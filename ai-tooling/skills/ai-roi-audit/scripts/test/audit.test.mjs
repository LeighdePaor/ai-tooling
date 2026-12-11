import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { main } from '../audit.mjs';

test('--save-evidence is rejected with --dry-run instead of writing files', async () => {
  await assert.rejects(
    () => main(['--online', '--dry-run', '--save-evidence', 'evidence.json']),
    /cannot be combined/,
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
