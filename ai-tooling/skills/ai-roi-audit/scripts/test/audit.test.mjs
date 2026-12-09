import test from 'node:test';
import assert from 'node:assert/strict';
import { main } from '../audit.mjs';

test('--save-evidence is rejected with --dry-run instead of writing files', async () => {
  await assert.rejects(
    () => main(['--online', '--dry-run', '--save-evidence', 'evidence.json']),
    /cannot be combined/,
  );
});
