# Optional: the site's DNS record in Cloudflare. Off by default (cloudflare_dns = false): then
# nothing here exists, no Cloudflare token is needed and the records are created by hand, see
# the custom_domain_dns_records output and the Show DNS records task.
#
# Terraform manages only the record the site needs, never the rest of the zone. It is DNS only
# (not proxied): Vercel handles HTTPS and caching. A record with the same name and type that
# already exists is taken over on the first apply (allow_overwrite), not duplicated.
#
# The record is always a CNAME to the host Vercel recommends for the project, for an apex domain
# too: Cloudflare serves a CNAME at the apex as an A record (CNAME flattening). A record Terraform
# already manages as an A record is replaced: the type changes, so the apply deletes the A record
# and then creates the CNAME, a short gap in resolution. A hand-made A record that Terraform does
# not manage has to be deleted first, Cloudflare cannot hold both on one name.
#
# Vercel only reports an ownership check (a TXT record) after the domain exists, which
# Terraform cannot use to plan, so that record is not managed here: Show DNS records lists it
locals {
  # The zone is the last two labels of the domain. Domains under a multi-part suffix such as
  # example.co.uk are not supported
  domain_labels   = split(".", var.custom_domain)
  cloudflare_zone = join(".", slice(local.domain_labels, max(length(local.domain_labels) - 2, 0), length(local.domain_labels)))
}

data "cloudflare_zones" "main" {
  count = var.cloudflare_dns ? 1 : 0

  filter {
    name = local.cloudflare_zone
  }

  lifecycle {
    precondition {
      condition     = var.custom_domain != ""
      error_message = "cloudflare_dns is on but custom_domain is empty. Set custom_domain in infra/variables.tf, or turn cloudflare_dns off."
    }

    precondition {
      condition     = var.cloudflare_api_token != ""
      error_message = "cloudflare_dns is on but there is no Cloudflare API token. Set CLOUDFLARE_API_TOKEN in .env (and run setup.sh to store it in the GitHub environments), or turn cloudflare_dns off."
    }

    postcondition {
      condition     = length(self.zones) == 1
      error_message = "The Cloudflare zone ${local.cloudflare_zone} was not found, or the token cannot see it. Check the zone name (domains under a suffix such as .co.uk are not supported) and that the token has Zone Read and DNS Edit on that zone."
    }
  }
}

resource "cloudflare_record" "custom_domain" {
  count = var.cloudflare_dns ? 1 : 0

  zone_id         = data.cloudflare_zones.main[0].zones[0].id
  name            = var.custom_domain
  type            = "CNAME"
  content         = local.recommended_cname
  proxied         = false
  ttl             = 1
  allow_overwrite = true
}
