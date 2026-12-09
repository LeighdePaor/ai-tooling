# Backlog

Shared, committed backlog ledger. Managed by the [`backlog` skill](../../skills/backlog/SKILL.md) —
add, update or close items through that skill rather than editing by hand.

Everything else under `ai-tooling/work/` is gitignored scratch; this file is a deliberate exception
and is shared with every branch and developer.

- IDs are permanent: `BL-` plus a zero-padded number, never reused or renumbered.
- Status: `open`, `in-progress`, `blocked`, `done`, `dropped`.
- Priority: `P0` urgent/blocking, `P1` high, `P2` normal, `P3` low.
- Keep rows in ascending ID order and never delete a row — close it instead.
- One short note per row; put detail in a plan file and link it from `Plan`.
- No secrets or personal data: this file is committed and shared.

| ID | Title | Status | Priority | Created | Plan | Notes |
| --- | --- | --- | --- | --- | --- | --- |
