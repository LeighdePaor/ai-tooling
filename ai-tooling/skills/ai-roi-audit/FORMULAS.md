# Formulas

Follow this order. Numbers come from [`defaults.yaml`](defaults.yaml) after the user's overlay is merged. Patterns come from [`agents.yaml`](agents.yaml) and [`classify.yaml`](classify.yaml). Evidence rules are in [`COLLECTION.md`](COLLECTION.md).

Round a finite number half away from zero to the stated decimals. A non-finite input rounds to 0. Clamp a non-finite input to the lower bound. Median: sort ascending; the middle value when the count is odd; the mean of the two middle values when even; 0 when empty, except lead time, which is null when no sample is valid. A month is `days / daysPerMonth` (`30.44` in `classify.yaml`).

`deliveryModel.deploymentValueHours` is stored and unused. Do not apply it.

Lines of code, commit counts, story points, and "percent of code written by AI" never enter a value. Commit counts may appear only as attribution evidence.

## 1. Configuration checks

Stop and list every error. Do not estimate from an invalid configuration.

- `currency` is three ASCII letters.
- `since` and `adoptionDate` are null or a real calendar date. Reject impossible dates such as 2026-02-30. A timezone offset that crosses midnight is still valid.
- Each role rate is a positive number. `blended_hourly_rate` is null or positive.
- Each role-mix share is zero or positive, and at least one share is positive. If the shares differ from 1 by more than 0.01, warn and normalise by dividing by the total.
- `aiToolCosts.period` is `monthly` or `annual`. `monthsInWindow` is null or positive. Each tool has an id and a non-negative amount. A tool currency that differs from `currency` is an error. There is no FX conversion.
- Effort hour knobs are zero or positive. Leverage and calibration values are from 0 to 1 inclusive. Warn if `codingLeverage + reviewLeverage` exceeds 1; the cap still applies.
- Every finding-category hour is zero or positive. Every severity multiplier and severity value is zero or positive. An explicit 0 multiplier is real and disables that severity. A missing multiplier falls back to 1.
- Every defect probability is from 0 to 1. `linkedDefectBoost` is at least 1. `maxFindingsPerPrPerAgent` is positive. `unresolvedCreditFactor` is from 0 to 1.
- Testing and documentation calibration factors are from 0 to 1. Each doc-type hour is zero or positive.
- `deliveryModel.enabled` is boolean. `minSampleSize` is positive. Its calibration factor is from 0 to 1.
- The five confidence weights are positive and there are no other weight keys. Always normalise them before scoring: divide each by the largest, sum those scaled weights, then divide each scaled weight by that sum. If the largest is not positive, keep the defaults. Warn when the raw sum differs from 1 by more than 0.01.
- Each cap is from 0 to 100. `privacy.includeHumanIdentities` is boolean. `maintainerMergeThreshold` is a positive number. `output.reportsDir` and `output.historyLimit` are present and valid (`output.historyLimit` positive, `output.reportsDir` a non-empty string). `output.writeHistory` is boolean.

### Blended rate

If `rates.blended_hourly_rate` is a positive number, use it. Otherwise weight each positive role rate by its mix share divided by the sum of the shares that are positive, and round to 2 decimals. If every share is zero, use the unweighted mean of the positive rates.

### Tool cost

No tools: total is null, basis `no AI tool costs configured`, and the ROI multiple is withheld.

Otherwise months are `monthsInWindow` when it is set, else the evidence window clamped to 1..36 (default 12). Multiplier is `months / 12` when the period is annual, else `months`. Each tool's attributed cost is `amount * multiplier`, rounded to 2 decimals at the end. Annualised amount is `amount` when annual, else `amount * 12`. A configured total of zero is a real zero, not missing data.

### Evidence window

Prefer `collection.since` through `collection.collectedAt` when both parse and the end is later, clamped to 1..36 months. Otherwise the span from the earliest to the latest of pull-request created/merged, commit dates, and release dates, same clamp. Fewer than two dates: 12 months.

## 2. Attribution

Classify one identity for one role, `coding` or `review`. Use only registry rows whose `roles` include that role.

An explicit account type `bot` is a bot. An explicit type `user` is a human. Otherwise apply `botLogin` or `automatedLogin` from `agents.yaml`.

For each candidate agent, collect evidence:

- Login, display name, and email domain against that agent's patterns. Record the email match as "author email domain matches this vendor" and do not store the address.
- On a commit message, read every `co-authored-by:` trailer on its own. A trailer that matches the agent's names or logins is `coAuthorTrailer`. Then strip those trailer lines and match `commitMarkers` against what remains, so a trailer is not also a generic marker.
- On a pull-request body, a marker match is `prBodyAssistance` when an assistance claim (`assistanceClaim`) names that marker inside the same clause, within `assistanceClaimMaxGap` characters and before `.!?;` or a newline. Otherwise it is `prBodyMarker`. "Generated by Copilot" is assistance. "Generated by our template; updated Copilot settings" is only a mention.
- Review text matches `reviewMarkers`.
- Do not apply `workflowMarkers` during an audit. The registry still lists them, and no standard collection passes workflow text, so that weight stays unused. Do not invent the match from a workflow-run name.

Combine the weights for one agent with a probabilistic OR. Clamp each weight to 0..0.99, ignore zeros, then:

```text
confidence = min(maxAttributionConfidence, 1 - product(1 - weight))
```

Round to 4 decimals. No weights means 0.

If the identity is a bot, add `botAccount` to each match and recombine. If it is human and every evidence type is in `weakEvidenceTypes`, cap that match at `humanWeakCap`.

No match and the identity is a bot: use the generic bot for that role at `unknownBot` weight. No match and the identity is human, but the login or name matches `aiLikeName`: record `suspected-ai-identity` at `aiLikeName` weight and kind `suspected-ai`. A human with no marker is kind `human` and confidence 0. Do not assign a suspected human to a vendor.

Sort matches by confidence descending, then agent id ascending.

A commit that already carries stored agents keeps those agents (merged over a fresh classification so role is not lost) and uses the max stored confidence. Coding classification only.

### Pull request

Coding evidence: the author plus the pull-request body, and each commit on that pull request. Review evidence: each review, review comment, and conversation comment, using the comment body as review text.

Drop an agent below `minPrAgentConfidence` when merging onto the pull request. Keep the max confidence per agent and count occurrences. `codingConfidence` and `reviewConfidence` are the max in each list, rounded to 4 decimals. Partition reviewer logins by the classified account type, not by a weak name guess.

Then attach squash or merge commits whose SHA is the pull request's merge SHA. Add their coding agents that clear `minPrAgentConfidence`, and recompute `codingConfidence`. Rebuild the repository agent table after this attachment.

Repository commit totals use the same threshold. Weak guesses stay visible in discovery and do not count as AI commits. `meanConfidence` is the mean of the max credited confidence across AI commits.

Unknown discovery: agent ids starting with `unknown`, `suspected`, or `custom`. List them for review. Do not force them into a known vendor.

### Human roles

Skip bots. Count the merger (`mergedBy`) of a merged pull request toward maintainer, not the author. A review author is a reviewer. An approval is an approver, and on a release pull request (title, head ref, or labels match `releaseKeywords`) also a release approver. Review or comment text matching `manualQa` is manual QA. A release author is a release approver. A CODEOWNERS user is an owner. A CODEOWNERS team increments `codeownerTeams` and is not a person.

Add the maintainer role when merged pull requests or approvals reach `maintainerMergeThreshold`. Add owner as well when merged pull requests reach twice that threshold. Report counts. Include logins only when `privacy.includeHumanIdentities` is true.

## 3. Findings

A review comment is a finding. A review summary is a finding when the body is at least `reviewSummaryMinChars` and matches `actionableIndicator`. A conversation comment is a finding when it is at least `prCommentMinChars` and matches `findingIndicator`. Empty text is never a finding. Skip thread replies (`commentIndex` greater than 0).

Classify the body plus the path. First matching category wins. No match is maintainability. Severity walks critical, then high, then low, and stops at the first hit. Otherwise medium. A medium finding whose category is style becomes low.

### Outcome

Replies are later thread comments plus any supplied replies, excluding the finding author, except a self-reply that matches a rejection phrase. Sort by timestamp when both have one; otherwise keep thread order. The latest decisive reply wins. Rejection phrases set rejected. Acceptance phrases set accepted unless a negated-acceptance phrase matches. "Thanks" is not acceptance.

Then:

1. Resolved thread and rejected reply: rejected, confidence `resolvedAndRejected`.
2. Resolved thread and a later commit touches the same path: accepted, `resolvedAndFileChanged`.
3. Resolved thread and an acceptance reply: accepted, `resolvedAndAcknowledged`.
4. Resolved thread with neither: rejected, `resolvedWithoutChange`.
5. Else a rejection reply outranks a later edit of the same file: rejected, `replyRejected`.
6. Else a later commit touches the path: accepted, `fileChangedWhileOpen` when the thread is explicitly unresolved, else `fileChangedNoThreadState`.
7. Else an acceptance reply: accepted, `replyAcknowledged`.
8. Else the thread is explicitly unresolved: unresolved, `stillOpen`.
9. Else unknown, `unknown`. `isResolved` absent is not the same as `false`.

Check: a resolved thread with no reply and no later edit is rejected, credit 0. A thread with `isResolved` false, no reply, and no later edit is unresolved, credit 0.25. A thread whose `isResolved` was not collected is unknown, credit 0.125 with the default unresolved factor.

A later commit counts only when the finding has a timestamp and the commit is strictly later. Compare paths as repository-relative, backslash to slash, no leading `./` or `/`. A missing timestamp cannot prove a later fix.

Credit: accepted 1, rejected 0, unresolved `unresolvedCreditFactor`, anything else half that factor, clamped to 0..1.

### Source

No login and no name: unknown review source, kind `unknown`, confidence 0.1. Not human.

Bot whose top agent clears `minPrAgentConfidence`: that agent, kind `ai`. Other bots: unclassified automation, kind `automation`, not AI. Human whose top agent clears the threshold: that agent, kind `ai`. Otherwise human reviewers, kind `human`, confidence 0.9.

### Value of one finding

```text
confidence = round(clamp(sourceConfidence, 0, 1) * clamp(0.4 + outcomeConfidence * 0.6, 0, 1), 4)
hours = categoryHours * severityMultiplier * credit * confidence
defectValue = severityValue * defectProbability(category) * credit * confidence * boost
```

`boost` is `linkedDefectBoost` when a bug-labelled issue (label or title matches `bugLabel`) cites that pull request or the finding's full path, else 1. A pull-request citation is `#` plus the number, then a word boundary: the end of the text, or a character that is not a letter, digit, or underscore. `#12` and `#12.` match. `#123` and `#12abcd` do not. A path link is an exact repository-relative path. `test/src/a.ts` does not link a finding on `src/a.ts`. Before comparing, strip one trailing `:line` and an optional `:column` (`:\d+(?::\d+)?`), then trailing dots and colons, so `src/a.ts:10:20` matches `src/a.ts`.

Round hours and defect value to 2 decimals.

Cap: per pull request per source, keep the oldest `maxFindingsPerPrPerAgent` findings (timestamp, then id).

AI review value uses kind `ai` only. Sum those hours. Value is that sum times the blended rate, rounded to 2 decimals. Defect value is the sum of AI finding defect values, rounded to 0 decimals for the headline. Human findings are the comparison, not AI ROI.

AI accuracy is accepted AI findings divided by accepted plus rejected, as a percent to 1 decimal, or null when the denominator is 0. Confidence of that rate: medium at 20 or more decided findings, low at 5 or more, otherwise very low. Human validation rate is accepted human findings over all human findings, as a percent to 1 decimal, or null when there are no human findings. Human override rate is rejected AI findings over all AI findings, as a percent to 1 decimal, or null when there are no AI findings.

## 4. Effort

### Expected manual hours

```text
filesChanged = max(len(file list), changedFiles count)
modules = distinct first two path segments of the file list
hours = basePrHours
  + hoursPerChangedFile * min(filesChanged, maxFilesCounted)
  + hoursPerModule * min(modules, maxModulesCounted)
  + reviewCycleHours * min(review count, maxReviewCyclesCounted)
  + commentHours * min(review comments + conversation comments, commentCountCap)
hours = min(max(hours, 0), maxPrHours)
```

Use the larger of the file list and `changedFiles`, so a truncated list does not shrink the estimate. Review cycles are the number of submitted reviews. Round to 2 decimals.

### Leverage

```text
raw = clamp(codingConfidence, 0, 1) * codingLeverage
    + clamp(reviewConfidence, 0, 1) * reviewLeverage
capped = min(maxAiLeverage, raw)
credited = capped * calibrationFactor
```

Round raw, capped, and credited to 4 decimals. Skip a pull request whose coding and review confidences are both 0. Saved hours are expected hours times credited leverage. Sum them. Value is hours times the blended rate.

Check: confidence 1 and 0 with the defaults gives raw 0.22, capped 0.22, credited 0.176. A security finding at high severity, source confidence 0.8, outcome confidence 0.7, and full credit has combined confidence 0.656 and 1.23 hours.

Unlinked commits are listed with their coding confidence and contribute 0 hours. A link counts only when that pull request is in the bundle.

### Testing

On pull requests with `codingConfidence` greater than 0, ignore `removed` files. Classify the rest fixture, else mock, else test, using `classify.yaml` paths. Specific fixture and mock rules beat the test rule. The uppercase `IT.java` pattern is case-sensitive; every other path pattern is not.

```text
credited = (testFiles * hoursPerTestFile + mockFiles * hoursPerMockFile
  + fixtureFiles * hoursPerFixtureFile) * codingConfidence * calibrationFactor
```

Sum credited hours. Value is hours times the blended rate.

### Documentation

Same coding-confidence and removed-file rules. First matching doc type wins, in this order: readme, changelog, architecture, onboarding, then api when any `apiAny` pattern matches or every `apiAll` pattern matches, else other when an `other` pattern matches. Implementation files that are not documentation contribute nothing.

```text
credited = hoursPerDocType[type] * codingConfidence * calibrationFactor
```

Sum raw hours, then round the total and each type total to 2 decimals. Do not round each file before summing.

### Delivery

Lead time hours are `(mergedAt - createdAt)` in hours, only when both parse and merged is not before created. Median of an empty set is null, not 0. Round a lead-time median to 2 decimals before subtracting or multiplying it.

Before: merged pull requests whose `mergedAt` is before the adoption instant. After: merged at or after adoption, and coding or review confidence is greater than 0. Both cohorts use only pull requests with a valid lead time.

Adoption is the configured `adoptionDate` at confidence 1 when set. Otherwise take the merged pull requests with `aiInvolved` (max of the two confidences greater than 0) that have a parseable `mergedAt`, and sort those dates ascending. No such pull request means no date and confidence 0. Fewer than `adoptionMinAiPrs` uses the earliest date at `adoptionThinConfidence`. Otherwise the date at index `floor(count * adoptionPercentile)` at `adoptionPercentileConfidence`.

Credit hours only when the model is enabled, an adoption date exists, both medians exist, and both cohorts have at least `minSampleSize`. Reduction is `max(0, medianBefore - medianAfter)`. An increase or a tie credits 0 and says so.

```text
hours = reduction * afterCount * calibrationFactor * clamp(adoptionConfidence, 0, 1)
```

### DORA, reported beside delivery, not added into it again

Deploy-like runs are those whose name or workflow name matches `deployWorkflow`. Change failure rate is failed completed deploys divided by all completed deploys, times 100, to 1 decimal. A run is completed when it has a conclusion. Failed conclusions match `failedConclusion`. The rate is null when there are no completed deploys. Frequency per week is `deployCount / spanDays * 7`, rounded to 2 decimals, when the first and last deploy are more than zero days apart, else null. MTTR is the mean of non-negative `(closedAt - createdAt)` hours, rounded to 2 decimals, on issues whose label matches `incidentLabel` or whose title says incident or outage. The incident count in the issue table is label-only; the title match is for MTTR. Ignore a timestamp that does not parse. Before/after counts are null on a side that has no rows, and null entirely when there is no adoption date. Overall lead time is the median over every pull request with a valid pair of dates, rounded to 2 decimals, or null.

Issue and pull-request table figures, beside the value models and not added into them: merge rate and rejection rate are percents to 1 decimal over merged plus closed-unmerged, or null when that denominator is 0. Enhancement requests are issues with a label matching `enhancement` or `feature`. Issues referencing a pull request are those whose body matches `#` plus digits. Median review cycles and median discussion comments are rounded to 2 decimals. Discussion comments are review comments plus conversation comments.

### Roll-up

```text
totalValue = engineering + review + testing + documentation + defectPrevention + delivery
netBenefit = totalValue - aiToolCost          only when cost is not null
roiMultiple = totalValue / aiToolCost         only when cost > 0
roiPercentage = (netBenefit / aiToolCost) * 100    only when cost > 0
```

Round money to 2 decimals, the percentage to 1. When cost is null, report gross value and withhold net benefit, multiple, and percentage. When tools are configured and the total is 0, net benefit equals gross value, and the multiple and the percentage are both null. Do not divide by zero.

Check: one tool with amount 0 yields cost 0, net benefit equal to total value, and null multiple and percentage.

## 5. Confidence

Score each factor from 0 to 1.

Data completeness is the sum of the weights for sources that are present: pull requests 0.20, reviews 0.15, review comments 0.10, commits 0.15, at least one pull request with a file entry 0.10, issues 0.10, workflow runs 0.05, releases 0.05, discussions 0.05, contributors 0.05. Name every missing source.

Attribution certainty: pull requests whose max confidence is greater than 0, and AI commits. If both are empty, the score is 0. Otherwise `prMean` is the mean of those max confidences, `prCoverage` is that count over all pull requests, and `prScore = prMean * (0.7 + 0.3 * prCoverage)`. `commitScore = commitMean * clamp(aiCommits / 20, 0, 1)`. When both an attributed pull request and an AI commit exist, weight pull requests 0.7 and commits 0.3. When only pull requests exist, weight them 1 and commits 0. When only commits exist, weight them 1 and pull requests 0. The weights always sum to 1. The score is `prWeight * prScore + commitWeight * commitScore`.

Repository maturity is the mean of five clamps: age in months over 24 (from repository `createdAt` or the first commit), pull-request count over 100, active months over 12, contributors over 10, releases over 5. Active months are the count of distinct `YYYY-MM` values among collected commit timestamps, not the calendar span from the first commit to the last. Two commits in January and December are 2 active months. Explain each part below 0.5.

Sample size is the mean of three log scales, `log10(1 + n) / log10(1 + ceiling)`, clamped 0..1: pull requests ceiling 200, review rows (reviews plus review comments) ceiling 500, AI-attributed pull requests ceiling 50.

Historical coverage: clamp(span of pull-request created/merged dates in months / 6, 0, 1) times 0.5, plus 0.25 when any merged pull request is before adoption, plus 0.25 when any is at or after it.

Overall score is `100 * sum(factorScore * normalisedWeight)`. Then apply every cap whose condition holds, keeping the minimum:

| Cap | When |
| --- | --- |
| `noPullRequests` | no pull requests and no commits |
| `noReviews` | at least one pull request, and no reviews, review comments, or actionable conversation comments |
| `noFiles` | at least one pull request, and none has a file entry |
| `noAttribution` | no pull request or credited commit has an AI signal |
| `gitOnly` | mode is `git-only` |
| `offlineLimited` | mode is `offline` and any source has `ok: false` |
| `smallSample` | AI-attributed pull requests are below `smallSampleAiPrs`, or reviews plus review comments plus actionable conversation comments are below `smallSampleFindings` |

Actionable conversation comments use the conversation-comment finding test. Publish the score to 1 decimal, and never above the tightest applied cap: if rounding would pass the cap, floor to 1 decimal. Bands: high at or above 75, medium at or above 50, low at or above 25, otherwise very low. Explain every applied cap and every factor below 0.6.

Per-estimate confidence renormalises these weights over the factors that exist, times 100, to 1 decimal:

| Estimate | Weights |
| --- | --- |
| engineering | attribution 0.45, data 0.30, sample 0.15, history 0.10 |
| review | attribution 0.40, data 0.30, sample 0.20, history 0.10 |
| testing | data 0.40, attribution 0.30, sample 0.20, history 0.10 |
| documentation | data 0.40, attribution 0.30, sample 0.20, history 0.10 |
| defectPrevention | attribution 0.45, data 0.25, sample 0.20, history 0.10 |
| delivery | sample 0.35, history 0.30, data 0.20, attribution 0.15 |

Then cap. No submitted reviews and no review comments limits review to 10 and defect prevention to 15. Actionable conversation comments lift the overall `noReviews` cap and count toward the small-sample finding total, and they do not lift these two per-estimate caps. No file entries on a coding-attributed pull request limits testing and documentation to 15. A file on an unrelated human pull request does not lift that cap. Delivery disabled scores 0. Delivery samples below `minSampleSize` on either side limit delivery to 20. Otherwise a side below `deliveryThinSide` limits delivery to 35.

## 6. Write the report

Use the templates. Put these method lines on the engineering report:

- Engineering: expected manual hours per AI-assisted pull request x credited AI leverage x blended hourly rate
- Review: AI review findings x effort-per-finding by category and severity x outcome credit x attribution confidence
- Testing: AI-authored test, mock and fixture files x hours-per-file x coding attribution confidence
- Documentation: AI-authored documentation files by type x hours-per-type x coding attribution confidence
- Delivery: median lead-time reduction after adoption x AI-assisted merged pull requests x calibration x blended rate
- Defect prevention: AI review findings x severity value x category defect probability x outcome credit

Attribution method lines, in order: automation account type or bot-suffixed login; login and display-name patterns from the agent registry; commit trailers and message markers (Co-authored-by, Made-with, Generated with); pull request body markers; review text markers for review agents; unknown bots and AI-like non-bot identities are reported, not forced into a known vendor. Do not list workflow metadata as a signal that was applied.

Schema version and tool version are the values in `defaults.yaml`. Round the reported window months to 2 decimals. Run id is `run-` plus the UTC timestamp `YYYYMMDDTHHMMSS` plus milliseconds and `Z`, so two runs in one second do not collide. Money in the prose uses whole currency units. Hours in the prose use one decimal. Say "not estimated" for a null amount.

Lead with confidence and what the audit does not prove. State these limitations: no causation and no control group; no measure of quality, maintainability, experience, learning, or retention; attribution misses agents that leave no trace; defect values are priors; tool costs are list prices with no FX; unresolved findings get partial credit only; pull-request reopen events are not collected; workspace counts are inventory; delivery is an association. Add the collection mode when it is not online, every cap reason, and a line when tool cost is missing.

Assumptions to include: the blended rate and currency; the leverage cap and calibration factor; full credit only for accepted findings, the unresolved fraction, and zero for rejected; defect probabilities are priors; the tool-cost basis or that the multiple is withheld; the adoption date and its basis; the exclusion of lines of code, commit counts, story points, and percent-AI; estimates use only the bundle.

Next steps: if tool cost is null, say to configure it; if caps fired, name them; treat a low-confidence category as a hypothesis; re-run after more AI-assisted pull requests and append history.

The configuration hash is the SHA-256 hex of the effective merged configuration (defaults after the user's overlay) in canonical JSON: object keys sorted recursively, UTF-8, no insignificant whitespace. Serialize as `JSON.stringify` does: no space after `:` or `,`; strings keep non-ASCII characters as themselves (do not write `\u00e9` for `é`) and escape only `"`, `\`, and U+0000–U+001F; numbers use the shortest plain form (`1`, not `1.0`). That digest is `configHash` in the report and the configuration hash in history. The other hash is `evidenceSha256` from [`COLLECTION.md`](COLLECTION.md).

History, when `output.writeHistory` is true: append one entry to `.ai-roi-history.yaml` under the reports directory and keep the last `output.historyLimit` entries. Fields: run id, time, repository, mode, both hashes, confidence score and band, total hours, total value, tool cost, multiple, percentage, and hours plus value per category. If an older `.ai-roi-history.json` is the only history, read its entries once and continue in the YAML file. Do not overwrite a history file you cannot read.
