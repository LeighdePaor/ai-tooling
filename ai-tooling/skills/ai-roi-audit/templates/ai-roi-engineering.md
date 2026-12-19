# AI ROI Audit - Engineering Report

## 1. Scope and provenance

| Field | Value |
| --- | --- |
| Repository | {{REPOSITORY}} |
| Run id | {{RUN_ID}} |
| Generated at | {{GENERATED_AT}} |
| Collection mode | {{MODE}} |
| Evidence SHA-256 | {{EVIDENCE_SHA256}} |
| Configuration SHA-256 | {{CONFIG_SHA256}} |
| Configuration path | {{CONFIG_PATH}} |
| Skill schema / tool version | {{SCHEMA_VERSION}} / {{TOOL_VERSION}} |

## 2. Data collected

| Source | Status | Count | Detail |
| --- | --- | --- | --- |
| {{SOURCE}} | {{STATUS}} | {{COUNT}} | {{DETAIL}} |

| Evidence type | Count |
| --- | --- |
| Pull requests | {{PR_COUNT}} |
| Reviews | {{REVIEW_COUNT}} |
| Review comments | {{REVIEW_COMMENT_COUNT}} |
| PR conversation comments | {{ISSUE_COMMENT_COUNT}} |
| Issues | {{ISSUE_COUNT}} |
| Discussions | {{DISCUSSION_COUNT}} |
| Commits | {{COMMIT_COUNT}} |
| Releases | {{RELEASE_COUNT}} |
| Workflow runs | {{WORKFLOW_RUN_COUNT}} |
| Contributors | {{CONTRIBUTOR_COUNT}} |
| Review threads | {{REVIEW_THREAD_COUNT}} |

**Collection warnings:**

- {{WARNING}}

**Workspace metadata (secondary — never used to compute value):**

| Metric | Value |
| --- | --- |
| Files scanned | {{FILES_SCANNED}} |
| Scan truncated | {{SCAN_TRUNCATED}} |
| Packages | {{PACKAGE_COUNT}} |
| Projects (manifest roots) | {{PROJECT_COUNT}} |
| Service descriptors | {{SERVICE_COUNT}} |
| Documentation files / bytes | {{DOC_FILES}} / {{DOC_BYTES}} |
| Test files / bytes | {{TEST_FILES}} / {{TEST_BYTES}} |

Omit the workspace table when the scan was not available, and say why.

**Pull request statistics:**

| Statistic | Value |
| --- | --- |
| Pull requests | {{PR_TOTAL}} |
| Merged | {{PR_MERGED}} |
| Closed unmerged | {{PR_CLOSED_UNMERGED}} |
| Open | {{PR_OPEN}} |
| Merge rate | {{MERGE_RATE}} |
| Rejection rate | {{REJECTION_RATE}} |
| Median review cycles | {{MEDIAN_REVIEW_CYCLES}} |
| Median discussion comments | {{MEDIAN_DISCUSSION_COMMENTS}} |
| Median lead time | {{MEDIAN_LEAD_TIME}} |

**Issue statistics:**

| Statistic | Value |
| --- | --- |
| Issues | {{ISSUE_TOTAL}} |
| Open / closed | {{ISSUE_OPEN}} / {{ISSUE_CLOSED}} |
| Defect reports | {{DEFECT_REPORTS}} |
| Enhancement requests | {{ENHANCEMENT_REQUESTS}} |
| Incidents | {{INCIDENTS}} |
| Issues referencing a PR | {{ISSUES_WITH_PR}} |

## 3. Attribution methodology

{{ATTRIBUTION_METHOD}}

**Commit-level attribution:** {{AI_COMMITS}} of {{COMMITS_ANALYZED}} commits were attributed to an AI agent (mean confidence {{COMMIT_MEAN_CONFIDENCE}}).

| Agent | Commits | Max confidence |
| --- | --- | --- |
| {{COMMIT_AGENT}} | {{COMMIT_COUNT}} | {{COMMIT_MAX_CONFIDENCE}} |

**Unknown automation discovered:** {{UNKNOWN_AGENTS}}

| Agent | Roles | Pull requests | Max confidence |
| --- | --- | --- | --- |
| {{AGENT}} | {{ROLES}} | {{PRS}} | {{MAX_CONFIDENCE}} |

| Role | People |
| --- | --- |
| {{ROLE}} | {{COUNT}} |

Human identities are aggregated into roles and not named, unless the configuration opts in. No email addresses are collected or reported.

## 4. Findings and human oversight

| Finding category | Count |
| --- | --- |
| {{CATEGORY}} | {{COUNT}} |

| Outcome | Count |
| --- | --- |
| {{OUTCOME}} | {{COUNT}} |

| Metric | Value | Definition |
| --- | --- | --- |
| Human validation rate | {{HUMAN_VALIDATION_RATE}} | percent: accepted human findings / all human findings, or n/a |
| Human override rate | {{HUMAN_OVERRIDE_RATE}} | percent: rejected AI findings / all AI findings, or n/a |
| AI accuracy estimate | {{AI_ACCURACY}} | percent: accepted AI findings / (accepted + rejected), or n/a |

## 5. Value models

All hour-based values use the blended rate **{{BLENDED_RATE}} {{CURRENCY}}/hour** over a **{{WINDOW_MONTHS}}-month** evidence window.

### 5.1 Engineering effort avoided

- **Method:** {{ENGINEERING_METHOD}}
- **Formula:** {{ENGINEERING_FORMULA}}
- **Result:** {{ENGINEERING_HOURS}} value {{ENGINEERING_VALUE}}
- **Confidence:** {{ENGINEERING_CONFIDENCE}}

### 5.2 Review effort avoided

- **Method:** {{REVIEW_METHOD}}
- **Formula:** {{REVIEW_FORMULA}}
- **Result:** {{REVIEW_HOURS}} value {{REVIEW_VALUE}}
- **Confidence:** {{REVIEW_CONFIDENCE}}

### 5.3 Testing effort avoided

- **Method:** {{TESTING_METHOD}}
- **Formula:** {{TESTING_FORMULA}}
- **Result:** {{TESTING_HOURS}} value {{TESTING_VALUE}}
- **Confidence:** {{TESTING_CONFIDENCE}}

### 5.4 Documentation effort avoided

- **Method:** {{DOCUMENTATION_METHOD}}
- **Formula:** {{DOCUMENTATION_FORMULA}}
- **Result:** {{DOCUMENTATION_HOURS}} value {{DOCUMENTATION_VALUE}}
- **Confidence:** {{DOCUMENTATION_CONFIDENCE}}

### 5.5 Defect cost avoided

- **Method:** {{DEFECT_METHOD}}
- **Formula:** {{DEFECT_FORMULA}}
- **Result:** {{DEFECT_VALUE}}
- **Confidence:** {{DEFECT_CONFIDENCE}}

### 5.6 Delivery acceleration

- **Method:** {{DELIVERY_METHOD}}
- **Formula:** {{DELIVERY_FORMULA}}
- **Adoption:** {{ADOPTION_DATE}} ({{ADOPTION_BASIS}}; confidence {{ADOPTION_CONFIDENCE}})
- **Lead time:** {{LEAD_TIME_BEFORE}} before vs {{LEAD_TIME_AFTER}} after
- **Result:** {{DELIVERY_HOURS}} value {{DELIVERY_VALUE}}
- **Confidence:** {{DELIVERY_CONFIDENCE}}

| DORA-style metric | Value |
| --- | --- |
| {{DORA_METRIC}} | {{DORA_VALUE}} |

## 6. Cost model

| Tool | Amount | Period | Annualised | Attributed to window |
| --- | --- | --- | --- | --- |
| {{TOOL}} | {{AMOUNT}} | {{PERIOD}} | {{ANNUALISED}} | {{ATTRIBUTED}} |

Cost basis: {{COST_BASIS}}.

## 7. ROI summary

| Line | Hours | Value |
| --- | --- | --- |
| {{CATEGORY}} | {{HOURS}} | {{VALUE}} |
| **Total value created** | **{{TOTAL_HOURS}}** | **{{TOTAL_VALUE}}** |
| AI tool cost | - | {{AI_TOOL_COST}} |
| **Net estimated benefit** | - | **{{NET_BENEFIT}}** |
| ROI multiple | - | {{ROI_MULTIPLE}} |
| ROI percentage | - | {{ROI_PERCENTAGE}} |

## 8. Confidence

**Overall:** {{CONFIDENCE}}

| Factor | Weight | Score | Reason |
| --- | --- | --- | --- |
| {{FACTOR}} | {{WEIGHT}} | {{SCORE}} | {{REASON}} |

**Caps applied:** {{CAPS}}

| Estimate | Confidence | Band |
| --- | --- | --- |
| {{ESTIMATE}} | {{SCORE}} | {{BAND}} |

## 9. Assumptions

1. {{ASSUMPTION}}

## 10. Limitations - what this does not prove

- {{LIMITATION}}

## 11. Reproducibility

- Re-running the audit with the same evidence bundle, configuration, run id and fixed clock produces the same figures; the clock also feeds repository-maturity confidence.
- Evidence hash: `{{EVIDENCE_SHA256}}`
- Configuration hash: `{{CONFIG_SHA256}}`
