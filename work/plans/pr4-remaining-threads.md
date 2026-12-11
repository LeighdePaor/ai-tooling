# PR #4: remaining review threads - action plan

## Context

104 review threads on PR #4 have been fixed, replied to and resolved. 62 remain unresolved.
This plan covers only threads with a real **security** or **operational** impact. Threads that
are purely stylistic, documentation wording, test-only nits, vendored third-party material or
scratch-file cleanup are explicitly excluded at the end so the scope does not creep.

The work stays on `add-ai-roi-audit`. The pipeline is still bootstrapping (its scripts are not on
`main` yet), so pipeline changes must keep the base-branch-first checkout with the
same-repository fallback.

## Track

Production.

## Scope

**In:** pipeline security and operational correctness; `ai-roi-audit` runtime bugs that crash an
audit, lose data, or materially misattribute effort; consumer-install commands.

**Out:** documentation wording, vendored `work/tools/actionlint/` material, test-only findings,
scratch files committed by mistake, pure style.

## Priority 0 - Security

### S1. Manual dispatch of a fork PR exposes repository and agent secrets
Thread: `PRRT_kwDOWF5Lcs7CD5fS` - `.github/workflows/pr-router.yml`

- Problem: `pr-router` passes `secrets: inherit` down the pipeline; a manual dispatch can point
  the run at a fork PR and fork-controlled code runs with repository and agent secrets.
- Plan:
  1. In `route`, resolve the PR origin from trusted code (`isCrossRepository`) and expose
     `same_repository` as a job output alongside the existing route outputs.
  2. Gate privileged stages on `same_repository`: remediation and feedback-loop never run for a
     fork PR; the pipeline still collects findings and records `needs:human-remediation`.
  3. Apply the "Resolve script source" pattern (`reviewer.yml`) to every remaining job that
     executes repository scripts with secrets: `pr-router` route, `review-pipeline` finalize and
     `review-feedback-loop`. Each job runs scripts from a base-branch checkout; only same-repo PRs
     fall back to the PR head while the pipeline is still being introduced.
  4. Keep `secrets: inherit` only on jobs that can no longer execute PR-controlled code.
- Risk: high (workflow permissions). Fork PRs must still get findings without secrets.
- Verify: actionlint; a fork-PR rehearsal (or documented manual check) shows no secret-bearing
  job runs; same-repo PR still routes and remediates.

### S2. Fork-PR overrides cannot write under the default token policy
Thread: `PRRT_kwDOWF5Lcs7CCWa4` - `.github/workflows/override-audit.yml`

- Problem: `pull_request` + `github.token` is read-only for fork PRs, so the marker comment, the
  `approved:ai` label and thread resolution all fail; the override never takes effect.
- Plan: switch the trigger to `pull_request_target` (labeled). This workflow never checks out or
  runs PR code - it checks out the base repository, validates the actor's permission and then
  writes. Keep the base checkout, the permission check and the exact-label-event binding from
  `4bfbe51`. Do not add any PR-head checkout to this workflow.
- Risk: high - `pull_request_target` is only safe while no PR code runs. Add a comment in the
  workflow stating that invariant.
- Verify: actionlint; dry-run the override path on a fork PR (marker posted, label applied).

### S3. Fork PRs cannot route because the router writes labels
Thread: `PRRT_kwDOWF5Lcs7CCWbE` - `.github/workflows/pr-router.yml`

- Problem: on a fork PR the token is read-only, so `Add-PrLabel`/`Update-PipelineStatus` throw in
  `router.ps1` before findings can be collected.
- Plan: in `router.ps1`, keep routing and state-file output mandatory, but make label and status
  writes tolerate a read-only token (warn and continue) - same contract as `Add-PrLabel` in
  `d548f12`. Do not give fork code privileged credentials.
- Risk: medium. A missing label must not silently pass the pipeline: `finalize` already fails
  closed.
- Verify: router replay with a mocked failing `gh pr edit`; route completes and writes outputs.

## Priority 1 - Pipeline operational correctness

| # | Thread | File | Change | Risk | Verify |
| --- | --- | --- | --- | --- | --- |
| P1 | `PRRT_kwDOWF5Lcs7CCWZa` | `ReviewPipeline.psm1` | Exclude outdated threads from blocking findings, or attribute them to the commit they were made on; never remediate an outdated finding as if it were on the new head. | Medium | mocked evaluation with an outdated blocking thread |
| P2 | `PRRT_kwDOWF5Lcs7CCWan` | `request.ps1` | Re-read the head before publishing a pass; write the evaluated SHA into the pass label and fail if it moved. | Medium | replay with a head change during the wait |
| P3 | `PRRT_kwDOWF5Lcs7CCWbl` | `reviewer.yml` | Make the default agent path runnable: grant `copilot-requests: write` and install `@github/copilot` (or document that `AGENT_COMMAND` is required) before remediation can run. | Medium | actionlint; manual dispatch on a test PR |
| P4 | `PRRT_kwDOWF5Lcs7CCWay` | `copilot-review.yml` | Document the "Copilot code review" repository prerequisite and fail the stage early with a clear message when no Copilot reviewer is configured. | Low | actionlint; dispatch without the setting |
| P5 | `PRRT_kwDOWF5Lcs7CCWbC` | `pr-router.yml` | Add `edited` to the router trigger types so a base-branch change reroutes non-production to production reviewers. | Low | actionlint; PR base-change rehearsal |
| P6 | `PRRT_kwDOWF5Lcs7CCWbX` | `reviewer.yml` | Publish the final verdict (blocking/exhausted outputs and summary) when remediation is skipped, including the fork path. | Low | unit replay of the job outputs |
| P7 | `PRRT_kwDOWF5Lcs7CD5e3` | `ReviewPipeline.psm1` | Do not publish the lessons PR when the agent output contains `ACTIONABLE_ERROR:`; throw before commit/push. | Medium | mocked agent output |
| P8 | `PRRT_kwDOWF5Lcs7CCWaV` | `ReviewPipeline.psm1` | Keep the skill's history snapshot and the run audit in separate files so one cannot overwrite the other. | Low | unit test of the generated paths |
| P9 | `PRRT_kwDOWF5Lcs7CD5e7` | `remediate.ps1` | Distinguish "stopped early" from "attempts exhausted" in the stage summary and outputs. | Low | replay with `MaxAttempts=3`, first attempt stops |
| P10 | `PRRT_kwDOWF5Lcs7CCWbw` | `ai-review-pipeline.md` | Document that `override:review` must exist before a maintainer applies it (the pipeline creates the rest on demand). | Low | none (documentation) |
| P11 | `PRRT_kwDOWF5Lcs7CCYg7` | `ai-review-pipeline.md` | Document the "Allow GitHub Actions to create and approve pull requests" setting required by the feedback loop's documentation PR. | Low | none (documentation) |

## Priority 2 - ai-roi-audit operational correctness

Ordered by impact: crash/data loss, then attribution, then metrics, then consumer UX.

### Crashes and data loss

| Thread | File | Change |
| --- | --- | --- |
| `PRRT_kwDOWF5Lcs7CDX9a` | `lib/config.mjs` | `isIsoDateString` rejects valid timestamps whose timezone offset moves the UTC date across midnight; validate the calendar date independently of UTC. |
| `PRRT_kwDOWF5Lcs7CD5fm` | `scripts/audit.mjs` | Reject an existing report set for the requested `--run-id` before writing, so a repeat run cannot overwrite earlier reports. |

### Attribution correctness

| Thread | File | Change |
| --- | --- | --- |
| `PRRT_kwDOWF5Lcs7CDX9e` | `lib/classify.mjs` | The author filter also removes a finding author's withdrawal; keep explicit retractions from the finding author while still excluding self-confirmations. |
| `PRRT_kwDOWF5Lcs7CDX9l` | `lib/agents.mjs` | `normaliseCommit` must not drop a saved agent's `role`; merge saved fields with freshly classified ones. |
| `PRRT_kwDOWF5Lcs7CD5gG` | `lib/classify.mjs` | Keep the finding author's explicit retraction ("False positive, not an issue") as a withdrawal. |
| `PRRT_kwDOWF5Lcs7CD5f6` | `lib/agents.mjs` | Require an assistance claim to name the agent; "Generated by our template" is not AI evidence. |
| `PRRT_kwDOWF5Lcs7CD5gm` | `lib/roi.mjs` | Keep the commit fallback when the linked PR is absent from an offline export. |
| `PRRT_kwDOWF5Lcs7CD5gq` | `lib/roi.mjs` | Use the squash commit's coding evidence on its PR instead of dropping it. |
| `PRRT_kwDOWF5Lcs7B_xXf` | `SKILL.md` | Remove commit-count credit from the ROI model (fallback contradicts the documented hard rule). |
| `PRRT_kwDOWF5Lcs7CD5fx` | `lib/agents.mjs` | Credit Claude Code Action only for its full product name. |
| `PRRT_kwDOWF5Lcs7CD5fs` | `scripts/collect.mjs` | Classify GitHub commit messages before truncation so the AI marker is not cut off. |

### Metric correctness

| Thread | File | Change |
| --- | --- | --- |
| `PRRT_kwDOWF5Lcs7B_vPA` | `lib/render.mjs` | Include the fixed clock in the reproducibility requirements when renders must be repeatable. |
| `PRRT_kwDOWF5Lcs7CCUY1` | `lib/render.mjs` | Include adoption confidence in the delivery formula when adoption is inferred. |
| `PRRT_kwDOWF5Lcs7CD5gM` | `lib/confidence.mjs` | Normalize large finite weights without overflowing. |
| `PRRT_kwDOWF5Lcs7CD5gT` | `lib/config.mjs` | Validate calendar dates without comparing them to UTC dates. |
| `PRRT_kwDOWF5Lcs7CD5gZ` | `lib/render.mjs` | Preserve unknown and automation source kinds in render output. |
| `PRRT_kwDOWF5Lcs7CD5gf` | `lib/roi.mjs` | Require a complete path when linking a defect to a file. |
| `PRRT_kwDOWF5Lcs7CD5gw` | `lib/roi.mjs` | Report unavailable lead time when there are no valid samples. |
| `PRRT_kwDOWF5Lcs7CD5g0` | `lib/roi.mjs` | Check file coverage on coding-attributed PRs. |
| `PRRT_kwDOWF5Lcs7CD5gB` | `lib/agents.mjs` | Include release PR approvals in the release-approver count. |

### Consumer UX

| Thread | File | Change |
| --- | --- | --- |
| `PRRT_kwDOWF5Lcs7CCUZ3` | `SKILL.md` | Make documented commands work in consumer installations (installed path is `ai-tooling/skills/ai-roi-audit/`, not a repo-root relative path). |
| `PRRT_kwDOWF5Lcs7CAb9-` | `SKILL.md` | Keep the default-configuration quick start runnable when optional Step 2 is skipped. |

### Verify first, then resolve or fix

| Thread | File | Action |
| --- | --- | --- |
| `PRRT_kwDOWF5Lcs7B_vN-` | `lib/classify.mjs` | Re-check against `27f79f9`: acknowledgments must not count as fixes. If already fixed, reply and resolve; otherwise apply the same decisive-reply logic as the sibling findings. |

## Explicitly excluded (no security or operational impact)

- **Vendored third-party actionlint tree** (11): `CCYhC`, `CCYhJ`, `CCYhb`, `CCYhj`, `CD7CU`,
  `CD7CX`, `CD7CZ`, `CD7Cc`, `CD7Cg`, `CD7DA`, `CCYhT`. Upstream docs; do not edit. Separate
  decision: stop tracking `work/tools/actionlint/` (it is local tooling, not repository content).
- **Documentation wording / handover / scratch** (10): `xXE`, `xXM`, `CAb6a`, `CAb6n`, `CCUXL`,
  `CD5hF`, `CD5hI`, `CD7CO`, `CD5fZ`, `CD5fe`.
- **Test-only** (4): `CCUZu`, `CCUZn`, `CD5g5`, `CD5g-`.

## Files

- Workflows: `.github/workflows/pr-router.yml`, `review-pipeline.yml`, `reviewer.yml`,
  `override-audit.yml`, `copilot-review.yml`, `review-feedback-loop.yml`
- Module and stages: `.github/scripts/lib/ReviewPipeline.psm1`,
  `.github/scripts/review-pipeline/{router,request,remediate,finalize,override}.ps1`
- ROI skill: `ai-tooling/skills/ai-roi-audit/{SKILL.md,scripts/*.mjs,scripts/lib/*.mjs,scripts/test/*.mjs}`
- Docs: `ai-tooling/docs/review/ai-review-pipeline.md`

## Acceptance criteria

1. No job that executes PR-controlled code can access repository or agent secrets.
2. A fork PR routes, collects findings and records `needs:human-remediation` without failing.
3. A reviewer pass is only accepted for the exact head it reviewed.
4. The ROI suite stays green (`node --test test`, 80+ tests) after each batch, with new tests
   for each crash/data-loss fix.
5. Every fixed thread gets a reply naming the commit, then is resolved; every excluded thread
   stays open.

## Verification

- PowerShell: parse every changed file, import the module, replay the affected stage with a
  mocked `gh`.
- Workflows: `work/tools/actionlint/actionlint.exe` on every changed workflow.
- ROI skill: `node --test test` from `ai-tooling/skills/ai-roi-audit/scripts`.
- Repository: `pwsh ai-tooling/scripts/validate-ai-tooling.ps1`.
- Push and confirm the PR checks (`route`, reviewer stages) pass.

## Risks and rollback

- Workflow permission changes are high risk; each lands in its own commit so it can be reverted
  individually.
- `pull_request_target` is safe only while no PR code runs in that workflow - enforce with a
  comment and review.
- ROI heuristic changes can shift estimates; each is covered by a focused test and the full suite.
