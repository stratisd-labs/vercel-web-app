# The name of the Vercel project is <framework>-<app>-<domain>. app and domain are closed
# lists: add a value to the list first, then use it as the default

variable "app" {
  description = "The product this project belongs to. A closed list: add your app here first. 10 characters at most, so the state storage account name fits."
  type        = string
  default     = "changeme"

  validation {
    condition     = contains(["changeme"], var.app)
    error_message = "app must be in the list in infra/variables.tf. Add it there first."
  }

  validation {
    condition     = can(regex("^[a-z0-9]{1,10}$", var.app))
    error_message = "app must be 1 to 10 lowercase letters and digits."
  }
}

variable "domain" {
  description = "The part of the app this project serves, or shared. A closed list: add yours here first."
  type        = string
  default     = "web"

  validation {
    condition     = contains(["web", "shared"], var.domain)
    error_message = "domain must be in the list in infra/variables.tf. Add it there first."
  }
}

variable "framework" {
  description = "Framework code of the project. static is plain files with no framework: Vercel serves web/ as it is."
  type        = string
  default     = "static"

  validation {
    condition     = contains(["static", "next", "astro", "ng", "vite", "svk", "nuxt"], var.framework)
    error_message = "framework must be one of: static, next, astro, ng, vite, svk, nuxt."
  }
}

variable "github_repository" {
  description = "The GitHub repository the project is linked to, as owner/repo. Set from the origin remote or GITHUB_REPOSITORY by the scripts."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.github_repository))
    error_message = "github_repository must look like owner/repo."
  }
}

variable "vercel_team" {
  description = "Vercel team slug or ID. Empty means the account the token belongs to. Set from VERCEL_TEAM."
  type        = string
  default     = ""
}

variable "root_directory" {
  description = "Folder of the repository that holds the site."
  type        = string
  default     = "web"
}

variable "install_command" {
  description = "Override of the install command. Null lets Vercel detect it."
  type        = string
  default     = null
}

variable "build_command" {
  description = "Override of the build command. Null lets Vercel detect it."
  type        = string
  default     = null
}

variable "output_directory" {
  description = "Override of the output folder. Null lets Vercel detect it."
  type        = string
  default     = null
}

variable "custom_domain" {
  description = "Optional custom domain for production, such as www.example.com. Empty means none."
  type        = string
  default     = ""
}

variable "cloudflare_dns" {
  description = "Manage the site's DNS record in Cloudflare. Off by default. The zone is the last two labels of custom_domain, so domains under a suffix such as .co.uk are not supported. Needs CLOUDFLARE_API_TOKEN."
  type        = bool
  default     = false
}

variable "redirect_domains" {
  description = "Optional extra domains that redirect to custom_domain, keeping the path and query string (a 308, permanent). Each has its own cloudflare_dns flag, off by default: on, its DNS record is created in its own Cloudflare zone; off, its records are listed in the redirect_domain_dns_records output to create by hand. Needs custom_domain. Example: [{ domain = \"old.example.com\" }, { domain = \"example.org\", cloudflare_dns = true }]"
  type = list(object({
    domain         = string
    cloudflare_dns = optional(bool, false)
  }))
  default = []

  validation {
    condition     = alltrue([for d in var.redirect_domains : can(regex("^([a-z0-9]([a-z0-9-]*[a-z0-9])?[.])+[a-z]{2,}$", d.domain))])
    error_message = "Each redirect domain must be a lowercase domain name such as old.example.com, with no scheme, port or path."
  }

  validation {
    condition     = length(distinct([for d in var.redirect_domains : d.domain])) == length(var.redirect_domains)
    error_message = "A domain is listed twice in redirect_domains."
  }
}

variable "cloudflare_api_token" {
  description = "Cloudflare API token, Zone Read and DNS Edit on every zone Terraform manages: the zone of custom_domain when cloudflare_dns is on, and the zone of each redirect domain whose cloudflare_dns is on. Only used then. Set from CLOUDFLARE_API_TOKEN, never from a file."
  type        = string
  default     = ""
  sensitive   = true
}

variable "environment_variables" {
  description = "Non-secret environment variables for the project, such as public URLs and feature flags. Never put a secret here: set secrets in the Vercel dashboard, so they stay out of GitHub, plan output and the state."
  type        = map(string)
  default     = {}
}

variable "deployment_check_name" {
  description = "Name of the GitHub check production waits for. It is the name of the job that runs the format, validate and lint checks in .github/workflows/terraform.yml."
  type        = string
  default     = "Format, validate and lint"
}
