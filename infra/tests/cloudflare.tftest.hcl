# Plans the optional Cloudflare record with mocked providers: nothing here reaches Cloudflare,
# Vercel or Azure. Run with `terraform -chdir=infra test` after `terraform init -backend=false`

mock_provider "vercel" {}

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

run "subdomain_gets_a_cname_that_is_not_proxied" {
  command = plan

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
      cloudflare_record.custom_domain[0].content == "cname.vercel-dns.com" &&
      cloudflare_record.custom_domain[0].zone_id == "zone-1"
    )
    error_message = "A subdomain needs one CNAME to Vercel in the zone."
  }

  assert {
    condition     = cloudflare_record.custom_domain[0].proxied == false && cloudflare_record.custom_domain[0].allow_overwrite == true
    error_message = "The record is DNS only and takes over an existing record."
  }
}

run "apex_domain_gets_an_a_record" {
  command = plan

  variables {
    custom_domain        = "example.com"
    cloudflare_dns       = true
    cloudflare_api_token = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMN"
  }

  assert {
    condition = (
      cloudflare_record.custom_domain[0].type == "A" &&
      cloudflare_record.custom_domain[0].name == "example.com" &&
      cloudflare_record.custom_domain[0].content == "76.76.21.21"
    )
    error_message = "An apex domain needs one A record to Vercel."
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
