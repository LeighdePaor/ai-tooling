# PR #5 review fixes: acp skill

## Context

PR #5 (`Add ai roi audit`, head `add-ai-roi-audit` -> `main`) is merged; `main` is `80a7145`
and contains `ai-tooling/skills/acp/`. Greptile and Gemini reviewed it and left 10 inline
threads, all on the ACP skill. This branch (`address-pr5`, from `80a7145`) fixes them.

## Track

Production. Done = `node --test` in `ai-tooling/skills/acp/scripts` passes with a regression
test per fix, every example validates, and `validate-ai-tooling.ps1` passes.

## Threads and fixes

### Span A - mapper and skill doc (`ai-tooling/skills/acp/scripts/map-to-a2a.mjs`, `SKILL.md`)

| Thread | Reviewer | Finding | Fix |
| --- | --- | --- | --- |
| 4893413228 | greptile P1 | Follow-ups lose their task: `TSK` always writes `hdr.id` as `messageId`, never `taskId`; reverse prefers `messageId`. | `pay.task` (or `hdr.task`) carries the task id: forward writes `taskId` for follow-ups and a fresh `messageId`; reverse prefers `taskId` for the envelope id. |
| 4893413197 | greptile P1 | Summaries replace update data: `UPD` drops structured `pay` when `val.sum` exists. | Emit a `data: pay` part alongside the text part. |
| 4893413171 | greptile P1 | Converted messages lack `pay`: `toAcp` omits the required `pay` for `STS`, `CAN`, `INP`, `AUT`, `ERR`. | Shared `base()` always sets `pay: {}` (callers override). |
| 4893413268 | greptile P1 | Converted content goes missing: `toAcp` reads only `parts[0].data`. | Read the first `data` part if present; otherwise join text parts into `pay.text`; reject unsupported parts. |
| 4893413244 | greptile P1 | Documented inputs cannot convert: raw A2A message (`messageId`, `role`, `parts`) and task (`id`, `status`) shapes are not recognised. | Recognise both shapes explicitly; a task maps via its status state. |
| 4893379299 | gemini high | `toAcp` with an envelope (`params`) but no `operation` calls `inferOperation` on the envelope. | `inferOperation(params)`. |
| 4893379351 | gemini medium | `pay` defaults to `{}` so `val.sum || pay` is always truthy and emits `"{}"`. | Test that `pay` is non-empty. |
| 4893413313 | greptile P2 | `SKILL.md` commands assume the `ai-tooling/skills/acp` directory without saying so. | State the working directory and show commands relative to the skill directory (also the installed location). |

### Span B - schema validator (`ai-tooling/skills/acp/scripts/lib/schema.mjs`)

| Thread | Reviewer | Finding | Fix |
| --- | --- | --- | --- |
| 4893379363 | gemini medium | `typeof schema.additionalProperties === 'object'` is true for `null`, so `additionalProperties: null` crashes the recursive validate. | Use the local `typeOf` helper. |
| 4893413292 | greptile P2 | `properties[name]` includes inherited names (`constructor`, `toString`), so those keys bypass `additionalProperties: false`. | `Object.prototype.hasOwnProperty.call(properties, name)`. |

## Approach

Two span subagents, each on its own branch/worktree from `address-pr5`, so the mapper and the
schema work in parallel without conflicts. Both extend `scripts/test/acp.test.mjs` with a
regression test per fix (fails before, passes after) and keep the documented examples valid.

## Acceptance criteria

1. Every listed thread is fixed with a test that would fail without the change.
2. `node --test test` passes; all examples still validate.
3. Reverse-mapped output of every type passes `validateDocument`.
4. No vendored or unrelated files change.

## Verification

- `cd ai-tooling/skills/acp/scripts; node --test test`
- `node validate.mjs ../examples/*.json`
- `pwsh ai-tooling/scripts/validate-ai-tooling.ps1`

## Lessons (review feedback loop)

The recurring pattern is unchecked edge cases in a hand-written mapper/validator: silent data
loss (first part only, summary over data), assumed shapes (envelope without `operation`, raw A2A
objects), and JS pitfalls (`typeof null`, prototype-inherited keys, always-truthy default).
The rule to keep: every lossy conversion must either preserve the data or throw, and every
validator branch needs a test for the adversarial input, not just the happy path.
