---
name: signoff
description: "Write a persistent AI-to-AI session handover and update durable repository memory at the end of a session. Use when ending a session, signing off, wrapping up work, or handing off context to the next agent."
type: user-invocable
---

# description

Persists AI-to-AI session continuity under `ai-tooling/work/handover/` so the next agent running [`signin`](../signin/SKILL.md) can resume work immediately without scanning the repository. Handovers are committed and pushed, and are kept **per branch** so parallel branches never touch the same file and merge without conflicts:

```text
ai-tooling/work/handover/
├── project-context.md                      # shared, durable repository memory (all branches)
└── branches/
    └── <branch>/                           # one folder per Git branch, e.g. branches/feature/login/
        ├── handover.md                     # active session state for that branch
        └── archive/
            └── handover-YYYYMMDD-HHMMSS-<sha>.md   # read-only prior snapshots
```

# when to use

Use at the end of a session, before context compaction or agent handoff, or whenever the user asks to `signoff` / sign off / signout / sign out / write a handover.

Do **not** use this skill to draft pull-request descriptions (use [`pr-summary`](../pr-summary/SKILL.md)) or feature plans (use `ai-tooling/templates/plan.md` under `ai-tooling/work/plans/`).

# non-negotiable rules

## 1. Durable repository memory (`project-context.md`)

`project-context.md` is shared by every branch and evolves slowly. **Never rewrite `project-context.md` from scratch on routine sessions.**

Apply the **durable-knowledge test** to every candidate fact:

> `"Will this still be useful six months from now?"`

- If **YES** → record it in `project-context.md` (surgical edit to the relevant section only).
- If **NO** → record it in the branch `handover.md`.
- Facts true only on this branch (an unmerged design, a renamed module not yet on the default branch) are **not** durable yet — record them in the branch `handover.md`.

| Belongs in `project-context.md` (Durable) | Belongs in branch `handover.md` (Session-only) |
| --- | --- |
| Authentication uses Azure AD. | Worked on login page. |
| Terraform lives in `infra/terraform`. | Need to test API tomorrow. |
| Integration tests require Docker. | Investigated bug #123. |
| Feature flags live in `src/config/features`. | Waiting for review. |

### What qualifies as durable

Record a fact in `project-context.md` only if it is one of these and cannot be worked out by reading the code:

- **A decision, with why it was made** — not just what was decided.
- **A gotcha that cost real time** to figure out.
- **A convention** the team settled on that is not obvious from the code.
- **A correction** — something a doc or an earlier entry got wrong.

Apply a second test alongside the six-month test: `"If the next session did not know this, would it repeat the mistake or re-derive the decision?"` If not, skip it. A quiet session that only carried out an already-understood plan leaves `project-context.md` unchanged.

Write each fact so that someone with no session context can act on it: what is true, why it matters, and what to do because of it.

**Corrections replace.** When a new fact corrects an existing bullet, replace that bullet rather than adding a contradicting one. This is the only case where an existing line is reworded.

## 2. Branch folder (`<branch>`)

- `<branch>` is `git branch --show-current`, used as a nested path (`feature/login` → `branches/feature/login/`). Git forbids a branch and a sub-branch of the same name, so folder paths cannot collide.
- Replace any character that is invalid in a file path on Windows (`<`, `>`, `:`, `"`, `|`, `?`, `*`, `\`, spaces) with `-`.
- **Detached HEAD:** use `_detached/<short-sha>` and say so in the output.
- Write only to the **current** branch's folder. Never edit another branch's folder.
- **Never sign off on the default branch.** The default branch is protected and only advances through pull requests, so a handover committed there cannot be pushed. Its folder changes only when a PR merges. See step 1 for what to do instead.

## 3. Handover archive lifecycle

- **Only one active `handover.md` per branch folder.**
- Before writing a new `handover.md`, **copy** (never rename) the existing one to `archive/handover-YYYYMMDD-HHMMSS-<sha>.md`, using a **UTC** timestamp and the `Commit` recorded inside the old handover. Copying keeps Git history as "modify + add" rather than a rename, which merges cleanly.
- Never overwrite an existing archive file; if the name exists, append `-2`, `-3`, … until it is unique.
- **Archived handovers are strictly read-only.** Never edit, truncate, or delete them. Folders of merged or deleted branches are history — leave them; pruning is a human decision.

## 4. Safety & portability

`ai-tooling/work/handover/` is **committed and pushed** (it is one of the two parts of `ai-tooling/work/` that are not gitignored; the other is the backlog ledger `ai-tooling/work/plans/backlog.md`), so everything written there is shared with every developer who can read the repository and stays in Git history.

- Never write secrets, tokens, API keys, passwords, connection strings, or private credentials into `project-context.md` or `handover.md`.
- Never write personal data (names, email addresses, customer or patient data) or anything that must not live in Git history. Identify the agent by tool/model, not by person.
- If unsure whether something is sensitive, do not write it — record the shape of the issue without the specifics.
- If the pre-commit secrets check (`ai-tooling/scripts/check-no-secrets.ps1`) refuses a handover commit, rewrite the content so it no longer needs the flagged value. Never bypass the hook (`--no-verify`) and never add an allowlist marker to handover files.
- Use repository-relative forward-slash paths (e.g. `src/index.js`, `infra/terraform/prod/main.tf`) — never host-specific absolute paths.

# instructions

## 1. Resolve the branch folder and gather Git metadata

Run local Git reads only (no `fetch`/`pull` — network calls need approval):

```bash
git branch --show-current        # empty on detached HEAD
git rev-parse --short HEAD       # recorded as Commit
git status -sb                   # shows ahead/behind vs the last-fetched upstream
```

- **Default-branch check (before writing anything):** find the default branch with `git symbolic-ref --short refs/remotes/origin/HEAD` (strip `origin/`). If that fails, use `main` if `refs/remotes/origin/main` or `refs/heads/main` exists, otherwise `master`. If the current branch **is** the default branch:
  1. Stop and propose a new branch named `<model>-<version>-<rand8>`:
     - `<model>-<version>`: the ID of the model you are running as, lowercased, with any character outside `a-z`, `0-9`, `.` and `-` replaced by `-` (for example `claude-opus-5-5`). If you do not know your model ID, use `ai-agent`.
     - `<rand8>`: 8 random lowercase hex characters.
       - **Windows (PowerShell 7):** `[guid]::NewGuid().ToString('N').Substring(0, 8)`
       - **macOS / Linux:** `head -c 4 /dev/urandom | od -An -tx1 | tr -d ' \n'`
     - If `git show-ref --verify --quiet refs/heads/<name>` succeeds (the name is taken), generate a new `<rand8>`.
  2. Show the user the proposed name and the command `git switch -c <name>`. It moves uncommitted changes onto the new branch, and it starts from the current commit, so any local commits not yet on `origin/<default>` come along too.
  3. Create the branch only if the user agrees or gives a different name, then continue signoff on the new branch. Do not push it unless asked.
  4. If the user declines, do not write a handover. Continue on the default branch only if the user explicitly says to, and warn that the handover commit cannot be pushed directly.
- Derive `<branch>` per rule 2 and set `DIR=ai-tooling/work/handover/branches/<branch>`.
- If `git status -sb` shows the branch is **behind** its upstream, stop and recommend `git pull` first (do not run it) — another developer may have signed off on this branch, and writing now would cause a merge conflict on `handover.md`. Continue only if the user says to.
- Create `$DIR/archive/` if missing:
  - **Windows (PowerShell 7):** `New-Item -ItemType Directory -Path "$DIR/archive" -Force | Out-Null`
  - **macOS / Linux:** `mkdir -p "$DIR/archive"`

## 2. Evaluate and update `project-context.md`

Template: [`ai-tooling/templates/project-context.md`](../../templates/project-context.md).

1. Check whether `ai-tooling/work/handover/project-context.md` exists:
   - **If missing (first-ever signoff):** Create it using all 14 headings from the template, populated strictly with verified durable facts discovered so far. Mark unknown sections `TBD (not yet verified)` rather than guessing or launching a broad repo scan.
   - **If present:** Read it and check whether genuinely new 6-month-durable repository knowledge was discovered this session.
2. If **no** new durable knowledge was discovered, **leave `project-context.md` completely unchanged**.
3. If **yes**, edit **only** the affected section(s) in place, preserving all existing verified content and keeping the 14 canonical headings intact:
   `Project Summary`, `Repository Structure`, `Technology Stack`, `Architecture Overview`, `Major Components`, `Build Process`, `Test Process`, `Deployment Process`, `Coding Conventions`, `External Dependencies`, `Important Locations`, `Architectural Constraints`, `Frequently Used Commands`, `Agent Notes`.
4. Add facts as new bullets rather than rewording existing lines — small, additive edits merge cleanly when several branches update `project-context.md`. The one exception is a correction, which replaces the bullet it corrects (rule 1).
5. If `project-context.md` now needs consolidating (see below), say so in the output report. Do not consolidate during signoff.

## 3. Archive the branch's existing `handover.md` (if present)

Copy `$DIR/handover.md` to a unique archive name, then verify the copy before continuing. `<sha>` is the `Commit` from the old handover's `Metadata` (use `unknown` if absent).

- **Windows (PowerShell 7):**
  ```powershell
  $src = "$DIR/handover.md"
  if (Test-Path -LiteralPath $src) {
    $ts = (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmss')
    $stem = "$DIR/archive/handover-$ts-$sha"
    $dest = "$stem.md"; $n = 2
    while (Test-Path -LiteralPath $dest) { $dest = "$stem-$n.md"; $n++ }
    Copy-Item -LiteralPath $src -Destination $dest
    if ((Get-FileHash -LiteralPath $src).Hash -ne (Get-FileHash -LiteralPath $dest).Hash) { throw "Archive copy failed: $dest" }
  }
  ```
- **macOS / Linux:**
  ```bash
  src="$DIR/handover.md"
  if [ -f "$src" ]; then
    stem="$DIR/archive/handover-$(date -u +%Y%m%d-%H%M%S)-$sha"
    dest="$stem.md"; n=2
    while [ -e "$dest" ]; do dest="$stem-$n.md"; n=$((n+1)); done
    cp "$src" "$dest" && cmp -s "$src" "$dest" || { echo "Archive copy failed: $dest" >&2; exit 1; }
  fi
  ```

If the archive step fails, **stop** — do not overwrite `handover.md`.

## 4. Write the new `handover.md`

Overwrite `$DIR/handover.md` following every section in [`ai-tooling/templates/handover.md`](../../templates/handover.md):

- `Metadata` (`Date` in UTC, `Repository`, `Branch` (the real branch name), `Commit` (from step 1), `Agent`)
- `Project Summary` (1–2 sentences)
- `Work Completed This Session`
- `Files Created` (repository-relative paths, or `None`)
- `Files Modified` (repository-relative paths, or `None`)
- `Files Investigated` (key files inspected so the next agent does not re-scan)
- `Important Findings`
- `Decisions Made`
- `Current State`
- `Pending Tasks` (ordered by priority)
- `Recommended Resumption Point` (exact file, command, or approval gate where the next agent starts)
- `Useful Commands`
- `Validation Performed` (exact commands run and pass/fail/skipped reason)
- `Risks / Blockers`
- `Session Summary`

Keep entries dense and concrete — write exact relative file paths, symbol names, command lines, and pass/fail statuses rather than vague narrative.

`Commit` is `HEAD` at signoff time, so the commit that later contains this handover is newer than it; `signin` excludes handover-only commits when measuring drift.

## 5. Stage handover files for commit

Stage only the shared context and this branch's folder:

```bash
git add ai-tooling/work/handover/project-context.md "ai-tooling/work/handover/branches/<branch>/"
```

- If the user asked to commit and/or push as part of signing off, include the staged handover files in that commit and push.
- Otherwise do **not** commit or push — report the files as staged. Committing and pushing remain the user's decision.
- If `git add` reports the path is ignored, do not force-add it. Report that `.gitignore` excludes the handover folder and that rerunning `ai-tooling/scripts/setup-ai-tooling.ps1` fixes it.

## Resolving handover merge conflicts

Conflicts are only possible when two sessions sign off on the **same** branch without pulling, or when two branches edit the same line of `project-context.md`:

- `branches/<branch>/handover.md`: keep the newer handover (later `Date`) as `handover.md`, and save the other side as a new archive file per rule 3.
- `project-context.md`: keep both sides' facts; remove only exact duplicates.

## Consolidating `project-context.md`

Consolidation is needed when any section passes about 40 bullets, or when the file contradicts itself. It is a rewrite, so it is **never** part of a routine signoff:

1. Propose it to the user and wait for approval.
2. Merge duplicate bullets, remove entries superseded by a later correction, and check that every path, command and file named still exists. Keep the 14 canonical headings.
3. Commit it on its own, separately from any handover, so the change is easy to review and to revert.

# output

Report concisely in chat:

1. `Branch folder`: `ai-tooling/work/handover/branches/<branch>/` (note if detached HEAD, or `created <branch> from <default>` if step 1 switched branches)
2. `project-context.md`: `created` | `updated (<sections>)` | `unchanged` — append `; consolidation recommended (<reason>)` when it applies
3. `Archived prior handover`: `.../archive/handover-YYYYMMDD-HHMMSS-<sha>.md` | `none (first handover on this branch)`
4. `Active handover`: `ai-tooling/work/handover/branches/<branch>/handover.md`
5. `Git`: `staged` | `committed <sha>` | `committed and pushed <sha>` | `not staged (<reason>)`
6. One-line `Recommended Resumption Point` recorded for the next session.
