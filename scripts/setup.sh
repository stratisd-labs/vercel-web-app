#!/usr/bin/env sh
set -e

# One-time setup, run by the owner with their own `az login` session (and `gh auth login`).
# It creates this project's Terraform state storage in Azure, lets the shared state identity
# read and write that state, lets this repository sign in as that identity (OIDC, no secret),
# and creates the GitHub environments and variables the workflows use.
# Safe to re-run: existing pieces are reused, nothing is duplicated.
#
# The shared state identity is a user-assigned managed identity that already exists. Its name
# and resource group come from .env (see .env.example), never from this repository.

# shellcheck source=scripts/common.sh
. ./scripts/common.sh

for required in TFSTATE_IDENTITY_NAME TFSTATE_IDENTITY_RESOURCE_GROUP; do
  eval "value=\$$required"
  if [ -z "$value" ]; then
    echo "Error: $required is not set; add it to .env (see .env.example)" >&2
    exit 1
  fi
done
identity_name="$TFSTATE_IDENTITY_NAME"
identity_rg="$TFSTATE_IDENTITY_RESOURCE_GROUP"
# The identity can live in another subscription than the project
identity_subscription="${TFSTATE_IDENTITY_SUBSCRIPTION_ID:-$subscription_id}"

tenant_id=$(az account show --subscription "$subscription_id" --query tenantId -o tsv)

# Client id and object id of the identity. Both are plain reads
identity_ids=$(az identity show --name "$identity_name" --resource-group "$identity_rg" \
  --subscription "$identity_subscription" --query "[clientId, principalId]" -o tsv) ||
  { echo "Error: could not read the managed identity $identity_name in $identity_rg" >&2; exit 1; }
identity_client_id=$(printf '%s\n' "$identity_ids" | sed -n 1p)
identity_principal_id=$(printf '%s\n' "$identity_ids" | sed -n 2p)

# The state storage account is created here because the identity only gets access to the
# state resource group, so it could not create it. Microsoft.Storage must be registered
az provider register --subscription "$subscription_id" --namespace Microsoft.Storage --wait
ensure_state_storage

# The identity can read and write this project's state, and nothing else
ensure_role "$identity_principal_id" ServicePrincipal "$state_data_role" "$state_rg_scope"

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
credential_prefix="gh-$(printf '%s' "$repo" | tr '/' '-')"

# ensure_federated_credential <name> <subject>: adds the credential to the shared identity, or
# updates its subject. An identity takes 20 federated credentials, and the workflows use two
# per repository. Azure rejects credentials written to one identity at the same time, so don't
# run this script for several repositories in parallel
ensure_federated_credential() {
  if az identity federated-credential show --name "$1" --identity-name "$identity_name" \
    --resource-group "$identity_rg" --subscription "$identity_subscription" >/dev/null 2>&1; then
    az identity federated-credential update --name "$1" --identity-name "$identity_name" \
      --resource-group "$identity_rg" --subscription "$identity_subscription" \
      --issuer "https://token.actions.githubusercontent.com" --subject "$2" \
      --audiences "api://AzureADTokenExchange" --output none
  else
    echo "Adding federated credential $1 for $2"
    az identity federated-credential create --name "$1" --identity-name "$identity_name" \
      --resource-group "$identity_rg" --subscription "$identity_subscription" \
      --issuer "https://token.actions.githubusercontent.com" --subject "$2" \
      --audiences "api://AzureADTokenExchange" --output none
  fi
}

# Apply runs in the production environment. The pull request plan runs in the plan environment.
# The credentials trust those two environments, not a branch or a pull request
ensure_federated_credential "$credential_prefix-production" "$subject_prefix:environment:production"
ensure_federated_credential "$credential_prefix-plan" "$subject_prefix:environment:plan"

if [ "$gh_ready" != true ]; then
  echo
  echo "The GitHub CLI is not signed in, so do these steps by hand (see the README):"
  echo "  Create the environments production (deploy from main only) and plan"
  echo "  Add these repository variables (Settings > Secrets and variables > Actions > Variables):"
  echo "    ARM_CLIENT_ID=$identity_client_id"
  echo "    ARM_TENANT_ID=$tenant_id"
  echo "    ARM_SUBSCRIPTION_ID=$subscription_id"
  echo "  Add the secret VERCEL_API_TOKEN to both environments"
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

# The identity's client id, the tenant and the subscription are not secrets, but they stay out
# of the repository: the workflows read them from repository variables. The job conditions
# read them too, which only repository-level variables allow
echo "Setting repository variables on $repo"
gh variable set ARM_CLIENT_ID --repo "$repo" --body "$identity_client_id"
gh variable set ARM_TENANT_ID --repo "$repo" --body "$tenant_id"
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
