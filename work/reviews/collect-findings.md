===== PRRT_kwDOWF5Lcs7CAb6z line 165 =====
** Minor** · **Data Integrity & Integration** · **Heavy lift**
**Collect file status before assigning `modified`.**
GitHub CLI v2.83.1 exports only `path`, `additions`, and `deletions` for PR files. A deleted test or documentation file therefore receives `changeType: 'modified'` here. ([raw.githubusercontent.com](https://raw.githubusercontent.com/cli/cli/v2.83.1/api/queries_pr.go))
`scripts/lib/roi.mjs`, Lines 384 and 432, excludes only `removed` files. The live audit consequently credits deletions that the equivalent offline record correctly excludes. Fetch file status from a suitable API and normalize deletions to `removed`.

===== PRRT_kwDOWF5Lcs7CCUXe line 175 =====
** Minor** · **Security & Privacy** · ** Detected with Advanced Tier** · **Quick win**
**Sensitive Data Exposure**
**Reachability:** External 
**Exploitability:** Moderate 
**CWE:** [CWE-532](https://cwe.mitre.org/data/definitions/532.html) — Insertion of Sensitive Information into Log File
[View Security blast radius](https://app.coderabbit.ai/change-stack/LeighdePaor/ai-tooling/pull/4/commits/9f54082ddf517428838451c9d1b03a21496230ecd9c3231159a8da9f9046dbf6/runs/718101c1-e229-438f-a358-546601bee403/blast-radius?scope=ghh_OusAJGA4HG8ljoOV0wJvVx8NmnZIjc2DdjmxOu0xZWA&securityFinding=f5228a2545e8bee708661154)
**Redact sensitive text before exporting the evidence bundle.**
If a review body contains a GitHub token, this line preserves it. The collector then writes it to the evidence file or stdout without redaction at Lines 1005–1014. PR bodies, issue bodies, thread bodies and commit subjects have the same omission. Error redaction does not protect these fields.
Apply `redactSensitive` to exported free-text fields before serialization. This prevents another persisted credential copy and satisfies the “Never read, print or store tokens” contract in `ai-tooling/skills/ai-roi-audit/SKILL.md:230-231`. No external exfiltration is established.

===== PRRT_kwDOWF5Lcs7B_vM6 line 202 =====
** Major** · **Data Integrity & Integration** · **Quick win**
**Preserve GitHub commit bodies for attribution.**
If a human-authored commit has `Made-with: Cursor` only in `messageBody`, this line retains only `messageHeadline`. When that commit is absent from local git, the later merge cannot restore the marker. `classifyCommit` then finds no AI assistance, unlike the local-git path.
The `gh` commit export provides `messageBody`. Combine it with the headline before redaction and truncation. Keep the headline-only `subject` separate. citehttps://github.com/cli/cli/blob/v2.10.1/api/export_pr.go

===== PRRT_kwDOWF5Lcs7CAb69 line 326 =====
** Minor** · **Data Integrity & Integration** · **Heavy lift**
**Preserve attribution independently of truncated messages.**
If a local commit has more than 2000 characters before its `Made-with: Cursor` footer, collection detects the assistance at Lines 311–318 but removes the footer here. Both `scripts/lib/agents.mjs`, Lines 583 and 673, and `scripts/lib/roi.mjs`, Lines 482–487, then reclassify the truncated message. They ignore the stored `agents`, so the audit loses that commit’s AI credit.
Make downstream attribution consume the normalized classification, or retain dedicated attribution evidence that survives display truncation. Keep author emails excluded.

===== PRRT_kwDOWF5Lcs7CAb7C line 418 =====
** Major** · **Data Integrity & Integration** · **Heavy lift**
**Handle pagination inside each selected PR.**
In GitHub CLI v2.83.1, `gh pr list --json` fetches only the first 100 files, commits, reviews, and conversation comments per PR. Its pagination advances the PR list, not those nested connections. ([raw.githubusercontent.com](https://raw.githubusercontent.com/cli/cli/v2.83.1/api/query_builder.go))
For a 101-file AI-authored PR whose only test file falls outside that page, `scripts/lib/roi.mjs`, Lines 399–404, reports no testing contribution. This successful command produces no coverage warning, and `--max-prs` cannot recover the file.
Fetch the required nested pages separately. If collection remains bounded, record incomplete coverage instead of treating the export as complete.

===== PRRT_kwDOWF5Lcs7CAb7I line 444 =====
** Minor** · **Data Integrity & Integration** · **Heavy lift**
**Do not value historical work solely because `updatedAt` changed.**
With `--since 2026-01-01`, an AI-authored PR merged in 2024 passes this filter if a label change updates it on June 1, 2026. The bundle retains the old files, commits, and reviews. `scripts/lib/roi.mjs`, Lines 454–476, then credits the completed PR inside the new audit window.
Separate context collection from activity eligible for valuation. A metadata update must not re-credit completed work. Preserve credit for PRs that actually merge within the selected window.
`ai-tooling/docs/review/coding-standards.md`, Lines 14–17, requires scope filters to apply uniformly.

===== PRRT_kwDOWF5Lcs7B_vNF line 503 =====
** Major** · **Data Integrity & Integration** · **Quick win**
**Collect review threads for the complete selected PR set.**
With `--max-prs 600`, this loop can inspect only 500 PRs: 20 pages of 25. At least 100 selected PRs cannot contribute inline findings, regardless of query ordering. The nested truncation warnings do not cover these omitted PRs.
Query the selected PRs directly, or continue until their review evidence is covered. Record a coverage warning if collection stops early.

===== PRRT_kwDOWF5Lcs7B_vNI line 816 =====
** Major** · **Data Integrity & Integration** · **Quick win**
**Exclude unverified local commits from an explicit remote audit.**
If the checkout has no `origin`, `git.parsedRemote` is null and this guard skips exclusion. With `--repo other-org/other-repo`, unrelated local AI-marked commits remain in the bundle. The unlinked-commit fallback then credits their engineering effort to the requested repository (`scripts/lib/roi.mjs`, Lines 482–493).
Require a verified repository match before adding local commits to an explicit remote audit. Preserve local history for the intentional `--git-only` workflow.
As per coding guidelines, “Exclude local evidence that does not belong to the selected repository.”

===== PRRT_kwDOWF5Lcs7B_vNQ line 820 =====
** Minor** · **Data Integrity & Integration** · **Quick win**
**Exclude mismatched local metadata as well as commits.**
When the checkout is repository A and `--repo` selects B, this branch removes only A's commits. The bundle still contains A's workspace counts, history metadata and CODEOWNERS. The audit uses those active months for confidence and those owners for human-role attribution (`scripts/lib/confidence.mjs`, Lines 134–142; `scripts/lib/agents.mjs`, Lines 811–812).
Apply the repository-match decision to all local evidence. Mark unavailable metadata as unavailable instead of assigning A's metadata to B.
As per coding guidelines, “Exclude local evidence that does not belong to the selected repository.”

===== PRRT_kwDOWF5Lcs7B_vNU line 828 =====
** Major** · **Data Integrity & Integration** · **Quick win**
**Link squash-merge commits before applying fallback credit.**
If an AI-assisted PR is squash-merged, its local squash SHA differs from its original PR commit SHAs. This SHA-only lookup leaves the squash commit unlinked. If its message retains an AI marker, `estimateEngineering` credits both the PR and the squash commit (`scripts/lib/roi.mjs`, Lines 457–493).
Collect and associate each PR's merge commit SHA before applying unlinked-commit credit. Preserve fallback credit for changes that are not already represented by a collected PR.

===== PRRT_kwDOWF5Lcs7CCUXq line 874 =====
** Minor** · **Data Integrity & Integration** · **Quick win**
**Use comment identity when removing duplicate representations.**
If two thread roots have the same author, body and timestamp in one PR file, this key treats them as one comment even when their lines differ. Line 875 drops the second finding. The audit builds finding candidates from `reviewComments`, so retaining both `reviewThreads` does not restore it.
Retain a stable comment or thread identifier. Use that identifier to merge the inline and flattened copies without merging distinct findings.

