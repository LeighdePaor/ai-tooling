---
name: asset-access-matrix
description: "Generated inventory of declared capability flags for skills, agents, and MCP servers, including whether a unit combines private data, untrusted input, and an outbound path without required human approval."
---

# Asset access control matrix

This file is generated from skill and agent frontmatter plus
[`mcp-servers.json`](../../mcp-servers.json). Do not edit it by hand.
`validate-ai-tooling.ps1` regenerates the table and fails if the committed
copy has drifted.

Capability flags are optional. A blank `no` means the unit did not declare
that flag. `trifecta` is `yes` only when one unit declares private data,
untrusted input, and an outbound path (`egress` or `write`) without
`hitl: required`.

| Kind | Unit | private-data | untrusted-input | egress | write | hitl | trifecta |
| --- | --- | --- | --- | --- | --- | --- | --- |
| agent | critical-lens | no | no | no | no | none | no |
| agent | implementer | no | no | no | no | none | no |
| skill | acp | no | no | no | no | none | no |
| skill | agentic-security-audit | yes | yes | no | no | none | no |
| skill | ai-roi-audit | no | no | no | no | none | no |
| skill | backlog | no | no | no | no | none | no |
| skill | cve-remediation | no | no | no | no | none | no |
| skill | gradle-verify | no | no | no | no | none | no |
| skill | grill-me | no | no | no | no | none | no |
| skill | i-have-adhd | no | no | no | no | none | no |
| skill | pr-summary | no | no | no | no | none | no |
| skill | review-feedback-loop | no | no | no | no | none | no |
| skill | signin | no | no | no | no | none | no |
| skill | signoff | no | no | no | no | none | no |
| skill | skill-creation | no | no | no | no | none | no |
| skill | skill-install-guard | yes | yes | no | no | none | no |
| skill | supply-chain-currency | no | no | no | no | none | no |
| skill | terraform-dr | no | no | no | no | none | no |
