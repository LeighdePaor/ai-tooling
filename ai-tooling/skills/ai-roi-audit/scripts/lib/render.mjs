import {
  escapeMarkdownCell,
  formatHours,
  formatMoney,
  formatPercent,
  round,
  stableSort,
  toArray,
} from './util.mjs';

function cell(value) {
  return escapeMarkdownCell(value);
}

function table(headers, rows) {
  const lines = [
    `| ${headers.map(cell).join(' | ')} |`,
    `| ${headers.map(() => '---').join(' | ')} |`,
  ];
  for (const row of rows) lines.push(`| ${row.map(cell).join(' | ')} |`);
  return lines.join('\n');
}

function money(value, currency) {
  return formatMoney(value, currency);
}

function confidenceLabel(confidence) {
  if (!confidence) return 'n/a';
  return `${confidence.bandLabel ?? ''} (${confidence.score}/100)`;
}

function estimateConfidence(result, id) {
  return result.confidence?.estimates?.[id] ?? null;
}

function categoryById(result, id) {
  return toArray(result.roi?.categories).find((category) => category.id === id) ?? { hours: 0, value: 0 };
}

function topPullRequests(result, count = 5) {
  return stableSort(toArray(result.estimates?.engineering?.perPullRequest), (a, b) => b.hoursSaved - a.hoursSaved)
    .slice(0, count);
}

function findingRows(result) {
  return toArray(result.findings?.byAgent).map((agent) => [
    agent.label,
    sourceKindLabel(agent.kind),
    agent.findings,
    agent.accepted,
    agent.rejected,
    agent.unresolved,
    `${agent.acceptedRate}%`,
    formatHours(agent.hours),
    money(agent.defectValue, result.costs?.currency),
    agent.meanConfidence,
  ]);
}

const SOURCE_KIND_LABELS = Object.freeze({
  human: 'Human',
  ai: 'AI',
  automation: 'Automation',
  unknown: 'Unknown',
});

function sourceKindLabel(kind) {
  return SOURCE_KIND_LABELS[kind] ?? 'Unknown';
}

function categoryRows(result) {
  return toArray(result.roi?.categories).map((category) => {
    const estimateId =
      category.id === 'defectPrevention' ? 'defectPrevention' : category.id;
    const confidence = estimateConfidence(result, estimateId);
    return [
      category.label,
      category.hours ? formatHours(category.hours) : '-',
      money(category.value, result.costs?.currency),
      confidenceLabel(confidence),
    ];
  });
}

function doraRows(result) {
  const dora = result.dora ?? {};
  return [
    ['Lead time for changes', dora.leadTimeForChangesHours === null ? 'not available' : formatHours(dora.leadTimeForChangesHours)],
    ['Deployment frequency', dora.deploymentFrequencyPerWeek === null ? 'not available' : `${dora.deploymentFrequencyPerWeek}/week`],
    ['Change failure rate', dora.changeFailureRate === null ? 'not available' : formatPercent(dora.changeFailureRate)],
    ['Mean time to recovery', dora.meanTimeToRecoveryHours === null ? 'not available' : formatHours(dora.meanTimeToRecoveryHours)],
    ['Deploy-like workflow runs', dora.deployRuns ?? 0],
    ['Failed deploy runs', dora.failedDeployRuns ?? 0],
    ['Workflow runs / failed', `${dora.workflowRuns ?? 0} / ${dora.failedWorkflowRuns ?? 0}`],
    ['Test-like runs / failed', `${dora.testLikeRuns ?? 0} / ${dora.failedTestRuns ?? 0}`],
    ['Incident-labelled issues', dora.incidentIssues ?? 0],
  ];
}

function notProvenBullets(result) {
  const bullets = toArray(result.limitations).slice(0, 6);
  return bullets.map((bullet) => `- ${bullet}`).join('\n');
}

export function renderExecutive(result) {
  const currency = result.costs?.currency ?? 'USD';
  const roi = result.roi ?? {};
  const overall = result.confidence?.overall;

  const lines = [
    '# AI ROI Audit - Executive Summary',
    '',
    `- **Repository:** ${cell(result.repository?.fullName || 'unknown')}`,
    `- **Run:** ${cell(result.run?.runId)} (generated ${cell(result.run?.generatedAt)})`,
    `- **Evidence mode:** ${cell(result.run?.mode)} - ${result.collection?.counts?.pullRequests ?? 0} pull requests, ${result.collection?.counts?.reviews ?? 0} reviews, ${result.collection?.counts?.commits ?? 0} commits`,
    `- **Overall confidence:** ${confidenceLabel(overall)}`,
    '',
    '## Headline',
    '',
    table(
      ['Metric', 'Estimate', 'Confidence'],
      [
        ['Total value created (gross)', money(roi.totalValue, currency), confidenceLabel(overall)],
        ['AI tool cost', roi.aiToolCost === null ? 'not configured' : money(roi.aiToolCost, currency), 'n/a'],
        ['Net estimated benefit', roi.netBenefit === null ? 'withheld (no cost basis)' : money(roi.netBenefit, currency), confidenceLabel(overall)],
        ['ROI multiple', roi.roiMultiple === null ? 'withheld (no cost basis)' : `${roi.roiMultiple}x`, confidenceLabel(overall)],
        ['ROI percentage', roi.roiPercentage === null ? 'withheld (no cost basis)' : formatPercent(roi.roiPercentage), confidenceLabel(overall)],
        ['Total hours estimated saved', formatHours(roi.totalHours), confidenceLabel(overall)],
      ],
    ),
    '',
    '> These are evidence-based estimates with explicit assumptions, not audited savings. Treat them as a decision aid and read the engineering report before quoting them.',
    '',
    '## Value by category',
    '',
    table(['Category', 'Hours', 'Value', 'Confidence'], categoryRows(result)),
    '',
    '## Review effectiveness',
    '',
    table(
      ['Review source', 'Kind', 'Findings', 'Accepted', 'Rejected', 'Unresolved', 'Accepted rate', 'Est. hours', 'Est. defect value', 'Mean confidence'],
      findingRows(result),
    ),
    '',
    '## Human oversight',
    '',
    `- AI findings: **${result.findings?.summary?.aiFindings ?? 0}** (accepted ${result.findings?.summary?.aiAccepted ?? 0}, rejected ${result.findings?.summary?.aiRejected ?? 0}, unresolved ${result.findings?.summary?.aiUnresolved ?? 0}, unknown ${result.findings?.summary?.aiUnknown ?? 0})`,
    `- Human findings: **${result.findings?.summary?.humanFindings ?? 0}** (accepted ${result.findings?.summary?.humanAccepted ?? 0})`,
    `- Human validation rate: **${formatPercent(result.findings?.summary?.humanValidationRate)}**`,
    `- Human override rate: **${formatPercent(result.findings?.summary?.humanOverrideRate)}**`,
    `- AI accuracy estimate: **${formatPercent(result.findings?.summary?.aiAccuracyEstimate)}** (${result.findings?.summary?.aiAccuracyConfidence ?? 'very-low'} confidence)`,
    '',
    '## Delivery signals (DORA-style, where data exists)',
    '',
    table(['Metric', 'Value'], doraRows(result)),
    '',
    '## What this does not prove',
    '',
    notProvenBullets(result),
    '',
    '## Recommended next steps',
    '',
    ...(roi.aiToolCost === null
      ? ['- Configure AI tool costs so an ROI multiple can be computed.']
      : []),
    ...(result.confidence?.overall?.capsApplied?.length
      ? [`- Close the evidence gaps that capped confidence: ${result.confidence.overall.capsApplied.map((cap) => cap.reason).join('; ')}.`]
      : []),
    '- Treat any category with low confidence as a hypothesis to test, not a budget line.',
    '- Re-run after a few months of additional AI-assisted pull requests to compare trend history.',
    '',
  ];

  return `${lines.join('\n')}\n`;
}

function estimateSection(result, { id, title, formula, extra = [] }) {
  const estimate = result.estimates?.[id] ?? {};
  const currency = result.costs?.currency ?? 'USD';
  const confidence = estimate.confidence ?? null;
  const lines = [
    `### ${title}`,
    '',
    `**Method:** ${estimate.method ?? 'n/a'}`,
    '',
    `**Formula:** ${formula}`,
    '',
    `**Result:** ${formatHours(estimate.hours)} value ${money(estimate.value, currency)} - confidence ${confidenceLabel(confidence)}`,
    '',
  ];
  if (confidence?.reasons?.length) {
    lines.push(`**Confidence reductions:** ${confidence.reasons.join('; ')}.`, '');
  }
  for (const entry of extra) lines.push(entry, '');
  return lines.join('\n');
}

export function renderEngineering(result) {
  const currency = result.costs?.currency ?? 'USD';
  const sources = toArray(result.collection?.sources);
  const counts = result.collection?.counts ?? {};

  const lines = [
    '# AI ROI Audit - Engineering Report',
    '',
    '## 1. Scope and provenance',
    '',
    table(
      ['Field', 'Value'],
      [
        ['Repository', result.repository?.fullName || 'unknown'],
        ['Run id', result.run?.runId],
        ['Generated at', result.run?.generatedAt],
        ['Collection mode', result.run?.mode],
        ['Evidence SHA-256', result.run?.evidenceSha256 ?? 'not recorded'],
        ['Configuration SHA-256', result.run?.configHash ?? 'default configuration'],
        ['Configuration path', result.run?.configPath ?? 'built-in defaults'],
        ['Skill schema / tool version', `${result.schemaVersion} / ${result.toolVersion}`],
      ],
    ),
    '',
    '## 2. Data collected',
    '',
    table(
      ['Source', 'Status', 'Count', 'Detail'],
      sources.length
        ? sources.map((source) => [source.source, source.ok ? 'ok' : 'unavailable', source.count ?? 0, source.detail ?? ''])
        : [['none', 'unavailable', 0, 'the evidence bundle records no source status']],
    ),
    '',
    table(
      ['Evidence type', 'Count'],
      [
        ['Pull requests', counts.pullRequests ?? 0],
        ['Reviews', counts.reviews ?? 0],
        ['Review comments', counts.reviewComments ?? 0],
        ['PR conversation comments', counts.issueComments ?? 0],
        ['Issues', counts.issues ?? 0],
        ['Discussions', counts.discussions ?? 0],
        ['Commits', counts.commits ?? 0],
        ['Releases', counts.releases ?? 0],
        ['Workflow runs', counts.workflowRuns ?? 0],
        ['Contributors', counts.contributors ?? 0],
        ['Review threads', counts.reviewThreads ?? 0],
      ],
    ),
    '',
    ...(toArray(result.collection?.warnings).length
      ? ['**Collection warnings:**', '', ...result.collection.warnings.map((warning) => `- ${warning}`), '']
      : []),
    ...(result.workspace?.available
      ? [
          '**Workspace metadata (secondary - never used to compute value):**',
          '',
          table(
            ['Metric', 'Value'],
            [
              ['Files scanned', result.workspace.filesScanned],
              ['Scan truncated', result.workspace.truncated ? 'yes' : 'no'],
              ['Packages', result.workspace.packageCount],
              ['Projects (manifest roots)', result.workspace.projectCount],
              ['Service descriptors', result.workspace.serviceCount],
              ['Documentation files / bytes', `${result.workspace.documentation?.files ?? 0} / ${result.workspace.documentation?.bytes ?? 0}`],
              ['Test files / bytes', `${result.workspace.testSuite?.files ?? 0} / ${result.workspace.testSuite?.bytes ?? 0}`],
            ],
          ),
          '',
        ]
      : []),
    '**Pull request statistics:**',
    '',
    table(
      ['Statistic', 'Value'],
      [
        ['Pull requests', result.pullRequestStats?.total ?? 0],
        ['Merged', result.pullRequestStats?.merged ?? 0],
        ['Closed unmerged', result.pullRequestStats?.closedUnmerged ?? 0],
        ['Open', result.pullRequestStats?.open ?? 0],
        ['Merge rate', formatPercent(result.pullRequestStats?.mergeRate)],
        ['Rejection rate', formatPercent(result.pullRequestStats?.rejectionRate)],
        ['Median review cycles', result.pullRequestStats?.medianReviewCycles ?? 0],
        ['Median discussion comments', result.pullRequestStats?.medianDiscussionComments ?? 0],
        ['Median lead time', result.pullRequestStats?.medianLeadTimeHours === null ? 'not available' : formatHours(result.pullRequestStats?.medianLeadTimeHours)],
      ],
    ),
    '',
    '**Issue statistics:**',
    '',
    table(
      ['Statistic', 'Value'],
      [
        ['Issues', result.issueStats?.total ?? 0],
        ['Open / closed', `${result.issueStats?.open ?? 0} / ${result.issueStats?.closed ?? 0}`],
        ['Defect reports', result.issueStats?.defectReports ?? 0],
        ['Enhancement requests', result.issueStats?.enhancementRequests ?? 0],
        ['Incidents', result.issueStats?.incidents ?? 0],
        ['Issues referencing a PR', result.issueStats?.withLinkedPr ?? 0],
      ],
    ),
    '',
    '## 3. Attribution methodology',
    '',
    'Each identity is matched against a registry of known AI coding and review agents. Evidence is combined with a probabilistic OR (`1 - product(1 - weight)`) and capped at 95% - a single signal never proves AI involvement.',
    '',
    '**Signals used:**',
    '',
    ...toArray(result.attribution?.method).map((method) => `- ${method}`),
    '',
    '**Agents detected:**',
    '',
    table(
      ['Agent', 'Roles', 'Pull requests', 'Max confidence'],
      toArray(result.attribution?.agents).map((agent) => [
        agent.label,
        toArray(agent.roles).join(', ') || 'unknown',
        agent.pullRequests,
        agent.maxConfidence,
      ]),
    ),
    '',
    '**Commit-level attribution:**',
    '',
    `${result.attribution?.commitAttribution?.aiAttributedCommits ?? 0} of ${result.attribution?.commitAttribution?.commitsAnalyzed ?? 0} commits were attributed to an AI agent (mean confidence ${result.attribution?.commitAttribution?.meanConfidence ?? 0}).`,
    '',
    table(
      ['Agent', 'Commits', 'Max confidence'],
      toArray(result.attribution?.commitAttribution?.agents).length
        ? result.attribution.commitAttribution.agents.map((agent) => [
            agent.label,
            agent.commits,
            agent.maxConfidence,
          ])
        : [['none', 0, 0]],
    ),
    '',
    '**Unknown automation discovered:**',
    '',
    toArray(result.attribution?.unknownAgents).length
      ? table(
          ['Candidate', 'Role', 'Occurrences', 'Confidence', 'Reasons'],
          result.attribution.unknownAgents.map((agent) => [
            agent.label,
            agent.role,
            agent.occurrences,
            agent.confidence,
            toArray(agent.reasons).join('; '),
          ]),
        )
      : 'No unknown automation accounts were found beyond the known registry.',
    '',
    '**Human roles (aggregated):**',
    '',
    table(
      ['Role', 'People'],
      Object.entries(result.attribution?.humanRoles?.summary ?? {}).map(([role, count]) => [role, count]),
    ),
    '',
    `Human identities are ${result.privacy?.humanIdentitiesIncluded ? 'included because the configuration opts in' : 'aggregated into roles and not named'}. No email addresses are collected or reported.`,
    '',
    '## 4. Findings and human oversight',
    '',
    table(
      ['Finding category', 'Count'],
      Object.entries(result.findings?.summary?.byCategory ?? {}).map(([category, count]) => [category, count]),
    ),
    '',
    table(
      ['Severity', 'Count'],
      Object.entries(result.findings?.summary?.bySeverity ?? {}).map(([severity, count]) => [severity, count]),
    ),
    '',
    table(
      ['Outcome', 'Count'],
      Object.entries(result.findings?.summary?.byOutcome ?? {}).map(([outcome, count]) => [outcome, count]),
    ),
    '',
    '**Oversight metrics:**',
    '',
    table(
      ['Metric', 'Value', 'Definition'],
      [
        ['Human validation rate', formatPercent(result.findings?.summary?.humanValidationRate), 'accepted human findings / all human findings'],
        ['Human override rate', formatPercent(result.findings?.summary?.humanOverrideRate), 'rejected AI findings / all AI findings'],
        ['AI accuracy estimate', formatPercent(result.findings?.summary?.aiAccuracyEstimate), `accepted AI findings / (accepted + rejected) - ${result.findings?.summary?.aiAccuracyConfidence ?? 'very-low'} confidence`],
        ['AI findings linked to a defect', result.findings?.summary?.aiLinkedToDefects ?? 0, 'issue labelled as a defect references the PR or finding path'],
        ['Human findings linked to a defect', result.findings?.summary?.humanLinkedToDefects ?? 0, 'same rule for human findings'],
      ],
    ),
    '',
    'Findings are credit-weighted: accepted = 1, unresolved = the configured fraction, rejected = 0. Acceptance is inferred from thread resolution, later commits touching the commented file, and reply text; every outcome records its evidence in the JSON output.',
    '',
    '## 5. Value models',
    '',
    `All hour-based values use the blended rate **${result.costs?.blendedHourlyRate ?? 0} ${currency}/hour** over a **${result.costs?.windowMonths ?? 0}-month** evidence window.`,
    '',
    estimateSection(result, {
      id: 'engineering',
      title: '5.1 Engineering effort avoided',
      formula:
        'sum over AI-assisted PRs of expectedManualHours(PR) x min(maxAiLeverage, codingLeverage*codingConfidence + reviewLeverage*reviewConfidence) x calibrationFactor x blendedRate',
      extra: [
        '**Expected manual hours per PR** use files changed, distinct modules, review cycles and comment volume - never lines of code.',
        '',
        table(
          ['PR', 'Expected manual hours', 'Files', 'Modules', 'Review cycles', 'Comments', 'Credited leverage', 'Hours saved'],
          topPullRequests(result).map((pr) => [
            pr.pullRequestNumber,
            pr.expectedManualHours,
            pr.complexityInputs?.filesChanged ?? 0,
            pr.complexityInputs?.modules ?? 0,
            pr.complexityInputs?.reviewCycles ?? 0,
            pr.complexityInputs?.commentCount ?? 0,
            pr.leverage,
            pr.hoursSaved,
          ]),
        ),
        `_Showing the top ${Math.min(5, toArray(result.estimates?.engineering?.perPullRequest).length)} of ${toArray(result.estimates?.engineering?.perPullRequest).length} contributing pull requests._`,
      ],
    }),
    estimateSection(result, {
      id: 'review',
      title: '5.2 Review effort avoided',
      formula:
        'sum over AI findings of effortPerFindingHours(category) x severityMultiplier(severity) x outcomeCredit x attributionConfidence x blendedRate',
    }),
    estimateSection(result, {
      id: 'testing',
      title: '5.3 Testing effort avoided',
      formula:
        'sum over AI-authored test/mock/fixture files of hoursPerFile x codingAttributionConfidence x calibrationFactor x blendedRate',
      extra: [
        `Contributing pull requests: ${toArray(result.estimates?.testing?.contributions).length}.`,
      ],
    }),
    estimateSection(result, {
      id: 'documentation',
      title: '5.4 Documentation effort avoided',
      formula:
        'sum over AI-authored documentation files of hoursPerDocType x codingAttributionConfidence x calibrationFactor x blendedRate',
      extra: [
        `By document type: ${
          Object.entries(result.estimates?.documentation?.byType ?? {})
            .map(([type, hours]) => `${type} ${formatHours(hours)}`)
            .join(', ') || 'none'
        }.`,
      ],
    }),
    estimateSection(result, {
      id: 'defectPrevention',
      title: '5.5 Defect cost avoided',
      formula:
        'sum over AI findings of severityValue(severity) x defectProbability(category) x outcomeCredit x attributionConfidence x linkedDefectBoost',
      extra: [
        `AI-attributed defect value ${money(result.estimates?.defectPrevention?.value, currency)}; human-review comparison ${money(result.estimates?.defectPrevention?.humanComparisonValue, currency)}; combined ${money(result.estimates?.defectPrevention?.combinedReviewValue, currency)}. Only the AI-attributed part enters the ROI total.`,
      ],
    }),
    estimateSection(result, {
      id: 'delivery',
      title: '5.6 Delivery acceleration',
      formula:
        'max(0, medianLeadTime(before) - medianLeadTime(after)) x AI-assisted merged PRs after adoption x calibrationFactor x adoptionConfidence x blendedRate',
      extra: [
        `Adoption: ${result.estimates?.delivery?.adoptionDate ?? 'unknown'} (${result.estimates?.delivery?.adoptionBasis ?? 'n/a'}; confidence ${result.estimates?.delivery?.adoptionConfidence ?? 0}).`,
        `Lead time before ${formatHours(result.estimates?.delivery?.leadTime?.beforeHours)} vs after ${formatHours(result.estimates?.delivery?.leadTime?.afterHours)} - ${result.estimates?.delivery?.leadTime?.reason ?? ''}`,
        '',
        table(['DORA-style metric', 'Value'], doraRows(result)),
      ],
    }),
    '## 6. Cost model',
    '',
    table(
      ['Tool', 'Amount', 'Period', 'Annualised', 'Attributed to window'],
      toArray(result.costs?.breakdown).length
        ? result.costs.breakdown.map((tool) => [
            tool.label,
            money(tool.amount, currency),
            tool.period,
            money(tool.annualised, currency),
            money(tool.attributed, currency),
          ])
        : [['none configured', '-', '-', '-', '-']],
    ),
    '',
    `Cost basis: ${result.costs?.basis ?? 'n/a'}.`,
    '',
    '## 7. ROI summary',
    '',
    table(
      ['Line', 'Hours', 'Value'],
      [
        ...toArray(result.roi?.categories).map((category) => [
          category.label,
          category.hours ? formatHours(category.hours) : '-',
          money(category.value, currency),
        ]),
        ['**Total value created**', `**${formatHours(result.roi?.totalHours)}**`, `**${money(result.roi?.totalValue, currency)}**`],
        ['AI tool cost', '-', result.roi?.aiToolCost === null ? 'not configured' : money(result.roi.aiToolCost, currency)],
        ['**Net estimated benefit**', '-', `**${money(result.roi?.netBenefit, currency)}**`],
        ['ROI multiple', '-', result.roi?.roiMultiple === null ? 'withheld' : `${result.roi.roiMultiple}x`],
        ['ROI percentage', '-', result.roi?.roiPercentage === null ? 'withheld' : formatPercent(result.roi.roiPercentage)],
      ],
    ),
    '',
    '## 8. Confidence',
    '',
    `**Overall:** ${confidenceLabel(result.confidence?.overall)}`,
    '',
    table(
      ['Factor', 'Weight', 'Score', 'Reason'],
      toArray(result.confidence?.overall?.factors).map((factor) => [
        factor.label,
        factor.weight,
        `${round(factor.score * 100, 1)}/100`,
        factor.reason,
      ]),
    ),
    '',
    ...(toArray(result.confidence?.overall?.capsApplied).length
      ? [
          `**Caps applied:** ${result.confidence.overall.capsApplied.map((cap) => `${cap.reason} (max ${cap.cap})`).join('; ')}.`,
          '',
        ]
      : []),
    table(
      ['Estimate', 'Confidence', 'Band'],
      Object.entries(result.confidence?.estimates ?? {}).map(([id, estimate]) => [
        id,
        `${estimate.score}/100`,
        estimate.bandLabel,
      ]),
    ),
    '',
    '## 9. Assumptions',
    '',
    ...toArray(result.assumptions).map((assumption, index) => `${index + 1}. ${assumption}`),
    '',
    '## 10. Limitations - what this does not prove',
    '',
    ...toArray(result.limitations).map((limitation) => `- ${limitation}`),
    '',
    '## 11. Reproducibility',
    '',
    '- Re-running the audit with the same evidence bundle, configuration, run id and fixed clock (`--now`) produces byte-identical reports; the clock also feeds repository-maturity confidence.',
    `- Evidence hash: \`${result.run?.evidenceSha256 ?? 'not recorded'}\``,
    `- Configuration hash: \`${result.run?.configHash ?? 'default'}\``,
    '',
  ];

  return `${lines.join('\n')}\n`;
}

export function renderJson(result) {
  return `${JSON.stringify(result, null, 2)}\n`;
}
