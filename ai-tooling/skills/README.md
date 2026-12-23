# Skills

Reusable AI workflows. Each skill is a self-contained directory: a `SKILL.md` (front matter +
instructions) plus any scripts/templates it needs. Only `SKILL.md` is loaded up front — its
front-matter `description` is how an agent decides it's relevant; the rest (and any sibling files)
are read on demand, not pulled into every session.

## Available

- **[`backlog`](backlog/SKILL.md)** — maintains the committed backlog ledger at
  `ai-tooling/work/plans/backlog.md`: add, list, update, prioritise, promote and close items with
  stable `BL-###` IDs, without losing history.
- **[`pr-summary`](pr-summary/SKILL.md)** — writes a PR summary for the current branch in this repo's dash-bullet house
  style, with a request/response sample for endpoint changes.
- **[`ai-roi-audit`](ai-roi-audit/SKILL.md)** — attributes coding and review activity to AI agents, then estimates the
  engineering, review, testing, documentation and defect-prevention value they displaced by the formulas in the skill.
  Reports carry evidence, assumptions, confidence scores and an explicit "what this does not prove" section. Read-only
  collection from git and `gh`, or from a saved evidence file.
- **[`agentic-security-audit`](agentic-security-audit/SKILL.md)** — read-only audit of an agent setup for control-plane,
  identity, capability-composition, MCP pin, HITL, and circuit-breaker gaps. Use when adding a tool, widening permissions,
  changing adapters, or running a periodic security review. Does not fix CVEs, bump pins, or review a single PR.
- **[`grill-me`](grill-me/SKILL.md)** — interviews the user with clarifying questions until reaching a common
  understanding of a request.
- **[`i-have-adhd`](i-have-adhd/SKILL.md)** — shapes every response for a reader with ADHD: lead with the next
  action, number multi-step work, restate state across turns, suppress tangents, give specific time estimates, and
  make wins visible. Stays on for the session until the reader says `stop adhd mode` or `normal mode`.
- **[`gradle-verify`](gradle-verify/SKILL.md)** — runs a Gradle build/test/coverage cycle quietly and reports a terse
  `BUILD:`/`COVERAGE:` sentinel instead of raw build output. Use on any Gradle/JVM project.
- **[`cve-remediation`](cve-remediation/SKILL.md)** — fixes a known-vulnerable dependency: the minimum fixed version,
  direct or transitive pin, verified through the matching `<stack>-verify` skill, and proof from a re-run audit that the CVE is gone.
- **[`skill-creation`](skill-creation/SKILL.md)** — scaffolds a new skill under `ai-tooling/skills/`, stamping it with its
  authoring LLM and a standing warning that fires on every future invocation of that skill.
- **[`skill-install-guard`](skill-install-guard/SKILL.md)** — run before installing, enabling, or trusting any agent skill.
  Structural gate for LeaderboardCoup hard-reject rules, static analysis, and Windows/WSL IOC checks.
- **[`review-feedback-loop`](review-feedback-loop/SKILL.md)** — harvests recurring review findings across human and AI
  review channels, keeps only durable lessons, and promotes repeated patterns into coding or architecture rules.
- **[`supply-chain-currency`](supply-chain-currency/SKILL.md)** — before pinning GitHub Actions or Terraform providers,
  check latest stable releases; SHA-pin Actions; prefer GA over `google-beta`; drive down HIGH/CRITICAL vulns.
- **[`terraform-dr`](terraform-dr/SKILL.md)** — all durable cloud infrastructure must live in Terraform remote state
  for DR; import click-ops leftovers; prefer CI federation for apply.
- **[`signin`](signin/SKILL.md)** — loads durable repository memory (`project-context.md`) and active session memory
  (the current branch's `handover.md`) from `ai-tooling/work/handover/` so an incoming agent understands the project and current session
  state in seconds, while minimising file scanning and token consumption. Read-only.
- **[`acp`](acp/SKILL.md)** — sends ACP/1 as one status line: a wake code (`DONE`, `STAT`, `BLOCKED`,
  `ASK`, `FAIL`, `ERR`, `CANCEL`), a task id, and a sanitised body under a character cap. `STAT` does
  not wake the receiver. The schema is [`acp/SCHEMA.md`](acp/SCHEMA.md). Map to A2A only through
  [`acp/A2A-MAPPING.md`](acp/A2A-MAPPING.md).
- **[`signoff`](signoff/SKILL.md)** — persists AI-to-AI session continuity under `ai-tooling/work/handover/` and stages
  it for commit, so the next developer or agent running [`signin`](signin/SKILL.md) can resume work without scanning
  the repository. Templates: [`handover.md`](../templates/handover.md),
  [`project-context.md`](../templates/project-context.md).

## Build-verification skills (`<stack>-verify`)

A recurring need: run a project's build, tests, and coverage, and report a short, token-cheap
summary instead of pasting raw tool output into agent context. Each build tool gets its own skill,
named `<stack>-verify` (e.g. `gradle-verify`, `maven-verify`, `npm-verify`, `pytest-verify`), so an
agent only loads the one relevant to the project it's actually in.

Each `<stack>-verify` skill owns:

- A documented **contract**: a `BUILD: SUCCESS|FAILED` sentinel (and `COVERAGE: SUCCESS|FAILED`
  where applicable), non-zero exit on failure, one terse line per real failure — never the raw tool
  log.
- Its own `scripts/`, runnable as-is from a project root using that stack's own tooling and result
  formats (JUnit XML, coverage XML, …) — not wired to any one project's module names. Copy the
  script(s) into the target project once (its own `scripts/` or equivalent) and run from there.

Add a new `<stack>-verify` skill only when a real project needs that stack — don't pre-build ones
nothing uses yet.

## First-party vs external skills

Skills in this directory are first-party. Curated third-party skills are vendored
separately under [`../skills-external/`](../skills-external/README.md) so they
cannot collide with these folders or inflate this index. Do not copy an upstream
skill into `ai-tooling/skills/` unless you are adopting it as a first-party skill
under a compatible license.

## Adding a skill

Check here, and each `SKILL.md` description, before building a new workflow (`instructions.md` rule
4). Prefer extending an existing skill over duplicating one.
