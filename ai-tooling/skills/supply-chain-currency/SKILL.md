---
name: supply-chain-currency
description: "Keep CI Actions and Terraform providers on latest stable releases (SHA-pinned Actions, GA over beta) and drive down known HIGH/CRITICAL vulnerabilities. Use when editing GitHub workflows, Terraform versions/locks, Docker base images, npm/Gradle dependency pins, security-scan findings, or Dependabot-related supply-chain work."
type: user-invocable
ai_generated: true
created_by: "Auto (Composer)"
created_at: "2026-12-02"
---

> **AI-generated skill.** This skill's instructions were written by Auto (Composer)
> on 2026-12-02, not a human author. Before relying on its output, tell the user this skill is
> AI-authored and that results need careful validation — don't present them as pre-vetted.

# description

Standing supply-chain hygiene for infrastructure-as-code and CI. Agents must not copy stale
version pins from the repo when fresher **stable** releases exist. Goal: align with current
secure-use guidance (OWASP / GitHub Actions secure-use) and keep known HIGH/CRITICAL findings
as close to zero as practical without reckless `--force` upgrades.

# when to use

Use whenever the task touches any of:

- `.github/workflows/**` (`uses:` pins, `node-version`, scanner actions)
- `**/versions.tf`, `**/.terraform.lock.hcl`, Terraform `required_version`
- Container base images in Dockerfiles
- Root/`server` lockfiles when addressing audit/Trivy HIGH/CRITICAL
- Security-scan job design (permissions, fail-open vs fail-closed)

Also use proactively when implementing features that **add** a new Action or Terraform provider.

# non-negotiable rules

1. **Check latest stable before writing a pin.** Do not inherit `~> 6.0`, `@v4.2.2`, or similar
   from neighboring files without verifying the current stable release.
2. **GitHub Actions:** pin to a **full commit SHA** with a trailing `# vX.Y.Z` comment (immutable
   reference). Prefer the latest **stable** tag's commit from the action's official repo — not
   `@latest`, not a moving major tag alone (`@v4`).
3. **Terraform:** set `required_version` to a floor that matches current stable Terraform the
   team runs (query HashiCorp releases). Pin providers with a tight constraint that tracks the
   current stable minor (e.g. `~> 8.12.0` when 8.12.x is current), then refresh
   `.terraform.lock.hcl` with `terraform providers lock` for linux/darwin/windows amd64.
4. **Prefer GA `hashicorp/google` over `google-beta`.** Only keep `google-beta` when a resource
   or field is documented as beta-only. If the same resource works on `google` (e.g. Cloud Run
   serverless NEGs with `cloud_run {}`), remove `provider = google-beta` and drop the beta
   provider from `versions.tf` / locks.
5. **Minimize HIGH/CRITICAL vulns.** For npm, prefer `overrides` / targeted bumps that clear
   HIGH/CRITICAL without a blind `npm audit fix --force` that downgrades major frameworks.
   For images, prefer maintained non-root bases (e.g. `nginxinc/nginx-unprivileged`) when
   Trivy DS-0002 fires. Do not leave scanner steps `|| true` / `continue-on-error` as a
   substitute for fixing HIGH findings unless the user explicitly accepts advisory-only CI.
6. **Permissions for scanners.** If gitleaks (or similar) runs on `pull_request`, grant
   `permissions: contents: read` and `pull-requests: read` on that job so the scan can run.
7. **Document the check.** In the plan or PR bullets, record the **previous pin → new pin** and
   the source you used (GitHub Releases / Terraform Registry).

# instructions

## 1. Inventory what the change touches

List every Action `uses:`, Terraform `required_providers` / `required_version`, and any base
image or lockfile override in scope. Skip unrelated pins.

## 2. Resolve current stable versions

For each Action:

```bash
gh api repos/<owner>/<action>/releases/latest --jq .tag_name
gh api repos/<owner>/<action>/git/ref/tags/<tag> --jq .object.sha
# If object.type is tag, resolve the annotated tag to the commit SHA
```

For Terraform core and providers:

```bash
gh api repos/hashicorp/terraform/releases/latest --jq .tag_name
gh api repos/hashicorp/terraform-provider-google/releases/latest --jq .tag_name
# Same pattern for google-beta (only if still required), time, etc.
```

Confirm "latest" is a stable release (not pre-release) before pinning.

## 3. Apply pins

- Workflows: `uses: org/action@<full40charSHA> # vX.Y.Z`
- Terraform: update `versions.tf`, then regenerate locks (use a Terraform binary that satisfies
  `required_version`):

```bash
terraform init -upgrade -backend=false
terraform providers lock -platform=linux_amd64 -platform=darwin_amd64 -platform=windows_amd64
```

- Drop unused providers from locks after removing them from config.

## 4. Verify vulnerabilites narrowly

- `npm audit --omit=dev` (or project equivalent): treat **high/critical** as must-address for
  the change set; note remaining moderates.
- Trivy (or CI security-scan): HIGH/CRITICAL vuln + Dockerfile USER misconfig for images you
  changed.
- Do not claim "no secrets" if gitleaks 403'd — fix permissions first.

## 5. Hand-off

Report: pins checked, old → new versions, whether beta was removed, HIGH/CRITICAL remaining,
and any apply/plan risk from provider major bumps.

# anti-patterns

- Copying Action versions from an old workflow "for consistency" without a latest check
- Leaving `google-beta` "because it was already there" when GA `google` supports the resource
- Using `~> 6.0` years after 8.x is stable
- Pinning only `@v3` with no SHA
- Clearing CI red with `continue-on-error: true` instead of fixing HIGH findings
