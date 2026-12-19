#!/usr/bin/env sh
set -e

# Applies the Terraform in infra/: it creates or updates the Vercel project. Locally it asks for
# confirmation, in CI it applies straight away. setup.sh must have been run once.
# Needs VERCEL_API_TOKEN (from .env locally, from the environment secret in CI)

# shellcheck source=scripts/common.sh
. ./scripts/common.sh

if [ -z "$VERCEL_API_TOKEN" ]; then
  echo "Error: VERCEL_API_TOKEN is not set; add it to .env (see .env.example)" >&2
  exit 1
fi

# A new role assignment can take a few minutes to apply
retry 20 15 az storage container create --name "$state_container" \
  --account-name "$state_account" --subscription "$subscription_id" \
  --auth-mode login --output none

terraform -chdir=infra init -input=false -reconfigure \
  -backend-config="resource_group_name=$state_rg" \
  -backend-config="storage_account_name=$state_account" \
  -backend-config="container_name=$state_container" \
  -backend-config="key=$state_key" \
  -backend-config="subscription_id=$subscription_id"

if [ "$CI" = "true" ]; then
  terraform -chdir=infra apply -input=false -auto-approve
else
  terraform -chdir=infra apply
fi
