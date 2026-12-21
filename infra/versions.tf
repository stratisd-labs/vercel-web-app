terraform {
  required_version = ">= 1.7"

  # Configured at init time by scripts/apply.sh and scripts/plan.sh. The state is read and
  # written with Entra ID sign-in (OIDC in GitHub Actions): shared-key access is off on the
  # state account, and there is no storage key or secret anywhere
  backend "azurerm" {
    use_azuread_auth = true
  }

  required_providers {
    vercel = {
      source  = "vercel/vercel"
      version = "~> 5.0"
    }
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 4.52"
    }
  }
}

# The API token comes from the VERCEL_API_TOKEN environment variable, never from a file
provider "vercel" {
  team = var.vercel_team != "" ? var.vercel_team : null
}

# Only used when cloudflare_dns is on, see infra/cloudflare.tf. The provider insists on a token
# even when no resource uses it, so with no token it gets a placeholder that is never sent
# anywhere: with cloudflare_dns off, Terraform makes no Cloudflare call
provider "cloudflare" {
  api_token = var.cloudflare_api_token != "" ? var.cloudflare_api_token : "0000000000000000000000000000000000000000"
}
