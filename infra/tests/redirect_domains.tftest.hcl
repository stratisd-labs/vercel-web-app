# Plans the optional redirect domains with mocked providers: nothing here reaches Cloudflare,
# Vercel or Azure. Run with `terraform -chdir=infra test` after `terraform init -backend=false`

mock_provider "vercel" {
  # What Vercel recommends for a domain: a per-project CNAME host (with the trailing dot Vercel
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
  custom_domain     = "www.example.com"
}

run "no_redirect_domains_adds_nothing" {
  command = apply

  assert {
    condition     = length(vercel_project_domain.redirect) == 0 && length(data.vercel_domain_config.redirect) == 0
    error_message = "With no redirect domains there must be no redirect resource and no lookup."
  }

  assert {
    condition     = length(cloudflare_record.redirect_domain) == 0 && length(data.cloudflare_zones.redirect) == 0
    error_message = "With no redirect domains there must be no Cloudflare resource and no lookup."
  }

  assert {
    condition     = length(output.redirect_domain_dns_records) == 0
    error_message = "With no redirect domains the output is empty."
  }

  assert {
    condition     = length(vercel_project_domain.main) == 1 && vercel_project_domain.main[0].redirect == null
    error_message = "The main domain is unchanged: it serves the site and does not redirect."
  }
}

run "a_redirect_domain_redirects_to_the_main_domain_with_a_308" {
  command = apply

  variables {
    redirect_domains = [{ domain = "old.example.net" }]
  }

  assert {
    condition = (
      vercel_project_domain.redirect["old.example.net"].domain == "old.example.net" &&
      vercel_project_domain.redirect["old.example.net"].redirect == "www.example.com" &&
      vercel_project_domain.redirect["old.example.net"].redirect_status_code == 308
    )
    error_message = "A redirect domain must redirect to custom_domain with a 308."
  }

  assert {
    condition     = length(vercel_project_domain.redirect) == 1
    error_message = "One redirect domain, one resource."
  }
}

run "the_cloudflare_flag_is_off_by_default" {
  command = apply

  variables {
    redirect_domains = [{ domain = "old.example.net" }]
  }

  assert {
    condition     = length(cloudflare_record.redirect_domain) == 0 && length(data.cloudflare_zones.redirect) == 0
    error_message = "A redirect domain without the flag has no Cloudflare record and no zone lookup."
  }
}

run "a_domain_in_cloudflare_gets_a_cname_in_its_own_zone" {
  command = apply

  variables {
    redirect_domains     = [{ domain = "old.example.net", cloudflare_dns = true }]
    cloudflare_api_token = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMN"
  }

  assert {
    condition     = length(data.cloudflare_zones.redirect) == 1 && contains(keys(data.cloudflare_zones.redirect), "example.net")
    error_message = "The zone is the last two labels of the redirect domain, not the main domain's."
  }

  assert {
    condition = (
      cloudflare_record.redirect_domain["old.example.net"].type == "CNAME" &&
      cloudflare_record.redirect_domain["old.example.net"].name == "old.example.net" &&
      cloudflare_record.redirect_domain["old.example.net"].content == "abc123def456.vercel-dns-016.com" &&
      cloudflare_record.redirect_domain["old.example.net"].zone_id == "zone-1" &&
      cloudflare_record.redirect_domain["old.example.net"].proxied == false &&
      cloudflare_record.redirect_domain["old.example.net"].allow_overwrite == true
    )
    error_message = "A redirect domain in Cloudflare needs one CNAME to the host Vercel recommends, without its trailing dot, DNS only."
  }

  assert {
    condition     = length(cloudflare_record.custom_domain) == 0
    error_message = "A redirect domain's flag does not turn on the main domain's record."
  }

  assert {
    condition     = length([for r in output.redirect_domain_dns_records : r if r.type != "TXT"]) == 0
    error_message = "A domain in Cloudflare lists no A or CNAME record by hand, at most the ownership check Terraform does not manage."
  }
}

run "an_apex_domain_in_cloudflare_gets_a_cname_too" {
  command = apply

  variables {
    redirect_domains     = [{ domain = "example.net", cloudflare_dns = true }]
    cloudflare_api_token = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMN"
  }

  assert {
    condition     = cloudflare_record.redirect_domain["example.net"].type == "CNAME" && cloudflare_record.redirect_domain["example.net"].name == "example.net"
    error_message = "An apex redirect domain gets a CNAME too: Cloudflare flattens it."
  }
}

run "a_domain_outside_cloudflare_is_listed_by_hand" {
  command = apply

  variables {
    redirect_domains = [
      { domain = "old.example.net" },
      { domain = "example.org" },
    ]
  }

  assert {
    condition     = length(cloudflare_record.redirect_domain) == 0 && length(data.cloudflare_zones.redirect) == 0
    error_message = "Domains outside Cloudflare have no Cloudflare record."
  }

  assert {
    condition = (
      contains([for r in output.redirect_domain_dns_records : "${r.type} ${r.name} ${r.value}"], "CNAME old.example.net abc123def456.vercel-dns-016.com") &&
      contains([for r in output.redirect_domain_dns_records : "${r.type} ${r.name} ${r.value}"], "A example.org 203.0.113.10") &&
      contains([for r in output.redirect_domain_dns_records : "${r.type} ${r.name} ${r.value}"], "A example.org 203.0.113.11")
    )
    error_message = "A subdomain lists the recommended CNAME and an apex domain the recommended A records."
  }
}

run "a_mix_of_both" {
  command = apply

  variables {
    redirect_domains = [
      { domain = "old.example.net", cloudflare_dns = true },
      { domain = "stratis.example.org" },
    ]
    cloudflare_api_token = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMN"
  }

  assert {
    condition     = keys(cloudflare_record.redirect_domain) == ["old.example.net"]
    error_message = "Only the flagged domain has a Cloudflare record."
  }

  assert {
    condition = (
      contains([for r in output.redirect_domain_dns_records : "${r.type} ${r.name}"], "CNAME stratis.example.org") &&
      !contains([for r in output.redirect_domain_dns_records : "${r.type} ${r.name}"], "CNAME old.example.net")
    )
    error_message = "Only the unflagged domain is listed by hand."
  }

  assert {
    condition     = length(vercel_project_domain.redirect) == 2
    error_message = "Both domains redirect."
  }
}

run "two_domains_in_one_zone_look_it_up_once" {
  command = apply

  variables {
    redirect_domains = [
      { domain = "a.example.net", cloudflare_dns = true },
      { domain = "b.example.net", cloudflare_dns = true },
    ]
    cloudflare_api_token = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMN"
  }

  assert {
    condition     = length(data.cloudflare_zones.redirect) == 1 && length(cloudflare_record.redirect_domain) == 2
    error_message = "Two flagged domains in one zone share one lookup and get one record each."
  }
}

run "stops_without_a_main_domain" {
  command = plan

  variables {
    custom_domain    = ""
    redirect_domains = [{ domain = "old.example.net" }]
  }

  expect_failures = [vercel_project_domain.redirect]
}

run "stops_when_a_redirect_domain_is_the_main_domain" {
  command = plan

  variables {
    redirect_domains = [{ domain = "www.example.com" }]
  }

  expect_failures = [vercel_project_domain.redirect]
}

run "stops_when_a_flagged_domain_has_no_token" {
  command = plan

  variables {
    redirect_domains = [{ domain = "old.example.net", cloudflare_dns = true }]
  }

  expect_failures = [data.cloudflare_zones.redirect]
}

run "stops_when_a_domain_is_listed_twice" {
  command = plan

  variables {
    redirect_domains = [{ domain = "old.example.net" }, { domain = "old.example.net" }]
  }

  expect_failures = [var.redirect_domains]
}

run "stops_when_a_domain_is_not_a_domain" {
  command = plan

  variables {
    redirect_domains = [{ domain = "https://old.example.net/" }]
  }

  expect_failures = [var.redirect_domains]
}
