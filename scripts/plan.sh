#!/usr/bin/env sh
set -e

# Shows what apply.sh would change, without changing anything: it reads the real state and the
# Vercel project and prints the Terraform plan. Nothing is applied. The state lock is not
# taken, so a plan never blocks an apply or another plan.
# Needs VERCEL_API_TOKEN. Vercel tokens have no read-only scope, so this token can change the
# project too: only the plan environment's jobs from this repository ever get it

# shellcheck source=scripts/common.sh
. ./scripts/common.sh

if [ -z "$VERCEL_API_TOKEN" ]; then
  echo "Error: VERCEL_API_TOKEN is not set; add it to .env (see .env.example)" >&2
  exit 1
fi

# Before the first apply there is no state blob. Terraform's backend would then try to write an
# empty state, which the read-only identity of the pull request plan is not allowed to do. So
# only a definite "no" counts as not applied yet: the az call is a plain assignment, so an Azure
# error stops the script instead of passing as "no"
state_blob_exists=$(az storage blob exists --auth-mode login --account-name "$state_account" \
  --container-name "$state_container" --name "$state_key" --subscription "$subscription_id" \
  --query exists -o tsv)
if [ "$state_blob_exists" != "true" ]; then
  echo "Not applied yet: there is no state, so there is nothing to plan against. Apply once first (a push to main, or scripts/apply.sh)."
  exit 0
fi

terraform -chdir=infra init -input=false -reconfigure \
  -backend-config="resource_group_name=$state_rg" \
  -backend-config="storage_account_name=$state_account" \
  -backend-config="container_name=$state_container" \
  -backend-config="key=$state_key" \
  -backend-config="subscription_id=$subscription_id"

terraform -chdir=infra plan -input=false -lock=false -no-color
