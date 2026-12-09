===== PRRT_kwDOWF5Lcs7B_vOt line 168 =====
** Minor** · **Data Integrity & Integration** · **Quick win**
**Validate date types and calendar dates before accepting them.**
With `"adoptionDate": 2026`, this check succeeds, but `runAudit` interprets the value as milliseconds after the Unix epoch (`scripts/lib/roi.mjs`, Line 747). The report then uses a 1970 adoption date with confidence 1. `"2026-02-30T00:00:00Z"` also passes and becomes March 2.
Require a string or null. Validate ISO syntax and calendar validity before using the date. Apply the same validation to `since`.
Based on learnings, native date parsing alone can normalize impossible dates.

===== PRRT_kwDOWF5Lcs7CCUYs line 282 =====
** Minor** · **Data Integrity & Integration** · **Quick win**
**Reject a non-object documentation rate map.**
With `{"documentationModel":{"hoursPerDocType":null}}`, merging removes the default map. This fallback validates no entries and accepts the configuration. `ai-tooling/skills/ai-roi-audit/scripts/lib/roi.mjs:437` then assigns zero documentation hours, including for AI-authored README files that receive credit with the defaults.
Require an object before validating its entries. Keep `{}` and partial objects valid so they inherit defaults.

===== PRRT_kwDOWF5Lcs7CAb8k line 308 =====
** Minor** · **Data Integrity & Integration** · **Quick win**
**Reject a non-object `confidence.caps` value.**
With `{"confidence":{"caps":null}}`, `deepMerge` removes the default cap map. Line 308 then validates an empty fallback and accepts the configuration. `scripts/lib/confidence.mjs`, Lines 220 and 281–283, skips every cap because each value is undefined. The audit silently loses its confidence safeguards.
Require `confidence.caps` to be an object before checking its entries. Keep `{}` valid so partial configuration still inherits the defaults.

===== PRRT_kwDOWF5Lcs7B_vO0 line 410 =====
** Minor** · **Data Integrity & Integration** · **Quick win**
**Do not silently replace an explicit cost window.**
The schema and validator accept any positive `monthsInWindow`. With a monthly price of 100 and `monthsInWindow: 48`, this line charges 3600 instead of 4800. A configured half-month becomes a full month. These costs enter net benefit and ROI.
Honor the explicit window. If the model requires a restricted window, reject unsupported values instead of silently changing them.

===== PRRT_kwDOWF5Lcs7B_vO8 line 431 =====
** Minor** · **Data Integrity & Integration** · **Quick win**
**Preserve a configured zero cost.**
A configured tool with `amount: 0` passes validation, but this line converts its total to `null`. `runAudit` then withholds net benefit and reports that costs are not configured.
Return `0` for configured zero-cost tools. Keep `null` for missing costs. The existing positive-cost checks can still withhold division-based ROI metrics.

