---
name: backlog
description: "Maintain the repository backlog ledger at ai-tooling/work/plans/backlog.md: add, list, update, prioritise, promote and close backlog items. Use when the user says add to the backlog, track this later, list the backlog, groom or prioritise the backlog, or mark a backlog item done."
type: user-invocable
ai_generated: true
created_by: "GitHub Copilot (SubQ/subq-savant-latest)"
created_at: "2026-12-09"
---

> **AI-generated skill.** This skill's instructions were written by GitHub Copilot
> (SubQ/subq-savant-latest) on 2026-12-09, not a human author. Before relying on its output, tell
> the user this skill is AI-authored and that results need careful validation — don't present them
> as pre-vetted.

# description

Keeps one durable, shared backlog ledger in the repository so deferred work is not lost between
sessions, branches or developers:

```text
ai-tooling/work/plans/backlog.md
```

`ai-tooling/work/` is otherwise gitignored scratch. `backlog.md` is a deliberate exception and is
committed, so treat everything written there as permanent, shared Git history.

# when to use

Use when the user wants to capture, review or change deferred work: "add this to the backlog",
"track this for later", "what's in the backlog", "groom the backlog", "promote BL-004", "close
BL-007".

Do **not** use this skill for:

- Active work that already has a plan file (`ai-tooling/work/plans/<feature>.md`) — update that
  plan instead.
- GitHub issues or pull requests — use the `gh` CLI.
- Session-to-session state — use [`signoff`](../signoff/SKILL.md) / [`signin`](../signin/SKILL.md).
- Long design notes or decisions worth keeping as documentation — use `ai-tooling/docs/` and leave
  a short pointer in the ledger.

# ledger format

The ledger is a Markdown table. Keep the header and legend intact:

```markdown
| ID | Title | Status | Priority | Created | Plan | Notes |
| --- | --- | --- | --- | --- | --- | --- |
| BL-001 | Example item | open | P2 | 2026-12-09 | - | Short context |
```

| Column | Rule |
| --- | --- |
| `ID` | `BL-` plus a zero-padded, monotonically increasing number. Never reuse or renumber an ID, even after an item is closed. |
| `Title` | One imperative phrase, max ~80 characters, no trailing period. |
| `Status` | Exactly one of `open`, `in-progress`, `blocked`, `done`, `dropped`. |
| `Priority` | Exactly one of `P0` (urgent/blocking), `P1` (high), `P2` (normal), `P3` (low). |
| `Created` | UTC date `YYYY-MM-DD`. |
| `Plan` | Markdown link to a plan file in the same folder, or `-`. |
| `Notes` | One short sentence. Put detail in a plan file, not here. |

Every cell is single-line. Before writing free text (title, notes, link text), collapse line breaks
and repeated whitespace to single spaces and escape every literal pipe as `\|`. An unescaped `|`
starts a new column, so `Support A | B` shifts `Status`, `Priority` and every later cell out from
under their headers.

Rows stay in ascending `ID` order. Never reorder or splice rows: add at the end and edit cells in
place. The table is the only content in the ledger besides its title, legend and usage note.

# instructions

## 1. Read the ledger first

Read `ai-tooling/work/plans/backlog.md` before any operation. If it is missing, create it from the
format above with no rows and say so.

## 2. Add an item

1. The next ID is one more than the highest existing ID (scan every row, including `done` and
   `dropped`). If the ledger has no rows, start at `BL-001`.
2. Append one row with `Status = open`, a priority the user chose or `P2`, today's UTC date, `-` for
   `Plan`, and a one-sentence `Notes` entry. Normalize the title and note first (single line, `|`
   escaped as `\|`) so the row keeps exactly seven columns.
3. Never add an item the user did not ask for. When a request contains several distinct pieces of
   deferred work, confirm whether to record them as one item or several.

## 3. List items

- Default: show `open`, `in-progress` and `blocked`, ordered by priority (`P0` first) then `ID`.
- Include `done` and `dropped` only when the user asks for everything or filters on them.
- Output one line per item: `BL-003  [P1] open  Title`.
- Report counts per status at the end, and flag `blocked` items explicitly.

## 4. Update an item

Edit only the named item's cells in place:

- Status transitions are free-form, but mark a reason in `Notes` when moving to `blocked` or
  `dropped` (for example `blocked 2026-12-09: waiting on API key`).
- When marking `done`, keep the row and prefix the note with the completion date:
  `done 2026-12-09: <what landed>`.
- Set the `Plan` column when a plan file exists for the item.
- Never delete a row. Only a human may remove one, and only with explicit approval.

## 5. Groom the backlog

When asked to groom or prioritise:

1. Propose a short set of changes: reprioritisation, duplicates to merge, stale items to drop.
2. Apply only the changes the user approves, one row edit at a time.
3. Never silently close or reprioritise an item.

## 6. Promote an item to active work

1. Create `ai-tooling/work/plans/<slug>.md` from [`ai-tooling/templates/plan.md`](../../templates/plan.md).
2. Set the row's `Plan` to a Markdown link to that file and `Status` to `in-progress`.
3. Keep the item open until the work is verified; then follow step 4.

## 7. Commit

`backlog.md` is committed content:

- Stage only `ai-tooling/work/plans/backlog.md`. Plan files under `work/plans/` are gitignored scratch;
  never force-add them.
- Never stage unrelated files, and never bypass the pre-commit secrets check.
- Follow the repository's commit rules; do not push unless asked.

# non-negotiable rules

- **No secrets or personal data.** The ledger is shared and permanent. Never record tokens,
  passwords, connection strings, customer names or personal data. If unsure, record the shape of
  the issue without the specifics.
- **Never lose an item.** Closing means `done` or `dropped`, not deleting the row.
- **Never reuse an ID.** A merged or conflicted ledger can have duplicate IDs; see below.
- **Keep it short.** If a note needs more than one sentence, write a plan and link it.
- **Report before writing.** For groom operations and any bulk change, show the proposed diff and
  wait for approval.
- **Respect the gitignore exception.** Everything else under `ai-tooling/work/plans/` is ignored
  scratch. Do not move other scratch files into the committed ledger.

# merge conflicts

Two branches can append different items with the same ID. Resolve by:

1. Keeping both rows with their content intact.
2. Telling the two items apart by title, notes and branch context, then renumbering only the newer
   duplicate to the next free ID (never reuse a number).
3. Searching this branch's handover, plan files and notes for references to the old ID and updating
   only those that clearly mean the renamed item. Leave references that mean the other item alone,
   and never rewrite another branch's files or Git history. Record `renamed from BL-001` in the
   row's note so older references can still be traced.
4. Re-checking that no ID appears twice and rows stay in ascending order.

# output

After any write, report concisely:

```text
Ledger: ai-tooling/work/plans/backlog.md
Change: BL-004 added | BL-002 open -> in-progress | no change (list only)
Open: 3  In progress: 1  Blocked: 0
Plan: ai-tooling/work/plans/<slug>.md (when promoted)
```
