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

# The record Vercel recommends for this project and domain: a per-project CNAME host and IPv4
# addresses. It is read, never hard-coded, so a change on Vercel's side shows up in the next plan.
# It only exists once the domain is added to the project, so on a new project its values are
# known after apply and one apply still sets the domain up end to end
data "vercel_domain_config" "main" {
  count = var.custom_domain != "" ? 1 : 0

  domain             = var.custom_domain
  project_id_or_name = vercel_project.main.id

  depends_on = [vercel_project_domain.main]
}

locals {
  # An apex domain has two labels. Most DNS providers cannot hold a CNAME there, so the manual
  # list gives the recommended IPv4 addresses; Cloudflare can (it flattens the CNAME)
  custom_domain_is_apex = length(split(".", var.custom_domain)) <= 2

  # Vercel writes the host with a trailing dot, Cloudflare stores it without one
  recommended_cname = var.custom_domain == "" ? "" : trimsuffix(data.vercel_domain_config.main[0].recommended_cname, ".")

  # What to create by hand when Cloudflare is not managed here: A records for an apex domain,
  # the CNAME for a subdomain. The custom_domain_dns_records output lists these
  custom_domain_records = var.custom_domain == "" ? [] : (
    local.custom_domain_is_apex
    ? [for ip in data.vercel_domain_config.main[0].recommended_ipv4s : { type = "A", name = var.custom_domain, value = ip }]
    : [{ type = "CNAME", name = var.custom_domain, value = local.recommended_cname }]
  )
}
