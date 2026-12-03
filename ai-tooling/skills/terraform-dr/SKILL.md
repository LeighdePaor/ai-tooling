---
name: terraform-dr
description: "Capture all cloud infrastructure in Terraform remote state for disaster recovery. Use when creating, changing, importing, or discovering GCP/cloud resources, DNS, IAM, WIF, buckets, click-ops leftovers, or any infra that must be rebuildable from state."
type: user-invocable
ai_generated: true
created_by: "Auto (Composer)"
created_at: "2026-12-03"
---

> **AI-generated skill.** This skill's instructions were written by Auto (Composer)
> on 2026-12-03, not a human author. Before relying on its output, tell the user this skill is
> AI-authored and that results need careful validation — don't present them as pre-vetted.

# description

Standing DR rule for cloud infrastructure: **every** durable cloud resource this
repository owns must be declared in Terraform and recorded in the project's remote
state backend (object store prefix). Console clicks, one-off CLI creates, and
"temporary" resources are defects until HCL + state cover them.

# when to use

Use whenever the task touches any of:

- New or changed cloud resources (DNS, IAM, WIF, storage, runtimes, networks, secrets containers, budgets, APIs)
- Discovery that something live is missing from `infra/terraform/**`
- `terraform import`, state moves, or bootstrap / chicken-egg setup
- Plans that mention "just create it in the console for now"

Do **not** use this skill for application feature code with no cloud surface, or for
editing secrets *values* (Secret Manager payloads stay out of git; the *secret
resource* still belongs in Terraform).

# non-negotiable rules

1. **Terraform is the source of truth.** Do not leave durable cloud resources
   managed only by console, `gcloud`, or CI shell one-liners.
2. **Remote state is the DR artifact.** Every root module must use the project's
   remote backend (locked object store). Local-only state is unacceptable for
   shared environments except a documented one-time bootstrap that is immediately
   migrated / imported into remote state.
3. **Found outside Terraform → bring in.** Inventory live vs HCL. Write matching
   resources, `terraform import` into the correct state prefix, then `plan` until
   the only remaining diffs are intentional.
4. **Prefer CI / federation identities for apply.** Routine `plan`/`apply`/`import`
   should use the standing deployer identity (e.g. GitHub Actions + workload
   identity), not an interactive laptop login. Laptop ADC is a break-glass path.
5. **No destructive surprise.** After import, require a clean plan (or an
   explicitly reviewed diff). Never `apply` a plan that replaces or destroys
   production data planes without a High-risk GO and rollback note.
6. **Bootstrap is still Terraform.** Project scaffolding (state bucket, deployer
   service account, workload identity pool/provider, deployer IAM) lives in a
   dedicated bootstrap root and is imported if it already exists.
7. **Pair with supply-chain hygiene.** When adding providers or workflow pins,
   follow [`supply-chain-currency`](../supply-chain-currency/SKILL.md).

# instructions

## 1. Classify the change

| Situation | Action |
| --- | --- |
| New resource for an existing root | Add HCL in that root; apply via CI |
| Resource exists live, missing from HCL | Author HCL → import → plan |
| Chicken-egg (state bucket / deployer / WIF) | Use bootstrap root; import if already live |
| App deploy only (image tag) | Keep image-only deploy; do not redefine the service outside Terraform |

## 2. Author HCL before mutating cloud

Match provider resource types already used in sibling roots. Prefer GA providers.
Do not encode secret *values* in tfvars committed to git.

## 3. Import existing live resources

For each resource:

1. Confirm the import ID format for that resource type (provider docs).
2. `terraform import <address> <id>` against the **remote** backend.
3. `terraform plan` — fix HCL until unexpected destroys/replaces are gone.
4. Record import IDs in the root's `IMPORT.md` (or equivalent) so DR can be
   re-run.

Never recreate a live stateful resource to "make Terraform happy" when import
is available.

## 4. Apply path

1. `terraform plan -out=tfplan` in CI (or break-glass local with impersonation).
2. Human reviews plan.
3. High-risk GO for production applies.
4. `terraform apply tfplan`.
5. Store outputs needed for DNS cutover / runbooks in docs without pasting secrets.

## 5. Verify DR readiness

- [ ] Resource address appears in `terraform state list` for the remote prefix
- [ ] Sibling docs/runbooks point at the Terraform root, not console steps
- [ ] Destroy/replace blast radius understood; rollback brief if High risk

# output

When finishing an infra task, report:

1. **Roots touched** (paths + state backend prefix)
2. **Created vs imported** (addresses)
3. **Plan summary** (add/change/destroy counts; call out any destroy)
4. **Auth path used** (CI federation vs break-glass local)
5. **Follow-ups** (resources still outside state, if any)

# gotchas

- Enabling an API (`google_project_service`) is still infrastructure — capture it.
- IAM bindings are easy to miss; import every standing deployer role the docs list.
- Image deploys must not wipe Terraform-managed env/scaling (image-only updates).
- Registrar / third-party DNS at the vendor is outside GCP state; still document
  cutover, and keep **in-cloud** records fully in Terraform before NS flip.
