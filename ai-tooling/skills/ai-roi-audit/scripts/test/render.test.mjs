import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { renderEngineering, renderExecutive, renderJson } from '../lib/render.mjs';
import { runAudit } from '../lib/roi.mjs';
import { deepMerge, DEFAULT_CONFIG } from '../lib/config.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const bundle = JSON.parse(
  readFileSync(path.resolve(here, '../../examples/evidence-export.example.json'), 'utf8'),
);
const config = deepMerge(DEFAULT_CONFIG, {
  deliveryModel: { minSampleSize: 2 },
  aiToolCosts: { period: 'monthly', monthsInWindow: 3, tools: [{ id: 'copilot', amount: 100 }] },
});
const now = new Date('2026-06-30T12:00:00Z');
const result = runAudit({ bundle, config, now, runId: 'run-render' });

test('executive report is concise and carries the required caveat sections', () => {
  const markdown = renderExecutive(result);
  assert.ok(markdown.startsWith('# AI ROI Audit - Executive Summary'));
  assert.ok(markdown.includes('## What this does not prove'));
  assert.ok(markdown.includes('## Recommended next steps'));
  assert.ok(markdown.includes('## Review effectiveness'));
  assert.ok(markdown.includes('## Human oversight'));
  assert.ok(markdown.includes('These are evidence-based estimates'));
  assert.ok(markdown.length < 12_000, 'executive report should stay short');
});

test('engineering report documents every model and the confidence engine', () => {
  const markdown = renderEngineering(result);
  for (const heading of [
    '## 1. Scope and provenance',
    '## 2. Data collected',
    '## 3. Attribution methodology',
    '## 4. Findings and human oversight',
    '## 5. Value models',
    '### 5.1 Engineering effort avoided',
    '### 5.2 Review effort avoided',
    '### 5.3 Testing effort avoided',
    '### 5.4 Documentation effort avoided',
    '### 5.5 Defect cost avoided',
    '### 5.6 Delivery acceleration',
    '## 6. Cost model',
    '## 7. ROI summary',
    '## 8. Confidence',
    '## 9. Assumptions',
    '## 10. Limitations - what this does not prove',
    '## 11. Reproducibility',
  ]) {
    assert.ok(markdown.includes(heading), `missing ${heading}`);
  }
  assert.ok(markdown.includes('never lines of code'));
  assert.ok(markdown.includes('Not configured') || markdown.includes('Cost basis'));
});

test('reproducibility requirements include the fixed clock', () => {
  const markdown = renderEngineering(result);
  assert.ok(markdown.includes('fixed clock (`--now`)'), 'the clock must be pinned for byte-identical reports');
});

test('delivery formula includes adoption confidence', () => {
  const markdown = renderEngineering(result);
  assert.ok(
    markdown.includes('x calibrationFactor x adoptionConfidence x blendedRate'),
    'the displayed delivery formula must reproduce the estimate',
  );
});

test('executive review table preserves unknown and automation source kinds', () => {
  const withAnonymous = {
    ...bundle,
    reviewComments: [
      ...bundle.reviewComments,
      {
        pullRequestNumber: 104,
        kind: 'review-comment',
        author: null,
        body: 'Maintainability: extract the duplicated branch into a helper.',
        createdAt: '2026-04-05T10:00:00.000Z',
        path: 'src/parser/index.ts',
        line: 120,
        isThreadResolved: false,
      },
    ],
  };
  const rendered = renderExecutive(runAudit({ bundle: withAnonymous, config, now, runId: 'run-kinds' }));
  assert.ok(rendered.includes('| Unclassified automation | Automation |'), 'automation is not AI');
  assert.ok(rendered.includes('| Unknown review source | Unknown |'), 'unknown is not AI');
});

test('json report is valid, complete and round-trips', () => {
  const json = renderJson(result);
  const parsed = JSON.parse(json);
  assert.equal(parsed.run.runId, 'run-render');
  assert.equal(parsed.schemaVersion, '1.0.0');
  assert.ok(Array.isArray(parsed.roi.categories));
  assert.equal(parsed.roi.categories.length, 6);
  assert.ok(parsed.confidence.overall.factors.length === 5);
  assert.equal(json, `${JSON.stringify(parsed, null, 2)}\n`);
});

test('rendered reports contain no bot logins or email addresses', () => {
  for (const text of [renderExecutive(result), renderEngineering(result), renderJson(result)]) {
    assert.ok(!/\[bot\]/.test(text), 'bot logins must not leak into reports');
    assert.ok(!/@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/.test(text), 'email addresses must not leak into reports');
  }
});

test('rendering is deterministic for a fixed run', () => {
  const second = runAudit({ bundle, config, now, runId: 'run-render' });
  assert.equal(renderExecutive(result), renderExecutive(second));
  assert.equal(renderEngineering(result), renderEngineering(second));
  assert.equal(renderJson(result), renderJson(second));
});

test('engineering report states when estimates are unavailable rather than inventing them', () => {
  const empty = {
    repository: { fullName: 'example-org/empty-repo' },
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
  const emptyResult = runAudit({ bundle: empty, config, now, runId: 'run-empty-render' });
  const markdown = renderEngineering(emptyResult);
  assert.ok(markdown.includes('not available'));
  assert.ok(markdown.includes('| Median lead time | not available |'), 'an empty cohort has no lead time');
  assert.ok(markdown.includes('No unknown automation accounts'));
  assert.ok(markdown.includes('## 11. Reproducibility'));
});
