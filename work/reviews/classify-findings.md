===== PRRT_kwDOWF5Lcs7B_vN- line 115 =====
** Major** · **Functional Correctness** · **Quick win**
**Do not treat an acknowledgment as confirmation of a fix.**
For an open thread with no later file change, “Thanks, but this is not fixed yet” matches both `thanks` and `fixed`. The classifier marks the finding accepted and grants full credit. Require an affirmative statement that the change was applied. Leave replies that only acknowledge or defer the finding unresolved.

===== PRRT_kwDOWF5Lcs7B_vOE line 162 =====
** Major** · **Data Integrity & Integration** · **Quick win**
**Match the exact repository-relative path.**
A finding on `src/a.ts` is marked accepted when a later commit changes only `test/src/a.ts`. The suffix match treats the two paths as one file. That grants full outcome credit even if the thread is still open. Normalize both paths to the same repository-relative form, then compare them for equality.

===== PRRT_kwDOWF5Lcs7CAb76 line 194 =====
** Minor** · **Functional Correctness** · **Quick win**
**Use the latest decisive reply when a thread reverses an earlier decision.**
If a maintainer first replies “Won't fix,” then applies the fix and replies “Fixed,” the combined text retains both decisions. The rejection branch wins even when the thread is resolved and a later commit touched the file. The finding earns zero credit. Evaluate decisive replies in order. Keep a rejection when no later reply explicitly reverses it.

===== PRRT_kwDOWF5Lcs7CCUYk line 197 =====
** Major** · **Data Integrity & Integration** · **Quick win**
**Do not let a reviewer confirm its own finding.**
If a bot replies to its own open thread with “Fixed,” the classifier marks the finding accepted even when no maintainer responded and no later commit touched the file. `outcomeCredit` then changes from partial to full credit. Exclude replies by the finding author from the outcome decision, and retain affirmative replies from maintainers.

===== PRRT_kwDOWF5Lcs7CAb8G line 265 =====
** Minor** · **Functional Correctness** · **Quick win**
**Preserve the `IT` suffix boundary when identifying tests.**
`src/main/java/Credit.java` matches `it.java` after lowercasing. The workspace scan counts it as a test, and the audit adds test hours if an AI-attributed PR changes it. Check the original filename for a conventional `IT` suffix or require test-directory evidence. Keep `CreditIT.java` as a positive case.

===== PRRT_kwDOWF5Lcs7B_vON line 299 =====
** Major** · **Functional Correctness** · **Quick win**
**Exclude API implementation files from documentation credit.**
`src/api/handler.ts` is classified as API documentation because the path has an `api` directory. On an AI-attributed PR, that adds documentation hours even when the PR changes only implementation code. Require documentation evidence for this category while retaining matches such as `docs/openapi.yaml`.

===== PRRT_kwDOWF5Lcs7B_vOU line 334 =====
** Major** · **Stability & Availability** · **Quick win**
**Reject invalid dates before calculating lead time.**
An offline PR with `createdAt: "unknown"` and a valid `mergedAt` passes the truthiness check. `parseDate` returns `null`, so `.getTime()` throws before the finite-value filter. The audit stops without producing a report. Parse both dates first and skip invalid pairs. Keep valid zero-hour samples.

