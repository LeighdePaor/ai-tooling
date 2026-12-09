# AI ROI Audit - Executive Summary

- **Repository:** {{REPOSITORY}}
- **Run:** {{RUN_ID}} (generated {{GENERATED_AT}})
- **Evidence mode:** {{MODE}} - {{PR_COUNT}} pull requests, {{REVIEW_COUNT}} reviews, {{COMMIT_COUNT}} commits
- **Overall confidence:** {{CONFIDENCE_BAND}} ({{CONFIDENCE_SCORE}}/100)

## Headline

| Metric | Estimate | Confidence |
| --- | --- | --- |
| Total value created (gross) | {{TOTAL_VALUE}} | {{CONFIDENCE}} |
| AI tool cost | {{AI_TOOL_COST}} | n/a |
| Net estimated benefit | {{NET_BENEFIT}} | {{CONFIDENCE}} |
| ROI multiple | {{ROI_MULTIPLE}} | {{CONFIDENCE}} |
| ROI percentage | {{ROI_PERCENTAGE}} | {{CONFIDENCE}} |
| Total hours estimated saved | {{TOTAL_HOURS}} | {{CONFIDENCE}} |

> These are evidence-based estimates with explicit assumptions, not audited savings. Treat them as a decision aid and read the engineering report before quoting them.

## Value by category

| Category | Hours | Value | Confidence |
| --- | --- | --- | --- |
| {{CATEGORY}} | {{HOURS}} | {{VALUE}} | {{CONFIDENCE}} |

## Review effectiveness

| Review source | Kind | Findings | Accepted | Rejected | Unresolved | Accepted rate | Est. hours | Est. defect value | Mean confidence |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| {{REVIEW_SOURCE}} | {{KIND}} | {{FINDINGS}} | {{ACCEPTED}} | {{REJECTED}} | {{UNRESOLVED}} | {{ACCEPTED_RATE}} | {{HOURS}} | {{DEFECT_VALUE}} | {{MEAN_CONFIDENCE}} |

## Human oversight

- AI findings: **{{AI_FINDINGS}}** (accepted {{AI_ACCEPTED}}, rejected {{AI_REJECTED}}, unresolved {{AI_UNRESOLVED}}, unknown {{AI_UNKNOWN}})
- Human findings: **{{HUMAN_FINDINGS}}** (accepted {{HUMAN_ACCEPTED}})
- Human validation rate: **{{HUMAN_VALIDATION_RATE}}**
- Human override rate: **{{HUMAN_OVERRIDE_RATE}}**
- AI accuracy estimate: **{{AI_ACCURACY}}** ({{AI_ACCURACY_CONFIDENCE}} confidence)

## Delivery signals (DORA-style, where data exists)

| Metric | Value |
| --- | --- |
| Lead time for changes | {{LEAD_TIME}} |
| Deployment frequency | {{DEPLOYMENT_FREQUENCY}} |
| Change failure rate | {{CHANGE_FAILURE_RATE}} |
| Mean time to recovery | {{MTTR}} |
| Deploy-like workflow runs | {{DEPLOY_RUNS}} |
| Failed deploy runs | {{FAILED_DEPLOY_RUNS}} |
| Incident-labelled issues | {{INCIDENT_ISSUES}} |

## What this does not prove

- {{LIMITATION}}

## Recommended next steps

- {{NEXT_STEP}}
