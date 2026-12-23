# Skills at a Glance

This repository ships a set of reusable AI workflows ("skills") under
[`ai-tooling/skills/`](ai-tooling/skills/). Each skill is a folder with a `SKILL.md` that an agent
loads when the task matches. This page is a map, not the manual: one entry per skill, grouped by
what you would reach for it for. Follow a link for the full instructions.

## Session continuity

- **[`signin`](ai-tooling/skills/signin/SKILL.md)** — loads durable repository memory and the
  current branch's handover at the start of a session. Use it to resume prior work or orient on a
  project without scanning the whole repository; it is read-only.
- **[`signoff`](ai-tooling/skills/signoff/SKILL.md)** — writes the per-branch handover and updates
  durable repository memory at the end of a session, staging both for commit. Use it when wrapping
  up so the next agent or developer can pick up where you left off.

## Planning and backlog

- **[`backlog`](ai-tooling/skills/backlog/SKILL.md)** — maintains the committed backlog ledger at
  `ai-tooling/work/plans/backlog.md`: add, list, update, prioritise, promote and close deferred
  items. Use it to capture work for later without losing it between sessions or branches.
- **[`grill-me`](ai-tooling/skills/grill-me/SKILL.md)** — interviews you with clarifying questions
  until you and the agent share a common understanding of the request, context and approach. Use it
  when a request is ambiguous and worth shaping before planning. Originator/contributor:
  [@squirer](https://github.com/squirer).

## Output style

- **[`i-have-adhd`](ai-tooling/skills/i-have-adhd/SKILL.md)** — shapes replies for a reader with
  ADHD: lead with the next action, number multi-step work, restate state across turns, suppress
  tangents, give specific time estimates, and make wins visible. Use it when you invoke
  `/i-have-adhd` or ask for ADHD-friendly output. It stays on until you say `stop adhd mode` or
  `normal mode`. Adapted from [Ayoub Ghriss (`@ayghri`)](https://github.com/ayghri/i-have-adhd)
  at commit `658a9d0ff51e087300d864d8fa3569426337f997` (MIT).

## Review and quality

- **[`review-feedback-loop`](ai-tooling/skills/review-feedback-loop/SKILL.md)** — harvests
  recurring review feedback from PR reviews, CI, static analysis and AI reviewers and promotes
  only durable lessons into coding or architecture rules. Use it when the same findings keep
  coming back.
- **[`pr-summary`](ai-tooling/skills/pr-summary/SKILL.md)** — drafts a PR description for the
  current branch in this repository's terse dash-bullet style, adding request/response samples for
  endpoint changes. Use it when opening a PR or asking for PR notes.
- **[`gradle-verify`](ai-tooling/skills/gradle-verify/SKILL.md)** — runs a Gradle build, tests and
  optional coverage quietly and reports a terse `BUILD:`/`COVERAGE:` sentinel plus one line per
  real failure. Use it after a change in a Gradle/JVM project instead of burning context on raw
  build logs. Originator/contributor: [@squirer](https://github.com/squirer).

## Dependencies and security

- **[`cve-remediation`](ai-tooling/skills/cve-remediation/SKILL.md)** — fixes a dependency with a
  published CVE by pinning the minimum fixed version, verifying the build and proving the finding
  is gone. Use it when an audit, scanner or advisory reports a vulnerable dependency.
- **[`supply-chain-currency`](ai-tooling/skills/supply-chain-currency/SKILL.md)** — keeps GitHub
  Actions SHA-pinned and Terraform providers on current stable releases, and drives down known
  HIGH/CRITICAL vulnerabilities. Use it when editing workflows, Terraform versions or locks,
  container base images or dependency pins.
- **[`agentic-security-audit`](ai-tooling/skills/agentic-security-audit/SKILL.md)** — read-only
  audit of an agent setup for control-plane, identity, capability-composition, MCP pin, HITL, and
  circuit-breaker gaps. Use it when adding a tool, widening permissions, changing adapters, or
  running a periodic security review.
- **[`skill-install-guard`](ai-tooling/skills/skill-install-guard/SKILL.md)** — run before
  installing, enabling, or trusting any agent skill. Structural gate for LeaderboardCoup
  hard-reject rules, static analysis, and Windows/WSL IOC checks.

## Platform and infrastructure

- **[`terraform-dr`](ai-tooling/skills/terraform-dr/SKILL.md)** — requires every durable cloud
  resource to be declared in Terraform and recorded in remote state so infrastructure stays
  rebuildable for disaster recovery. Use it when creating, changing or importing cloud resources,
  DNS, IAM, buckets or console-made leftovers.

## Reporting

- **[`ai-roi-audit`](ai-tooling/skills/ai-roi-audit/SKILL.md)** — estimates the engineering,
  review, testing, documentation and defect-prevention value AI coding and review agents have
  produced for a GitHub repository, with evidence and confidence scores. Use it when justifying AI
  tooling cost or auditing agent attribution.

## Multi-agent communication

- **[`acp`](ai-tooling/skills/acp/SKILL.md)** — sends ACP/1 as one status line between agents:
  a wake code, a task id, and a short sanitised body. Use it when agents must exchange a task,
  a progress note, a blocker, a question, a result, a cancel, a request error, or a failure
  without a JSON envelope. This is not IBM/BeeAI Agent Communication Protocol or Zed Agent
  Client Protocol.

## External skills (curated)

Third-party skills are **not** listed with the first-party roster above. They live
under [`ai-tooling/skills-external/`](ai-tooling/skills-external/README.md) and
are declared in [`ai-tooling/external-skills.json`](ai-tooling/external-skills.json).
The allowlist starts empty. Add a skill only after reviewing it at the pinned
upstream commit, then sync, verify, and index it. See
[`ai-tooling/skills-external/README.md`](ai-tooling/skills-external/README.md)
for the add / pin / verify / upgrade commands.

The upstream catalog is
[`sickn33/agentic-awesome-skills`](https://github.com/sickn33/agentic-awesome-skills),
created and maintained by [@sickn33](https://github.com/sickn33). Upstream
tooling is MIT-licensed; original catalog prose is CC BY 4.0. Individual skill
authors, source repositories, and licenses are credited in
[`ai-tooling/skills-external/THIRD_PARTY_NOTICES.md`](ai-tooling/skills-external/THIRD_PARTY_NOTICES.md)
when those skills are synced.

## Authoring the tooling

- **[`skill-creation`](ai-tooling/skills/skill-creation/SKILL.md)** — scaffolds a new skill under
  `ai-tooling/skills/` following this repository's conventions, stamping it with its authoring LLM
  and a standing AI-generated warning. Use it when adding a skill.
