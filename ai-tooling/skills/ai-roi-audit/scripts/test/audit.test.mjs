import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { main } from '../audit.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const skill = readFileSync(path.resolve(here, '../../SKILL.md'), 'utf8');

test('--save-evidence is rejected with --dry-run instead of writing files', async () => {
  await assert.rejects(
    () => main(['--online', '--dry-run', '--save-evidence', 'evidence.json']),
    /cannot be combined/,
  );
});

test('quick start works in consumer installations and without the optional config', () => {
  assert.ok(skill.includes('SKILL_DIR=ai-tooling/skills/ai-roi-audit'), 'the skill directory is resolved once');
  assert.ok(skill.includes('ai-tooling/core/skills/ai-roi-audit'), 'the vendored layout is documented');
  assert.ok(skill.includes('node "$SKILL_DIR/scripts/audit.mjs"'));
  assert.ok(
    !skill.includes('--config ai-roi-audit.config.json'),
    'configuration discovery already loads the file when Step 2 created it',
  );
  assert.ok(
    !/node ai-tooling\/skills\/ai-roi-audit\/scripts/.test(skill),
    'commands must not hard-code a single layout',
  );
});

test('a repeated --run-id refuses to overwrite the earlier report set', async () => {
  const root = mkdtempSync(path.join(tmpdir(), 'ai-roi-audit-cli-'));
  try {
    writeFileSync(
      path.join(root, 'evidence.json'),
      JSON.stringify({ repository: {}, pullRequests: [], commits: [] }),
      'utf8',
    );
    const argv = [
      '--offline',
      'evidence.json',
      '--root',
      root,
      '--run-id',
      'baseline',
      '--now',
      '2026-01-01T00:00:00Z',
      '--no-history',
    ];
    assert.equal(await main(argv), 0);
    const reportPath = path.join(root, '.ai-tooling/reports/ai-roi-audit/baseline/ai-roi-report.json');
    const firstReport = readFileSync(reportPath, 'utf8');

    await assert.rejects(() => main(argv), /refusing to overwrite existing reports/);
    assert.equal(readFileSync(reportPath, 'utf8'), firstReport, 'the earlier report is untouched');
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});
