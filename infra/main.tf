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

# Optional redirect domains: each is added to the project as a redirect to custom_domain, a 308
# (permanent, keeps the method) that keeps the path and query string. The target has to be on the
# project first, hence the depends_on: custom_domain is a plain string, not a reference
resource "vercel_project_domain" "redirect" {
  for_each = local.redirect_domains

  project_id           = vercel_project.main.id
  domain               = each.key
  redirect             = var.custom_domain
  redirect_status_code = 308

  depends_on = [vercel_project_domain.main]

  lifecycle {
    precondition {
      condition     = var.custom_domain != ""
      error_message = "redirect_domains is set but custom_domain is empty: a redirect domain needs a main domain to redirect to. Set custom_domain in infra/variables.tf, or empty redirect_domains."
    }

    precondition {
      condition     = each.key != var.custom_domain
      error_message = "${each.key} is both custom_domain and a redirect domain. Remove it from redirect_domains."
    }
  }
}

# The record Vercel recommends for each redirect domain, as for the main domain above
data "vercel_domain_config" "redirect" {
  for_each = local.redirect_domains

  domain             = each.key
  project_id_or_name = vercel_project.main.id

  depends_on = [vercel_project_domain.redirect]
}

locals {
  redirect_domains = { for d in var.redirect_domains : d.domain => d }

  # What to create by hand for a redirect domain that is not managed in Cloudflare, the same
  # records as for the main domain: A records for an apex domain, the CNAME for a subdomain. A
  # domain managed in Cloudflare has none to create by hand
  redirect_domain_records = {
    for domain, d in local.redirect_domains : domain => d.cloudflare_dns ? [] : (
      length(split(".", domain)) <= 2
      ? [for ip in data.vercel_domain_config.redirect[domain].recommended_ipv4s : { type = "A", name = domain, value = ip }]
      : [{ type = "CNAME", name = domain, value = trimsuffix(data.vercel_domain_config.redirect[domain].recommended_cname, ".") }]
    )
  }
}
