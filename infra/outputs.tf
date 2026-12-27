output "project_name" {
  description = "Name of the Vercel project, <framework>-<app>-<domain>."
  value       = local.project_name
}

output "project_id" {
  description = "ID of the Vercel project."
  value       = vercel_project.main.id
}

output "custom_domain_dns_records" {
  description = "DNS records to create at your DNS provider for the custom domain. Empty when no custom domain is set. The values are Vercel's recommendation for this project, the same ones its dashboard shows."
  value = var.custom_domain == "" ? [] : concat(
    local.custom_domain_records,
    [for challenge in vercel_project_domain.main[0].verification : {
      type  = challenge.type
      name  = challenge.domain
      value = challenge.value
    }]
  )
}

output "redirect_domain_dns_records" {
  description = "DNS records to create at your DNS provider for the redirect domains. A domain whose cloudflare_dns is off lists its A records (apex) or CNAME (subdomain); the ownership check Vercel asks for, if any, is listed for every redirect domain, because Terraform does not manage it. Empty when there are no redirect domains."
  value = flatten([
    for domain in keys(local.redirect_domains) : concat(
      local.redirect_domain_records[domain],
      [for challenge in vercel_project_domain.redirect[domain].verification : {
        type  = challenge.type
        name  = challenge.domain
        value = challenge.value
      }]
    )
  ])
}
