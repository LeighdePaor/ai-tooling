===== PRRT_kwDOWF5Lcs7B_xXP line 81 =====
** Minor** · **Functional Correctness** · **Quick win**
**Do not consume `--dry-run` as a missing path operand.**
With `--offline export.json --out --dry-run`, `next()` assigns `--dry-run` to `options.out`. `options.dryRun` stays false. The CLI then writes reports into a directory named `--dry-run` and updates history instead of printing a preview.
Reject a recognized option when the preceding option requires an operand. Preserve valid explicit path operands. Based on learnings, distinguish an absent operand from an absent flag.

===== PRRT_kwDOWF5Lcs7B_vMz line 89 =====
** Minor** · **Functional Correctness** · **Quick win**
**Validate `--since` before collecting evidence.**
With `--online --since not-a-date`, this operand reaches `collect.mjs:434-438`. `Date.parse()` returns `NaN`, so `withinSince()` accepts every PR timestamp. The audit can therefore include older PRs instead of rejecting the invalid window.
Validate the date before collection and return a usage error. Keep omission of `--since` valid for full-history collection.

===== PRRT_kwDOWF5Lcs7CCUXT line 108 =====
** Minor** · **Functional Correctness** · **Quick win**
**Require a positive integer for `--max-prs`.**
`1.5` and `Infinity` pass this check. Both reach `gh pr list --limit` in the full query and the fallback query. GitHub CLI 2.102.1 rejects both during integer parsing. The collector then records warnings and returns no PRs, but the audit still writes a report and exits successfully.
Use `Number.isInteger()` with the positive-value check. Keep positive integer limits valid. Based on learnings, validate operands against the option's contract.

===== PRRT_kwDOWF5Lcs7B_xXY line 175 =====
** Minor** · **Data Integrity & Integration** · **Quick win**
**Preserve history when the existing file cannot be read.**
If `.ai-roi-history.json` contains truncated JSON, this catch sets `existing` to `null`. `mergeHistory()` then creates a one-entry history, and Line 180 overwrites the original file without a warning. This removes the remaining recoverable trend records.
Stop the history update and report the read error. Create empty history only when no history file exists.

