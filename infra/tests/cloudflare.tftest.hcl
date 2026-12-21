# Plans the optional Cloudflare record with mocked providers: nothing here reaches Cloudflare,
# Vercel or Azure. Run with `terraform -chdir=infra test` after `terraform init -backend=false`

mock_provider "vercel" {
  # What Vercel recommends for the domain: a per-project CNAME host (with the trailing dot Vercel
  # writes) and IPv4 addresses. Example values, not real ones
  mock_data "vercel_domain_config" {
    defaults = {
      recommended_cname = "abc123def456.vercel-dns-016.com."
      recommended_ipv4s = ["203.0.113.10", "203.0.113.11"]
    }
  }
}

mock_provider "cloudflare" {
  mock_data "cloudflare_zones" {
    defaults = {
      zones = [{ id = "zone-1", name = "example.com" }]
    }
  }
}

variables {
  app               = "changeme"
  github_repository = "owner/repo"
}

run "off_by_default_has_no_cloudflare_resources" {
  command = plan

  variables {
    custom_domain = "www.example.com"
  }

  assert {
    condition     = length(cloudflare_record.custom_domain) == 0
    error_message = "With cloudflare_dns off there must be no Cloudflare record."
  }

  assert {
    condition     = length(data.cloudflare_zones.main) == 0
    error_message = "With cloudflare_dns off Terraform must not look up a zone."
  }
}

# These two read the recommended host, which Vercel only knows once the domain is on the project: on a
# new project it is known after apply, so they apply against the mocks
run "subdomain_gets_a_cname_that_is_not_proxied" {
  command = apply

  variables {
    custom_domain        = "www.example.com"
    cloudflare_dns       = true
    cloudflare_api_token = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMN"
  }

  assert {
    condition     = local.cloudflare_zone == "example.com"
    error_message = "The zone is the last two labels of the domain."
  }

  assert {
    condition = (
      cloudflare_record.custom_domain[0].type == "CNAME" &&
      cloudflare_record.custom_domain[0].name == "www.example.com" &&
      cloudflare_record.custom_domain[0].content == "abc123def456.vercel-dns-016.com" &&
      cloudflare_record.custom_domain[0].zone_id == "zone-1"
    )
    error_message = "A subdomain needs one CNAME to the host Vercel recommends, without its trailing dot, in the zone."
  }

  assert {
    condition     = cloudflare_record.custom_domain[0].proxied == false && cloudflare_record.custom_domain[0].allow_overwrite == true
    error_message = "The record is DNS only and takes over an existing record."
  }
}

run "apex_domain_gets_a_cname_too" {
  command = apply

  variables {
    custom_domain        = "example.com"
    cloudflare_dns       = true
    cloudflare_api_token = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMN"
  }

  assert {
    condition = (
      cloudflare_record.custom_domain[0].type == "CNAME" &&
      cloudflare_record.custom_domain[0].name == "example.com" &&
      cloudflare_record.custom_domain[0].content == "abc123def456.vercel-dns-016.com"
    )
    error_message = "An apex domain needs one CNAME to the recommended host (Cloudflare flattens it)."
  }

  assert {
    condition     = cloudflare_record.custom_domain[0].proxied == false && cloudflare_record.custom_domain[0].allow_overwrite == true
    error_message = "The apex record is DNS only and takes over an existing record."
  }

  assert {
    condition     = length(cloudflare_record.custom_domain) == 1
    error_message = "Only the site's one record is managed."
  }
}

run "switch_off_subdomain_lists_the_recommended_cname" {
  command = apply

  variables {
    custom_domain = "www.example.com"
  }

  assert {
    condition     = length(cloudflare_record.custom_domain) == 0
    error_message = "With cloudflare_dns off there must be no Cloudflare resource."
  }

  assert {
    condition = (
      output.custom_domain_dns_records[0].type == "CNAME" &&
      output.custom_domain_dns_records[0].name == "www.example.com" &&
      output.custom_domain_dns_records[0].value == "abc123def456.vercel-dns-016.com"
    )
    error_message = "A subdomain lists the recommended CNAME."
  }
}

run "switch_off_apex_lists_the_recommended_ipv4s_as_a_records" {
  command = apply

  variables {
    custom_domain = "example.com"
  }

  assert {
    condition = (
      length([for r in output.custom_domain_dns_records : r if r.type == "A"]) == 2 &&
      [for r in output.custom_domain_dns_records : r.value if r.type == "A"] == ["203.0.113.10", "203.0.113.11"] &&
      length([for r in output.custom_domain_dns_records : r if r.type == "CNAME"]) == 0
    )
    error_message = "An apex domain lists the recommended IPv4 addresses as A records and no CNAME."
  }
}

run "no_custom_domain_reads_and_lists_nothing" {
  command = apply

  assert {
    condition     = length(data.vercel_domain_config.main) == 0
    error_message = "With no custom domain Terraform must not ask Vercel for a domain configuration."
  }

  assert {
    condition     = length(output.custom_domain_dns_records) == 0
    error_message = "With no custom domain there are no DNS records."
  }
}

run "stops_without_a_token" {
  command = plan

  variables {
    custom_domain  = "www.example.com"
    cloudflare_dns = true
  }

  expect_failures = [data.cloudflare_zones.main]
}

run "stops_without_a_domain" {
  command = plan

  variables {
    cloudflare_dns       = true
    cloudflare_api_token = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMN"
  }

  expect_failures = [data.cloudflare_zones.main]
}

run "stops_when_the_zone_is_not_found" {
  command = plan

  variables {
    custom_domain        = "www.example.com"
    cloudflare_dns       = true
    cloudflare_api_token = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMN"
  }

  override_data {
    target = data.cloudflare_zones.main[0]
    values = {
      zones = []
    }
  }

  expect_failures = [data.cloudflare_zones.main]
}
