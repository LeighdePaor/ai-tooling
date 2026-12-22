# AI-Agnostic Repository Tooling

Define our AI tooling — instructions, skills, agents, documentation — **once**, then make it
available to whichever AI development tool a contributor chooses, on whichever OS they use.

Works across Windows, macOS and Linux, on x64 and ARM64, without making any one vendor's directory
structure the source of truth.

> **Reading this to understand the architecture?** Go to
> [`ai-tooling/README.md`](ai-tooling/README.md). That document explains the canonical/adapter
> model, the directory map, and the `core/`/`local/` split — and unlike this file it is vendored
> into consuming repositories, so it is the one that stays with the tooling.
>
> This file covers working **on** this repository: setup, validation, contributing, and installing
> the tooling elsewhere.

New here? [`README-SKILLS.md`](README-SKILLS.md) is a one-page guide to every skill in this
repository.

## Why this exists

AI development tools use different filenames and directories for repository instructions:

| Tool | Repository entry point |
| --- | --- |
| Claude Code | `CLAUDE.md` |
| OpenAI Codex and compatible tools | `AGENTS.md` |
| Gemini CLI | `GEMINI.md` |
| GitHub Copilot | `.github/copilot-instructions.md` |
| Cursor | `.cursor/rules/` |
| Windsurf | `.windsurf/rules/` |

Maintaining the same instructions independently in all of these would produce duplication and
configuration drift. Instead, shared resources live under `ai-tooling/`, and each vendor file is a
small adapter pointing at them.

That gives us one source of truth, less duplicated configuration, support for multiple AI tools,
easier adoption of future ones, and consistent behaviour across development environments.

---

## Repository structure

```text
repo/
├── README.md
│
├── ai-tooling/
│   ├── README.md               # architecture + navigation (vendored to consumers)
│   ├── instructions.md         # canonical instructions AND the index of everything below
│   ├── skill-style-guide.md    # normative rules for authoring a skill
│   │
│   ├── agents/
│   │   ├── README.md           # roster + when-to-use table
│   │   ├── critical-lens.md    # read-only independent reviewer
│   │   └── implementer.md
│   │
│   ├── docs/
│   │   ├── README.md           # documentation index
│   │   └── reference/
│   │       ├── nsg-rules.md
│   │       └── subnet-masks.md
│   │
│   ├── scripts/
│   │   ├── init.json
│   │   ├── check-no-secrets.ps1  # pre-commit secrets check (setup installs the hook)
│   │   ├── hard-safety-rules.ps1 # shared extract/sync helpers for generated adapter blocks
│   │   ├── static-security-scan.ps1
│   │   ├── check-mcp-tools.ps1
│   │   ├── capability-controls.ps1
│   │   ├── setup-ai-tooling.ps1
│   │   ├── validate-ai-tooling.ps1
│   │   ├── sync-external-skills.ps1
│   │   ├── check-ai-tooling-update.ps1
│   │   └── update-ai-tooling.ps1
│   │
│   ├── mcp-servers.json        # pinned MCP servers and tool-definition hashes
│   ├── external-skills.json    # SHA-pinned allowlist of curated third-party skills
│   ├── skills-external/        # vendored third-party skills (never mixed into skills/)
│   │
│   ├── skills/
│   │   ├── README.md           # skill index + the <stack>-verify contract
│   │   ├── backlog/
│   │   ├── cve-remediation/
│   │   ├── gradle-verify/
│   │   ├── grill-me/
│   │   ├── i-have-adhd/
│   │   ├── pr-summary/
│   │   ├── signin/
│   │   ├── signoff/
│   │   ├── skill-creation/
│   │   ├── supply-chain-currency/
│   │   ├── agentic-security-audit/
│   │   └── terraform-dr/
│   │
│   ├── templates/
│   └── work/                   # gitignored, except handover/ and plans/backlog.md
│       ├── handover/           # committed (signin/signoff): project-context.md,
│       │                       #   branches/<branch>/handover.md + archive/
│       ├── plans/              # agreed change plans; backlog.md is committed (backlog skill)
│       ├── reviews/            # review + traceability output
│       └── logs/               # ERRORS.md, agents-build-log-YYYY-MM-DD.md
│
├── AGENTS.md
├── CLAUDE.md
├── GEMINI.md
│
├── .claude/agents/
├── .cursor/rules/ai-tooling.mdc
├── .github/copilot-instructions.md
└── .windsurf/rules/ai-tooling.md
```

This tree reflects what `setup-ai-tooling.ps1` creates and `validate-ai-tooling.ps1` checks today,
driven from `ai-tooling/scripts/init.json`. Directories such as `.github/agents/`,
`.github/instructions/` and `.github/prompts/` are documented native locations for their tools but
are not currently scaffolded; add them to `init.json` if and when the repository needs them.

### Everything must be indexed

Three index files make the tooling navigable without a filesystem sweep:

- `ai-tooling/instructions.md` — the top-level index; names every skill, agent and document.
- `ai-tooling/skills/README.md` and `ai-tooling/agents/README.md` — per-area detail.
- `ai-tooling/docs/README.md` — the documentation index.

`validate-ai-tooling.ps1` cross-checks these against the filesystem in both directions. Adding a
skill, agent or document without indexing it fails validation, as does renaming one without
updating the links. Index in the same change as the addition.

### `scripts/`

Cross-platform automation. The project standard is **PowerShell 7+ (`pwsh`)** so the same scripts
run on Windows, macOS and Linux.

`init.json` is the single source of truth for the directories that `setup-ai-tooling.ps1` creates
and `validate-ai-tooling.ps1` checks. Update it rather than hardcoding directory lists in either
script. Only add a directory if something actually needs it to exist — avoid scaffolding
directories "for later".

`check-ai-tooling-update.ps1` and `update-ai-tooling.ps1` are used by **consuming** repositories to
install and refresh a pinned release of this repository's `ai-tooling/` content. They are not used
within this repository itself.

Scripts must not assume Windows-only or Unix-only paths, a particular CPU architecture, that the
current working directory is the repository root, or administrator/root privileges.

---

## Getting started

This section is for working **on this repository**. To **use** this tooling in a different project,
see [Consuming this repository from another project](#consuming-this-repository-from-another-project).

## Prerequisites

- a Git repository;
- PowerShell 7 or later (`pwsh`);
- whichever supported AI development tool you want to use — you do not need all of them.

## Set up the repository

From anywhere inside the repository:

```powershell
pwsh ./ai-tooling/scripts/setup-ai-tooling.ps1
```

The script discovers the Git repository root by walking upward until it finds `.git`, because it
normally lives at `ai-tooling/scripts/` and must create files relative to the repository root, not
to itself. You can also be explicit:

```powershell
pwsh ./ai-tooling/scripts/setup-ai-tooling.ps1 -Root /path/to/repository
```

Setup is idempotent. Existing files are not silently overwritten.

## Validate the setup

```powershell
pwsh ./ai-tooling/scripts/validate-ai-tooling.ps1
```

The validator checks that the expected structure and adapter files are present and reference the
canonical tooling, that the indexes match the filesystem, that no machine-specific absolute
paths have crept in, and that generated hard-safety-rules blocks in non-`@`-expanding adapters
match `ai-tooling/instructions.md` byte-for-byte after LF normalization.

```text
0 = validation passed
1 = validation failed
```

Suitable for both local development and CI. Warnings do not currently fail validation.

---

## Consuming this repository from another project

Treat this repository as a **versioned dependency** — not something to copy by hand or track
against `main`.

## Why not just copy files, or track `main`?

Copying drifts the moment either side changes. Tracking `main` is worse: an AI agent's operating
instructions could change mid-task, differently in every consuming repository, with no reviewable
diff and no way to roll back.

Instead, every consuming repository installs a specific **release**, recorded in a manifest; keeps
that vendored content separate from anything it adds itself; and updates only when someone
deliberately runs the updater, producing an ordinary reviewable Git diff.

## What gets installed

```text
your-repo/
├── ai-tooling/
│   ├── core/              # vendored from a pinned release — do not edit
│   │   ├── agents/
│   │   ├── docs/
│   │   ├── skills/
│   │   ├── templates/
│   │   ├── instructions.md
│   │   ├── skill-style-guide.md
│   │   └── README.md
│   │
│   ├── local/             # yours — never touched by an update
│   │   └── instructions.md
│   │
│   ├── scripts/
│   │   ├── check-ai-tooling-update.ps1
│   │   ├── hard-safety-rules.ps1
│   │   └── update-ai-tooling.ps1
│   │
│   └── version.json       # which release/commit is installed
│
├── AGENTS.md
├── CLAUDE.md
├── GEMINI.md
├── .github/copilot-instructions.md
├── .cursor/rules/ai-tooling.mdc
└── .windsurf/rules/ai-tooling.md
```

Every adapter reads `ai-tooling/core/instructions.md` first, then `ai-tooling/local/instructions.md`.
Local instructions supplement the core ones; they never replace them. **Never edit anything under
`ai-tooling/core/`** — an update wipes and re-vendors it entirely. Repository-specific rules,
additional skills and overrides go under `ai-tooling/local/`.

The full consumer-side guide ships with the install, at `ai-tooling/core/README.md`.

## First-time install

You need the [GitHub CLI](https://cli.github.com/) (`gh`), authenticated against this repository
(`gh auth login`).

Run this from your repository root, in `pwsh`:

```powershell
& ([scriptblock]::Create((gh api repos/LeighdePaor/ai-tooling/contents/ai-tooling/scripts/update-ai-tooling.ps1 -H "Accept: application/vnd.github.raw" | Out-String))) -Source LeighdePaor/ai-tooling
```

Replace `LeighdePaor/ai-tooling` with the source repository that publishes this tooling.

This runs the installer straight from memory instead of saving it as a `.ps1` file first. That
matters on Windows: a script *file* downloaded via a browser or `Invoke-WebRequest` is tagged as
coming from the internet, and under the common `RemoteSigned` execution policy, Windows refuses to
run an unsigned file with that tag — this pattern never writes a file, so that check never applies.
(Prefer this over the shorter `irm url | iex` idiom: invoking via `&` runs it in its own scope, so the
script's `Set-StrictMode`/`$ErrorActionPreference` settings don't leak into your interactive session
afterward.)

For a private source repository, the bootstrap command fetches the script via `gh api` (which uses
your authenticated `gh` session) instead of an anonymous request against
`raw.githubusercontent.com`, which cannot access private repositories.

This installs the latest release into `ai-tooling/core/`, scaffolds `ai-tooling/local/`, creates the
root adapter files if they don't already exist, and writes `ai-tooling/version.json`. It also copies
`update-ai-tooling.ps1` and `check-ai-tooling-update.ps1` into `ai-tooling/scripts/`, so every later
run uses your repository's own copy (a local file, not something downloaded — this problem only
applies to the one-time bootstrap) rather than re-downloading the installer.

To install a specific release instead of the latest, bootstrap with the one-liner above first, then
immediately re-run using the copy it just installed:

```powershell
pwsh ./ai-tooling/scripts/update-ai-tooling.ps1 -Version v1.2.0 -Source LeighdePaor/ai-tooling
```

Nothing is committed automatically. Review `git status` / `git diff` and commit the result yourself.

### Troubleshooting: "is not digitally signed. You cannot run this script"

You bypassed the one-liner above and downloaded `update-ai-tooling.ps1` to a file before running it
(or used an older copy of these instructions). Either switch to the one-liner, or unblock the file
you already downloaded before running it locally:

```powershell
Unblock-File ./update-ai-tooling.ps1
pwsh ./update-ai-tooling.ps1 -Source LeighdePaor/ai-tooling
```

If that still fails, your organization's execution policy is enforced centrally (Group Policy) rather
than just defaulted, and even `Unblock-File` won't help — use the `irm | iex` one-liner instead, which
isn't subject to script-file signing checks at all.

### Troubleshooting: "The GitHub CLI is not authenticated" right after `gh auth login`

The script runs `gh auth status` and fails on any non-zero exit code across configured hosts.
Check with `gh auth status`; if a host reports an invalid token, refresh or remove that host's
authentication:

```powershell
gh auth logout -h HOSTNAME   # or: gh auth login -h HOSTNAME
gh auth status; $LASTEXITCODE            # should print 0
```

## Checking for updates

```powershell
pwsh ./ai-tooling/scripts/check-ai-tooling-update.ps1
```

Read-only — it compares `ai-tooling/version.json` against the latest GitHub Release and prints the
current vs latest version, the release notes or compare URL, and the exact command to run if an
update is available. If no GitHub Release exists, it falls back to the newest tag, then to the
default branch commit. It never modifies your repository and never runs the updater.

Agents run this check on session open and ask before pulling. Pass `-Source LeighdePaor/ai-tooling`
to override the source recorded in `version.json`. Add `-FailIfUpdateAvailable` to use it as a CI
gate that flags (without blocking the default exit code) when tooling has drifted behind. `-Force`
bypasses the 24-hour local cache. Set `AI_TOOLING_SKIP_UPDATE_CHECK=1` or pass `-Skip` to opt out.
The check uses a short network timeout and exits cleanly when offline, so session start is never
blocked.

## Updating

Review what changed upstream, then:

```powershell
pwsh ./ai-tooling/scripts/update-ai-tooling.ps1 -Version v1.3.0 -Source LeighdePaor/ai-tooling
```

This re-vendors `ai-tooling/core/` entirely, updates `ai-tooling/version.json`, refreshes the
generated hard-safety-rules block in adapters that do not reliably expand `@` imports, and leaves
`ai-tooling/local/` otherwise untouched. Review the resulting diff like any other dependency bump
before committing it.

## Caveats

- `update-ai-tooling.ps1` requires the `gh` CLI, authenticated against the source repository supplied with `-Source`.
- `check-ai-tooling-update.ps1` uses the GitHub HTTPS API from `pwsh` and does not require `gh`. An optional `GH_TOKEN` or `GITHUB_TOKEN` is sent when present.
- The updater still expects a published GitHub Release (or a tag passed with `-Version`). The update check can fall back to tags or the default branch when no Release exists yet.

## Known issues and workarounds

### Pre-existing adapter MCP servers (`WARN` on first-time install, fail-closed on subsequent updates)

`pwsh ./ai-tooling/scripts/check-mcp-tools.ps1 -Verify` is an MCP supply-chain security gate. It catches silent server additions in adapter MCP config, unpinned servers, and tool-definition rug-pulls / hash drift.

**First-time install.** When you run `update-ai-tooling.ps1` or `setup-ai-tooling.ps1` for the first time into a repository that already has an editor/adapter MCP config (`.cursor/mcp.json`, `.mcp.json`, `.vscode/mcp.json`, `.claude/settings.json`, or `.claude/settings.local.json`) referencing servers (for example `terraform`), the installer finishes full scaffolding and emits a `WARN` naming the undeclared server(s) and adapter config path(s). It does not abort.

**Subsequent updates.** Once `ai-tooling/mcp-servers.json` already exists, `-Verify` fails closed and aborts the update if any adapter MCP config still references an undeclared server, or if a pinned server's tool hash has drifted.

**Workaround / resolution.** Declare each legitimate server in `ai-tooling/mcp-servers.json` with its reviewed pin and tool definitions (`-Update` recomputes `toolsHash` from those records; it does not contact MCP servers or copy servers out of adapter config). Then, in Windows PowerShell:

```powershell
pwsh ./ai-tooling/scripts/check-mcp-tools.ps1 -Update
```

Review the diff in `ai-tooling/mcp-servers.json`, then confirm:

```powershell
pwsh ./ai-tooling/scripts/check-mcp-tools.ps1 -Verify
```

Or remove the unused server entry from the adapter MCP config file named in the warning or error.

---

## Contributing

The most important rule:

> **Make shared changes in the canonical `ai-tooling/` structure rather than duplicating them
> across vendor-specific configuration.**

The second most important rule:

> **Anything you add must be reachable from `ai-tooling/instructions.md` without a search.**

Before submitting a change, consider whether it is shared knowledge or genuinely specific to one AI
tool.

## Adding repository instructions

For instructions that apply regardless of the AI tool, update `ai-tooling/instructions.md`. Do not
copy the same instruction into `AGENTS.md`, `CLAUDE.md`, `GEMINI.md`,
`.github/copilot-instructions.md`, `.cursor/rules/` or `.windsurf/rules/` — those remain thin
adapters. The only generated exception is the hard-safety-rules block: edit it only between the
canonical markers in `ai-tooling/instructions.md`, then rerun `setup-ai-tooling.ps1` so the
non-`@`-expanding adapters stay in sync.

## Adding documentation

Choose by purpose: `ai-tooling/docs/operations/` for operational procedures,
`ai-tooling/docs/reference/` for technical or contextual reference material. Follow
[`ai-tooling/docs/README.md`](ai-tooling/docs/README.md) — lowercase kebab-case filename, `name`
and `description` frontmatter, and a row added to both that index and `instructions.md`.

Prefer linking to an existing document over duplicating its contents.

## Adding a skill

Follow [`ai-tooling/skill-style-guide.md`](ai-tooling/skill-style-guide.md) — the normative
reference for skill frontmatter, body structure, and the provenance/warning fields required on
AI-authored skills. The `skill-creation` skill applies it automatically when scaffolding.

Create a descriptive, lowercase, hyphen-separated directory under `ai-tooling/skills/` with a
`SKILL.md` entry point, for example `ai-tooling/skills/database-migration/SKILL.md`. Supporting
resources live alongside it when specific to that workflow.

Skills should be focused on a repeatable task, self-contained enough to be reusable, vendor-neutral
where practical, explicit about safety and operational constraints, and concise enough that an AI
tool can quickly determine what to do. Avoid creating a skill for something better expressed as
general documentation.

Then add it to `ai-tooling/skills/README.md` and `ai-tooling/instructions.md`.

## Adding, pinning, verifying, and upgrading an external skill

First-party skills live in `ai-tooling/skills/`. Curated third-party skills live in
`ai-tooling/skills-external/<source-alias>/<skill-id>/` and are declared in
[`ai-tooling/external-skills.json`](ai-tooling/external-skills.json). Do not copy
upstream catalogs into `ai-tooling/skills/`, and do not track an upstream `main`
branch.

The allowlist is pinned to a release tag **and** a 40-character commit SHA. The
sync script uses only PowerShell 7+ and `git`, copies plain files (no symlinks),
and refuses CC-BY-SA, unspecified licenses, `risk: offensive`, and unreviewed
executable scripts.

```powershell
# Fetch allowlisted skills at the pinned SHA and refresh notices
pwsh ./ai-tooling/scripts/sync-external-skills.ps1

# Recompute local SHA-256 digests without fetching
pwsh ./ai-tooling/scripts/sync-external-skills.ps1 -Verify

# Read-only check for a newer upstream tag
pwsh ./ai-tooling/scripts/sync-external-skills.ps1 -CheckUpdates

# Move the pin after reviewing allowlisted skill diffs
pwsh ./ai-tooling/scripts/sync-external-skills.ps1 -UpdatePin vX.Y.Z
```

To add a skill: review it at the pinned commit, add an allowlist entry
(`id`, `license`, `risk`, `allowScripts`, `reviewedBy`, `reviewedAt`), run the
sync script, index the vendored `SKILL.md` in `ai-tooling/instructions.md` and
`ai-tooling/skills-external/README.md`, then run
`pwsh ./ai-tooling/scripts/validate-ai-tooling.ps1`. The sync script never
commits. If upstream renamed or removed a skill, it fails and leaves the
currently committed copy untouched.

`ai-tooling/skills-external/` carries per-skill third-party licenses. Attribution
is generated into `ai-tooling/skills-external/THIRD_PARTY_NOTICES.md`. This
repository remains MIT-licensed for first-party content.

## MCP tool-definition pins

MCP servers used with this tooling are declared in
[`ai-tooling/mcp-servers.json`](ai-tooling/mcp-servers.json). Each server records
a SHA-256 `toolsHash` over canonicalized tool names, descriptions, and input
schemas.

```powershell
# Fail on hash drift, unpinned servers, or undeclared adapter references
pwsh ./ai-tooling/scripts/check-mcp-tools.ps1 -Verify

# Recompute hashes from the tool records already stored in the manifest
pwsh ./ai-tooling/scripts/check-mcp-tools.ps1 -Update
```

`-Update` does not contact MCP servers. Record the reviewed tool definitions in
the manifest first, then refresh the hashes.

A first-time install that finds undeclared adapter MCP servers warns instead of
aborting; later updates fail closed. See
[Known issues and workarounds](#known-issues-and-workarounds).

## Agentic security attribution

Conceptual background for the agentic-security controls is the OWASP GenAI
Security Project, "Securing Agentic Applications V2"
(https://genai.owasp.org/resource/securing-agentic-applications-v2/). No text
from that work is reproduced. First-party rules, scripts, and skills are
original and MIT-licensed. See [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).

The curated upstream catalog is
[`sickn33/agentic-awesome-skills`](https://github.com/sickn33/agentic-awesome-skills),
created and maintained by [@sickn33](https://github.com/sickn33). Upstream
tooling is MIT-licensed; original catalog prose is CC BY 4.0. Individual
vendored skills keep their own authors, `source_repo`, and licenses, which are
recorded in `THIRD_PARTY_NOTICES.md` when those skills are synced.

## Adding an agent

Place the canonical definition under `ai-tooling/agents/`, for example
`ai-tooling/agents/security-reviewer.md`. If a vendor requires a different format or location,
create the smallest practical adapter rather than maintaining two independent definitions.

Then add it to `ai-tooling/agents/README.md` and `ai-tooling/instructions.md`.

## Adding support for another AI tool

1. Identify the tool's **documented native repository instruction mechanism**.
2. Prefer the native mechanism rather than inventing a convention.
3. **If the tool supports importing or transcluding another file, use that** — a prose pointer only
   works if the agent chooses to follow it. Add the adapter to the import contract check in
   `validate-ai-tooling.ps1`. If the tool has no import mechanism, say so in the adapter itself so
   the weaker guarantee is visible.
4. Keep the adapter as small as practical.
5. Do not duplicate the contents of `ai-tooling/instructions.md`.
6. Add any required directories to `ai-tooling/scripts/init.json` so both scripts pick them up, and
   update `setup-ai-tooling.ps1` to create any required adapter files.
7. Update `validate-ai-tooling.ps1` to validate the integration.
8. Update this README to document the newly supported tool.

Do not assume that concepts such as agents, skills, rules or prompts have identical semantics
across vendors. The common layer stays vendor-neutral; the adapter handles the differences.

## Cross-platform requirements

Changes must continue to work on Windows, macOS and Linux, on x64 and ARM64.

For PowerShell scripts:

- require PowerShell 7+ where appropriate;
- use `Join-Path` or .NET path APIs;
- avoid manually constructing paths with `\` or `/`;
- use repository-relative paths in generated documentation;
- do not assume the current working directory is the repository root;
- avoid platform-specific shell commands where PowerShell or .NET provides an equivalent;
- avoid requiring administrator/root privileges;
- use UTF-8 for generated text files.

The tooling deliberately does **not depend on filesystem symlinks**. Repositories may use symlinks
for unrelated purposes; they are simply not part of this architecture.

## Changing the setup or validation scripts

`setup-ai-tooling.ps1` and `validate-ai-tooling.ps1` describe two sides of the same contract. Both
read their directory list from `ai-tooling/scripts/init.json`, so changing that file keeps them in
sync automatically. Required files, adapter content checks, index checks and skill-specific
validation still live in each script and must be kept in sync manually.

When modifying either script, test at minimum:

```powershell
pwsh ./ai-tooling/scripts/setup-ai-tooling.ps1
pwsh ./ai-tooling/scripts/validate-ai-tooling.ps1
```

Run setup more than once to verify it remains idempotent, and run both from a directory below the
repository root to confirm Git-root discovery still works.

---

## AI review pipeline

`.github/workflows/` orchestrates AI review deterministically. Non-production branches run
Greptile then CodeRabbit; production branches (`prod` by default) run Gemini then Copilot. Each
reviewer blocks on critical, high or unclassified findings, and a remediation loop lets a coding
agent fix them (at most 3 attempts). When every reviewer passes, the existing
[`review-feedback-loop`](ai-tooling/skills/review-feedback-loop/SKILL.md) skill harvests durable
lessons before the PR is labelled `ready-for-merge`. If the harvesting agent fails, the run is
recorded with a warning and the lessons PR is skipped - finalization can still mark the PR ready,
so review the feedback-loop artifacts when a run reports a failure.

```mermaid
flowchart LR
    A[PR] --> B{Base branch}
    B -- Non-production --> C[Greptile] --> D[Remediation] --> E[CodeRabbit] --> F[Remediation]
    B -- Production --> G[Gemini] --> H[Remediation] --> I[Copilot] --> J[Remediation]
    F --> K[review-feedback-loop]
    J --> K
    K --> L[approved:ai + ready-for-merge]
    L --> M[Human merge]
```

A maintainer can waive remaining findings with `override:review`; it is only honoured after
permission validation and is recorded in the audit log. Full details, labels and required secrets:
[`ai-tooling/docs/review/ai-review-pipeline.md`](ai-tooling/docs/review/ai-review-pipeline.md).

---

## Pull request checklist

- Shared instructions are under `ai-tooling/`, not duplicated between vendors.
- **New skills, agents and documents are indexed in `ai-tooling/instructions.md` and their area README.**
- **Vendor adapters import the canonical instructions rather than describing them in prose.**
- **Hard safety rules are edited only in `ai-tooling/instructions.md`; generated adapter copies match that block.**
- **Renamed or moved files have had every referring link updated.**
- New documents carry `name` and `description` frontmatter.
- New paths are repository-relative.
- PowerShell remains compatible with PowerShell 7+.
- Changes do not introduce unnecessary OS-specific assumptions.
- Vendor-specific behaviour uses documented native conventions.
- New skills and agents have clear names and purposes.
- Setup remains idempotent.
- Validation reflects any structural changes.
- `setup-ai-tooling.ps1` completes successfully.
- `validate-ai-tooling.ps1` passes.
- Documentation has been updated where behaviour changed.

---

## Supported AI tools

| Tool | Integration | Canonical instructions reach it by |
| --- | --- | --- |
| Claude Code | `CLAUDE.md` and `.claude/` | `@` import, expanded at load time |
| OpenAI Codex / AGENTS-compatible tools | `AGENTS.md` | Pointer plus auto-inlined hard safety rules (`@` is not reliably expanded) |
| Gemini CLI | `GEMINI.md` | `@./` import, expanded at load time |
| GitHub Copilot | `.github/copilot-instructions.md` and `.github/` | `@` reference on CLI; auto-inlined hard safety rules because other Copilot surfaces do not reliably expand `@` |
| Cursor | `.cursor/rules/` and compatible `AGENTS.md` usage | `alwaysApply` rule, pointer, and auto-inlined hard safety rules |
| Windsurf | `.windsurf/rules/` | Directive plus auto-inlined hard safety rules — no import mechanism |

`CLAUDE.md` and `GEMINI.md` keep their load-time `@` imports and do not carry a generated copy of
the hard safety rules. `AGENTS.md`, `.github/copilot-instructions.md`, `.cursor/rules/ai-tooling.mdc`
and `.windsurf/rules/ai-tooling.md` keep their pointer to `ai-tooling/instructions.md` and also
carry a generated block synced by `setup-ai-tooling.ps1` / `update-ai-tooling.ps1`.
`validate-ai-tooling.ps1` fails if that generated block is missing, malformed, or drifted from the
canonical markers in `ai-tooling/instructions.md`.

Support means the repository provides an appropriate integration point. It does not imply that
every vendor-specific feature has been abstracted into the common layer.

---

## Summary

```text
                  ┌─────────────────────────┐
                  │       AI Tooling        │
                  │                         │
                  │  ai-tooling/            │
                  │  ├── instructions.md    │  ← index: names everything below
                  │  ├── agents/            │
                  │  ├── skills/            │
                  │  ├── docs/              │
                  │  ├── scripts/           │
                  │  └── templates/         │
                  └────────────┬────────────┘
                               │
                     Canonical source
                               │
          ┌──────────┬─────────┼─────────┬──────────┐
          │          │         │         │          │
          ▼          ▼         ▼         ▼          ▼
       Claude      Codex     Gemini    Copilot    Others
      CLAUDE.md   AGENTS.md  GEMINI.md  .github/   adapters
```

**Define shared AI knowledge once. Index it so it can be found. Expose it through native adapters.
Keep the repository portable, understandable, and independent of any single AI vendor.**

## License

This repository is MIT-licensed. See [`LICENSE`](LICENSE).

Skills vendored under `ai-tooling/skills-external/` keep their own upstream
licenses. Those licenses are recorded in
[`ai-tooling/skills-external/THIRD_PARTY_NOTICES.md`](ai-tooling/skills-external/THIRD_PARTY_NOTICES.md).

Credit for the curated upstream catalog goes to
[@sickn33](https://github.com/sickn33), creator and maintainer of
[`sickn33/agentic-awesome-skills`](https://github.com/sickn33/agentic-awesome-skills).
That catalog's original code and tooling are MIT-licensed; its original written
content is CC BY 4.0. When a skill is synced, its individual author,
`source_repo`, and license are recorded in `THIRD_PARTY_NOTICES.md`.

Credit for the `gradle-verify` and `grill-me` skills goes to
[@squirer](https://github.com/squirer), originator/contributor of those skills.
See [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).
