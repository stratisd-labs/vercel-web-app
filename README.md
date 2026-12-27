# Vercel web app template

This is a template for web apps hosted on [Vercel](https://vercel.com/). It works for plain static files and for the frameworks Vercel supports (Next.js, Astro, Angular, Vite, SvelteKit, Nuxt): the framework is one Terraform variable.

Terraform creates the Vercel project and links it to this repository. From then on **Vercel builds and deploys by itself**: every push to `main` goes to production, and every pull request gets a preview. There is no deploy workflow. GitHub Actions only checks and applies the Terraform. The Terraform state is kept in Azure and is read and written with OIDC, so there is no storage key or secret for it.

## Repository layout

```text
infra/              Terraform for the Vercel project, its production check, domain and environment variables
scripts/            setup.sh - one-time setup of the state storage, roles, sign-in and GitHub;
                    plan.sh - shows what apply.sh would change, without changing anything;
                    apply.sh - runs Terraform;
                    common.sh - settings shared by all of them
web/                The site itself (a placeholder page, a 404 page, a stylesheet and vercel.json)
.github/workflows/  terraform.yml - checks every pull request and push, shows the plan on pull requests,
                    applies on push to main
.vscode/tasks.json  A task for each script
.env.example        Every setting the scripts read
```

## Prerequisites

- [Terraform](https://developer.hashicorp.com/terraform/install) >= 1.7
- [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli), logged in with `az login`
- [GitHub CLI](https://cli.github.com/), logged in with `gh auth login`
- A [Vercel](https://vercel.com/) account, and the [Vercel GitHub app](https://vercel.com/docs/git/vercel-for-github) installed for this repository
- Two shared Terraform state identities: user-assigned managed identities in Azure that already exist. One reads and writes state, for production apply. The other only reads it, for pull request plans. Their names and resource groups are not in this repository; you put them in `.env`

## Using this template

### 1. Set the project name

The Vercel project is named `<framework>-<app>-<domain>`, for example `static-acme-web`:

| Part          | Example | Where it is set                                           |
| ------------- | ------- | --------------------------------------------------------- |
| `<framework>` | `next`  | `framework` variable, from a closed list of codes (below) |
| `<app>`       | `acme`  | `app` variable, a closed list in `infra/variables.tf`     |
| `<domain>`    | `web`   | `domain` variable, a closed list in `infra/variables.tf`  |

Add your app to the list in the `app` variable's validation in `infra/variables.tf` and set it as the default. `app` is at most 10 letters and digits, so the name of the state storage account fits in its 24 characters. The scripts refuse to run while `app` is still `changeme`. Add a `domain` to its list the same way when `web` and `shared` do not fit.

The framework codes, and what each selects in Vercel:

| Code     | Framework                 | Vercel framework |
| -------- | ------------------------- | ---------------- |
| `static` | Plain files, no framework | none             |
| `next`   | Next.js                   | `nextjs`         |
| `astro`  | Astro                     | `astro`          |
| `ng`     | Angular                   | `angular`        |
| `vite`   | Vite (React and others)   | `vite`           |
| `svk`    | SvelteKit                 | `sveltekit`      |
| `nuxt`   | Nuxt                      | `nuxtjs`         |

A value outside the list fails Terraform's validation at plan time. `terraform validate` does not check variable values: they are checked when you plan or apply.

The framework is part of the name, and a Vercel project keeps its `*.vercel.app` address when it is renamed. When a site changes stack, for example from `static` to `astro`, create a new project instead of changing the variable.

`install_command`, `build_command`, `output_directory` and `root_directory` override what Vercel detects. The first three are empty by default and `root_directory` is `web`.

### 2. Replace the site content

Put your site in `web/`. The included files are only a placeholder.

- **Plain static site (`static`):** put the HTML, CSS, JS and assets directly in `web/`. Vercel serves them as they are.
- **A framework:** run its scaffold in `web/` (`create-next-app`, `ng new`, and so on) and change `framework` to its code. `web/vercel.json` sits next to any framework's files.

#### Site defaults

`web/vercel.json` sets these headers on every response:

| Header                      | Value                                                              |
| --------------------------- | ------------------------------------------------------------------ |
| `Strict-Transport-Security` | `max-age=31536000`                                                 |
| `Content-Security-Policy`   | Only the site's own files; no inline scripts or styles; no framing |
| `X-Content-Type-Options`    | `nosniff`                                                          |
| `Referrer-Policy`           | `strict-origin-when-cross-origin`                                  |
| `X-Frame-Options`           | `DENY` (and `frame-ancestors 'none'` in the policy)                |
| `Permissions-Policy`        | Camera, microphone, geolocation and other sensors off              |

HSTS leaves out `includeSubDomains` on purpose: on a custom apex domain it would force HTTPS on every subdomain of it. Add it once you know all of them support HTTPS.

An unknown path returns `web/404.html` with status 404.

The content security policy is strict on purpose, which is why the placeholder page keeps its CSS in `styles.css` and not in a `<style>` block.

**A framework project must loosen the policy for its framework.** Next.js and Angular, for example, inject inline scripts and styles that this policy blocks, so the site would load without styles or scripts. When you switch to a framework, widen the matching directive in `web/vercel.json` (a nonce, a hash, or `'unsafe-inline'` as a last resort) instead of removing the header, and check the browser console for CSP violations.

### 3. Configure `.env`

Copy `.env.example` to `.env` (it is git-ignored) and fill in:

- `VERCEL_API_TOKEN`: a [Vercel token](https://vercel.com/account/tokens), limited to one team, with an expiry date. **Vercel tokens have no read-only scope**: a token that can read the project can also change and delete it.
- `VERCEL_TEAM`: the team slug or ID, when the project is not on your personal account.
- `CLOUDFLARE_API_TOKEN`: optional, only when `cloudflare_dns` is on, for the main domain or for a redirect domain (see [Cloudflare DNS](#cloudflare-dns-optional)). The token has to cover every Cloudflare zone in use.

None of these values are committed. In GitHub Actions the same names come from repository variables and environment secrets, which `setup.sh` sets.

The identities are not in `.env`: setup finds them from the variables below.

#### The shared identities and their variables

The workflows and `setup.sh` sign in as two shared user-assigned managed identities that you create once for all your GitHub repositories. This template creates neither and names neither. It reads their client IDs and the tenant from GitHub Actions variables:

| Name                  | Value                                                 | Set on                                      |
| --------------------- | ----------------------------------------------------- | ------------------------------------------- |
| `ARM_CLIENT_ID`       | Client ID of the deploy identity (reads and writes the state, trusted only from `production`) | Organization, or the repository to override |
| `ARM_PLAN_CLIENT_ID`  | Client ID of the pull request identity (only reads the state, trusted only from `plan`) | Organization, or the repository to override |
| `ARM_TENANT_ID`       | Tenant ID (`az account show --query tenantId -o tsv`) | Organization, or the repository to override |
| `ARM_SUBSCRIPTION_ID` | The project's subscription                            | The repository only (`setup.sh` sets it)    |

Set them in **Settings → Secrets and variables → Actions → Variables**. A variable of the repository wins over one of the organization with the same name, which is how GitHub resolves them for the workflows and how `setup.sh` reads them. If an organization variable is limited to selected repositories, include this one. Outside an organization, set the three identity variables on the repository. If `setup.sh` finds one missing at both levels, it stops before changing anything and says which. If the GitHub CLI is not signed in, it reads them from the environment of the command instead (`ARM_CLIENT_ID=<id> ARM_PLAN_CLIENT_ID=<id> ARM_TENANT_ID=<id> sh scripts/setup.sh`).

To use other identities for a repository, set `ARM_CLIENT_ID` and `ARM_PLAN_CLIENT_ID` as variables of that repository. Nothing else changes.

### 4. Run the one-time setup

```sh
sh scripts/setup.sh
```

You run it once, with your own `az login` and `gh auth login` sessions. It:

- creates this project's state resource group and storage account in the subscription, named by the Azure naming rules (`rg-<app>-<domain>-global-<region>` and `st<app><domain>global<region>`) and tagged `app`, `domain`, `environment=global`, `region`, `managedby` and `hosted=vercel`, plus `owner` from `RESOURCE_OWNER` when it is set. The tags go on the create call itself, so a tag policy that denies untagged resource groups lets them through. If your organization requires an `owner` tag, set `RESOURCE_OWNER` in `.env` before running setup: without it the script prints a warning and Azure refuses the create;
- turns on versioning and soft delete (14 days) and turns off shared-key and public blob access, so the state is only read with Entra ID sign-in;
- finds the two identities from their client IDs (in the subscriptions you can see), before changing anything;
- gives the deploy identity **Storage Blob Data Contributor on this state resource group only**, and gives you the same role to run the scripts locally;
- gives the pull request identity **Storage Blob Data Reader on this state resource group only**;
- adds one federated credential for this repository to each identity: `production` to the deploy identity, and `plan` to the pull request one, so GitHub signs in with OIDC and no secret. A pull request plan never signs in as the identity that can write state. Setup checks this before it changes anything: if the deploy identity holds a credential that trusts a pull request or the `plan` environment, it names the credential and stops, and you delete it yourself. Credential names start with `gh-<owner>-<repo>` (characters Azure does not accept become `-`), so every repository gets its own. If a credential with that name already trusts another repository, the script stops and names it;
- creates the `production` GitHub environment, which only deploys from `main`, and the `plan` environment;
- sets `ARM_SUBSCRIPTION_ID` as a repository variable, and no other identity variable, and the Vercel token as the secret `VERCEL_API_TOKEN` of both environments when `VERCEL_API_TOKEN` is in `.env`, and the same for `CLOUDFLARE_API_TOKEN` when it is set (only needed for the optional Cloudflare DNS).

It is safe to run again: existing pieces are reused, not duplicated. An identity holds 20 federated credentials and this template adds one to each identity per repository, so a pair of shared identities serves 20 repositories. For the 21st, create a second pair (for example with the suffix `-02`) and set `ARM_CLIENT_ID` and `ARM_PLAN_CLIENT_ID` as variables of that repository; setup then uses those. Azure rejects credentials written to one identity at the same time, so run the script for one repository at a time.

If the GitHub CLI is not signed in, the script prints what to create by hand.

### 5. Set the secrets in Vercel

**Application secrets are set in the Vercel dashboard, not in this repository.** Terraform only manages non-secret environment variables (the `environment_variables` map, for example a public URL or a feature flag). A secret set through Terraform would pass through GitHub, the plan output and the Terraform state. Set API keys, database passwords and anything else secret under **Project → Settings → Environment Variables** in Vercel, and mark them sensitive there. Vercel injects them into the build itself.

Variables that are safe to publish go in the default of `environment_variables` in `infra/variables.tf`, which is committed:

```hcl
default = {
  NEXT_PUBLIC_SITE_URL = "https://www.example.com"
}
```

### 6. Create the project

```sh
sh scripts/plan.sh   # optional: shows what will be created
sh scripts/apply.sh
```

Or push to `main` and let the workflow apply. Terraform creates the Vercel project linked to this repository, with `web/` as its root folder, and the production check described below.

### 7. Optional: a custom domain

Set `custom_domain` (for example `www.example.com`) and apply. Terraform adds the domain to the project. After the apply, run the **Show DNS records** task in VS Code (or `sh scripts/dns-records.sh`) to print the records to create at your DNS provider, including any ownership check Vercel asks for. The values are Vercel's recommendation for your project and domain, read from Vercel on each plan, never fixed values in this repository: A records with the recommended IPv4 addresses for an apex domain (most DNS providers cannot hold a CNAME there), the recommended CNAME for a subdomain. It reads the `custom_domain_dns_records` output from the recorded state, with your `az login` and the read access you already have, and changes nothing. With no custom domain set, no state storage yet, or a domain that is not applied yet, it says so. Vercel's dashboard shows the same values. Custom domains serve production only: previews keep their `*.vercel.app` address.

#### Redirect domains (optional)

To answer on more than one domain, list the others in `redirect_domains` in `infra/variables.tf`, next to `custom_domain`:

```hcl
default = [
  { domain = "old.example.com" },
  { domain = "example.org", cloudflare_dns = true },
]
```

`custom_domain` serves the site. Each redirect domain is added to the project as a redirect to it, a permanent **308** that keeps the path and query string. The list is empty by default and then nothing changes. Redirect domains need a `custom_domain`: with it empty, the plan stops.

Each redirect domain has its own `cloudflare_dns` flag, off by default, independent of the main domain's `cloudflare_dns` and of the other domains. This is for a project whose domains do not all use Cloudflare name servers:

- **On:** the apply creates the domain's record in its own Cloudflare zone, like the main domain's (see below). The zone is the last two labels of the domain, so `example.org` and `old.example.org` are in the zone `example.org`.
- **Off:** you create its records at its own DNS provider. They are in the `redirect_domain_dns_records` output, and the **Show DNS records** task prints them after the main domain's: A records with the recommended IPv4 addresses for an apex domain, the recommended CNAME for a subdomain.

Vercel's ownership check (a TXT record), when it asks for one, is listed for every redirect domain, in Cloudflare or not, because Terraform only learns about it once the domain exists and does not create it.

A redirect domain's DNS has to point at Vercel, which is what sends the redirect.

#### Cloudflare DNS (optional)

If the domain's DNS is on Cloudflare, Terraform can create the site's record for you. Set `cloudflare_dns = true` in `infra/variables.tf`, next to `custom_domain`. It is off by default: then there is no Cloudflare resource, no token is needed and you create the records by hand from the **Show DNS records** task.

With it on, the apply that adds the domain also creates the record in the domain's Cloudflare zone (a redirect domain with its own flag on gets the same, in its own zone): a CNAME to the host Vercel recommends for the project, for an apex domain as well as for a subdomain (Cloudflare serves a CNAME at the apex as an A record, called CNAME flattening). It is DNS only (not proxied), because Vercel handles HTTPS and caching. On a new project the recommendation only exists once the domain is added, so the plan shows the record's value as known after apply, and one apply still does both.

- **Only the site's record.** Terraform manages that one record and never reads, changes or deletes any other record in the zone, such as email records.
- **The record follows Vercel's recommendation.** When Vercel recommends something else, the next plan shows the record's update. An apex domain that had an A record from an earlier version of this template gets a CNAME instead: the type changes, so the apply deletes the A record and then creates the CNAME, and the domain may stop resolving for a few seconds. An A record you added by hand and Terraform does not manage has to be deleted first: Cloudflare cannot hold an A record and a CNAME on one name.
- **An existing record is taken over.** If a CNAME with the same name is already in the zone (one you added by hand, say), the first apply sets it to the needed value instead of failing or duplicating it, and the domain keeps resolving. The plan shows it as a create.
- **Ownership check.** If Vercel asks for a TXT record to verify the domain, it is not created for you, because Terraform only learns about it once the domain exists. **Show DNS records** lists it: add it by hand.
- **The zone is the last two labels of `custom_domain`**: `example.com` for `example.com` or `www.example.com`. Domains under a multi-part suffix, such as `example.co.uk`, are not supported: leave `cloudflare_dns` off and add the record by hand.
- **The token.** Create a [Cloudflare API token](https://dash.cloudflare.com/profile/api-tokens) with **Zone: Read** and **DNS: Edit** on **every zone Terraform manages**: the zone of `custom_domain` when `cloudflare_dns` is on, and the zone of each redirect domain whose flag is on (limit it to those zones, not the whole account), and set it as `CLOUDFLARE_API_TOKEN` in `.env`. `setup.sh` stores it as a secret of the `production` and `plan` environments. It is never printed or committed. A pull request plan uses the same token, so limit it to the zone and give it an expiry date.
- **If something is missing** (the switch is on but there is no token or no `custom_domain`, or a zone is not found or not visible to the token), the plan stops with a message saying what to set.

The plan on a pull request shows the record before it is applied on `main`.

## Deployments

Vercel builds and deploys, on its own machines. It does not use GitHub Actions minutes.

- **Production.** A push to `main` is built by Vercel. Terraform sets a [Deployment Check](https://vercel.com/docs/deployment-checks) on the project, so Vercel only assigns the deployment to the production domains once the GitHub check **Format, validate and lint** has passed. A broken change never reaches the live site. That check runs on every push to `main`, whichever files changed, because the deployment waits for it. If you rename the job, change `deployment_check_name` in `infra/variables.tf` to match.
- **Previews.** Every pull request gets a preview from Vercel, whether or not its checks have passed yet, so you can see a change early. Previews keep Vercel's default deployment protection, so only your team can open them.

## GitHub Actions

One workflow, `terraform.yml`:

| Job                       | Runs on                               | What it does                                                  |
| ------------------------- | ------------------------------------- | ------------------------------------------------------------- |
| Format, validate and lint | every pull request and push to `main` | `terraform fmt -check`, `terraform validate` and `shellcheck` |
| Terraform plan            | pull requests from this repository    | shows the plan as a comment, updated on each push             |
| Terraform apply           | push to `main`                        | applies the Terraform, in the `production` environment        |

Plan and apply are skipped until `ARM_PLAN_CLIENT_ID` (plan) or `ARM_CLIENT_ID` (apply) and `ARM_SUBSCRIPTION_ID` are set. `ARM_SUBSCRIPTION_ID` is the one `setup.sh` writes to the repository, so a repository that has not run setup skips every job that signs in to Azure, even when the organization sets the identity variables.

### The Vercel token

The token is a secret of the `plan` and `production` environments, and:

- No step prints, encodes or transforms it. `environment_variables` holds only non-secret values by design, because secrets are set in the Vercel dashboard, so the plan and its comment show those values in clear.
- No workflow uses `pull_request_target`, and a workflow for a pull request from a fork gets no secrets and never runs the plan.
- The plan comment is public on a public repository, so GUIDs, Vercel team and project IDs and the owner tag are replaced before it is posted.
- `production` only deploys from `main`.
- The plan signs in as the pull request identity, with `-lock=false`, so a pull request can read the state of this project but never write it. Because the identity is shared, it holds `Storage Blob Data Reader` on every project whose setup ran, so a pull request in any repository that uses the pair can read all of those states. The deploy identity likewise holds the write role on all of them. For stronger isolation, set `ARM_CLIENT_ID` and `ARM_PLAN_CLIENT_ID` as variables of the repository, pointing at identities of its own.

The plan runs on pull requests with the full token, because Vercel has no read-only token. The risk is that someone with write access to the repository can open a pull request whose workflow reads the token. Limit the token to one team, give it an expiry date and rotate it.

## Tearing down

```sh
terraform -chdir=infra destroy
```

Run `apply.sh` first on a fresh clone so Terraform is initialised against the remote state.

This removes the Vercel project. The state resource group and storage account stay, because `setup.sh` created them. Once you no longer need them, remove them too, and the federated credentials from the shared identity:

```sh
az group delete --name rg-<app>-<domain>-global-<location_short>
az identity federated-credential delete --name gh-<owner>-<repo>-production --identity-name <identity> --resource-group <identity resource group>
az identity federated-credential delete --name gh-<owner>-<repo>-plan --identity-name <identity> --resource-group <identity resource group>
```
