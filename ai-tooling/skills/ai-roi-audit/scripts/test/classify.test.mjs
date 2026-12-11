import test from 'node:test';
import assert from 'node:assert/strict';
import {
  classifyDocFile,
  classifyFinding,
  classifyFindingOutcome,
  inferAdoptionDate,
  isFixturePath,
  isMockPath,
  isTestPath,
  medianLeadTimeHours,
  outcomeCredit,
  rankReviewSources,
} from '../lib/classify.mjs';

test('security findings outrank style and get critical severity', () => {
  const finding = classifyFinding('Security: SQL injection in the query builder; sanitize the input.');
  assert.equal(finding.category, 'security');
  assert.equal(finding.severity, 'critical');
});

test('reliability and style findings classify correctly', () => {
  assert.equal(classifyFinding('Potential null dereference when the cache misses.').category, 'reliability');
  assert.equal(classifyFinding('Style nit: prefer const.').category, 'style');
  assert.equal(classifyFinding('Style nit: prefer const.').severity, 'low');
  assert.equal(classifyFinding('Performance: this is O(n^2).').category, 'performance');
  assert.equal(classifyFinding('Tests are missing for this branch.').category, 'testing');
});

test('an unremarkable comment falls back to maintainability without crashing', () => {
  const finding = classifyFinding('Looks fine to me.');
  assert.equal(finding.category, 'maintainability');
  assert.equal(finding.severity, 'medium');
});

test('outcome: resolved thread with a later change is accepted', () => {
  const outcome = classifyFindingOutcome({
    comment: { path: 'src/a.ts', body: 'bug' },
    thread: { isResolved: true, path: 'src/a.ts', comments: [{ body: 'bug' }] },
    laterCommits: [{ files: ['src/a.ts'] }],
  });
  assert.equal(outcome.outcome, 'accepted');
  assert.ok(outcome.confidence >= 0.8);
});

test('outcome: explicit rejection wins over a coincidental later change', () => {
  const outcome = classifyFindingOutcome({
    comment: { path: 'src/a.ts', body: 'style' },
    thread: {
      isResolved: true,
      path: 'src/a.ts',
      comments: [{ body: 'style' }, { body: "Won't fix - by design" }],
    },
    laterCommits: [{ files: ['src/a.ts'] }],
  });
  assert.equal(outcome.outcome, 'rejected');
});

test('outcome: an unanswered finding does not accept itself', () => {
  const comment = {
    path: 'src/a.ts',
    body: 'This must be fixed before merge',
    createdAt: '2026-01-01T00:00:00Z',
  };
  const outcome = classifyFindingOutcome({
    comment,
    thread: { isResolved: false, path: 'src/a.ts', comments: [comment] },
    laterCommits: [],
  });
  assert.equal(outcome.outcome, 'unresolved');
});

test('outcome: explicit rejection outranks a later change on an open thread', () => {
  const outcome = classifyFindingOutcome({
    comment: { path: 'src/a.ts', body: 'style', createdAt: '2026-01-01T00:00:00Z' },
    thread: {
      isResolved: false,
      path: 'src/a.ts',
      comments: [
        { body: 'style', createdAt: '2026-01-01T00:00:00Z' },
        { body: "Won't fix - by design", createdAt: '2026-01-02T00:00:00Z' },
      ],
    },
    laterCommits: [{ files: ['src/a.ts'] }],
  });
  assert.equal(outcome.outcome, 'rejected');
});

test('outcome: the finding author withdrawing its own finding blocks credit', () => {
  const author = { login: 'demo-greptile[bot]' };
  const outcome = classifyFindingOutcome({
    comment: { path: 'src/a.ts', body: 'bug', author, createdAt: '2026-01-01T00:00:00Z' },
    thread: {
      isResolved: false,
      path: 'src/a.ts',
      comments: [
        { body: 'bug', author, createdAt: '2026-01-01T00:00:00Z' },
        { body: 'False positive, not an issue', author, createdAt: '2026-01-02T00:00:00Z' },
      ],
    },
    laterCommits: [{ files: ['src/a.ts'] }],
  });
  assert.equal(outcome.outcome, 'rejected');
});

test('outcome: the finding author confirming its own fix is not independent evidence', () => {
  const author = { login: 'demo-greptile[bot]' };
  const outcome = classifyFindingOutcome({
    comment: { path: 'src/a.ts', body: 'bug', author, createdAt: '2026-01-01T00:00:00Z' },
    thread: {
      isResolved: false,
      path: 'src/a.ts',
      comments: [
        { body: 'bug', author, createdAt: '2026-01-01T00:00:00Z' },
        { body: 'Fixed in abc123', author, createdAt: '2026-01-02T00:00:00Z' },
      ],
    },
    laterCommits: [],
  });
  assert.equal(outcome.outcome, 'unresolved');
});

test('outcome: unresolved thread without changes earns partial credit', () => {
  const outcome = classifyFindingOutcome({
    comment: { path: 'src/a.ts', body: 'x' },
    thread: { isResolved: false, path: 'src/a.ts', comments: [{ body: 'x' }] },
    laterCommits: [],
  });
  assert.equal(outcome.outcome, 'unresolved');
  assert.equal(outcomeCredit('unresolved', { unresolvedCreditFactor: 0.25 }), 0.25);
  assert.equal(outcomeCredit('rejected'), 0);
  assert.equal(outcomeCredit('accepted'), 1);
});

test('outcome: no data is unknown, not accepted', () => {
  const outcome = classifyFindingOutcome({ comment: { body: 'x' }, thread: null });
  assert.equal(outcome.outcome, 'unknown');
  assert.ok(outcomeCredit(outcome.outcome) < 0.25);
});

test('file classifiers recognise tests, mocks, fixtures and docs', () => {
  assert.ok(isTestPath('src/api/validate.test.ts'));
  assert.ok(isTestPath('tests/integration/login.py'));
  assert.ok(isTestPath('src/main/java/com/example/FooTest.java'));
  assert.ok(!isTestPath('src/api/validate.ts'));
  assert.ok(isMockPath('src/mocks/user-service.ts'));
  assert.ok(isMockPath('__mocks__/fs.js'));
  assert.ok(isFixturePath('src/fixtures/invalid-payload.json'));
  assert.ok(isFixturePath('testdata/golden/output.txt'));

  assert.equal(classifyDocFile('README.md'), 'readme');
  assert.equal(classifyDocFile('CHANGELOG.md'), 'changelog');
  assert.equal(classifyDocFile('docs/adr/0001-use-x.md'), 'architecture');
  assert.equal(classifyDocFile('CONTRIBUTING.md'), 'onboarding');
  assert.equal(classifyDocFile('docs/openapi.yaml'), 'api');
  assert.equal(classifyDocFile('src/index.ts'), null);
});

test('adoption date inference is conservative', () => {
  const none = inferAdoptionDate([]);
  assert.equal(none.date, null);

  const few = inferAdoptionDate([
    { mergedAt: '2026-03-01T00:00:00Z', aiInvolved: true },
    { mergedAt: '2026-03-02T00:00:00Z', aiInvolved: true },
  ]);
  assert.equal(few.confidence, 0.3);

  const many = inferAdoptionDate(
    Array.from({ length: 20 }, (_, index) => ({
      mergedAt: new Date(Date.UTC(2026, 2, 1 + index)).toISOString(),
      aiInvolved: true,
    })),
  );
  assert.ok(many.date);
  assert.equal(many.confidence, 0.55);
});

test('median lead time ignores unmerged pull requests', () => {
  const median = medianLeadTimeHours([
    { createdAt: '2026-01-01T00:00:00Z', mergedAt: '2026-01-01T10:00:00Z' },
    { createdAt: '2026-01-01T00:00:00Z', mergedAt: '2026-01-02T00:00:00Z' },
    { createdAt: '2026-01-01T00:00:00Z', mergedAt: null },
  ]);
  assert.equal(median, 17);
});

test('median lead time is unavailable without valid samples but keeps a real zero', () => {
  assert.equal(medianLeadTimeHours([]), null);
  assert.equal(medianLeadTimeHours([{ createdAt: '2026-01-01T00:00:00Z', mergedAt: null }]), null);
  assert.equal(
    medianLeadTimeHours([
      { createdAt: '2026-01-01T00:00:00Z', mergedAt: '2026-01-01T00:00:00Z' },
    ]),
    0,
  );
});

test('review source ranking aggregates outcomes per source', () => {
  const ranking = rankReviewSources([
    { sourceId: 'greptile', sourceLabel: 'Greptile', sourceKind: 'ai', outcome: 'accepted', hours: 2, defectValue: 100, confidence: 0.8 },
    { sourceId: 'greptile', sourceLabel: 'Greptile', sourceKind: 'ai', outcome: 'rejected', hours: 0, defectValue: 0, confidence: 0.6 },
    { sourceId: 'human-reviewers', sourceLabel: 'Human reviewers', sourceKind: 'human', outcome: 'accepted', hours: 1, defectValue: 50, confidence: 0.9 },
  ]);
  const greptile = ranking.find((entry) => entry.sourceId === 'greptile');
  assert.equal(greptile.findings, 2);
  assert.equal(greptile.accepted, 1);
  assert.equal(greptile.rejected, 1);
  assert.equal(greptile.acceptedRate, 50);
  assert.equal(greptile.hours, 2);
});
