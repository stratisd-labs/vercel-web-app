#!/usr/bin/env sh
set -e

# One-time setup, run by the owner with their own `az login` session (and `gh auth login`).
# It creates this project's Terraform state storage in Azure, lets the shared deploy identity
# read and write that state, lets this repository sign in as the shared identities (OIDC, no
# secret), and creates the GitHub environments and variables the workflows use. It creates no
# identity: the deploy identity (ARM_CLIENT_ID) and the pull request identity
# (ARM_PLAN_CLIENT_ID) are shared user-assigned managed identities that already exist. Their
# client IDs and the tenant come from GitHub variables (the repository's, otherwise the
# organization's), never from this repository, and this script never writes them. The only
# identity variable it writes is ARM_SUBSCRIPTION_ID.
# Safe to re-run: existing pieces are reused, nothing is duplicated.

# shellcheck source=scripts/common.sh
. ./scripts/common.sh

# Find both identities before changing anything: a variable that is not set, or an identity
# that can't be found, stops the script here
resolve_shared_identity "$repo"
subscription_tenant=$(az account show --subscription "$subscription_id" --query tenantId -o tsv)
subscription_tenant=$(printf '%s' "$subscription_tenant" | tr '[:upper:]' '[:lower:]')
shared_tenant_lc=$(printf '%s' "$shared_tenant_id" | tr '[:upper:]' '[:lower:]')
if [ "$subscription_tenant" != "$shared_tenant_lc" ]; then
  echo "Error: ARM_TENANT_ID is not the tenant of subscription $subscription_id. Nothing was changed." >&2
  exit 1
fi

# The deploy identity reads and writes the state (production apply). The pull request identity
# only reads it (pull request plans)
find_identity "$shared_client_id"
identity_name=$found_identity_name
identity_rg=$found_identity_rg
identity_subscription=$found_identity_subscription
identity_principal_id=$found_identity_principal_id
find_identity "$shared_plan_client_id"
plan_identity_name=$found_identity_name
plan_identity_rg=$found_identity_rg
plan_identity_subscription=$found_identity_subscription
plan_identity_principal_id=$found_identity_principal_id
if [ "$plan_identity_principal_id" = "$identity_principal_id" ]; then
  echo "Error: ARM_CLIENT_ID and ARM_PLAN_CLIENT_ID are the same identity: pull requests must not sign in as the identity that writes. Nothing was changed." >&2
  exit 1
fi
check_deploy_identity "$identity_name" "$identity_rg" "$identity_subscription"

# The state storage account is created here because the identity only gets access to the
# state resource group, so it could not create it. Microsoft.Storage must be registered
az provider register --subscription "$subscription_id" --namespace Microsoft.Storage --wait
ensure_state_storage

# The identity can read and write this project's state, and nothing else. The plan identity
# can only read it: a pull request plan never writes, and it runs code from a branch
ensure_role "$identity_principal_id" ServicePrincipal "$state_data_role" "$state_rg_scope"
ensure_role "$plan_identity_principal_id" ServicePrincipal "$state_read_role" "$state_rg_scope"

# The person running the script needs the data role to run apply.sh and plan.sh locally
signed_in_user=$(az ad signed-in-user show --query id -o tsv 2>/dev/null || true)
if [ -n "$signed_in_user" ]; then
  ensure_role "$signed_in_user" User "$state_data_role" "$state_rg_scope"
fi

# The state container is created here too, so a pull request plan that runs before the first
# apply finds it. A new role assignment can take a few minutes to apply
retry 20 15 az storage container create --name "$state_container" \
  --account-name "$state_account" --subscription "$subscription_id" \
  --auth-mode login --output none

# Repositories can use a different subject format (e.g. immutable IDs:
# repo:<owner>@<id>/<repo>@<id>), so ask GitHub for it when the GitHub CLI is signed in
gh_ready=false
if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  gh_ready=true
fi
sub_prefix=""
if [ "$gh_ready" = true ]; then
  sub_prefix=$(gh api "repos/$repo/actions/oidc/customization/sub" --jq '.sub_claim_prefix // empty' 2>/dev/null || true)
fi
subject_prefix="${sub_prefix:-repo:$repo}"
# Azure takes letters, digits, - and _ in the name, up to 120 characters. Two repositories can
# still give the same name (a.b/c and a-b/c), which ensure_federated_credential catches
credential_prefix=$(printf 'gh-%s' "$repo" | tr -c 'A-Za-z0-9_\n-' '-' | cut -c1-100)

# ensure_federated_credential <identity> <identity resource group> <identity subscription>
# <name> <subject> <plain subject>: adds the credential to a shared identity. An existing one
# with another subject is updated only when it belongs to this repository, that is the same
# subject in the other format (<plain subject> is the format with the repository's name, and
# immutable IDs are the other). Anything else is another repository's credential: stop,
# because updating it would move that repository's trust here. An identity takes 20 federated
# credentials, and this repository adds one to each of the two. Azure rejects credentials
# written to one identity at the same time, so don't run this script for several repositories
# in parallel
ensure_federated_credential() {
  if current_subject=$(az identity federated-credential show --name "$4" --identity-name "$1" \
    --resource-group "$2" --subscription "$3" --query subject -o tsv 2>/dev/null); then
    if [ "$current_subject" != "$5" ]; then
      current_plain=$(printf '%s' "$current_subject" | sed 's/@[0-9][0-9]*//g' | tr '[:upper:]' '[:lower:]')
      own_plain=$(printf '%s' "$6" | tr '[:upper:]' '[:lower:]')
      if [ "$current_plain" != "$own_plain" ]; then
        echo "Error: the federated credential $4 on $1 trusts $current_subject, which is not this repository. Two repositories share this name, or the credential was changed by hand. Nothing more was changed; remove it or fix it by hand, then run this script again." >&2
        exit 1
      fi
      echo "Updating federated credential $4 to $5"
      az identity federated-credential update --name "$4" --identity-name "$1" \
        --resource-group "$2" --subscription "$3" \
        --issuer "https://token.actions.githubusercontent.com" --subject "$5" \
        --audiences "api://AzureADTokenExchange" --output none
    fi
  else
    echo "Adding federated credential $4 for $5 to $1"
    az identity federated-credential create --name "$4" --identity-name "$1" \
      --resource-group "$2" --subscription "$3" \
      --issuer "https://token.actions.githubusercontent.com" --subject "$5" \
      --audiences "api://AzureADTokenExchange" --output none
  fi
}

# Apply runs in the production environment, as the identity that writes. The pull request plan
# runs in the plan environment, as the identity that only reads. The credentials trust those
# two environments, not a branch or a pull request. The identity that writes has no plan
# credential, and the read-only one has no production credential
ensure_federated_credential "$identity_name" "$identity_rg" "$identity_subscription" \
  "$credential_prefix-production" "$subject_prefix:environment:production" \
  "repo:$repo:environment:production"
ensure_federated_credential "$plan_identity_name" "$plan_identity_rg" "$plan_identity_subscription" \
  "$credential_prefix-plan" "$subject_prefix:environment:plan" \
  "repo:$repo:environment:plan"

if [ "$gh_ready" != true ]; then
  echo
  echo "The GitHub CLI is not signed in, so do these steps by hand (see the README):"
  echo "  Create the environments production (deploy from main only) and plan"
  echo "  Add this repository variable (Settings > Secrets and variables > Actions > Variables):"
  echo "    ARM_SUBSCRIPTION_ID=$subscription_id"
  echo "  Add the secret VERCEL_API_TOKEN to both environments (and CLOUDFLARE_API_TOKEN, when cloudflare_dns is on)"
  exit 0
fi

# ensure_environment <name> <main only>: creates the environment when missing. For production
# it only deploys from main: without a branch rule, a workflow on any pushed branch that names
# the environment could sign in as the state identity. Reviewers and a wait timer that someone
# added to an existing environment are kept
ensure_environment() {
  env_url="repos/$repo/environments/$1"
  if [ "$2" != true ]; then
    if ! gh api "$env_url" >/dev/null 2>&1; then
      echo "Creating the $1 environment on $repo"
      gh api --method PUT "$env_url" --silent ||
        { echo "Error: could not create the $1 environment on $repo" >&2; exit 1; }
    fi
    return 0
  fi
  env_policy='{"protected_branches":false,"custom_branch_policies":true}'
  if ! gh api "$env_url" >/dev/null 2>&1; then
    echo "Creating the $1 environment on $repo, restricted to main"
    printf '{"deployment_branch_policy":%s}' "$env_policy" |
      gh api --method PUT "$env_url" --input - --silent ||
      { echo "Error: could not create the $1 environment on $repo" >&2; exit 1; }
  elif [ "$(gh api "$env_url" --jq '.deployment_branch_policy.custom_branch_policies // false')" != true ]; then
    echo "Restricting the $1 environment on $repo to main"
    # Updating an environment replaces its settings, so send the current ones back with it
    env_body=$(gh api "$env_url" --jq '{
      can_admins_bypass: (if .can_admins_bypass == null then true else .can_admins_bypass end),
      wait_timer: ([.protection_rules[]? | select(.type == "wait_timer") | .wait_timer] | first // 0),
      prevent_self_review: ([.protection_rules[]? | select(.type == "required_reviewers") | .prevent_self_review] | first // false),
      reviewers: [.protection_rules[]? | select(.type == "required_reviewers") | .reviewers[]? | {type: .type, id: .reviewer.id}],
      deployment_branch_policy: {protected_branches: false, custom_branch_policies: true}
    }') || { echo "Error: could not read the $1 environment on $repo" >&2; exit 1; }
    printf '%s' "$env_body" | gh api --method PUT "$env_url" --input - --silent ||
      { echo "Error: could not restrict the $1 environment on $repo" >&2; exit 1; }
  fi
  env_branches=$(gh api "$env_url/deployment-branch-policies" --jq '.branch_policies[].name') ||
    { echo "Error: could not read the branch rules of the $1 environment" >&2; exit 1; }
  if ! printf '%s\n' "$env_branches" | grep -qx main; then
    echo "Allowing deployments from main"
    gh api --method POST "$env_url/deployment-branch-policies" -f name=main --silent ||
      { echo "Error: could not add the main branch rule to the $1 environment" >&2; exit 1; }
  fi
}

ensure_environment production true
ensure_environment plan false

# The subscription is the only identity variable that belongs to this project. The identity
# variables (ARM_CLIENT_ID, ARM_PLAN_CLIENT_ID and ARM_TENANT_ID) are never written here, so
# the organization's values stay in effect and a repository variable you set yourself is kept
echo "Setting ARM_SUBSCRIPTION_ID on $repo"
gh variable set ARM_SUBSCRIPTION_ID --repo "$repo" --body "$subscription_id"
for override in RESOURCE_OWNER TFSTATE_RESOURCE_GROUP TFSTATE_STORAGE_ACCOUNT TFSTATE_CONTAINER TFSTATE_KEY LOCATION LOCATION_SHORT VERCEL_TEAM; do
  eval "override_value=\$$override"
  if [ -n "$override_value" ]; then
    gh variable set "$override" --repo "$repo" --body "$override_value"
  fi
done

# The Vercel token is a secret, so it goes in as a secret of each environment, read from the
# environment of this script and never printed. Vercel tokens have no read-only scope
if [ -n "$VERCEL_API_TOKEN" ]; then
  for token_env in production plan; do
    echo "Setting VERCEL_API_TOKEN on the $token_env environment"
    printf '%s' "$VERCEL_API_TOKEN" |
      gh secret set VERCEL_API_TOKEN --repo "$repo" --env "$token_env"
  done
else
  echo
  echo "Add the Vercel API token as the secret VERCEL_API_TOKEN of the production and plan"
  echo "environments (Settings > Environments), or set VERCEL_API_TOKEN in .env and re-run."
fi

# The optional Cloudflare token (cloudflare_dns in infra/variables.tf) goes in the same way. It is
# only written when it is set, so a project that does not use Cloudflare never gets the secret
if [ -n "$CLOUDFLARE_API_TOKEN" ]; then
  for token_env in production plan; do
    echo "Setting CLOUDFLARE_API_TOKEN on the $token_env environment"
    printf '%s' "$CLOUDFLARE_API_TOKEN" |
      gh secret set CLOUDFLARE_API_TOKEN --repo "$repo" --env "$token_env"
  done
fi
