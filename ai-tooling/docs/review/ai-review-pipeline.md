---
name: ai-review-pipeline
description: "How the deterministic AI review orchestration in .github/workflows routes pull requests through Greptile/CodeRabbit (non-production) or Gemini/Copilot (production), runs the remediation loop, and invokes the review-feedback-loop skill before a PR is marked ready for merge - plus the labels, blocking rules, secrets and override process it relies on."
---

# AI review pipeline

The pipeline lives in `.github/workflows/` and runs the same rubric across every AI reviewer. It
does not define its own review standards: reviewers are configured from
[`review-rubric.md`](review-rubric.md), and lessons are harvested by the existing
[`review-feedback-loop`](../../skills/review-feedback-loop/SKILL.md) skill.

## Routing

The target branch decides the reviewer sequence. Production branches default to `prod` and are
configurable with the `PRODUCTION_BRANCHES` repository variable (comma-separated).

| Target branch | Reviewer 1 | Reviewer 2 | Blocking policy |
| --- | --- | --- | --- |
| anything except a production branch | Greptile | CodeRabbit | critical, high or unclassified findings block |
| a production branch | Gemini | Copilot | critical, high or unclassified findings block; Copilot additionally requires an `APPROVED` review |

```mermaid
flowchart TD
    A[PR opened or updated] --> B{Target branch is a production branch?}
    B -- No --> C[Greptile review]
    C --> D{Blocking findings?}
    D -- Yes --> E[VS Code Agent remediation<br/>max 3 attempts]
    E --> C
    D -- No --> F[CodeRabbit review]
    F --> G{Blocking findings?}
    G -- Yes --> H[VS Code Agent remediation<br/>max 3 attempts]
    H --> F
    G -- No --> R

    B -- Yes --> I[Gemini review]
    I --> J{Blocking findings?}
    J -- Yes --> K[VS Code Agent remediation<br/>max 3 attempts]
    K --> I
    J -- No --> L[Copilot review]
    L --> M{Approved and no blocking findings?}
    M -- No --> N[VS Code Agent remediation<br/>max 3 attempts]
    N --> L
    M -- Yes --> R

    R[review-feedback-loop skill] --> S[approved:ai + ready-for-merge]
    S --> T[Human review and merge]
    D -- Exhausted --> X[Pipeline fails<br/>human action required]
    G -- Exhausted --> X
    J -- Exhausted --> X
    M -- Exhausted --> X
```

## Workflow files

| File | Role |
| --- | --- |
| [`pr-router.yml`](../../../.github/workflows/pr-router.yml) | Entry point. Resolves the route, applies labels, starts the pipeline. |
| [`review-pipeline.yml`](../../../.github/workflows/review-pipeline.yml) | Reusable orchestrator. Sequences the reviewers, the feedback loop and finalisation. |
| [`reviewer.yml`](../../../.github/workflows/reviewer.yml) | Reusable reviewer stage: request review, wait, evaluate, remediate. |
| [`greptile-review.yml`](../../../.github/workflows/greptile-review.yml) | Greptile wrapper for standalone or manual runs. |
| [`coderabbit-review.yml`](../../../.github/workflows/coderabbit-review.yml) | CodeRabbit wrapper for standalone or manual runs. |
| [`gemini-review.yml`](../../../.github/workflows/gemini-review.yml) | Gemini wrapper for standalone or manual runs. |
| [`copilot-review.yml`](../../../.github/workflows/copilot-review.yml) | Copilot wrapper for standalone or manual runs. |
| [`review-feedback-loop.yml`](../../../.github/workflows/review-feedback-loop.yml) | Gathers context, runs the skill, audits the run, uploads artifacts. |
| [`override-audit.yml`](../../../.github/workflows/override-audit.yml) | Validates `override:review` against maintainer permission and records it. |

The implementation is in `.github/scripts/review-pipeline/` (stage scripts) and
`.github/scripts/lib/ReviewPipeline.psm1` (shared helpers), plus the composite action
`.github/actions/approve-ai-findings/`.

## Labels

| Label | Meaning |
| --- | --- |
| `ai-review:enabled` | The pipeline is active on this PR. |
| `review:<tool>` | That reviewer has requested or outstanding findings. |
| `fixed:<tool>` | That reviewer passed (no blocking findings, or override). |
| `ready-for-feedback-loop` | All reviews passed; the skill is running or queued. |
| `approved:ai` | AI review (or a recorded override) is complete. |
| `ready-for-merge` | All stages passed; waiting for a human. |
| `needs:human-remediation` | The agent cannot push fixes (fork PR or no changes produced). |
| `override:review` | Maintainer override request; honoured only after validation. |

Most labels are created on demand by the pipeline, so a fresh repository needs no manual setup -
except `override:review`, which a human applies: create it once with
`gh label create override:review --description "Request a maintainer review override"` before
using it.

## Blocking rules

- Findings come from **unresolved** review threads whose first comment was written by the
  reviewer's bot account. Resolved threads never block.
- Severity is parsed from the finding text (`[P0]`, `critical`, `[P1]`, `high`, and so on). A
  finding with no detectable severity is treated as blocking rather than ignored, per
  [`review-rubric.md`](review-rubric.md).
- CodeRabbit and Greptile block on critical, high or unclassified findings, and on a
  `CHANGES_REQUESTED` review.
- Gemini follows the same rule; its architectural and security concerns arrive as findings.
- Copilot additionally blocks until its review state is `APPROVED`. Approving reviews are opt-in:
  the repository must allow Copilot code review to submit approving reviews. A clean `COMMENTED`
  review is reported as a configuration error instead of sending clean code to remediation.

## Remediation loop

1. Collect the blocking findings for the reviewer.
2. Generate a remediation task summary at `ai-tooling/work/reviews/remediation-pr<N>-<tool>-attempt<M>.md`.
3. Run the coding agent with that task (`AGENT_COMMAND`, default GitHub Copilot CLI).
4. Commit and push the fixes to the PR branch.
5. Re-request the same reviewer and wait for its review of the new commit.
6. Repeat, at most **3 attempts** per reviewer. A fourth blocking verdict fails the job and the
   pipeline.

A `concurrency` group per PR cancels a stale pipeline when a new push arrives, and every verdict is
tied to the head commit so an old review can never advance a new commit.

## review-feedback-loop integration

The skill is the single source of truth for learning; the workflow only gathers its inputs and
audits the run.

- **Invocation:** [`SKILL.md`](../../skills/review-feedback-loop/SKILL.md) is given to the coding
  agent verbatim, with the inputs listed below.
- **Inputs:** PR number, title, source and target branch, head commit, review-comment metadata
  (author, path, line, URL), resolved and unresolved threads, reviewer outputs (login, review
  state, URL), remediation commits of the reviewed PR, the final diff, and workflow run metadata.
  They are written to `ai-tooling/work/reviews/feedback-loop-input-pr<N>.md`; comment and review
  text is available through the linked threads and the diff, not copied into the bundle.
- **Outputs:** the skill writes to its documented locations. In a consuming repository that
  already has a harvest corpus in `.ai/`, that is `.ai/review-lessons.md`, `.ai/coding-standards.md` or
  `.ai/architecture-rules.md` on promotion, `.ai/ai-prompt-summary.md`, and `.ai/` history.
  In the tooling source repository lessons live under `ai-tooling/docs/review/`. A history-only
  `.ai/` directory does not change that harvest root. Snapshots and metrics still go to
  `.ai/review-history/` and `.ai/metrics/` so a skipped harvest can upload them.
- **Prerequisites:** all routed reviewers passed, `ready-for-feedback-loop` was applied, and no
  blocking findings remain.
- **Commit policy:** Mode A harvests are batched (weekly, or after about 10 merged
  non-Dependabot pull requests). A standalone harvest pull request is skipped when the only
  change is a source-count bump or a single one-occurrence candidate. Actionable documentation
  changes are pushed to a `review-feedback/pr<N>-<run>` branch and opened as a PR against the
  base branch for human review. Opening that PR with `github.token` requires **Allow GitHub
  Actions to create and approve pull requests** (Settings -> Actions -> General -> Workflow
  permissions); an organisation policy can also block it. Review history, metrics, and logs are
  uploaded as artifacts, including `.ai/review-history/`, `.ai/metrics/`, and gitignored `work/`
  paths.
- **Review exclusion:** pull requests that only change `.ai/**` are ignored by the automatic
  review router so a harvest cannot start another bot review loop.
- **Remediation contract:** the remediation prompt loads the same Mode B files as an initial
  pull request. See [`templates/review-remediation.md`](../../templates/review-remediation.md).
- **Audit:** the workflow log and step summary record start, completion, duration and state. The
  pipeline only fails on an `ACTIONABLE_ERROR:` reported by the skill.

## Overrides

A maintainer applies `override:review` (create the label once per repository - the pipeline only
reads it). [`override-audit.yml`](../../../.github/workflows/override-audit.yml)
checks the actor's permission (`admin`, `maintain` or `write`), records an audit entry, resolves the
open AI threads through the `approve-ai-findings` composite action, and posts an approval marker.
It is triggered by `pull_request_target` so that an override on a fork PR can write with the base
repository token. It checks out the base repository only: no PR head code is ever checked out or
executed there, which is the invariant that keeps the privileged trigger safe.
The pipeline ignores the label unless that marker exists, so a non-maintainer cannot waive reviews:
the marker is only accepted from `github-actions[bot]` and only when it is newer than the latest
`override:review` label event. A rejected override has the label removed again.
The audit log is kept as an artifact for 90 days.

## Required secrets and variables

| Name | Kind | Required | Purpose |
| --- | --- | --- | --- |
| `AGENT_COMMAND` | secret | No | Agent command template. `{promptFile}` is replaced with the task file. Default: `copilot -p (Get-Content -Raw '{promptFile}') --allow-all-tools`. |
| `AGENT_GH_TOKEN` | secret | No | Token used by the agent (e.g. a Copilot-enabled token). Falls back to the workflow token. |
| `PRODUCTION_BRANCHES` | variable | No | Comma-separated production branches. Default `prod`. |
| `COPILOT_REVIEWER_LOGIN` | variable | No | Copilot reviewer login for the review request. Default `copilot-pull-request-reviewer[bot]`. |
| `AI_REVIEW_ENABLED` | variable | No | Kill switch. Set to `false` to skip every review-pipeline workflow. Any other value, including unset, leaves the pipeline enabled. |

The workflow token provides `contents: write`, `pull-requests: write` and `issues: write`. The
reviewer bots (Greptile, CodeRabbit, Gemini Code Assist, Copilot) must be installed on the
repository; the pipeline addresses them with their documented PR commands.

## Kill switch

Set the repository variable `AI_REVIEW_ENABLED` to `false` to disable the review
pipeline. Every workflow under `.github/workflows/` that starts or continues a
review job checks `vars.AI_REVIEW_ENABLED != 'false'`. Leave the variable unset,
or set it to any value other than `false`, to keep reviews running. After an
incident, also revoke agent tokens; the variable only stops new workflow jobs.

## Safety notes

- Fork pull requests get a read-only token. The pipeline records findings but skips remediation
  and asks a maintainer to apply fixes. The fork check runs before the privileged job: the
  remediation job is gated on the PR being same-repository, and it is skipped entirely for forks.
  The feedback loop is gated the same way.
  Router label and status-comment writes are best-effort on the read-only token (they warn and
  continue): routing, the job outputs and the local state file still complete, and `finalize`
  fails closed on a missing pass label.
- A manual dispatch is classified from the API (`isCrossRepository`), not from the event payload,
  so dispatching a run against a fork PR cannot route it into a privileged stage.
- Privileged pipeline scripts are executed from a checkout of the base repository, never from the
  pull request tree. While the pipeline is still being introduced on a PR branch (the scripts are
  not on the base branch yet), a same-repository PR falls back to its own head with a warning; a
  fork PR never gets that fallback. The pull request head is checked out only in the working
  directory the agent edits.
- Reviewer identity checks match exact bot logins (normalising the REST `[bot]` suffix), so an
  unrelated account cannot satisfy a reviewer gate.
- The agent runs on the PR branch with repository secrets only for same-repository PRs, which are
  authored by collaborators.
- Remediation commits never include changes under `.github/workflows/`, `.github/scripts/` or
  `ai-tooling/work/handover/`.
- Reviewer logins, comment commands and the Copilot reviewer account are the only vendor-specific
  assumptions; they are isolated in `ReviewPipeline.psm1`.
