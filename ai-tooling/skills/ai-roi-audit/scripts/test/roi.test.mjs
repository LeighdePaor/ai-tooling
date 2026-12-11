import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  appendHistory,
  codingLeverage,
  createRunId,
  estimateExpectedManualHours,
  findLinkedDefects,
  historyEntry,
  runAudit,
} from '../lib/roi.mjs';
import { deepMerge, DEFAULT_CONFIG, resolveBlendedRate } from '../lib/config.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const bundle = JSON.parse(
  readFileSync(path.resolve(here, '../../examples/evidence-export.example.json'), 'utf8'),
);
const config = deepMerge(DEFAULT_CONFIG, {
  deliveryModel: { minSampleSize: 2 },
});
const now = new Date('2026-06-30T12:00:00Z');

function audit(overrides = {}) {
  return runAudit({ bundle, config, now, runId: 'run-test', ...overrides });
}

test('expected manual hours grow with files, modules and review cycles but not line counts', () => {
  const small = estimateExpectedManualHours(
    { files: [{ path: 'src/a.ts' }], changedFiles: 1 },
    { reviewCycles: 0, commentCount: 0 },
    config,
  );
  const larger = estimateExpectedManualHours(
    {
      files: [{ path: 'src/a.ts' }, { path: 'src/b.ts' }, { path: 'lib/c.ts' }],
      changedFiles: 3,
    },
    { reviewCycles: 2, commentCount: 5 },
    config,
  );
  assert.ok(larger.hours > small.hours);
  assert.equal(small.inputs.filesChanged, 1);

  // Line counts are ignored: a PR with huge additions but one file scores the same.
  const withLines = estimateExpectedManualHours(
    { files: [{ path: 'src/a.ts', additions: 100000, deletions: 90000 }], changedFiles: 1 },
    { reviewCycles: 0, commentCount: 0 },
    config,
  );
  assert.equal(withLines.hours, small.hours);
});

test('expected manual hours are capped', () => {
  const capped = deepMerge(config, { effortModel: { maxPrHours: 20 } });
  const files = Array.from({ length: 500 }, (_, index) => ({ path: `src/module${index}/file${index}.ts` }));
  const estimate = estimateExpectedManualHours(
    { files, changedFiles: files.length },
    { reviewCycles: 100, commentCount: 1000 },
    capped,
  );
  assert.equal(estimate.hours, 20);
});

test('AI leverage is capped and calibration reduces it', () => {
  const uncapped = codingLeverage({ codingConfidence: 1, reviewConfidence: 1 }, config);
  assert.equal(uncapped.capApplied, false);
  assert.ok(uncapped.capped <= config.effortModel.maxAiLeverage);
  assert.equal(uncapped.credited, Math.round(uncapped.capped * config.effortModel.calibrationFactor * 10000) / 10000);

  const tight = deepMerge(config, { effortModel: { maxAiLeverage: 0.2 } });
  const capped = codingLeverage({ codingConfidence: 1, reviewConfidence: 1 }, tight);
  assert.equal(capped.capApplied, true);
  assert.equal(capped.capped, 0.2);

  const none = codingLeverage({ codingConfidence: 0, reviewConfidence: 0 }, config);
  assert.equal(none.credited, 0);
});

test('run id is timestamped, keeps milliseconds and is stable for a given clock', () => {
  assert.equal(createRunId(now), 'run-20260630T120000000Z');
  assert.equal(createRunId(new Date('2026-01-02T03:04:05.006Z')), 'run-20260102T030405006Z');
  assert.notEqual(
    createRunId(new Date('2026-01-02T03:04:05.006Z')),
    createRunId(new Date('2026-01-02T03:04:05.007Z')),
  );
});

test('the audit is reproducible for the same evidence, config, clock and run id', () => {
  assert.deepEqual(audit(), audit());
});

test('the audit reports all required artefacts and sections', () => {
  const result = audit();
  assert.equal(result.run.runId, 'run-test');
  assert.equal(result.repository.fullName, 'example-org/example-repo');
  assert.equal(result.roi.categories.length, 6);
  assert.ok(result.roi.totalValue > 0);
  assert.ok(result.roi.totalHours > 0);
  assert.equal(result.roi.aiToolCost, null, 'default config has no tool costs');
  assert.equal(result.roi.roiMultiple, null);
  assert.equal(result.roi.roiPercentage, null);
  assert.equal(result.roi.netBenefit, null);
  assert.equal(result.roi.grossValueOnly, true);
  assert.ok(result.confidence.overall.score <= config.confidence.caps.smallSample);
  assert.ok(result.limitations.length >= 5);
  assert.ok(result.assumptions.length >= 5);
  assert.equal(result.secondaryMetadata.linesOfCode, null);
  assert.equal(result.secondaryMetadata.storyPoints, null);
  assert.equal(result.secondaryMetadata.percentAiWritten, null);
  assert.equal(result.findings.summary.aiAccepted + result.findings.summary.aiRejected + result.findings.summary.aiUnresolved + result.findings.summary.aiUnknown, result.findings.summary.aiFindings);
});

test('ROI multiple and percentage appear only when a cost basis exists', () => {
  const withCosts = deepMerge(config, {
    aiToolCosts: { period: 'monthly', monthsInWindow: 2, tools: [{ id: 'copilot', amount: 100 }] },
  });
  const result = runAudit({ bundle, config: withCosts, now, runId: 'run-cost' });
  assert.equal(result.roi.aiToolCost, 200);
  assert.equal(result.roi.roiMultiple, Math.round((result.roi.totalValue / 200) * 100) / 100);
  assert.equal(result.roi.roiPercentage, Math.round(((result.roi.totalValue - 200) / 200) * 1000) / 10);
  assert.equal(result.roi.netBenefit, Math.round((result.roi.totalValue - 200) * 100) / 100);
});

test('blended rate enters every hour-based value', () => {
  const rate = resolveBlendedRate(config);
  const result = audit();
  const engineering = result.roi.categories.find((category) => category.id === 'engineering');
  const expected = engineering.hours * rate;
  assert.ok(Math.abs(engineering.value - expected) <= 1, `${engineering.value} vs ${expected}`);
});

test('an empty repository yields zero estimates and low confidence, not invented savings', () => {
  const empty = {
    repository: {},
    pullRequests: [],
    commits: [],
    reviews: [],
    reviewComments: [],
    issueComments: [],
    issues: [],
    releases: [],
    workflowRuns: [],
    collection: { mode: 'offline', sources: [], warnings: [] },
  };
  const result = runAudit({ bundle: empty, config, now, runId: 'run-empty' });
  assert.equal(result.roi.totalValue, 0);
  assert.equal(result.roi.totalHours, 0);
  assert.ok(result.confidence.overall.score <= config.confidence.caps.noPullRequests);
});

test('thread replies are not counted as extra findings', () => {
  const withReplies = {
    ...bundle,
    reviewThreads: [
      {
        pullRequestNumber: 12,
        path: 'src/a.ts',
        line: 4,
        isResolved: false,
        comments: [
          { author: { login: 'demo-greptile[bot]' }, body: 'This must be fixed', createdAt: '2026-01-01T00:00:00Z' },
          { author: { login: 'octo-dev' }, body: 'Thanks, fixed', createdAt: '2026-01-02T00:00:00Z' },
        ],
      },
    ],
    reviewComments: [
      {
        pullRequestNumber: 12,
        kind: 'review-comment',
        author: { login: 'demo-greptile[bot]' },
        body: 'This must be fixed',
        createdAt: '2026-01-01T00:00:00Z',
        path: 'src/a.ts',
        commentIndex: 0,
      },
      {
        pullRequestNumber: 12,
        kind: 'review-comment',
        author: { login: 'octo-dev' },
        body: 'Thanks, fixed',
        createdAt: '2026-01-02T00:00:00Z',
        path: 'src/a.ts',
        commentIndex: 1,
      },
    ],
  };
  const result = runAudit({ bundle: withReplies, config, now, runId: 'run-replies' });
  const forPr = result.findings.items.filter((finding) => finding.pullRequestNumber === 12);
  assert.equal(forPr.length, 1);
  assert.ok(forPr[0].outcomeEvidence.length > 0, 'outcome evidence is exported');
  // The reply must change the original finding's classification, not just exist.
  assert.equal(forPr[0].outcome, 'accepted');
  assert.equal(forPr[0].credit, 1);
});

test('removed files earn no testing or documentation credit', () => {
  const removed = {
    ...bundle,
    pullRequests: [
      {
        number: 99,
        author: { login: 'demo-copilot[bot]', type: 'Bot' },
        body: 'Generated by Copilot',
        files: [
          { path: 'src/__tests__/a.test.ts', changeType: 'removed' },
          { path: 'docs/README.md', changeType: 'removed' },
        ],
        changedFiles: 2,
      },
    ],
    reviews: [],
    reviewComments: [],
    issueComments: [],
    commits: [],
  };
  const result = runAudit({ bundle: removed, config, now, runId: 'run-removed' });
  const testing = result.roi.categories.find((category) => category.id === 'testing');
  const documentation = result.roi.categories.find((category) => category.id === 'documentation');
  assert.equal(testing.hours, 0);
  assert.equal(documentation.hours, 0);
});

test('a defect link requires a complete path reference', () => {
  const finding = { pullRequestNumber: 7, path: 'src/a.ts' };
  const issue = (body) => ({ number: 1, title: 'Bug: parser crash', labels: ['bug'], body });

  assert.equal(findLinkedDefects([issue('Reproduced in test/src/a.ts at line 3')], finding).length, 0);
  assert.equal(findLinkedDefects([issue('Reproduced in src/a.ts at line 3')], finding).length, 1);
  assert.equal(findLinkedDefects([issue('Fixed by #7')], finding).length, 1, 'explicit PR references stay eligible');
});

test('file coverage is checked on coding-attributed pull requests', () => {
  const mixed = {
    ...bundle,
    pullRequests: [
      {
        number: 101,
        author: { login: 'demo-copilot[bot]', type: 'Bot' },
        body: 'Generated by Copilot',
        files: [],
        changedFiles: 0,
      },
      {
        number: 102,
        author: { login: 'octo-dev', type: 'User' },
        files: [{ path: 'src/human.ts' }],
        changedFiles: 1,
      },
    ],
    reviews: [],
    reviewComments: [],
    issueComments: [],
    commits: [],
  };
  const missing = runAudit({ bundle: mixed, config, now, runId: 'run-has-files' });
  assert.ok(
    missing.confidence.estimates.testing.reasons.includes('no changed-file data was collected'),
    'an unrelated human PR with files must not remove the missing-file cap',
  );

  const withAiFiles = {
    ...mixed,
    pullRequests: [
      { ...mixed.pullRequests[0], files: [{ path: 'src/ai.ts' }], changedFiles: 1 },
      mixed.pullRequests[1],
    ],
  };
  const covered = runAudit({ bundle: withAiFiles, config, now, runId: 'run-has-files-covered' });
  assert.ok(
    !covered.confidence.estimates.testing.reasons.includes('no changed-file data was collected'),
    'files on the coding-attributed PR satisfy the cap',
  );
});

const emptyBundle = {
  repository: {},
  pullRequests: [],
  commits: [],
  reviews: [],
  reviewComments: [],
  issueComments: [],
  issues: [],
  releases: [],
  workflowRuns: [],
  collection: { mode: 'offline', sources: [], warnings: [] },
};

test("a squash commit's coding evidence is attached to its pull request", () => {
  const squashBundle = {
    ...emptyBundle,
    pullRequests: [
      {
        number: 7,
        author: { login: 'octo-dev', type: 'User' },
        mergeCommit: 'squash7',
        files: [{ path: 'src/a.ts' }],
        changedFiles: 1,
      },
    ],
    commits: [
      {
        sha: 'squash7',
        author: { login: 'octo-dev', type: 'User' },
        message: 'feat: x\n\nGenerated with [Claude Code]',
      },
    ],
  };
  const result = runAudit({ bundle: squashBundle, config, now, runId: 'run-squash' });
  const engineering = result.estimates.engineering;
  const attributed = engineering.perPullRequest.find((entry) => entry.pullRequestNumber === 7);
  assert.ok(attributed, 'the PR receives the squash commit attribution');
  assert.ok(attributed.codingConfidence > 0);
  assert.ok(engineering.hours > 0);
  // Counted once, through the PR - not again as an unlinked commit.
  assert.equal(engineering.commitFallback.aiAttributedCommits, 0);
  // The report-level aggregates are rebuilt after the squash attribution.
  assert.equal(result.attribution.summary.pullRequestsWithCodingAgent, 1);
  assert.ok(result.attribution.agents.some((agent) => agent.agentId === 'claude-code'));
});

test('a commit linked to a missing PR stays in the unlinked attribution metadata', () => {
  const missingPrBundle = {
    ...emptyBundle,
    pullRequests: [{ number: 1, author: { login: 'octo-dev', type: 'User' }, files: [], changedFiles: 0 }],
    commits: [
      {
        sha: 'c1',
        pullRequestNumber: 99,
        author: { login: 'octo-dev', type: 'User' },
        message: 'Generated with [Claude Code]',
      },
    ],
  };
  const result = runAudit({ bundle: missingPrBundle, config, now, runId: 'run-missing-pr' });
  const fallback = result.estimates.engineering.commitFallback;
  assert.equal(fallback.unlinkedCommitsAnalyzed, 1);
  assert.equal(fallback.aiAttributedCommits, 1);
});

test('unlinked AI commits are attribution evidence, not engineering value', () => {
  const commitOnlyBundle = {
    ...emptyBundle,
    commits: [
      { sha: 'c1', author: { login: 'octo-dev', type: 'User' }, message: 'Generated with [Claude Code]' },
      { sha: 'c2', author: { login: 'octo-dev', type: 'User' }, message: 'Made-with: Cursor' },
    ],
  };
  const result = runAudit({ bundle: commitOnlyBundle, config, now, runId: 'run-commits' });
  const engineering = result.estimates.engineering;
  assert.equal(engineering.hours, 0);
  assert.equal(engineering.commitFallback.aiAttributedCommits, 2);
  assert.equal(engineering.commitFallback.creditedHours, 0);
});

test('history appends newest entries and honours the limit', () => {
  assert.deepEqual(appendHistory(null, { runId: 'a' }, { limit: 2 }), {
    schemaVersion: '1.0.0',
    updatedAt: undefined,
    entries: [{ runId: 'a' }],
  });
  const history = appendHistory(
    { entries: [{ runId: 'a' }, { runId: 'b' }] },
    { runId: 'c', generatedAt: '2026-06-30T12:00:00Z' },
    { limit: 2 },
  );
  assert.deepEqual(history.entries.map((entry) => entry.runId), ['b', 'c']);
});

test('history entries contain no raw evidence or identities', () => {
  const entry = historyEntry(audit());
  const serialised = JSON.stringify(entry);
  assert.ok(!serialised.includes('octo-dev'));
  assert.ok(!serialised.includes('maint-lead'));
  assert.ok(!serialised.includes('@'));
  assert.equal(entry.repository, 'example-org/example-repo');
});
