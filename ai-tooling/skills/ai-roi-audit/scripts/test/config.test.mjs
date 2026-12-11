import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  deepMerge,
  DEFAULT_CONFIG,
  loadConfig,
  resolveBlendedRate,
  resolveToolCost,
  validateConfig,
} from '../lib/config.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const exampleConfigPath = path.resolve(here, '../../examples/config.example.json');

test('default configuration is valid', () => {
  const validation = validateConfig(deepMerge(DEFAULT_CONFIG, {}));
  assert.equal(validation.valid, true, validation.errors.join('\n'));
});

test('example configuration is valid and matches the schema file', () => {
  const example = JSON.parse(readFileSync(exampleConfigPath, 'utf8'));
  const merged = deepMerge(DEFAULT_CONFIG, example);
  const validation = validateConfig(merged);
  assert.equal(validation.valid, true, validation.errors.join('\n'));

  const schema = JSON.parse(readFileSync(path.resolve(here, '../../config.schema.json'), 'utf8'));
  for (const key of Object.keys(example)) {
    if (key === '$schema') continue;
    assert.ok(schema.properties[key], `schema is missing property ${key}`);
  }
});

test('deepMerge keeps defaults and replaces arrays', () => {
  const merged = deepMerge(
    { a: { b: 1, c: 2 }, list: [1, 2] },
    { a: { c: 3 }, list: [9] },
  );
  assert.deepEqual(merged, { a: { b: 1, c: 3 }, list: [9] });
});

test('validation rejects bad rates, currencies and probabilities', () => {
  const config = deepMerge(DEFAULT_CONFIG, {
    currency: 'usd',
    rates: { senior_hourly_rate: -1 },
    defectModel: { defectProbability: { security: 2 } },
  });
  const validation = validateConfig(config);
  assert.equal(validation.valid, false);
  assert.ok(validation.errors.some((error) => error.includes('currency')));
  assert.ok(validation.errors.some((error) => error.includes('senior_hourly_rate')));
  assert.ok(validation.errors.some((error) => error.includes('defectProbability.security')));
});

test('validation accepts offset timestamps that cross UTC midnight', () => {
  const config = deepMerge(DEFAULT_CONFIG, {
    since: '2026-03-05T00:30:00+05:00',
    adoptionDate: '2025-12-31T23:30:00-05:00',
  });
  const validation = validateConfig(config);
  assert.equal(validation.valid, true, validation.errors.join('\n'));
});

test('validation still rejects impossible calendar dates', () => {
  for (const since of ['2026-02-30', '2026-13-01', '2025-02-29']) {
    const validation = validateConfig(deepMerge(DEFAULT_CONFIG, { since }));
    assert.equal(validation.valid, false, `${since} must be rejected`);
  }
  const leap = validateConfig(deepMerge(DEFAULT_CONFIG, { since: '2024-02-29T01:00:00+01:00' }));
  assert.equal(leap.valid, true, leap.errors.join('\n'));
});

test('validation rejects mixed currencies instead of converting', () => {
  const config = deepMerge(DEFAULT_CONFIG, {
    aiToolCosts: { tools: [{ id: 'x', amount: 10, currency: 'EUR' }] },
  });
  const validation = validateConfig(config);
  assert.equal(validation.valid, false);
  assert.ok(validation.errors.some((error) => error.includes('no FX conversion')));
});

test('validation accepts timestamps whose timezone offset crosses midnight', () => {
  const offset = validateConfig(deepMerge(DEFAULT_CONFIG, { adoptionDate: '2026-01-01T00:30:00+02:00' }));
  assert.equal(offset.valid, true, offset.errors.join('\n'));

  const utc = validateConfig(deepMerge(DEFAULT_CONFIG, { since: '2025-12-31T22:30:00Z' }));
  assert.equal(utc.valid, true, utc.errors.join('\n'));
});

test('validation still rejects impossible calendar dates', () => {
  const february30 = validateConfig(deepMerge(DEFAULT_CONFIG, { adoptionDate: '2026-02-30' }));
  assert.equal(february30.valid, false);
  assert.ok(february30.errors.some((error) => error.includes('adoptionDate')));

  const month13 = validateConfig(deepMerge(DEFAULT_CONFIG, { since: '2026-13-01' }));
  assert.equal(month13.valid, false);
});

test('loadConfig throws on malformed JSON', () => {
  const root = path.resolve(here, '../../examples');
  assert.throws(() => loadConfig('does-not-exist.json', { root }), /cannot read configuration/);
});

test('blended rate follows the role mix unless overridden', () => {
  const config = deepMerge(DEFAULT_CONFIG, {
    roleMix: { junior: 0, mid: 1, senior: 0, principal: 0, contractor: 0 },
  });
  assert.equal(resolveBlendedRate(config), 75);
  const overridden = deepMerge(config, { rates: { blended_hourly_rate: 99 } });
  assert.equal(resolveBlendedRate(overridden), 99);
});

test('tool cost multiplies monthly prices by the window', () => {
  const config = deepMerge(DEFAULT_CONFIG, {
    aiToolCosts: {
      period: 'monthly',
      monthsInWindow: 3,
      tools: [
        { id: 'copilot', amount: 10 },
        { id: 'cursor', amount: 20 },
      ],
    },
  });
  const cost = resolveToolCost(config, 6);
  assert.equal(cost.total, 90);
  assert.equal(cost.months, 3);
  assert.equal(cost.breakdown.length, 2);
});

test('annual costs scale with the evidence window', () => {
  const config = deepMerge(DEFAULT_CONFIG, {
    aiToolCosts: { period: 'annual', tools: [{ id: 'x', amount: 1200 }] },
  });
  assert.equal(resolveToolCost(config, 12).total, 1200);
  assert.equal(resolveToolCost(config, 24).total, 2400);
  assert.equal(resolveToolCost(config, 1).total, 100, 'partial years are not rounded away');
});

test('validation rejects out-of-range calibration and defect boost values', () => {
  const badCalibration = validateConfig(
    deepMerge(DEFAULT_CONFIG, { testingModel: { calibrationFactor: 100 } }),
  );
  assert.equal(badCalibration.valid, false);
  assert.ok(badCalibration.errors.some((error) => error.includes('testingModel.calibrationFactor')));

  const badDocs = validateConfig(
    deepMerge(DEFAULT_CONFIG, { documentationModel: { calibrationFactor: -1 } }),
  );
  assert.ok(badDocs.errors.some((error) => error.includes('documentationModel.calibrationFactor')));

  const badBoost = validateConfig(deepMerge(DEFAULT_CONFIG, { defectModel: { linkedDefectBoost: 0.5 } }));
  assert.ok(badBoost.errors.some((error) => error.includes('defectModel.linkedDefectBoost')));
});

test('missing tool costs produce null, not zero', () => {
  const cost = resolveToolCost(DEFAULT_CONFIG, 12);
  assert.equal(cost.total, null);
  assert.match(cost.basis, /no AI tool costs/);
});
