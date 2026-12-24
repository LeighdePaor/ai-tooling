---
name: review-feedback-loop
description: "Convert recurring review feedback into durable engineering rules. Use when harvesting lessons from PR reviews, CI failures, static analysis, and AI review tools to prevent repeated mistakes."
type: user-invocable
ai_generated: true
created_by: "GitHub Copilot (model id unavailable)"
created_at: "2026-12-07"
---

> **AI-generated skill.** This skill's instructions were written by GitHub Copilot (model id unavailable) on 2026-12-07, not a human author. Before relying on its output, tell the user this skill is AI-authored and that results need careful validation — don't present them as pre-vetted.

# description

Continuously improve AI-generated code quality by turning repeated review findings into durable,
reusable repository guidance. Extract only permanent engineering lessons. Ignore one-off bugs,
feature-specific mistakes, typos, and personal style preferences.

# when to use

Use when asked to:

- harvest lessons from code reviews
- summarize recurring PR feedback
- convert CI/static-analysis findings into standards
- reduce repeated review comments across future PRs

Do NOT use this skill for:

- triaging a single bug fix
- writing feature-specific implementation notes
- preserving reviewer opinions that are not repository-wide engineering guidance

# output locations

Resolve the harvest root from the repository layout. Use repository-root paths.

If a `.ai/` directory exists, write there:

- `.ai/review-lessons.md`
- `.ai/coding-standards.md`
- `.ai/architecture-rules.md`
- `.ai/ai-prompt-summary.md`
- `.ai/review-history/yyyy-mm-dd-pr123.md`
- `.ai/metrics/review-trends.md`

Otherwise, in the tooling source repository, write:

- `ai-tooling/docs/review/coding-standards.md`
- `ai-tooling/docs/review/architecture-rules.md`
- `ai-tooling/docs/review/review-lessons.md`
- `ai-tooling/work/review-history/yyyy-mm-dd-pr123.md`
- `ai-tooling/work/review-history/review-trends.md`

Do not create `.ai/` in the tooling source repository: its appearance would change the
harvest root mid-run and drop the lessons just written from the harvest pull request. The
`ai-tooling/work/review-history/` paths are uploaded as a workflow artifact even when the
harvest pull request is skipped.

Never write harvested lessons into `ai-tooling/core/docs/review/`. That tree is the vendored
template and is overwritten on update.

# workflow

## 1) Discover review sources

Collect findings from:

- GitHub PR review comments
- Greptile reports
- Gemini reviews
- Copilot reviews
- CI/CD failures
- Human reviewer feedback
- Static analysis findings

## 2) Consolidate findings

Normalize each finding into:

- source
- timestamp
- PR/commit reference
- affected files/components
- concise problem statement

## 3) Deduplicate observations

Group semantically equivalent findings into one pattern. Keep a source-occurrence count.
Count independent occurrences (different change or different root cause), not the number of
reviewer reports.

## 4) Categorize each finding

Assign one primary category:

- Architecture
- Design Patterns
- Security
- Testing
- Reliability
- Performance
- Maintainability
- Documentation
- Dependency Management
- Project Conventions

## 5) Classify permanence

Classify each deduplicated finding as either `PERMANENT` or `TEMPORARY`.

Mark `PERMANENT` only when at least one applies:

- likely to recur
- repository-wide relevance
- architectural guidance
- coding-standard guidance
- testing guidance
- security guidance

Mark `TEMPORARY` when any applies:

- feature-specific bug
- typo
- one-off implementation detail
- isolated business logic error

## 6) Ignore temporary findings

Do not convert temporary findings into standards or lessons.

## 7) Convert permanent findings into durable rules

Rewrite each accepted pattern into a reusable rule.

Example transformation:

- Input: `Service created a database session but never disposed it.`
- Rule: `Always use context managers or dependency injection to dispose database sessions.`

When a permanent rule is a repeat async deadline, denied-versus-unavailable, or stale-state
pattern, also point at
[`docs/review/shared-async-primitives.md`](../../docs/review/shared-async-primitives.md)
so the consuming repository can enforce it in a shared helper.

## 8) Update review lessons

Append or refresh entries in the harvest-root `review-lessons.md` using this exact format:

```markdown
## Lesson Title

Source Count: X occurrences

Problem Pattern
- ...

Recommended Rule
- ...

Rationale
- ...

Example
- ...

Confidence
- High / Medium / Low
```

# harvest cadence

Mode A harvests are batched. Do not open a standalone harvest pull request after every
merged change.

- Prefer a weekly harvest, or a harvest after about 10 merged non-Dependabot pull requests.
- Skip a standalone harvest pull request when the only change is a source-count bump, or
  when the only new item is a single one-occurrence candidate.
- Keep artifacts and the local snapshot even when no harvest pull request is opened.
- Exclude `.ai/**` from automatic AI review loops so a harvest pull request cannot start
  another bot review cycle.

# repository-awareness gate

Before creating or changing any rule:

1. Search the codebase for existing patterns.
2. Verify whether a convention already exists.
3. Reuse existing conventions where valid.
4. Reject any rule that contradicts existing repository-wide guidance unless explicitly superseded.

# rule promotion

If the same lesson appears **3 or more times**:

- promote from the harvest-root `review-lessons.md`
- to the harvest-root `coding-standards.md` or `architecture-rules.md`

Promotion target selection:

- architecture/system boundary guidance -> `architecture-rules.md`
- implementation/testing/security/convention guidance -> `coding-standards.md`

A below-threshold promotion is allowed only for a genuinely cross-cutting security or
architecture rule. A style nit, a single-call-site defect, or a one-off product detail does
not promote below 3 occurrences.

# prompt-summary budget

Keep `.ai/ai-prompt-summary.md` (Mode B) compact:

- at most 100 lines **and** at most 6 KiB
- concise, scannable bullets
- one rule per bullet; no nested essays
- point at the full standards files for evidence instead of copying them

If a harvest would break the budget, merge or drop lower-value bullets before writing.

# metrics and trends

Maintain `.ai/metrics/review-trends.md` with:

- most common review findings
- recurring architecture mistakes
- repeated security findings
- repeated testing gaps
- repeated documentation omissions

Record each run snapshot in `.ai/review-history/yyyy-mm-dd-pr123.md`, or in
`ai-tooling/work/review-history/yyyy-mm-dd-pr123.md` in the tooling source repository.

# implementation prompt injection requirement

Before any AI coding task generation, including the first commit of a feature pull request
and every later fix round:

1. Load the review contract from repository-root paths:
   - `.ai/ai-prompt-summary.md` when it exists
   - `.ai/coding-standards.md` and `.ai/architecture-rules.md` as needed
   - otherwise `ai-tooling/docs/review/coding-standards.md`,
     `ai-tooling/docs/review/architecture-rules.md` when present, and
     `ai-tooling/docs/review/review-lessons.md`
2. Inject relevant rules into the implementation prompt.
3. Apply rules before generating code.
4. Report in the task output and the pull request body: `Review lessons applied: X`.

Do not load `ai-tooling/core/docs/review/coding-standards.md` as a consuming repository's
contract.

# safety rules

Never create or promote rules from:

- personal reviewer preferences
- one-off style comments
- feature-specific implementation details

Preserve only durable engineering knowledge with repository-wide reuse value.

# success criteria

- A review finding should appear once.
- A lesson should be learned once.
- The same mistake should not appear repeatedly in future PRs.
- Mode B stays inside the prompt-summary budget.
- Harvest pull requests stay batched and do not re-enter automatic review loops.
