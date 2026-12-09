import test from 'node:test';
import assert from 'node:assert/strict';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

// collect.mjs imports node:child_process but only uses it when a runner is
// invoked; importing it here must not touch git or gh.
import { collectEvidence, collectWorkspaceMetrics, createRunner, parseRepoFromRemote, parseRepoFromString } from '../collect.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));

test('workspace metrics are counted without reading content', () => {
  const skillRoot = path.resolve(here, '../..');
  const metrics = collectWorkspaceMetrics({ cwd: skillRoot, maxFiles: 20_000 });
  assert.equal(metrics.available, true);
  assert.equal(metrics.truncated, false);
  assert.ok(metrics.filesScanned > 10);
  assert.ok(metrics.documentation.files >= 1, 'SKILL.md counts as documentation');
  assert.ok(metrics.testSuite.files >= 1, 'test files are detected');
  assert.ok(Object.keys(metrics.manifests).length > 0, 'file extensions are inventoried');
});

test('workspace metrics are bounded and degrade on a missing directory', () => {
  const metrics = collectWorkspaceMetrics({ cwd: path.join(here, 'does-not-exist') });
  assert.equal(metrics.available, false);

  const bounded = collectWorkspaceMetrics({ cwd: path.resolve(here, '../..'), maxFiles: 5 });
  assert.ok(bounded.filesScanned <= 5);
  assert.equal(bounded.truncated, true);
});

test('remote URLs parse for https, ssh and scp-like forms', () => {
  assert.deepEqual(parseRepoFromRemote('https://github.com/example-org/example-repo.git'), {
    owner: 'example-org',
    name: 'example-repo',
  });
  assert.deepEqual(parseRepoFromRemote('git@github.com:example-org/example-repo.git'), {
    owner: 'example-org',
    name: 'example-repo',
  });
  assert.deepEqual(parseRepoFromRemote('ssh://git@github.com/example-org/example-repo'), {
    owner: 'example-org',
    name: 'example-repo',
  });
  assert.equal(parseRepoFromRemote('not a remote'), null);
  assert.equal(parseRepoFromRemote(''), null);
});

test('owner/name strings parse only when well formed', () => {
  assert.deepEqual(parseRepoFromString('example-org/example-repo'), { owner: 'example-org', name: 'example-repo' });
  assert.equal(parseRepoFromString('example-org'), null);
  assert.equal(parseRepoFromString('example-org/example-repo/extra'), null);
});

test('collector degrades gracefully when git and gh are unavailable', async () => {
  const calls = [];
  const runner = async (command, args) => {
    calls.push([command, ...args].join(' '));
    const error = new Error(`${command} is not installed`);
    error.code = 'ENOENT';
    throw error;
  };

  const bundle = await collectEvidence({
    cwd: process.cwd(),
    repo: 'example-org/example-repo',
    runner,
    now: new Date('2026-06-30T12:00:00Z'),
    includeDiscussions: false,
    includeActions: false,
    includeReviewThreads: false,
  });

  assert.equal(bundle.collection.mode, 'offline');
  assert.deepEqual(bundle.pullRequests, []);
  assert.deepEqual(bundle.commits, []);
  assert.ok(bundle.collection.warnings.some((warning) => warning.includes('git is not available')));
  assert.ok(bundle.collection.warnings.some((warning) => warning.includes('gh is not available')));
  assert.ok(bundle.evidenceSha256);
  // Only availability probes were attempted.
  assert.ok(calls.every((call) => call.endsWith('--version')));
});

test('collector reads local git evidence when gh is missing', async () => {
  const logOutput =
    '\x1e' +
    'abc123\x1fOcto Dev\x1focto@example.invalid\x1f2026-01-05T10:00:00Z\x1f\x1ffeat: first\x1fbody one\x1f\n' +
    'src/a.ts\n' +
    'src/a.test.ts\n' +
    '\x1e' +
    'def456\x1fSample Dev\x1fsample@example.invalid\x1f2026-02-05T10:00:00Z\x1fabc123\x1ffix: second\x1f\x1f\n' +
    'src/b.ts\n';

  const runner = async (command, args) => {
    const key = [command, ...args].join(' ');
    if (key === 'git --version') return 'git version 2.x\n';
    if (key === 'gh --version') throw new Error('gh not found');
    if (args[0] === 'rev-parse') return `${process.cwd()}\n`;
    if (args[0] === 'log' && args.includes('--max-count=2000')) return logOutput;
    if (args[0] === 'log' && args.includes('--max-parents=0')) return '2026-01-05T10:00:00Z\n';
    if (args[0] === 'rev-list') return '2\n';
    if (args[0] === 'tag') return 'v1.0.0\n';
    if (args[0] === 'branch') return '* main\n  feature/x\n';
    if (args[0] === 'remote') return 'https://github.com/example-org/example-repo.git\n';
    throw new Error(`unexpected command: ${key}`);
  };

  const bundle = await collectEvidence({ cwd: process.cwd(), runner, now: new Date('2026-06-30T12:00:00Z') });

  assert.equal(bundle.collection.mode, 'git-only');
  assert.equal(bundle.repository.owner, 'example-org');
  assert.equal(bundle.repository.name, 'example-repo');
  assert.equal(bundle.commits.length, 2);
  assert.equal(bundle.commits[0].files.length, 2);
  assert.deepEqual(bundle.git.tags, ['v1.0.0']);
  assert.ok(bundle.collection.warnings.some((warning) => warning.includes('gh is not available')));

  // Emails are used for attribution but never serialised.
  const serialised = JSON.stringify(bundle);
  assert.ok(!serialised.includes('octo@example.invalid'));
  assert.ok(!serialised.includes('sample@example.invalid'));
  assert.ok(!serialised.includes('@example.invalid'));
});

test('runner wraps command failures and redacts token-shaped text', async () => {
  const fakeExec = (command, args, options, callback) => {
    callback(new Error('boom'), '', 'token ghp_abcdefghijklmnopqrstuvwxyz0123456789 leaked'); // pragma: allowlist secret
  };
  const run = createRunner({ execFileImpl: fakeExec });
  await assert.rejects(() => run('gh', ['api', 'repos/x/y']), (error) => {
    assert.ok(!error.message.includes('ghp_abcdefghijklmnopqrstuvwxyz0123456789')); // pragma: allowlist secret
    assert.ok(error.message.includes('[redacted-token]'));
    return true;
  });
});

test('collector never issues a mutating gh command', async () => {
  const calls = [];
  const runner = async (command, args) => {
    calls.push([command, ...args]);
    if (command === 'git' && args[0] === '--version') return 'git version 2.x';
    if (command === 'gh' && args[0] === '--version') return 'gh version 2.x';
    if (command === 'git') {
      if (args[0] === 'rev-parse') return `${process.cwd()}\n`;
      if (args[0] === 'log' && args.includes('--max-parents=0')) return '';
      if (args[0] === 'log') return '';
      if (args[0] === 'rev-list') return '0';
      if (args[0] === 'tag' || args[0] === 'branch') return '';
      if (args[0] === 'remote') return '';
      return '';
    }
    if (command === 'gh') {
      if (args[0] === 'api' && args[1] === 'repos/example-org/example-repo') {
        return JSON.stringify({ name: 'example-repo', owner: { login: 'example-org' }, created_at: '2024-01-01T00:00:00Z' });
      }
      return '[]';
    }
    throw new Error(`unexpected ${command}`);
  };

  await collectEvidence({
    cwd: process.cwd(),
    repo: 'example-org/example-repo',
    runner,
    includeDiscussions: false,
    includeActions: false,
    includeReviewThreads: false,
  });

  const mutating = /^(?:pr (?:create|merge|close|edit|review|comment)|issue (?:create|close|edit|comment)|release (?:create|delete|edit)|run (?:cancel|rerun|delete)|repo (?:create|delete|edit|fork)|workflow (?:run|disable|enable))$/;
  for (const [command, ...args] of calls) {
    if (command !== 'gh') continue;
    assert.ok(!mutating.test(args.join(' ')), `mutating gh command: gh ${args.join(' ')}`);
    if (args[0] === 'api') assert.ok(args[1] === 'graphql' || args[1].startsWith('repos/'));
  }
});
