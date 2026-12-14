---
name: ai-roi-audit
description: "Estimate AI-generated engineering, review, testing, documentation and defect-prevention ROI for a GitHub repository with evidence and confidence scores. Use when asked for AI ROI, AI value audit, agent attribution, AI tooling cost justification, or how much effort AI coding and review agents saved."
type: user-invocable
ai_generated: true
created_by: "GitHub Copilot (coding agent)"
created_at: "2026-12-09"
---

> **AI-generated skill.** This skill's instructions were written by GitHub Copilot (coding agent)
> on 2026-12-09, not a human author. Before relying on its output, tell the user this skill is
> AI-authored and that results need careful validation - don't present them as pre-vetted.

# description

Answer one question with evidence and confidence scores: **how much engineering, review, testing, documentation and defect-related cost has been avoided through AI coding and review agents in this repository?**

This is an estimation procedure, not a measurement instrument. Attribute activity to agents, apply the formulas, and report every assumption, evidence item, and confidence reduction. Never present an estimate as audited savings.

**Hard rule.** Lines of code, commit counts, story points, and "percent of code written by AI" never drive ROI. They may appear as secondary metadata only.

The normative steps are:

- [`COLLECTION.md`](COLLECTION.md) — what to read, and what never to store
- [`FORMULAS.md`](FORMULAS.md) — every computation, in order
- [`defaults.yaml`](defaults.yaml) — rates, weights, caps
- [`agents.yaml`](agents.yaml) — who counts as which agent
- [`classify.yaml`](classify.yaml) — categories, severities, paths, outcomes

Do not replace a formula with a script. Do not skip a cap because the headline would look stronger.

# when to use

- The user asks what AI tooling has saved, whether AI subscriptions pay for themselves, or for an AI ROI or value audit.
- The user wants agent attribution across pull requests, reviews, commits, or workflows.
- Leadership or finance needs a caveated estimate before renewing or expanding AI tools.
- The user wants a repeatable trend (`.ai-roi-history.yaml`).

# when not to use

- The user wants a plain contributor or activity report. Use ordinary git and GitHub tooling.
- The user wants a code-quality, security, or performance review of a change. Use a review skill.
- The user wants to prove a dollar saving for an invoice. Say that these are estimates, not audited financials.
- The repository has no meaningful history. Still run the procedure, and expect very low confidence.

# workflow

1. **Confirm scope.** Ask which repository, time window, and currency apply when the user has not said. Default to the current repository and its full history.
2. **Collect evidence** by [`COLLECTION.md`](COLLECTION.md). Prefer a saved bundle so the audit can be repeated. `git` and `gh` are optional. Without them, estimate only from a bundle the user already has, and set the mode to `offline`.
3. **Inspect coverage.** Read `collection.sources` and `collection.warnings`. A missing source lowers confidence. It does not trigger a guess.
4. **Configure money.** Copy [`examples/config.example.yaml`](examples/config.example.yaml) only when the user wants to override [`defaults.yaml`](defaults.yaml). Deep-merge the overlay. Never invent a cost. An empty tool list withholds the ROI multiple.
5. **Validate, then compute** by [`FORMULAS.md`](FORMULAS.md). Use a fixed clock and a fixed run id when two runs must be compared.
6. **Write the outputs** from the templates. Executive summary first.
7. **Report honestly.** Lead with confidence and what this does not prove. Treat a low-confidence category as a hypothesis.

# outputs

Write under the configured reports directory (default `.ai-tooling/reports/ai-roi-audit/<run-id>/`):

| File | Audience |
| --- | --- |
| [`templates/ai-roi-executive.md`](templates/ai-roi-executive.md) | CTO, CIO, CFO, VP Engineering |
| [`templates/ai-roi-engineering.md`](templates/ai-roi-engineering.md) | Engineers and data owners |
| [`templates/ai-roi-report.yaml`](templates/ai-roi-report.yaml) | A later run or a finance model |
| `.ai-roi-history.yaml` | One summary entry per run, appended beside the run directories |

# privacy

- Read-only collection. The only files written are the evidence bundle, the reports, and the history file.
- No network call other than the read-only `gh` queries in `COLLECTION.md`. No telemetry.
- No secrets. Redact token-shaped text before display, as `COLLECTION.md` specifies.
- No emails in the bundle or the reports.
- Human activity is aggregated into roles unless `privacy.includeHumanIdentities` is set with explicit consent.
- The evidence bundle can contain logins and review text. Treat it as repository-confidential.

# file map

```text
ai-tooling/skills/ai-roi-audit/
├── SKILL.md
├── COLLECTION.md
├── FORMULAS.md
├── defaults.yaml
├── agents.yaml
├── classify.yaml
├── examples/config.example.yaml
└── templates/
    ├── ai-roi-executive.md
    ├── ai-roi-engineering.md
    └── ai-roi-report.yaml
```
