---
name: review-lessons
description: "Deduplicated, permanent engineering lessons harvested from pull request reviews: the recurring defect patterns behind review comments and the rule that prevents each one from coming back."
---

# Review lessons

Lessons harvested from PR reviews in this repository (Greptile reviews on PRs #2, #3 and #4,
harvested 2026-12-09). Each entry is one underlying pattern, not one report: duplicate reports of
the same issue are counted once. One-off bugs, typos and feature-specific mistakes are omitted.

A lesson with three or more independent occurrences is promoted to
[`coding-standards.md`](coding-standards.md) or `architecture-rules.md` and stays listed here as
its source record. No architecture rule has cleared that threshold yet, so
`architecture-rules.md` is not created until one does.

## Apply scope and time filters uniformly

Source Count: 3 occurrences

Problem Pattern

- A filter or selector is applied to one data source but not its siblings: `--since` filtered
  `git log` but not GitHub data; `--repo owner/B` scoped metadata but not `gh pr list`; review
  threads were fetched for every PR while only some PRs were selected.
- Local evidence from one checkout is merged into a report about another repository.

Recommended Rule

- When a command accepts a scope (repository, PR set, date window), pass it to every query of
  that scope, and filter any result set that cannot carry the scope into membership of the
  selected set. Exclude local evidence that does not belong to the selected repository.

Rationale

- Mixed windows or repositories silently mislabel one project's work as another's, which is
  worse than an empty report because it looks plausible.

Example

- `collectGitHub({ since })` must filter pull requests, issues, releases, runs and discussions,
  not just local `git log`.

Confidence

- High

## Merge duplicate records field-wise

Source Count: 2 occurrences

Problem Pattern

- Two sources describe the same entity (same commit SHA locally and on GitHub) and the merge
  replaces one record wholesale. GitHub's version had `files: []` and no local message; the local
  version had no PR number and a `null` author login.
- Each replacement silently discarded the only source of a field, so later checks saw no files
  and no bot identity.

Recommended Rule

- Merge duplicates field by field: keep the non-empty value from either side, prefer the identity
  from the source that knows it, and never replace a richer record with a poorer one.

Rationale

- A record is a bag of independently sourced facts; "last writer wins" loses facts that no other
  source can supply.

Example

- `{ ...existing, pullRequestNumber: existing.pullRequestNumber ?? commit.pullRequestNumber,
  files: existing.files.length ? existing.files : commit.files,
  author: mergeIdentities(existing.author, commit.author) }`.

Confidence

- High

## Caps apply only to weak evidence

Source Count: 2 occurrences

Problem Pattern

- A confidence cap meant for name-only guesses was applied to every non-bot match, dropping an
  explicit `Generated with [Claude Code]` co-author below the attribution threshold.
- After the cap was relaxed for all markers, a bare PR-body mention ("Add Copilot support") was
  credited as AI assistance.

Recommended Rule

- Penalise only the weakest class of evidence (name, login, email domain, bare tool mention).
  Explicit assistance markers (commit trailers, generated-with lines, review text) keep their
  combined confidence; never let a cap intended for guesses suppress a marker.

Rationale

- A cap encodes "this signal alone is not proof". Applying it to a set instead of a signal class
  makes it either too strict or too loose.

Example

- Partition evidence types into weak and explicit before capping.

Confidence

- High

## Round only final monetary outputs

Source Count: 2 occurrences

Problem Pattern

- A per-year cost multiplier was fixed at 1, so a two-year window counted two years of value but
  one year of subscription.
- After scaling, the multiplier was rounded before multiplying (`months / 12`), turning a
  one-month share of $1200 into $96 instead of $100.

Recommended Rule

- Compute derived quantities at full precision and round only when formatting the final
  monetary or percentage output. Scale recurring costs by the actual evidence window.

Rationale

- Intermediate rounding compounds: it changes net benefit and ROI even though each step looks
  harmless.

Example

- `const multiplier = period === 'annual' ? months / 12 : months;` then round the total.

Confidence

- High

## Only original items are findings; replies are outcome evidence

Source Count: 2 occurrences

Problem Pattern

- Every review-thread comment, including replies, became a finding. A reply like "Thanks, fixed"
  was priced as another accepted finding.
- The reply text used to decide an outcome included the original finding itself, so "this must
  be fixed" matched `fixed` and accepted itself.

Recommended Rule

- The first comment in a thread is the finding. Later comments are evidence for that finding's
  outcome: exclude the finding from its own evidence and never price a reply as a new finding.

Rationale

- Counting and judging must operate on different sets, or a finding manufactures its own
  confirmation.

Example

- Skip `commentIndex > 0` when building candidates; filter thread comments by `createdAt >
  finding.createdAt` when classifying.

Confidence

- High

## Verify external command argument arrays

Source Count: 1 occurrence

Problem Pattern

- A helper `ghJson(run, endpointArgs, cwd)` was called as `ghJson(run, repo, [...args], cwd)`, so
  the repository object was passed where the argument array belonged and the array became `cwd`.

Recommended Rule

- When wrapping a CLI, unit-test the argument array each call site produces, and assert every
  argument is a string. Prefer one helper per command shape over positional overloads.

Rationale

- Extra positional arguments are silently accepted by JavaScript and only fail at runtime, and
  a fake runner in tests will happily accept the wrong shape unless asserted.

Example

- `assert.ok(call.args.every((arg) => typeof arg === 'string'))`.

Confidence

- High

## Carry derived evidence across pipeline stages

Source Count: 1 occurrence

Problem Pattern

- Collection detected AI agents from a commit message, then normalisation dropped the message.
  The audit re-classified the same commit from `subject` only, losing a body-only marker.

Recommended Rule

- Either preserve the input (redacted and truncated) for later stages, or make later stages
  consume the attribution already computed. Never discard derived evidence and then recompute it
  from a weaker input.

Rationale

- A pipeline that computes then discards forces downstream stages to guess from less context.

Example

- Keep `message: truncate(redactSensitive(message), 2000)` in the normalised commit.

Confidence

- High

## Exclude the item under evaluation from its own evidence

Source Count: 1 occurrence

Problem Pattern

- Outcome classification concatenated every comment in a thread, including the finding being
  classified, and matched acknowledgement phrases against it.

Recommended Rule

- When judging an item, build its evidence from everything except the item itself, and prefer
  timestamp ordering over array position when the source order is not guaranteed.

Rationale

- Self-inclusion makes the judgement always positive for any text that asserts the problem.

Example

- Exclude the finding by identity and keep thread order:
  `comments.slice(1).filter((entry) => entry.id !== comment.id)`. A timestamp filter drops replies
  with an equal or missing timestamp.

Confidence

- High

## Negative evidence outranks positive proxies

Source Count: 1 occurrence

Problem Pattern

- An open thread with a "won't fix - by design" reply was marked accepted because a later,
  unrelated commit touched the same file. File-touch is only a proxy; the rejection is explicit.

Recommended Rule

- Check explicit negative evidence (rejection, "not applicable", "already handled") before any
  proxy signal such as a later change in the same area, regardless of thread state.

Rationale

- Proxies are ambiguous; a direct statement about the outcome is not.

Example

- Order: rejected-by-text, then changed-later, then accepted-by-text, then unresolved.

Confidence

- High

## Respect semantic change types

Source Count: 1 occurrence

Problem Pattern

- Testing and documentation credit counted files by path only. A PR that deleted a test and a
  README earned the same credit as one that wrote them.

Recommended Rule

- When estimating work from file lists, inspect `changeType`: a removed file is not authored
  work. Apply the same rule to every model that keys off paths.

Rationale

- Path matching answers "what kind of file", not "was work created".

Example

- `if (changeType === 'removed') continue;` before classifying test or doc files.

Confidence

- High

## Validate every schema-bounded field at runtime

Source Count: 1 occurrence

Problem Pattern

- The JSON schema bounded `testingModel.calibrationFactor`,
  `documentationModel.calibrationFactor` and `defectModel.linkedDefectBoost`, but
  `validateConfig` checked none of them. A calibration factor of 100 passed and multiplied
  every reported saving.

Recommended Rule

- For every field with bounds in the schema, enforce the same bounds in the runtime validator,
  and test that an out-of-range value is rejected.

Rationale

- The schema documents intent to tools; only the validator protects the computation.

Example

- `if (!isNonNegativeNumber(value) || value > 1) errors.push('... must be between 0 and 1')`.

Confidence

- High

## Apply thresholds before assigning roles

Source Count: 1 occurrence

Problem Pattern

- Merging one PR immediately added the `maintainer` role, so the later
  `maintainerMergeThreshold` check could never remove it. One merged PR made a contributor a
  maintainer even with a threshold of three.

Recommended Rule

- Count activity first, then derive roles from counts in one place. A role that has a threshold
  must never be assigned on the way in.

Rationale

- Two assignment paths for one role means the stricter one is dead code.

Example

- Track `mergedPrs`; add `maintainer` only `if (mergedPrs >= threshold)`.

Confidence

- High

## Enforce limits inside loops

Source Count: 1 occurrence

Problem Pattern

- A file-walk checked `maxFiles` before opening a directory but not while iterating its entries,
  so a single large flat directory could exceed the limit by any amount.

Recommended Rule

- Check a budget before consuming each item, inside the innermost loop, and break out of the
  whole walk (labelled break) when exhausted.

Rationale

- A limit checked per outer iteration is only as tight as the largest inner batch.

Example

- `walk: while (...) { for (entry of entries) { if (scanned >= maxFiles) { truncated = true; break walk; } } }`.

Confidence

- High

## Verify documented commands actually run

Source Count: 1 occurrence

Problem Pattern

- The skill documented `node --test <directory>`, which fails with `MODULE_NOT_FOUND` on the
  stated Node version.

Recommended Rule

- Execute every command you document on a supported runtime, and update docs when the command
  or the runtime changes.

Rationale

- An untested instruction is a broken onboarding path that no test catches.

Example

- `node --test ai-tooling/skills/ai-roi-audit/scripts/test` (a directory argument works in
  PowerShell and POSIX shells; Node 20 does not expand the `*.test.mjs` glob itself).

Confidence

- High

## Dry-run must be side-effect free

Source Count: 1 occurrence

Problem Pattern

- `--dry-run` promised to write nothing, but `--online --save-evidence ... --dry-run` wrote (and
  could overwrite) the evidence file before reaching the dry-run branch.

Recommended Rule

- Validate mutually exclusive intent flags up front and reject the combination, rather than
  relying on control flow to skip writes. A dry run must perform no filesystem mutation.

Rationale

- Safety flags must be enforced at the entry point, not by ordering inside the happy path.

Example

- `if (dryRun && saveEvidence) throw new Error('--save-evidence cannot be combined with --dry-run')`.

Confidence

- High

## Derive confidence from actual evidence presence

Source Count: 1 occurrence

Problem Pattern

- `changedFiles > 0` was treated as proof that per-file evidence existed, so a lean response
  with a count but no file paths avoided the no-files cap and the testing/documentation
  confidence reduction.

Recommended Rule

- Gate confidence on the data the model actually consumes (file entries), not on a summary count
  that may be available without it.

Rationale

- A proxy count can be present while the underlying evidence is absent, which inflates
  confidence exactly when it should fall.

Example

- `hasFiles = pullRequests.some((pr) => toArray(pr.files).length > 0)`.

Confidence

- High

## Export every field the report claims

Source Count: 1 occurrence

Problem Pattern

- `computeFindings` recorded `outcomeEvidence`, and the engineering report said every outcome
  records its evidence in JSON, but the report mapping dropped the field.

Recommended Rule

- When a report asserts a field is available for audit, export it in the machine-readable output
  and add a round-trip test over the documented shape.

Rationale

- Claims in prose drift from the serialiser unless a test asserts them together.

Example

- `items: findings.map((finding) => ({ ..., outcomeEvidence: finding.outcomeEvidence }))`.

Confidence

- High

## Record truncation instead of silently accepting partial data

Source Count: 1 occurrence

Problem Pattern

- The review-thread query read only the first 100 threads per PR and the first 25 comments per
  thread without requesting page info, silently losing findings and replies.

Recommended Rule

- Request page info for every capped connection and record a warning (or lower confidence) when
  `hasNextPage` is true. Never let a fixed page size look like a complete result.

Rationale

- Truncation is indistinguishable from absence unless it is recorded.

Example

- `comments(first: 25) { pageInfo { hasNextPage } ... }` and push a warning when it is true.

Confidence

- High

## Put shared guidance on the shared entry path

Source Count: 1 occurrence

Problem Pattern

- The requirement to load review lessons before coding lived inside a skill that only activates
  for harvesting feedback, so later coding sessions never loaded the saved rules.

Recommended Rule

- Inject shared guidance from the files every session already reads (the instruction index and
  the implementation agent), and guard for files that do not exist yet.

Rationale

- Guidance that is only reachable from one workflow is not repository-wide guidance.

Example

- Reference the lessons from `ai-tooling/instructions.md` and `ai-tooling/agents/implementer.md`
  rather than only from the harvesting skill.

Confidence

- High

## New documents must satisfy repository validation

Source Count: 1 occurrence

Problem Pattern

- A skill's lesson format omitted the setup for new documents. Files created from it alone fail
  `validate-ai-tooling.ps1`, which requires `name`/`description` frontmatter and index links for
  every Markdown file under `docs/`.

Recommended Rule

- When a workflow can create repository documents, include the frontmatter and the index rows in
  both indexes as part of the workflow, and run the validator.

Rationale

- A generator that produces invalid artefacts shifts the failure to the next person.

Example

- Frontmatter plus rows in `ai-tooling/instructions.md` and `ai-tooling/docs/README.md`.

Confidence

- High

## Count independent occurrences, not reports

Source Count: 1 occurrence

Problem Pattern

- The promotion threshold counted reports. One issue reported by Greptile, Gemini and Copilot
  would reach three without recurring in another change, and repeated harvests would count the
  same occurrence again.

Recommended Rule

- Keep source references, but count distinct underlying occurrences (different change or
  different root cause) before promoting a lesson. Deduplicate across tools and runs.

Rationale

- Counting reports measures how many reviewers are configured, not how often the mistake
  happens.

Example

- Two comments about the same cap in one PR are one occurrence.

Confidence

- High

## Escape user text before embedding it in structured formats

Source Count: 1 occurrence

Problem Pattern

- A ledger row was written with a raw title. A title containing `|` added a column and shifted
  every later cell out of alignment with its header.

Recommended Rule

- Escape the delimiter (and collapse newlines) for every user-supplied value before writing it
  into a table, CSV, or other delimited format.

Rationale

- Structured formats treat delimiters as structure; unescaped content silently changes the shape.

Example

- `title.replace(/\|/g, '\\|').replace(/\r?\n/g, ' ')`.

Confidence

- High

## Update references when renaming identifiers

Source Count: 1 occurrence

Problem Pattern

- A merge-conflict procedure renamed a duplicate backlog ID but left references to the old ID
  unchanged, so handover or plan references now pointed at the other item.

Recommended Rule

- Treat a rename as a two-part change: the definition and every reference to it. Search the
  repository for the old identifier (using branch context to disambiguate) and update matches.

Rationale

- IDs are indirection; renaming one without its references silently redirects readers.

Example

- After renaming `BL-001` to `BL-002`, grep for `BL-001` in handovers and plans and update the
  references that belong to the renamed item.

Confidence

- High
