locals {
  # Framework codes, as in the vercel-project-naming convention, and the framework each one
  # selects in Vercel. static selects none: Vercel serves the files as they are
  frameworks = {
    static = null
    next   = "nextjs"
    astro  = "astro"
    ng     = "angular"
    vite   = "vite"
    svk    = "sveltekit"
    nuxt   = "nuxtjs"
  }

  # <framework>-<app>-<domain>
  project_name = "${var.framework}-${var.app}-${var.domain}"

  # The record the custom domain needs: an A record for an apex domain, a CNAME for a subdomain.
  # The custom_domain_dns_records output and the optional Cloudflare record use the same one
  custom_domain_record = {
    type  = length(split(".", var.custom_domain)) > 2 ? "CNAME" : "A"
    value = length(split(".", var.custom_domain)) > 2 ? "cname.vercel-dns.com" : "76.76.21.21"
  }
}

# Vercel's Git integration builds and deploys every push: main to production and every pull
# request to a preview. There is no deploy workflow. Previews keep Vercel's default deployment
# protection, which this configuration does not change. The Vercel GitHub app must be installed
# on the repository first, see the README
resource "vercel_project" "main" {
  name           = local.project_name
  framework      = local.frameworks[var.framework]
  root_directory = var.root_directory

  install_command  = var.install_command
  build_command    = var.build_command
  output_directory = var.output_directory

  git_repository = {
    type = "github"
    repo = var.github_repository
  }
}

# Production waits for the GitHub check that runs the format, validate and lint steps. Vercel
# builds the deployment, but only assigns it to the production domains once that check passes
resource "vercel_project_deployment_check" "checks" {
  project_id = vercel_project.main.id

  name             = var.deployment_check_name
  requires         = "build-ready"
  blocks           = "deployment-alias"
  targets          = ["production"]
  is_rerequestable = false

  source = {
    kind                = "git-provider"
    provider            = "github"
    external_check_name = var.deployment_check_name
  }
}

# Only non-secret values belong here. A secret set through Terraform would pass through the
# GitHub workflow, the plan output and the state: set secrets in the Vercel dashboard instead
resource "vercel_project_environment_variable" "main" {
  for_each = var.environment_variables

  project_id = vercel_project.main.id
  key        = each.key
  value      = each.value
  target     = ["production", "preview"]
  sensitive  = false
}

# Optional custom domain, served by the production deployment. The DNS records are created at
# your DNS provider, see the custom_domain_dns_records output
resource "vercel_project_domain" "main" {
  count = var.custom_domain != "" ? 1 : 0

  project_id = vercel_project.main.id
  domain     = var.custom_domain
}
