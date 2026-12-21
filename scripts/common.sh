# shellcheck shell=sh
# This file is only sourced. The scripts that source it use its variables, but older versions
# of the linter, like the one on the Ubuntu runner, check this file on its own and report
# them as unused.
# shellcheck disable=SC2034
# Shared setup for the scripts in this folder. Sourced from the repository root.

# Load .env and export its values so Terraform and the Azure CLI can see them
if [ -f .env ]; then
  set -a
  # shellcheck disable=SC1091
  . ./.env
  set +a
fi

# Default value of a variable in infra/variables.tf
tf_default() {
  awk -v name="$1" '
    $0 ~ "^variable \"" name "\"" { found = 1 }
    found && $1 == "default" { gsub(/"/, "", $3); print $3; exit }
  ' infra/variables.tf
}

# Auth: in CI, azure/login signs the Azure CLI in and Terraform uses OIDC (ARM_USE_OIDC).
# Locally, both use the current `az login` session
if [ -z "$ARM_SUBSCRIPTION_ID" ]; then
  ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv 2>/dev/null || true)
fi
if [ -z "$ARM_SUBSCRIPTION_ID" ]; then
  echo "Error: no Azure subscription found (run 'az login' or set ARM_SUBSCRIPTION_ID in .env)" >&2
  exit 1
fi
export ARM_SUBSCRIPTION_ID
subscription_id="$ARM_SUBSCRIPTION_ID"

# owner/repo from GITHUB_REPOSITORY (set by GitHub Actions), or from the origin remote
repo="$GITHUB_REPOSITORY"
if [ -z "$repo" ]; then
  repo=$(git remote get-url origin 2>/dev/null | sed -n 's#.*github\.com[:/]\(.*\)$#\1#p' | sed 's#\.git$##')
fi
if [ -z "$repo" ]; then
  echo "Error: could not determine the GitHub repository; set GITHUB_REPOSITORY=<owner>/<repo>" >&2
  exit 1
fi
# Terraform links the Vercel project to this repository
TF_VAR_github_repository="$repo"
export TF_VAR_github_repository

# The Vercel team the project belongs to, when it is not the personal account
if [ -z "$TF_VAR_vercel_team" ] && [ -n "$VERCEL_TEAM" ]; then
  TF_VAR_vercel_team="$VERCEL_TEAM"
  export TF_VAR_vercel_team
fi

# The Cloudflare token, for the optional Cloudflare DNS record (cloudflare_dns in
# infra/variables.tf). It is only read by Terraform, never printed, and may be empty
if [ -z "$TF_VAR_cloudflare_api_token" ] && [ -n "$CLOUDFLARE_API_TOKEN" ]; then
  TF_VAR_cloudflare_api_token="$CLOUDFLARE_API_TOKEN"
  export TF_VAR_cloudflare_api_token
fi

# The names the project is built from: infra/variables.tf holds the closed lists
app="${TF_VAR_app:-$(tf_default app)}"
domain="${TF_VAR_domain:-$(tf_default domain)}"

# Projects that keep the template's name would share state
if [ "$app" = "changeme" ]; then
  echo "Error: app is still the template default 'changeme'; change it in infra/variables.tf" >&2
  exit 1
fi

# Azure region of the state storage. The short code goes in the names and the region tag
location="${LOCATION:-westeurope}"
location_short="${LOCATION_SHORT:-weu}"

# Terraform state storage, named by the Azure naming rules. State is an environment of its own
# (`global`). The account name takes no hyphens and has at most 24 characters, so app and
# domain share 13 (24 - st - global - region code). Set TFSTATE_STORAGE_ACCOUNT to override
# the name when it is already taken
state_base="$app-$domain-global-$location_short"
state_compact=$(printf '%s' "$state_base" | tr -d '-')
state_rg="${TFSTATE_RESOURCE_GROUP:-rg-$state_base}"
state_account="${TFSTATE_STORAGE_ACCOUNT:-st$state_compact}"
state_container="${TFSTATE_CONTAINER:-tfstate}"
state_key="${TFSTATE_KEY:-terraform.tfstate}"

if [ "${#state_account}" -gt 24 ]; then
  echo "Error: the state storage account name '$state_account' is longer than 24 characters; shorten app or domain, or set TFSTATE_STORAGE_ACCOUNT" >&2
  exit 1
fi

# Days that deleted state blobs and containers stay recoverable
state_retention_days=14

# Role that lets an identity read and write the state with Entra ID sign-in
state_data_role="Storage Blob Data Contributor"

# Role that lets an identity only read the state (the pull request plan)
state_read_role="Storage Blob Data Reader"

# gh_signed_in: true when the GitHub CLI is installed and signed in
gh_signed_in() {
  command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1
}

# shared_variable <name> <owner/repo>: the value of a GitHub Actions variable as the workflows
# see it. The repository variable wins, otherwise the organization variable shared with the
# repository. Prints nothing when neither is set
shared_variable() {
  shared_value=$(gh variable get "$1" --repo "$2" 2>/dev/null || true)
  if [ -z "$shared_value" ]; then
    shared_value=$(gh api --paginate "repos/$2/actions/organization-variables" \
      --jq ".variables[] | select(.name == \"$1\") | .value" 2>/dev/null | sed -n 1p || true)
  fi
  printf '%s' "$shared_value"
}

# resolve_shared_identity <owner/repo>: reads ARM_CLIENT_ID (the identity that deploys),
# ARM_PLAN_CLIENT_ID (the pull request identity) and ARM_TENANT_ID as they are in effect and
# sets shared_client_id, shared_plan_client_id and shared_tenant_id. Setup never writes these
# variables. When the GitHub CLI is not signed in it reads them from the environment of the
# command instead. Stops before anything has been changed when one of them is not set. Keep this text
# the same in both templates
resolve_shared_identity() {
  if gh_signed_in; then
    shared_client_id=$(shared_variable ARM_CLIENT_ID "$1")
    shared_plan_client_id=$(shared_variable ARM_PLAN_CLIENT_ID "$1")
    shared_tenant_id=$(shared_variable ARM_TENANT_ID "$1")
  else
    echo "The GitHub CLI is not signed in, so the identity variables are read from the environment of this command"
    shared_client_id="$ARM_CLIENT_ID"
    shared_plan_client_id="$ARM_PLAN_CLIENT_ID"
    shared_tenant_id="$ARM_TENANT_ID"
  fi
  shared_missing=false
  for shared_pair in "ARM_CLIENT_ID:$shared_client_id" "ARM_PLAN_CLIENT_ID:$shared_plan_client_id" \
    "ARM_TENANT_ID:$shared_tenant_id"; do
    if [ -z "${shared_pair#*:}" ]; then
      echo "Error: ${shared_pair%%:*} is not set. Set it as a variable of your GitHub organization, or of $1 to use another value (Settings > Secrets and variables > Actions > Variables), then run this script again. Nothing was changed." >&2
      shared_missing=true
    fi
  done
  if [ "$shared_missing" = true ]; then
    return 1
  fi
  for shared_check in "$shared_client_id" "$shared_plan_client_id" "$shared_tenant_id"; do
    if ! printf '%s' "$shared_check" | grep -Eqx '[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}'; then
      echo "Error: ARM_CLIENT_ID, ARM_PLAN_CLIENT_ID and ARM_TENANT_ID must be GUIDs. Nothing was changed." >&2
      return 1
    fi
  done
  shared_client_lc=$(printf '%s' "$shared_client_id" | tr '[:upper:]' '[:lower:]')
  shared_plan_client_lc=$(printf '%s' "$shared_plan_client_id" | tr '[:upper:]' '[:lower:]')
  if [ "$shared_client_lc" = "$shared_plan_client_lc" ]; then
    echo "Error: ARM_PLAN_CLIENT_ID must be a different identity from ARM_CLIENT_ID: pull requests must not sign in as the identity that writes. Nothing was changed." >&2
    return 1
  fi
}

# find_identity <client id>: finds the user-assigned managed identity with this client ID in
# the subscriptions you can see, and sets found_identity_name, found_identity_rg,
# found_identity_subscription and found_identity_principal_id. A read only, so setup can
# check both identities before it changes anything
find_identity() {
  found_identity_name=""
  # Azure returns client IDs in lower case and the query compares exactly
  find_client_id=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  find_subscriptions=$(az account list --query "[?state=='Enabled'].id" -o tsv) ||
    { echo "Error: could not list your Azure subscriptions (az account list); run az login. Nothing was changed." >&2; return 1; }
  find_failed=0
  for find_subscription in $find_subscriptions; do
    if find_result=$(az identity list --subscription "$find_subscription" \
      --query "[?clientId=='$find_client_id'] | [0:1].[name, resourceGroup, principalId]" -o tsv 2>/dev/null); then
      if [ -n "$find_result" ]; then
        found_identity_name=$(printf '%s\n' "$find_result" | cut -f1)
        found_identity_rg=$(printf '%s\n' "$find_result" | cut -f2)
        found_identity_principal_id=$(printf '%s\n' "$find_result" | cut -f3)
        found_identity_subscription="$find_subscription"
        return 0
      fi
    else
      find_failed=$((find_failed + 1))
    fi
  done
  if [ "$find_failed" -gt 0 ]; then
    echo "Error: no managed identity with client ID $1 in the subscriptions that could be read, and $find_failed subscription(s) could not be read (az identity list failed: an expired sign-in or a missing permission). Run az login or ask for read access, and try again. Nothing was changed." >&2
  else
    echo "Error: no managed identity with client ID $1 in the subscriptions you can see (az account list). Sign in with an account that can read it. Nothing was changed." >&2
  fi
  return 1
}

# check_deploy_identity <name> <resource group> <subscription>: stops when the deploy identity
# holds a federated credential that a pull request, or the plan environment, can sign in with.
# That identity writes state and deploys, so such a credential, whichever repository it was
# added for, would let pull request code sign in as it. Setup does not delete credentials of
# a shared identity: it names the credential and stops, before any change
check_deploy_identity() {
  if ! deploy_credentials=$(az identity federated-credential list --identity-name "$1" \
    --resource-group "$2" --subscription "$3" --query "[].[name, subject]" -o tsv); then
    echo "Error: could not list the federated credentials of $1. Nothing was changed." >&2
    return 1
  fi
  deploy_unsafe=false
  while IFS="$(printf '\t')" read -r deploy_cred_name deploy_cred_subject; do
    case "$deploy_cred_subject" in
      *:pull_request | *:pull_request:* | *:environment:plan)
        echo "Error: the deploy identity $1 has the federated credential $deploy_cred_name, which trusts $deploy_cred_subject. Pull requests would sign in as the identity that writes. Delete that credential, then run this script again. Nothing was changed." >&2
        deploy_unsafe=true
        ;;
    esac
  done <<EOF
$deploy_credentials
EOF
  if [ "$deploy_unsafe" = true ]; then
    return 1
  fi
}

# retry <attempts> <seconds> <command...>: new role assignments can take a while to
# replicate, so try again a few times before giving up
retry() {
  retry_attempts=$1
  retry_wait=$2
  shift 2
  retry_try=1
  until "$@"; do
    if [ "$retry_try" -ge "$retry_attempts" ]; then
      return 1
    fi
    retry_try=$((retry_try + 1))
    sleep "$retry_wait"
  done
}

# with_state_tags <command...>: runs the command with the tag set of the state resources added
# as --tags. Tag keys are lowercase with no separator, and `hosted` says where the project
# runs. The tags go on the create call itself: a tag policy with the deny effect refuses a
# resource group or account that is created first and tagged afterwards
with_state_tags() {
  set -- "$@" --tags "app=$app" "domain=$domain" "environment=global" "region=$location_short" \
    "managedby=$repo" "hosted=vercel"
  if [ -n "$RESOURCE_OWNER" ]; then
    set -- "$@" "owner=$RESOURCE_OWNER"
  fi
  "$@"
}

# warn_without_owner <what>: RESOURCE_OWNER is optional, but an organization may require an
# owner tag, and then Azure refuses the create. Say so before the call, not after the refusal
warn_without_owner() {
  if [ -z "$RESOURCE_OWNER" ]; then
    echo "Warning: RESOURCE_OWNER is not set, so $1 is created without an owner tag. If your organization requires one, Azure will refuse it: set RESOURCE_OWNER in .env and run this again." >&2
  fi
}

# tag_resource <resource id>: merges the tag set of the state resources onto a resource and
# keeps any other tags, so a store made by an earlier run is brought up to date
tag_resource() {
  with_state_tags az tag update --resource-id "$1" --subscription "$subscription_id" --operation Merge --output none
}

# ensure_state_storage: creates the state resource group and storage account when missing,
# then applies the account settings on every run, so a store made by an earlier run is brought
# up to date. The state is read and written with Entra ID sign-in, so shared-key access is
# off. Versioning and soft delete keep earlier and deleted state recoverable.
# Sets state_rg_scope and state_account_scope
ensure_state_storage() {
  state_rg_scope="/subscriptions/$subscription_id/resourceGroups/$state_rg"
  if [ "$(az group exists --name "$state_rg" --subscription "$subscription_id")" != "true" ]; then
    warn_without_owner "the resource group $state_rg"
    echo "Creating resource group $state_rg"
    with_state_tags az group create --name "$state_rg" --location "$location" \
      --subscription "$subscription_id" --output none
  fi
  tag_resource "$state_rg_scope"

  if ! az storage account show --name "$state_account" --resource-group "$state_rg" \
    --subscription "$subscription_id" >/dev/null 2>&1; then
    available=$(az storage account check-name --name "$state_account" \
      --subscription "$subscription_id" --query nameAvailable -o tsv)
    if [ "$available" != "true" ]; then
      echo "Error: the storage account name $state_account is already taken; set TFSTATE_STORAGE_ACCOUNT to another name" >&2
      exit 1
    fi
    warn_without_owner "the storage account $state_account"
    echo "Creating storage account $state_account"
    with_state_tags az storage account create --name "$state_account" --resource-group "$state_rg" \
      --subscription "$subscription_id" --location "$location" \
      --sku Standard_LRS --kind StorageV2 --min-tls-version TLS1_2 \
      --allow-blob-public-access false --allow-shared-key-access false --output none
  fi

  az storage account update --name "$state_account" --resource-group "$state_rg" \
    --subscription "$subscription_id" --min-tls-version TLS1_2 \
    --allow-blob-public-access false --allow-shared-key-access false --output none
  az storage account blob-service-properties update --account-name "$state_account" \
    --resource-group "$state_rg" --subscription "$subscription_id" \
    --enable-versioning true \
    --enable-delete-retention true --delete-retention-days "$state_retention_days" \
    --enable-container-delete-retention true \
    --container-delete-retention-days "$state_retention_days" --output none

  state_account_scope=$(az storage account show --name "$state_account" \
    --resource-group "$state_rg" --subscription "$subscription_id" --query id -o tsv)
  tag_resource "$state_account_scope"
}

# role_assignment_ids <assignee object id> <role> <scope>: ids of the assignments made at
# exactly this scope (not on a parent or a child). Azure may change the case of a scope.
# It lists by object id and doesn't look the principal up in Microsoft Graph, so a principal
# that has not replicated yet is not an error. Fails when the Azure call fails, so that a
# failed call is never taken for "no assignments".
# Call it as `ids=$(role_assignment_ids ...)` (or with `|| return 1`), never inside another
# command substitution, which would hide the failure
role_assignment_ids() {
  role_scope_lc=$(printf '%s' "$3" | tr '[:upper:]' '[:lower:]')
  if ! role_list=$(az role assignment list --assignee-object-id "$1" --fill-principal-name false \
    --role "$2" --scope "$3" --subscription "$subscription_id" --query "[].[id,scope]" -o tsv); then
    echo "Error: could not list the $2 assignments on $3" >&2
    return 1
  fi
  while IFS="$(printf '\t')" read -r role_id role_found_scope; do
    if [ "$(printf '%s' "$role_found_scope" | tr '[:upper:]' '[:lower:]')" = "$role_scope_lc" ]; then
      echo "$role_id"
    fi
  done <<EOF
$role_list
EOF
}

# ensure_role <assignee object id> <ServicePrincipal|User> <role> <scope>
ensure_role() {
  existing_role_ids=$(role_assignment_ids "$1" "$3" "$4") || return 1
  if [ -n "$existing_role_ids" ]; then
    return 0
  fi
  echo "Assigning $3 on $4"
  retry 5 10 az role assignment create --assignee-object-id "$1" \
    --assignee-principal-type "$2" --role "$3" --scope "$4" --subscription "$subscription_id" --output none
}
