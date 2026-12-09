===== PRRT_kwDOWF5Lcs7B_vOa line 19 =====
** Minor** · **Data Integrity & Integration** · **Quick win**
**Normalize only the five scored confidence factors.**
The CLI validator checks the five known keys but does not reject an extra key (ai-tooling/skills/ai-roi-audit/scripts/lib/config.mjs:299–307). If a user misspells `dataCompleteness` as `dataCompletness` and gives it a weight of 10, the default still applies, but the typo enters the denominator. It never enters the weighted sum. The reported weights no longer sum to one. Reject unknown keys in the CLI validator and restrict normalization to the factors the scorer uses.

===== PRRT_kwDOWF5Lcs7CAb8S line 41 =====
** Minor** · **Functional Correctness** · **Quick win**
**Count-only PRs receive per-file completeness credit.**
The completeness check at line 41 treats a PR as having per-file change data when `changedFiles` is positive, even when `files` is empty. The file-dependent check at line 238 rejects that same PR. Its own comment states that `changedFiles` alone does not identify changed files. The overall score therefore credits the "changed files" factor for data the audit does not have. Use the file-entry predicate in both places.
Suggested fix
```diff
--- "a/ai-tooling/skills/ai-roi-audit/scripts/lib/confidence.mjs"
+++ "b/ai-tooling/skills/ai-roi-audit/scripts/lib/confidence.mjs"
@@ -38,7 +38,7 @@
 {
 id: 'changed files',
 weight: 0.1,
- present: prs.some((pr) => prFiles(pr) > 0 || Number(pr.changedFiles) > 0),
+ present: prs.some((pr) => prFiles(pr) > 0),
 detail: 'per-file change data',
 },
 { id: 'issues', weight: 0.1, present: toArray(bundle.issues).length > 0, detail: `${toArray(bundle.issues).length} issues` },
```
Committable suggestion
> **IMPORTANT**
> Review the replacement and indentation, then test before committing.
```suggestion
 present: prs.some((pr) => prFiles(pr) > 0),
```

===== PRRT_kwDOWF5Lcs7B_vOh line 235 =====
** Minor** · **Data Integrity & Integration** · **Quick win**
**Count actionable PR conversation findings as review evidence.**
The audit can credit a CodeRabbit finding posted as a PR conversation comment. If the PR has no submitted reviews or inline comments, the overall confidence calculation still reports that review evidence is missing. The same mismatch triggers the estimate caps in `roi.mjs`. Derive these flags and counts from the review inputs the finding model accepts. Keep ordinary conversation out of the finding count.
Also applies to: 246-246

===== PRRT_kwDOWF5Lcs7B_vOn line 286 =====
** Minor** · **Functional Correctness** · **Quick win**
**Keep the published score below fractional caps.**
If a configured cap of 24.96 limits an otherwise higher score, rounding publishes 25.0. This exceeds the cap and changes the band from Very low to Low. Use the capped value for the band and round the published score without exceeding the cap. Keep ordinary rounding when it stays within the ceiling.

