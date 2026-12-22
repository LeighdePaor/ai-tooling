# AI Tooling

Shared, vendor-neutral AI tooling: one set of instructions, skills, agents and documentation,
exposed to whichever AI development tool a contributor chooses.

**Start at [`instructions.md`](instructions.md)** — it indexes every skill, agent and document by
name. You should not need to list directories to find out what exists.

## The model

AI tools each look for repository instructions in a different place. Rather than maintaining the
same content in six files, everything canonical lives here and each vendor file is a thin adapter
pointing at it:

```text
CLAUDE.md ── AGENTS.md ── GEMINI.md ── .github/copilot-instructions.md
    .cursor/rules/ai-tooling.mdc ── .windsurf/rules/ai-tooling.md
                              │
                              ▼
                      ai-tooling/instructions.md
```

Two consequences worth internalising:

- **Shared knowledge goes here, not in a vendor file.** A rule written into `CLAUDE.md` is invisible
  to everyone using Cursor or Copilot.
- **Adapters hold integration, not policy.** They carry the smallest amount of wiring needed to
  reach `instructions.md`. The only generated exception is a machine-synced copy of the hard
  safety rules in adapters that cannot rely on load-time `@` expansion.

### Import, don't mention

An adapter that *mentions* the canonical file in prose is a suggestion — the agent reads it only if
it decides to. An adapter that *imports* it is a guarantee. Claude Code's documentation is explicit
on both halves of this: a prose pointer means "Claude sees it only if it decides to open the file",
and a path written inside backticks is deliberately **not** imported.

So every adapter whose tool supports transclusion uses a real import, on its own line:

```text
@ai-tooling/instructions.md
```

| Adapter | Mechanism | Guaranteed in context? |
| --- | --- | --- |
| `CLAUDE.md` | `@` import, expanded by Claude Code at load time | Yes — full instructions, including hard safety rules |
| `GEMINI.md` | `@./` import, expanded by Gemini CLI at load time | Yes — full instructions, including hard safety rules |
| `AGENTS.md` | `@` import for Claude Code and Copilot CLI; plain text elsewhere | Full file only for those two; hard safety rules are auto-inlined |
| `.github/copilot-instructions.md` | `@` reference on Copilot CLI; other Copilot surfaces do not reliably expand `@` | CLI yes; hard safety rules are auto-inlined for the rest |
| `.cursor/rules/ai-tooling.mdc` | `alwaysApply` rule + `@` reference | Rule yes; `@` is resolved by Cursor's tools, not inlined; hard safety rules are auto-inlined |
| `.windsurf/rules/ai-tooling.md` | Directive only — Windsurf has no import mechanism | Hard safety rules are auto-inlined |

`CLAUDE.md` and `GEMINI.md` stay load-time `@` importers. Every other adapter above keeps its
pointer to `instructions.md` and also carries a generated hard-safety-rules block copied from the
marked section of that file. `setup-ai-tooling.ps1` and `update-ai-tooling.ps1` rewrite that
generated block; `validate-ai-tooling.ps1` compares it to the canonical block byte-for-byte after
LF normalization and fails on missing, malformed, or drifted copies.

`validate-ai-tooling.ps1` also enforces the import on every adapter that supports one, so an
adapter cannot quietly decay back into a prose pointer. Windsurf is exempt from the import check
by necessity, not by choice.

This is also why `instructions.md` must stay small: an import is *not* progressive disclosure. The
imported file loads in full, every session. Keeping it a thin index — and leaving skills, agents and
documents to be opened on demand — is what makes the guarantee affordable.

## Layout

| Path | Holds |
| --- | --- |
| [`instructions.md`](instructions.md) | Canonical shared instructions, and the index of everything below. |
| [`skills/`](skills/README.md) | First-party reusable workflows, one directory each, entry point `SKILL.md`. |
| [`skills-external/`](skills-external/README.md) | Curated third-party skills, SHA-pinned via [`external-skills.json`](external-skills.json). Isolated from `skills/`. |
| [`external-skills.json`](external-skills.json) | Allowlist, license/risk policy, upstream tag, and 40-character commit pin. |
| [`mcp-servers.json`](mcp-servers.json) | Pinned MCP servers and SHA-256 hashes of canonicalized tool names, descriptions, and input schemas. |
| [`agents/`](agents/README.md) | Canonical agent definitions. Vendor agent files adapt to these. |
| [`docs/`](docs/README.md) | `reference/` for stable technical knowledge, `operations/` for runbooks. |
| [`templates/`](templates/) | Reusable output shapes — plan, PR summary, deploy rollback. |
| `scripts/` | Setup, validation and update automation. PowerShell 7+ (`pwsh`). |
| `work/` | Per-run working artifacts. Gitignored, except `work/handover/` and the backlog ledger `work/plans/backlog.md` — never a permanent documentation store. |
| [`skill-style-guide.md`](skill-style-guide.md) | Normative rules for authoring a skill. |

Anything in `work/` that turns out to be worth keeping should be moved into `docs/`, `skills/`, or
another canonical location.

## If this was vendored into your repository

You installed a **pinned release** of this tooling, which lives under `ai-tooling/core/`. Your
layout is:

```text
ai-tooling/
├── core/            # vendored from a pinned release — DO NOT EDIT
├── local/
│   └── instructions.md    # yours; never touched by an update
├── scripts/
│   ├── check-ai-tooling-update.ps1
│   └── update-ai-tooling.ps1
└── version.json     # which release is installed
```

Every adapter reads `core/instructions.md` first, then `local/instructions.md`. Local instructions
**supplement** the core ones; they never replace them.

Before writing code, including the first commit of a pull request and every later fix round,
read `.ai/ai-prompt-summary.md` when it exists, then `.ai/coding-standards.md` and
`.ai/architecture-rules.md` as needed. Do not treat `ai-tooling/core/docs/review/` as the
consuming repository's harvested standards. Include a `Review lessons applied:` line in the
pull request body. Keep `.ai/ai-prompt-summary.md` at or under 100 lines and 6 KiB.

Run `pwsh ./ai-tooling/scripts/check-repo-contracts.ps1` to catch broken Markdown links,
`args.map(String)` in JavaScript or TypeScript tests, `git check-ignore` without `--no-index`,
and an oversized prompt summary.

**Never edit anything under `core/`.** An update deletes and re-vendors that directory wholesale, so
your changes disappear with no warning and no diff. Repository-specific rules, extra skills and
overrides go in `local/`.

Check for and apply updates:

```powershell
pwsh ./ai-tooling/scripts/check-ai-tooling-update.ps1   # read-only; prints the command to run
pwsh ./ai-tooling/scripts/update-ai-tooling.ps1 -Version v1.3.0
```

On session open, agents run the check and ask whether to pull the latest release. They never run
the updater without an explicit yes. The check compares `version.json` to the latest GitHub
Release, falls back to tags or the default branch when no Release exists, caches the result for
24 hours, and exits cleanly when offline. Opt out with `AI_TOOLING_SKIP_UPDATE_CHECK=1` or `-Skip`.
Bypass the cache with `-Force`.

An update is an ordinary reviewable Git diff. Nothing is committed for you — review it like any
other dependency bump. The updater needs the `gh` CLI, authenticated. The update check uses the
GitHub HTTPS API from `pwsh` and does not require `gh`.

To change something shared rather than local, submit a change to the tooling source repository and
update your pin — that is the whole point of pinning rather than copying.

## Design principles

1. **One source of truth** — shared AI knowledge lives under `ai-tooling/`.
2. **Native adapters** — use each tool's documented mechanism; don't invent conventions.
3. **Thin adapters** — vendor files carry integration. The only generated duplication is the
   hard-safety-rules block in adapters that do not reliably expand `@` at load time.
4. **Vendor neutral** — no contributor is forced onto a particular AI provider.
5. **OS and architecture neutral** — Windows, macOS, Linux; x64 and ARM64. No symlink dependency.
6. **Repository-relative paths** — never machine-specific ones.
7. **Indexed, not searched** — anything added must be findable from `instructions.md` without a
   filesystem sweep. `validate-ai-tooling.ps1` enforces this.
8. **Human readable** — browsable and reviewable without running an AI tool.

## Agentic security controls

MCP servers are inventoried in [`mcp-servers.json`](mcp-servers.json) and checked
with `pwsh ./ai-tooling/scripts/check-mcp-tools.ps1 -Verify`. Shared static
scanning lives in `scripts/static-security-scan.ps1`, including skill
YAML/JSON metadata and `SKILL.md` markdown. The generated
[`docs/reference/asset-access-matrix.md`](docs/reference/asset-access-matrix.md)
lists declared capability flags. The read-only
[`agentic-security-audit`](skills/agentic-security-audit/SKILL.md) skill reviews
the whole setup.

Conceptual background: OWASP GenAI Security Project, "Securing Agentic
Applications V2" (https://genai.owasp.org/resource/securing-agentic-applications-v2/).
No text from that work is reproduced here. See [`../THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md).
