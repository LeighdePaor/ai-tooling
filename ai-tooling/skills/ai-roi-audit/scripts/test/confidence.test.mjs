import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { bandFor, computeConfidence, computeEstimateConfidences } from '../lib/confidence.mjs';
import { attributeRepository } from '../lib/agents.mjs';
import { deepMerge, DEFAULT_CONFIG } from '../lib/config.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const bundle = JSON.parse(
  readFileSync(path.resolve(here, '../../examples/evidence-export.example.json'), 'utf8'),
);
const config = deepMerge(DEFAULT_CONFIG, {
  deliveryModel: { minSampleSize: 2 },
});

test('bands map scores to labels', () => {
  assert.equal(bandFor(80).id, 'high');
  assert.equal(bandFor(60).id, 'medium');
  assert.equal(bandFor(30).id, 'low');
  assert.equal(bandFor(0).id, 'very-low');
});

test('confidence is deterministic for the same bundle, config and clock', () => {
  const attribution = attributeRepository(bundle);
  const first = computeConfidence(bundle, attribution, config, {
    adoptionDate: '2026-03-05T14:00:00.000Z',
    now: new Date('2026-06-30T12:00:00Z'),
  });
  const second = computeConfidence(bundle, attribution, config, {
    adoptionDate: '2026-03-05T14:00:00.000Z',
    now: new Date('2026-06-30T12:00:00Z'),
  });
  assert.deepEqual(first, second);
  assert.ok(first.score > 0 && first.score <= 100);
  assert.equal(first.factors.length, 5);
});

test('missing review data caps confidence', () => {
  const sparse = {
    ...bundle,
    reviews: [],
    reviewComments: [],
    reviewThreads: [],
  };
  const attribution = attributeRepository(sparse);
  const confidence = computeConfidence(sparse, attribution, config, {
    now: new Date('2026-06-30T12:00:00Z'),
  });
  assert.ok(confidence.score <= config.confidence.caps.noReviews);
  assert.ok(confidence.capsApplied.some((cap) => /review/.test(cap.reason)));
});

test('small samples cap confidence', () => {
  const attribution = attributeRepository(bundle);
  const confidence = computeConfidence(bundle, attribution, config, {
    now: new Date('2026-06-30T12:00:00Z'),
  });
  assert.ok(confidence.score <= config.confidence.caps.smallSample);
  assert.ok(confidence.capsApplied.some((cap) => /small sample/.test(cap.reason)));
});

test('no attribution produces the lowest cap', () => {
  const empty = { ...bundle, pullRequests: [], reviews: [], reviewComments: [], commits: [] };
  const attribution = attributeRepository(empty);
  const confidence = computeConfidence(empty, attribution, config, {
    now: new Date('2026-06-30T12:00:00Z'),
  });
  assert.ok(confidence.score <= config.confidence.caps.noPullRequests);
});

test('human-only activity applies the no-attribution cap independently', () => {
  const humanOnly = {
    ...bundle,
    pullRequests: [
      { number: 5, author: { login: 'octo-dev', type: 'User' }, files: [{ path: 'src/a.ts' }], changedFiles: 1 },
    ],
    reviews: [],
    reviewComments: [],
    commits: [{ sha: 'c1', author: { login: 'octo-dev', type: 'User' }, message: 'refactor parser' }],
  };
  const attribution = attributeRepository(humanOnly);
  const confidence = computeConfidence(humanOnly, attribution, config, {
    now: new Date('2026-06-30T12:00:00Z'),
  });
  assert.ok(
    confidence.capsApplied.some((cap) => /no AI-agent attribution/.test(cap.reason)),
    'the no-attribution cap must be reported for human-only evidence',
  );
  assert.ok(confidence.score <= config.confidence.caps.noAttribution);
});

test('per-estimate confidence drops when review and file data are missing', () => {
  const attribution = attributeRepository(bundle);
  const confidence = computeConfidence(bundle, attribution, config, {
    now: new Date('2026-06-30T12:00:00Z'),
  });
  const estimates = computeEstimateConfidences(confidence, {
    hasReviews: false,
    hasFiles: false,
    hasDeliverySamples: false,
  });
  assert.ok(estimates.review.score <= 10);
  assert.ok(estimates.defectPrevention.score <= 15);
  assert.ok(estimates.testing.score <= 15);
  assert.ok(estimates.documentation.score <= 15);
  assert.ok(estimates.delivery.score <= 20);
  assert.ok(estimates.review.reasons.length > 0);
});

test('changedFiles without file entries still caps file-dependent confidence', () => {
  const lean = {
    ...bundle,
    pullRequests: bundle.pullRequests.map((pr) => ({ ...pr, files: [], changedFiles: 12 })),
  };
  const attribution = attributeRepository(lean);
  const confidence = computeConfidence(lean, attribution, config, {
    now: new Date('2026-06-30T12:00:00Z'),
  });
  assert.ok(confidence.capsApplied.some((cap) => /changed-file/.test(cap.reason)));

  const estimates = computeEstimateConfidences(confidence, { hasFiles: false });
  assert.ok(estimates.testing.score <= 15);
  assert.ok(estimates.documentation.score <= 15);
});

test('weights are normalised rather than trusted verbatim', () => {
  const attribution = attributeRepository(bundle);
  const skewed = deepMerge(config, {
    confidence: { weights: { dataCompleteness: 10, attributionCertainty: 10, repositoryMaturity: 10, sampleSize: 10, historicalCoverage: 10 } },
  });
  const confidence = computeConfidence(bundle, attribution, skewed, {
    now: new Date('2026-06-30T12:00:00Z'),
  });
  const total = confidence.factors.reduce((sum, factor) => sum + factor.weight, 0);
  assert.ok(Math.abs(total - 1) < 1e-9);
});

test('very large finite weights normalise without overflowing to zero', () => {
  const attribution = attributeRepository(bundle);
  const huge = 1e308;
  const extreme = deepMerge(config, {
    confidence: {
      weights: {
        dataCompleteness: huge,
        attributionCertainty: huge,
        repositoryMaturity: huge,
        sampleSize: huge,
        historicalCoverage: huge,
      },
    },
  });
  const confidence = computeConfidence(bundle, attribution, extreme, {
    now: new Date('2026-06-30T12:00:00Z'),
  });
  const total = confidence.factors.reduce((sum, factor) => sum + factor.weight, 0);
  assert.ok(Math.abs(total - 1) < 1e-9, `weights sum to ${total}`);
  for (const factor of confidence.factors) {
    assert.ok(Math.abs(factor.weight - 0.2) < 1e-9, `${factor.id} weight ${factor.weight}`);
  }
  assert.ok(confidence.score > 0, 'evidence scores must not be scaled away');
});
