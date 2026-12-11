---
name: review-rubric
description: "Shared focus, ignore and severity rubric for AI code review (CodeRabbit, Greptile, Gemini, Copilot Review): what to report, what to suppress, and which findings block a merge."
---

# Review rubric

One rubric for every AI review tool used on this repository: CodeRabbit, Greptile, Gemini and
Copilot Review. This document is the canonical, human-readable source of truth; tool configuration
files (YAML for CodeRabbit, JSON for Greptile) reference it and carry only tool-specific settings,
never a second copy of the policy. Gemini and Copilot Review read it through
[`instructions.md`](../../instructions.md).

## Rubric

```yaml
review_focus:
  bugs: true
  security: true
  performance: true
  maintainability: true
  tests: true

ignore:
  formatting: true
  linting: true
  naming_preference: true
  whitespace: true
  subjective_style: true

severity:
  critical:
    - security exploit
    - data loss
    - production outage

  high:
    - functional bug
    - broken edge case

  medium:
    - maintainability risk
    - performance issue

  low:
    - future technical debt
```

## Severity to action

| Severity | Examples | Action |
| --- | --- | --- |
| critical | security exploit, data loss, production outage | Block the merge; fix before anything else. |
| high | functional bug, broken edge case | Block the merge until fixed. |
| medium | maintainability risk, performance issue | Fix in this change, or file a backlog item before merging. |
| low | future technical debt | Optional; record it as a backlog item. |

## Tool mapping

- **CodeRabbit** - [`.coderabbit.yaml`](../../../.coderabbit.yaml): `reviews.profile: assertive`
  plus the rubric in `instructions`.
- **Greptile** - [`.greptile/config.json`](../../../.greptile/config.json): rubric rules with
  `low`/`medium`/`high` severities. Greptile has no `critical` level, so critical findings use its
  highest severity (`high`) and are labelled `critical` in the finding text.
- **Gemini and Copilot Review** - read this rubric via
  [`ai-tooling/instructions.md`](../../instructions.md).
