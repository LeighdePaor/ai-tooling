---
name: pr-summary
description: Write a PR summary for the current branch in this repository's PR style — a terse dash-bullet list of only the non-obvious behavior/overrides, followed (for a new or changed API endpoint) by a request sample and a truncated response sample. Use when the user asks to summarise a branch for a PR, write PR notes, or draft a PR description.
type: user-invocable
---

# description

Produces a PR summary for the changes on the current branch. This is a **writing/formatting** task, not a code change — no build or tests. The output goes to the chat (or a PR body if asked); don't commit anything.

The style is punchy and reviewer-facing: a short dash-bullet list of what a reviewer actually needs to know, then — only if the change adds or alters an API endpoint — a runnable request sample and a truncated real response so the reviewer can see the shape.

# style rules (authoritative — this is the whole point of the skill)

- **Dash bullets only.** Use `-` for every list item. No numbering, no `*`.
- **Terse and to the point.** Lead with what the change *is*, then the non-obvious behaviors. Match the density of the reference example — short lowercase-ish sentences, no marketing tone.
- **Only include what matters to a reviewer.** Cut anything semi-irrelevant or self-evident from the diff. Do NOT list new file names or project structure changes, package layout, or line counts.
- **Assume tests are done.** Never mention that unit/integration tests were added — that's assumed. Don't list test files.
- **DO include cross-cutting fixes.** Behavioral fixes that ride along and touch other areas are worth a bullet — State the old value → new value and the blast radius.
- **DO include `Review lessons applied:`.** Name the harvested rules the change followed, after reading `.ai/ai-prompt-summary.md` when that file exists.
- **DO answer the revert question for new branches.** What fails if I revert the new branch?
- **DO include server-side overrides / forced knobs.** Any input a caller might expect to control but which the backend silently forces to a fixed value, e.g. "X is always overridden to Y for this feature in the backend." These are exactly what a reviewer needs.
- Provide well-formatted code blocks or samples where needed. Keep it readable.

# structure of the output

The exact output shape, the **non-negotiable fencing rules**, and a full reference example live in [`ai-tooling/templates/pr-summary.md`](../../templates/pr-summary.md). Read it
before drafting — the fencing is the thing that keeps breaking.

A good example of an API endpoint summary might be:
  In short: dash bullets → `Request sample:` (fenced, starts with the literal client command, e.g. `curl`) →
  `Response Sample:` (separately fenced).

# instructions

## 1. Gather the diff

```bash
git log --oneline main..HEAD
git diff --stat main...HEAD
git diff main...HEAD -- <the non-test source files>
```

Read the changed entry points (controller/handler/route), core logic, data-access, and any shared
util/config diffs to understand: the endpoint path, forced server-side overrides, how it differs from
similar existing code, config keys + defaults, the unit/data format, and any cross-cutting fix. Ignore
test files for the summary content (tests are assumed).

## 2. Draft the bullet list

Follow the style rules above. Keep it tight — the reference example in the template is about the
right length for a single-endpoint feature.

## 3. Provide additional context if needed

The bullet list should capture the high level change, this section is used to provide any additional context. 
For example - if a new API endpoint was developed, provide a simple API request sample, and possible response in a 
backticked code block. If it was updates to configurations or env variables, provide a sample run command that can show
the user how the new configuration or env variable can be used.
