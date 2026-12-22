# Documentation

Reference material and runbooks that AI tools read while doing work. Everything here is indexed
below — if a document is not in this table, it is not discoverable, and
`validate-ai-tooling.ps1` fails.

Each document carries `name` and `description` frontmatter, the same convention `SKILL.md` uses, so
a document can be routed to without being opened.

## `reference/`

Relatively stable technical knowledge: architecture, conventions, schemas, APIs, terminology.

| Document | What it answers |
| --- | --- |
| [`nsg-rules.md`](reference/nsg-rules.md) | How Azure NSG rule priorities are scoped (per subnet, per direction), why cross-subnet traffic needs a matching outbound *and* inbound rule, and when to use a service tag rather than a CIDR. |
| [`subnet-masks.md`](reference/subnet-masks.md) | How to size Azure subnet masks to avoid address exhaustion — including why a fully secured App Service needs two subnets. |
| [`asset-access-matrix.md`](reference/asset-access-matrix.md) | Generated capability flags for skills, agents, and MCP servers, and whether any unit combines private data, untrusted input, and an outbound path without required human approval. |

## `review/`

Durable guidance distilled from pull request reviews: what keeps going wrong and the rule that
prevents it from coming back.

| Document | What it answers |
| --- | --- |
| [`review-lessons.md`](review/review-lessons.md) | Which defect patterns recur in review feedback, how often, and what rule prevents each one. |
| [`coding-standards.md`](review/coding-standards.md) | Which lessons cleared the three-occurrence threshold and are binding coding standards. |
| [`shared-async-primitives.md`](review/shared-async-primitives.md) | How to centralize repeat async deadline, 401-vs-5xx and stale-state rules in a shared helper. |
| [`review-rubric.md`](review/review-rubric.md) | What every AI review tool should focus on, ignore, and how each severity level maps to a merge-blocking decision. |
| [`ai-review-pipeline.md`](review/ai-review-pipeline.md) | How the AI review workflows route, block, remediate and hand off to the review-feedback-loop skill - and the labels, secrets and override process they use. |

## `operations/`

Operational procedures and runbooks — how to *operate* something: deployment, troubleshooting,
recovery, environment management.

This directory does not exist yet. Create it along with the first runbook, and add a section here.
It is deliberately not scaffolded empty: this repository does not add directories to
`ai-tooling/scripts/init.json` ahead of something needing them.

## Adding a document

1. Choose `reference/` for stable knowledge, `operations/` for procedures.
2. Name the file in lowercase kebab-case, matching the skills convention.
3. Give it `name` and `description` frontmatter. The description is how an agent decides whether to
   open it — write it to answer "would this help with my current task?", not to restate the title.
4. Add a row to the table above **and** to the documentation table in
   [`../instructions.md`](../instructions.md). Both are enforced.
5. Prefer extending an existing document over adding a near-duplicate.
