---
name: signin
description: "Load persistent repository context and session handover at the start of a session while minimising file scanning and token usage. Use when starting a session, resuming prior AI work, signing in, or orienting on project state."
type: user-invocable
---

# description

Loads durable repository memory (`project-context.md`) and the current branch's session memory (`branches/<branch>/handover.md`) from `ai-tooling/work/handover/` so an incoming agent understands the project and current session state in seconds while minimising file scanning and token consumption. Layout is defined by [`signoff`](../signoff/SKILL.md):

```text
ai-tooling/work/handover/
├── project-context.md              # shared across branches
└── branches/<branch>/handover.md   # one active handover per branch (+ archive/)
```

# when to use

Use at the start of a session, when the user answers **Y** to the session-start question in [`instructions.md`](../../instructions.md), when asked to `signin` / sign in, when switching to another branch mid-session, or when resuming work left by a previous agent or developer.

Do **not** use this skill to write or archive handover files — use [`signoff`](../signoff/SKILL.md) for that. Do **not** modify repository files during `signin`; `signin` is strictly read-only. Do **not** run `git fetch`, `git pull`, or `git checkout` — recommend them instead. Do **not** run `update-ai-tooling.ps1` during `signin` unless the user has explicitly answered **Y** to the update prompt.

# context priority order

Follow this exact lookup hierarchy. Advance to a lower tier **only** when the higher tiers lack information needed for the current task:

1. `ai-tooling/work/handover/project-context.md` — durable repository memory (architecture, stack, build/test/deploy, conventions, constraints).
2. `ai-tooling/work/handover/branches/<branch>/handover.md` — this branch's session state (work completed, findings, decisions, pending tasks, exact resumption point, blockers).
3. The **default branch's** handover, only when the current branch has none (see step 4) — read as inherited background, not as this branch's task.
4. Targeted file inspection — open only the specific files named in the handover or directly required by the user's prompt.
5. Repository discovery — run narrow searches only when tiers 1–4 leave a genuine gap. Never run broad recursive directory listings (`ls -R`, `Get-ChildItem -Recurse` across the whole repo) to orient.

Never read other branches' folders or `archive/` files unless the user explicitly asks about another branch or an earlier session, or the active handover points to one. Do not list `branches/` to discover them.

# instructions

1. Run the read-only update check unless `AI_TOOLING_SKIP_UPDATE_CHECK` is `1` or `true`:
   `pwsh ./ai-tooling/scripts/check-ai-tooling-update.ps1`
   - This is the approved session-open GitHub API call. It never pulls and never modifies files.
   - If it reports `UPDATE_CHECK: UPDATE_AVAILABLE`, show current vs latest, the notes/compare URL, and ask: `A newer ai-tooling release is available. Pull the latest release with update-ai-tooling.ps1? (Y/N)`.
   - Run `update-ai-tooling.ps1` only after an explicit **Y**. Never auto-pull.
   - If the check is skipped, unavailable, or this is not a vendored install, continue `signin` and do not ask again.
2. Resolve the branch folder with local reads:
   - `git branch --show-current` → `<branch>`, mapped to a path exactly as `signoff` rule 2 does (nested on `/`; Windows-invalid characters and spaces → `-`; detached HEAD → `_detached/<short-sha>`).
   - `DIR=ai-tooling/work/handover/branches/<branch>`.
3. Read `ai-tooling/work/handover/project-context.md` (expected shape: [`ai-tooling/templates/project-context.md`](../../templates/project-context.md)).
4. Read `$DIR/handover.md` (expected shape: [`ai-tooling/templates/handover.md`](../../templates/handover.md)).
   - **If missing (new branch, or never signed off here):** find the default branch with `git symbolic-ref --short refs/remotes/origin/HEAD` (strip `origin/`; fall back to `main`). If `ai-tooling/work/handover/branches/<default>/handover.md` exists and `<default>` ≠ `<branch>`, read it as inherited context and report `CURRENT TASK: None on this branch (inherited context from <default>)`. Do not adopt its pending tasks as this branch's work.
5. Detect drift since the handover was written (skip if no branch handover):
   - If the handover's `Metadata` `Branch` differs from the live branch (folder copied, or branch renamed), report it in `STATUS:`.
   - `git log --oneline <Commit>..HEAD -- . ':(exclude)ai-tooling/work/handover'` — commits since the handover, **excluding** handover-only commits (the commit that saved the handover is always newer than its recorded `Commit`). If `<Commit>` is unknown locally, say so.
   - `git status -sb` — report uncommitted changes and ahead/behind against the last-fetched upstream. If behind, note in `NEXT ACTION:` that a newer handover may exist on the remote and recommend `git pull` (do not run it).
6. Treat `project-context.md` and the branch handover as authoritative startup context. Do not re-scan the repository to re-derive facts already recorded there.
7. **Cold-start fallback:** If `ai-tooling/work/handover/` or `project-context.md` does not exist and there is no branch or default-branch handover:
   - Do not fail and do not perform a full-repo scan.
   - Read only `ai-tooling/instructions.md` and the repository-root `README.md` (if not already in context) plus `git branch --show-current` / `git status -sb`.
   - Note which handover file(s) are missing in `STATUS:` and state in `NEXT ACTION:` that running `signoff` at session end will initialize them.
8. Emit the startup summary using the exact format below and await instructions (or proceed directly if the user paired `signin` with a task). If an update is available and the user has not answered yet, put that question in `NEXT ACTION:` and wait.

# output

Emit this exact 7-field block (keep each field concise, factual, and 1–3 lines):

```text
PROJECT: <one-line project name and purpose from project-context.md>
STATUS: <current implementation/environment state, plus drift since handover: branch mismatch, non-handover commits since, dirty tree, behind upstream>
ACTIVE BRANCH: <current git branch and handover source: branches/<branch>/handover.md | inherited from <default> | none>
LAST COMPLETED: <most recent completed milestone or change from the handover>
CURRENT TASK: <in-progress work item from this branch's handover, "None on this branch (inherited context from <default>)", or "None (awaiting task)">
NEXT ACTION: <exact recommended resumption point from the handover>
RISKS/BLOCKERS: <active blockers, approval gates, or risks from the handover, or "None">
```
