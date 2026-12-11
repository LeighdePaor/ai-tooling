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

Answer one question with evidence and confidence scores: **how much engineering, review,
testing, documentation and defect-related cost has been avoided through AI coding and review
agents in this repository?**

This is an estimation skill, not a measurement instrument. It attributes activity to agents,
models the effort those agents plausibly displaced, and reports every assumption, evidence item
and confidence reduction. It never presents an estimate as audited savings.

**Hard rule - these never drive ROI:** lines of code, commit counts, story points, or "percent of
code written by AI". They may appear as secondary metadata only.

# when to use

- The user asks what AI tooling has saved, whether AI subscriptions pay for themselves, or for an
  AI ROI / value audit.
- The user wants agent attribution across pull requests, reviews, commits or workflows.
- Leadership or finance needs a credible, caveated estimate before renewing or expanding AI tools.
- The user wants a repeatable trend of AI value over time (`.ai-roi-history.json`).

# when not to use

- The user wants a plain contributor or activity report - use normal git/GitHub tooling.
- The user wants code-quality, security or performance review of a change - use a review skill.
- The user wants to prove a specific dollar saving for an invoice - this skill produces estimates,
  not audited financials; say so.
- The repository has no meaningful history: still run it, but expect very low confidence.

# prerequisites

- Node.js 18+ (Node 22+ recommended). No npm dependencies.
- Optional: `git` for local history and `gh` (authenticated) for GitHub data.
- Without `gh` or network access, run in `--git-only` mode or from a cached evidence export.

# quick start

From the root of the repository you are auditing. The skill lives at
`ai-tooling/skills/ai-roi-audit` in this repository and at
`ai-tooling/core/skills/ai-roi-audit` in a repository that vendors it through
`update-ai-tooling.ps1` - set `SKILL_DIR` to the path that exists.

```bash
# 0. Resolve the skill directory once; every command below uses it.
SKILL_DIR=ai-tooling/skills/ai-roi-audit

# 1. Collect evidence (read-only). Writes a bundle for repeatable audits.
node "$SKILL_DIR/scripts/collect.mjs" \
  --repo owner/name --out .ai-tooling/evidence/ai-roi-audit/evidence.json

# 2. Optional: copy and edit the example configuration.
cp "$SKILL_DIR/examples/config.example.json" ai-roi-audit.config.json

# 3. Audit offline from the cached export. The configuration is discovered from
#    ai-roi-audit.config.json when Step 2 created it, and defaults otherwise.
node "$SKILL_DIR/scripts/audit.mjs" \
  --offline .ai-tooling/evidence/ai-roi-audit/evidence.json

# 4. Preview without writing anything.
node "$SKILL_DIR/scripts/audit.mjs" \
  --offline .ai-tooling/evidence/ai-roi-audit/evidence.json --dry-run

# 5. Collect and audit in one step.
node "$SKILL_DIR/scripts/audit.mjs" --online --repo owner/name
```

Run the skill's own tests with:

```bash
node --test "$SKILL_DIR"/scripts/test/*.test.mjs
```

# workflow

1. **Confirm scope.** Ask which repository, time window and currency apply. Default to the
   current repository and its full history.
2. **Collect evidence.** Run `collect.mjs` (or `audit.mjs --online`). Prefer a saved evidence
   bundle so the audit is reproducible and reviewable.
3. **Inspect coverage.** Read the `collection.sources` and `collection.warnings` in the bundle.
   Missing sources must lower confidence, not trigger guesses.
4. **Configure money inputs.** Set hourly rates, role mix and AI tool costs in the configuration.
   Never invent a cost: an unset cost leaves the ROI multiple withheld.
5. **Run the audit.** Use `--now` and `--run-id` for reproducible output when comparing runs.
6. **Read the outputs.** Executive summary first, then the engineering report for evidence,
   formulas, assumptions and confidence reductions.
7. **Report honestly.** Lead with confidence and "what this does not prove", not the biggest
   number. Treat any low-confidence category as a hypothesis.

# configuration

- Schema: [`config.schema.json`](config.schema.json)
- Example: [`examples/config.example.json`](examples/config.example.json)

Defaults are conservative and live in `scripts/lib/config.mjs`. A configuration file is optional:
without one, default rates and no tool costs apply. Key knobs:

| Section | Controls |
| --- | --- |
| `rates`, `roleMix` | Blended hourly rate; set `rates.blended_hourly_rate` to override. |
| `aiToolCosts` | Monthly or annual list prices per tool; annual prices scale with the evidence window; no FX conversion. |
| `effortModel` | Expected manual hours and the AI leverage cap. |
| `reviewModel` | Hours and credit per review finding. |
| `testingModel`, `documentationModel` | Hours per AI-authored file type. |
| `defectModel` | Severity values, category defect probabilities. |
| `deliveryModel` | Minimum samples and calibration for lead-time comparison. |
| `confidence` | Factor weights and explicit caps. |
| `privacy.includeHumanIdentities` | Off by default; reports aggregate humans into roles. |

Validate a configuration by running the audit; invalid values exit with code 2 and a list of
errors.

# data sources

| Source | What is read | Fallback |
| --- | --- | --- |
| GitHub REST/GraphQL via `gh api` | Repository metadata, languages, releases, contributors, discussions, review-thread resolution | Skip the source and record a warning |
| `gh pr list` | Pull requests with files, reviews, comments and commits | Retry with a lean field set |
| `gh issue list` | Issues, labels and bodies (defect links) | Skip |
| `gh run list` | GitHub Actions runs (DORA-style delivery signals) | Skip |
| Local `git` | Commit history, tags, branches, remote, author names | `--git-only` mode |
| Workspace files | `CODEOWNERS` for owner hints; a bounded, read-only file walk for package/project/service counts, documentation and test-suite size (no file contents) | Skip |

Commands issued by the collector are fixed and read-only: `git log`, `git rev-list`, `git tag`,
`git branch`, `git remote`, `git rev-parse`, `gh api` (GET/GraphQL queries), `gh pr list`,
`gh issue list`, `gh run list`. The collector never runs a mutating `gh` or `git` command.

# attribution heuristics

Attribute an identity to an agent only from evidence; a single signal never proves AI
involvement.

| Signal | Example |
| --- | --- |
| Bot account | GitHub bot account type or bot-suffixed login. |
| Login / display name | Registry patterns for Grok Build/Code, Cursor Agent/Composer/Background, SubQ Savant, GitHub Copilot, Claude Code / Claude Code Action, OpenHands, OpenClaw, Cline, Aider, Codex, Gemini Code Assist. |
| Commit markers | `Co-authored-by:`, `Made-with: Cursor`, `Generated with [Claude Code]`, `aider:`. |
| PR / workflow metadata | Agent name in the PR body or workflow name. |
| Review text | Gemini Review, Greptile, Copilot Review, CodeRabbit, SonarCloud, SonarQube, Claude Review, OpenAI reviewers. |

Rules:

1. **Role-scoped.** Match coding agents only against authored activity and review agents only
   against review activity, so a bot used for both is not double counted.
2. **Probabilistic OR.** Combine independent evidence as `1 - product(1 - weight)`, capped at
   95%. Two weak signals do not become certainty.
3. **Humans stay human.** A normal account with no AI markers is a human. An AI-like name on a
   non-bot account is labelled *suspected* with low confidence, never assigned to a vendor.
4. **Unknown is a result.** Unexplained automation becomes `unknown`/`custom` and is listed for
   review rather than forced into a known agent.
5. **Human roles are inferred, not asserted.** Reviewers come from reviews; maintainers from
   merged PRs or approvals above a threshold; owners from CODEOWNERS and heavy maintainers;
   release approvers from releases and release PRs; manual QA from QA language in reviews.

# ROI model

All hour-based values use the blended hourly rate. Every estimate records its formula, inputs,
assumptions and confidence.

| Model | Estimate | Conservative controls |
| --- | --- | --- |
| Engineering effort | `expectedManualHours(PR) x creditedLeverage x blendedRate`, plus unlinked AI commits at `hoursPerCommit x confidence x calibration` | Expected hours use files changed, modules, review cycles and comment volume - no LOC. Leverage is capped (`maxAiLeverage`, default 35%) then calibrated (`0.8`). Commit credit is capped by `maxCommitsCounted`. |
| Review effort | `sum(effortPerFinding(category) x severityMultiplier x outcomeCredit x attributionConfidence)` | Accepted = 1, unresolved = `0.25`, rejected = 0. Findings per PR per agent are capped. |
| Testing effort | AI-authored test/mock/fixture files x hours per file x coding confidence | File-level evidence only; coverage claims are not made without coverage data. |
| Documentation effort | AI-authored doc files by type x hours per type x coding confidence | README, changelog, architecture, onboarding, API and other are weighted separately. |
| Defect prevention | `severityValue x defectProbability(category) x outcomeCredit x attributionConfidence` | Probabilities are configured priors, not observed incident rates. Only AI-attributed findings enter AI ROI. |
| Delivery acceleration | `medianLeadTimeReduction x AI PRs after adoption x calibration x adoptionConfidence x blendedRate` | Requires the configured minimum samples on both sides of the adoption date; otherwise not estimated. |

**ROI:**

```text
totalValue   = engineering + review + testing + documentation + defect + delivery
netBenefit   = totalValue - aiToolCost
roiMultiple  = totalValue / aiToolCost          (only when aiToolCost > 0)
roiPercentage = (netBenefit / aiToolCost) * 100 (only when aiToolCost > 0)
```

When tool costs are not configured, report gross value and **withhold** the multiple (and net benefit) rather than
assuming a cost. DORA-style signals (lead time, deployment frequency, change failure rate, MTTR) are reported where
data exists and compared before/after adoption only when both sides have data.

Keep the evidence bundle next to the report: the report records its SHA-256, and the bundle is what makes an
estimate auditable and reproducible.

# confidence scoring

Every estimate carries a 0-100 confidence. The overall score is a weighted mean of five factors,
then explicitly capped:

| Factor | Weight | High score means |
| --- | --- | --- |
| Data completeness | 0.30 | PRs, reviews, comments, commits, files, issues, workflows, releases, discussions, contributors present |
| Attribution certainty | 0.30 | Strong agent-match confidence across most PRs |
| Repository maturity | 0.15 | Age, PR volume, active months, contributors, releases |
| Sample size | 0.15 | Many PRs, findings and AI-attributed PRs |
| Historical coverage | 0.10 | Months of history plus pre-AI and post-AI periods |

Caps fire when a source is missing: no PR data (20), no reviews (45), no files (55), no
attribution (25), git-only (50), limited offline export (60), small sample (55). Every cap and
every factor below 60% is explained in the reports. Bands: high >= 75, medium >= 50, low >= 25,
otherwise very low.

When data is missing, **lower the confidence - never invent the saving.**

# outputs

Written to `.ai-tooling/reports/ai-roi-audit/<run-id>/` (leading dot, timestamped run id):

| File | Audience | Contents |
| --- | --- | --- |
| `ai-roi-executive.md` | CTO, CIO, CFO, VP Engineering | Headline value, cost, ROI, confidence, review effectiveness, oversight, DORA, what it does not prove |
| `ai-roi-engineering.md` | Engineers, data owners | Sources, attribution, findings, each model with formula and inputs, cost, confidence factors and caps, assumptions, limitations, reproducibility |
| `ai-roi-report.json` | Machines, finance models | Complete result: estimates, per-PR contributions, findings, confidence, assumptions |
| `.ai-roi-history.json` | Trend tracking | One summary entry per run, appended at `.ai-tooling/reports/ai-roi-audit/` |

Templates live in [`templates/`](templates/).

# privacy and safety

- **Read-only.** Scripts never modify source, history or GitHub state. Only report files are
  written, under the configured reports directory.
- **No exfiltration.** No network call other than the read-only `gh` queries the user runs; no
  telemetry; no third-party upload.
- **No secrets.** Never read, print or store tokens. Error text is redacted for token-shaped
  strings before display.
- **No emails.** Author emails may be used in memory for attribution but are never serialised into
  the evidence bundle or reports.
- **Human privacy.** Human activity is aggregated into roles by default. Set
  `privacy.includeHumanIdentities` only with explicit consent.
- **Local evidence.** The evidence bundle can contain logins and review text. Treat it as
  repository-confidential; do not paste it into external tools.

# limitations

What this audit does **not** prove:

- Causation. AI-assisted PRs may differ in scope, seniority, urgency or team; no control group is
  constructed.
- Code quality, maintainability, developer experience, learning or retention.
- That every AI agent was found. Agents that leave no trace, or that share a human account, are
  missed or under-attributed.
- That configured defect values match real incident or remediation costs.
- That list-price tool costs match invoices, or that one currency applies across all tools.
- That unresolved review findings were worthless or valuable - they get partial credit only.
- That pull request reopen events were measured. They are not collected; review-cycle counts are a proxy.
- That the workspace metadata (package, project, service, documentation or test-suite counts) measures quality. It is
  inventory only and never drives ROI.

Prefer conservative estimates. If the evidence is thin, say so and report a low confidence.

# file map

```text
ai-tooling/skills/ai-roi-audit/
├── SKILL.md
├── config.schema.json                 # JSON Schema for the configuration
├── examples/
│   ├── config.example.json            # Synthetic configuration
│   └── evidence-export.example.json   # Synthetic evidence bundle (no real people or data)
├── templates/
│   ├── ai-roi-executive.md
│   ├── ai-roi-engineering.md
│   └── ai-roi-report.json
└── scripts/
    ├── collect.mjs                    # Read-only git/gh collection -> evidence bundle
    ├── audit.mjs                      # CLI: evidence -> ROI reports
    ├── lib/
    │   ├── agents.mjs                 # Agent registry, attribution, human roles
    │   ├── classify.mjs               # Finding category/severity/outcome, file types
    │   ├── confidence.mjs             # Confidence factors, caps, per-estimate scores
    │   ├── config.mjs                 # Defaults, validation, rates, tool costs
    │   ├── render.mjs                 # Executive/engineering/JSON rendering
    │   ├── roi.mjs                    # Value models and ROI assembly
    │   └── util.mjs                   # Statistics, hashing, redaction, formatting
    └── test/
        ├── agents.test.mjs
        ├── classify.test.mjs
        ├── collect.test.mjs
        ├── confidence.test.mjs
        ├── config.test.mjs
        ├── render.test.mjs
        └── roi.test.mjs
```
