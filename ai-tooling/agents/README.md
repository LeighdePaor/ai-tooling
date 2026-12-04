# Agents — lean roster

Planning happens **inline in the main session** (plan mode), where there's full context and you can
steer. Agents are for execution, not deliberation.

## Roster

- **[`implementer`](implementer.md)** — builds an agreed plan end-to-end, in whatever stack the target project uses,
  plus tests. Reads its spec from a plan doc in `ai-tooling/work/plans/<feature>.md` or an inline
  brief. Verifies via this project's matching `<stack>-verify` skill (see `ai-tooling/skills/`) when
  one exists. Follows the two-track model (production = tests + verify; spike = skip tests,
  `// TODO(spike):`).
- **[`critical-lens`](critical-lens.md)** — independent, read-only review of a change against its plan, acceptance
  criteria, OWASP ASVS and this project's conventions. Returns findings, open questions and a
  PASS / PASS-WITH-WARNINGS / FAIL gate verdict; the main session saves it to `ai-tooling/work/reviews/`.
  It never edits anything (Claude Code's adapter limits it to Read, Grep, Glob and Bash).

That's the whole standing roster — two agents. Some tools also offer built-in agents for ad-hoc
fan-out searches (for example Claude Code's `Explore`).

## When to use what

| Situation | Do this |
|---|---|
| New feature | Plan inline → write `ai-tooling/work/plans/<feature>.md` → hand to `implementer` |
| Quick UI-unblock spike | Plan inline (mark Track: spike) → `implementer`, or just do it inline if small |
| Review the current branch before a PR | `critical-lens`, against the plan in `ai-tooling/work/plans/` |
| Broad search across the codebase | `Explore` agent (parallel, read-only) |
| Trivial change (typo, one-liner) | Just do it inline; no plan, no agent |

## Workflow

1. Reach consensus on requirements inline (the `grill-me` skill helps).
2. Write the agreed plan to `ai-tooling/work/plans/` (template: `ai-tooling/templates/plan.md`).
3. `implementer` builds and verifies against it.
4. `critical-lens` reviews the change against the same plan. Blocker and high findings block the
   gate until they are fixed (test-first where the finding is behavioural) or the user waives them;
   record each waiver in the review file.

> Agent **output** goes to `ai-tooling/work/`, which is gitignored — it's per-run, per-developer, and
> would otherwise conflict on every branch. Only the agent *definitions* are shared. The one
> exception is `ai-tooling/work/handover/` (written by `signoff`), which is committed on purpose.
