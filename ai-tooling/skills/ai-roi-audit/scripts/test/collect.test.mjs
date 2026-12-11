import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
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

test('a large flat directory cannot exceed the file limit', () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'ai-roi-audit-'));
  try {
    for (let index = 0; index < 10; index += 1) {
      writeFileSync(path.join(dir, `file-${index}.txt`), 'x');
    }
    const metrics = collectWorkspaceMetrics({ cwd: dir, maxFiles: 3 });
    assert.equal(metrics.filesScanned, 3);
    assert.equal(metrics.truncated, true);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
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
  assert.ok(bundle.commits[0].message.includes('feat: first'), 'commit message is preserved for attribution');
  assert.deepEqual(bundle.git.tags, ['v1.0.0']);
  assert.ok(bundle.collection.warnings.some((warning) => warning.includes('gh is not available')));

  // Emails are used for attribution but never serialised.
  const serialised = JSON.stringify(bundle);
  assert.ok(!serialised.includes('octo@example.invalid'));
  assert.ok(!serialised.includes('sample@example.invalid'));
  assert.ok(!serialised.includes('@example.invalid'));
});

test('gh list commands receive argument arrays, never the repo object', async () => {
  const calls = [];
  const runner = async (command, args) => {
    calls.push({ command, args });
    if (command === 'git' && args[0] === '--version') return 'git version 2.x';
    if (command === 'gh' && args[0] === '--version') return 'gh version 2.x';
    if (command === 'git') {
      if (args[0] === 'rev-parse') return `${process.cwd()}\n`;
      if (args[0] === 'log' && args.includes('--max-parents=0')) return '';
      if (args[0] === 'log') return '';
      if (args[0] === 'rev-list') return '0';
      if (args[0] === 'tag' || args[0] === 'branch' || args[0] === 'remote') return '';
      return '';
    }
    if (command === 'gh') {
      if (args[0] === 'api' && args[1] === 'repos/example-org/example-repo') {
        return JSON.stringify({ name: 'example-repo', owner: { login: 'example-org' } });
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

  for (const call of calls) {
    assert.ok(Array.isArray(call.args), `${call.command} received a non-array argument`);
    assert.ok(call.args.every((arg) => typeof arg === 'string'));
  }
  for (const subcommand of ['pr', 'issue', 'run']) {
    const call = calls.find((entry) => entry.args[0] === subcommand && entry.args[1] === 'list');
    if (!call) continue;
    assert.equal(call.args[call.args.indexOf('--repo') + 1], 'example-org/example-repo');
  }
});

test('the since window filters GitHub pull requests', async () => {
  const pullRequests = [
    {
      number: 1,
      title: 'old',
      state: 'MERGED',
      author: { login: 'dev' },
      createdAt: '2024-01-01T00:00:00Z',
      mergedAt: '2024-01-02T00:00:00Z',
    },
    {
      number: 2,
      title: 'new',
      state: 'MERGED',
      author: { login: 'dev' },
      createdAt: '2026-02-01T00:00:00Z',
      mergedAt: '2026-02-02T00:00:00Z',
    },
  ];
  const runner = async (command, args) => {
    if (command === 'git' && args[0] === '--version') throw new Error('git not found');
    if (command === 'gh' && args[0] === '--version') return 'gh version 2.x';
    if (command === 'gh' && args[0] === 'pr' && args[1] === 'list') return JSON.stringify(pullRequests);
    if (command === 'gh' && args[0] === 'api') return '[]';
    throw new Error(`unexpected ${command} ${args.join(' ')}`);
  };

  const bundle = await collectEvidence({
    cwd: process.cwd(),
    repo: 'example-org/example-repo',
    since: '2026-01-01T00:00:00Z',
    runner,
    includeDiscussions: false,
    includeActions: false,
    includeReviewThreads: false,
  });

  assert.deepEqual(bundle.pullRequests.map((pr) => pr.number), [2]);
  assert.equal(bundle.collection.since, '2026-01-01T00:00:00Z');
});

test('duplicate commits keep the local file list and gain the PR number', async () => {
  const logOutput =
    '\x1eabc123\x1fOcto Dev\x1focto@example.invalid\x1f2026-01-05T10:00:00Z\x1f\x1ffeat: first\x1f\x1f\n' +
    'src/a.ts\n';
  const pullRequests = [
    {
      number: 5,
      title: 'first',
      state: 'MERGED',
      author: { login: 'octo-dev' },
      commits: [
        {
          oid: 'abc123',
          authors: [{ login: 'octo-dev' }],
          committedDate: '2026-01-05T10:00:00Z',
          messageHeadline: 'feat: first',
        },
      ],
    },
  ];
  const runner = async (command, args) => {
    if (command === 'git' && args[0] === '--version') return 'git version 2.x';
    if (command === 'gh' && args[0] === '--version') return 'gh version 2.x';
    if (command === 'git') {
      if (args[0] === 'rev-parse') return `${process.cwd()}\n`;
      if (args[0] === 'log' && args.includes('--max-parents=0')) return '';
      if (args[0] === 'log') return logOutput;
      if (args[0] === 'rev-list') return '1';
      if (args[0] === 'tag' || args[0] === 'branch') return '';
      if (args[0] === 'remote') return 'https://github.com/example-org/example-repo.git\n';
      return '';
    }
    if (command === 'gh') {
      if (args[0] === 'pr' && args[1] === 'list') return JSON.stringify(pullRequests);
      if (args[0] === 'api') return '[]';
      return '[]';
    }
    throw new Error(`unexpected ${command}`);
  };

  const bundle = await collectEvidence({
    cwd: process.cwd(),
    repo: 'example-org/example-repo',
    runner,
    includeDiscussions: false,
    includeActions: false,
    includeReviewThreads: false,
  });

  const commit = bundle.commits.find((entry) => entry.sha === 'abc123');
  assert.ok(commit);
  assert.deepEqual(commit.files, ['src/a.ts']);
  assert.equal(commit.pullRequestNumber, 5);
});

test('duplicate commits keep the GitHub bot identity and the local files', async () => {
  const logOutput =
    '\x1eabc123\x1fOcto Dev\x1focto@example.invalid\x1f2026-01-05T10:00:00Z\x1f\x1fchore: bump\x1f\x1f\n' +
    'src/a.ts\n';
  const pullRequests = [
    {
      number: 6,
      title: 'bump',
      state: 'MERGED',
      author: { login: 'octo-dev' },
      commits: [
        {
          oid: 'abc123',
          authors: [{ login: 'demo-copilot[bot]', type: 'Bot' }],
          committedDate: '2026-01-05T10:00:00Z',
          messageHeadline: 'chore: bump',
        },
      ],
    },
  ];
  const runner = async (command, args) => {
    if (command === 'git' && args[0] === '--version') return 'git version 2.x';
    if (command === 'gh' && args[0] === '--version') return 'gh version 2.x';
    if (command === 'git') {
      if (args[0] === 'rev-parse') return `${process.cwd()}\n`;
      if (args[0] === 'log' && args.includes('--max-parents=0')) return '';
      if (args[0] === 'log') return logOutput;
      if (args[0] === 'rev-list') return '1';
      if (args[0] === 'tag' || args[0] === 'branch') return '';
      if (args[0] === 'remote') return 'https://github.com/example-org/example-repo.git\n';
      return '';
    }
    if (command === 'gh') {
      if (args[0] === 'pr' && args[1] === 'list') return JSON.stringify(pullRequests);
      return '[]';
    }
    throw new Error(`unexpected ${command}`);
  };

  const bundle = await collectEvidence({
    cwd: process.cwd(),
    repo: 'example-org/example-repo',
    runner,
    includeDiscussions: false,
    includeActions: false,
    includeReviewThreads: false,
  });

  const commit = bundle.commits.find((entry) => entry.sha === 'abc123');
  assert.ok(commit);
  assert.equal(commit.author.login, 'demo-copilot[bot]');
  assert.equal(commit.author.type, 'bot');
  assert.equal(commit.author.name, 'Octo Dev');
  assert.deepEqual(commit.files, ['src/a.ts']);
});

test('GitHub commit messages are classified before truncation', async () => {
  const pullRequests = [
    {
      number: 8,
      title: 'long body',
      state: 'MERGED',
      author: { login: 'octo-dev' },
      commits: [
        {
          oid: 'abc123',
          authors: [{ login: 'octo-dev' }],
          committedDate: '2026-01-05T10:00:00Z',
          messageHeadline: 'feat: long body',
          // The AI footer sits well past the 2000-character export limit.
          messageBody: `${'padding '.repeat(300)}\n\nMade-with: Cursor`,
        },
      ],
    },
  ];
  const runner = async (command, args) => {
    if (command === 'git' && args[0] === '--version') return 'git version 2.x';
    if (command === 'gh' && args[0] === '--version') return 'gh version 2.x';
    if (command === 'git') {
      if (args[0] === 'rev-parse') return `${process.cwd()}\n`;
      if (args[0] === 'log' && args.includes('--max-parents=0')) return '';
      if (args[0] === 'log') return '';
      if (args[0] === 'rev-list') return '0';
      if (args[0] === 'tag' || args[0] === 'branch') return '';
      if (args[0] === 'remote') return 'https://github.com/example-org/example-repo.git\n';
      return '';
    }
    if (command === 'gh') {
      if (args[0] === 'pr' && args[1] === 'list') return JSON.stringify(pullRequests);
      return '[]';
    }
    throw new Error(`unexpected ${command}`);
  };

  const bundle = await collectEvidence({
    cwd: process.cwd(),
    repo: 'example-org/example-repo',
    runner,
    includeDiscussions: false,
    includeActions: false,
    includeReviewThreads: false,
  });

  const commit = bundle.commits.find((entry) => entry.sha === 'abc123');
  assert.ok(commit);
  assert.ok(commit.message.length <= 2000, 'the exported message stays bounded');
  assert.ok(
    commit.agents.some((agent) => agent.agentId === 'cursor-agent'),
    'the footer beyond the truncation limit is still classified',
  );
  assert.equal(commit.agents[0].role, 'coding', 'the saved attribution keeps its role');
});

test('local commits are excluded when the checkout is a different repository', async () => {
  const logOutput =
    '\x1eabc123\x1fOcto Dev\x1focto@example.invalid\x1f2026-01-05T10:00:00Z\x1f\x1ffeat: first\x1f\x1f\n' +
    'src/a.ts\n';
  const runner = async (command, args) => {
    if (command === 'git' && args[0] === '--version') return 'git version 2.x';
    if (command === 'gh' && args[0] === '--version') throw new Error('gh not found');
    if (command === 'git') {
      if (args[0] === 'rev-parse') return `${process.cwd()}\n`;
      if (args[0] === 'log' && args.includes('--max-parents=0')) return '';
      if (args[0] === 'log') return logOutput;
      if (args[0] === 'rev-list') return '1';
      if (args[0] === 'tag' || args[0] === 'branch') return '';
      if (args[0] === 'remote') return 'https://github.com/example-org/example-repo.git\n';
      return '';
    }
    throw new Error(`unexpected ${command}`);
  };

  const bundle = await collectEvidence({
    cwd: process.cwd(),
    repo: 'other-org/other-repo',
    runner,
    includeDiscussions: false,
    includeActions: false,
    includeReviewThreads: false,
  });

  assert.equal(bundle.commits.length, 0);
  assert.ok(bundle.collection.warnings.some((warning) => warning.includes('local commits were excluded')));
});

test('review threads are limited to selected PRs and truncation is warned', async () => {
  const pullRequests = [{ number: 2, title: 'x', state: 'MERGED', author: { login: 'dev' } }];
  const graphql = {
    data: {
      repository: {
        pullRequests: {
          pageInfo: { hasNextPage: false },
          nodes: [
            {
              number: 2,
              reviewThreads: {
                pageInfo: { hasNextPage: true },
                nodes: [
                  {
                    isResolved: false,
                    isOutdated: false,
                    path: 'src/a.ts',
                    line: 3,
                    comments: {
                      pageInfo: { hasNextPage: true },
                      nodes: [{ author: { login: 'bot', __typename: 'Bot' }, body: 'finding', createdAt: '2026-01-01T00:00:00Z' }],
                    },
                  },
                ],
              },
            },
            {
              number: 999,
              reviewThreads: {
                pageInfo: { hasNextPage: false },
                nodes: [{ isResolved: false, path: 'src/b.ts', comments: { pageInfo: { hasNextPage: false }, nodes: [] } }],
              },
            },
          ],
        },
      },
    },
  };
  const runner = async (command, args) => {
    if (command === 'git' && args[0] === '--version') throw new Error('git not found');
    if (command === 'gh' && args[0] === '--version') return 'gh version 2.x';
    if (command === 'gh' && args[0] === 'pr' && args[1] === 'list') return JSON.stringify(pullRequests);
    if (command === 'gh' && args[0] === 'api' && args[1] === 'graphql') return JSON.stringify(graphql);
    if (command === 'gh' && args[0] === 'api') return '[]';
    throw new Error(`unexpected ${command} ${args.join(' ')}`);
  };

  const bundle = await collectEvidence({
    cwd: process.cwd(),
    repo: 'example-org/example-repo',
    runner,
    includeDiscussions: false,
    includeActions: false,
  });

  assert.deepEqual(bundle.reviewThreads.map((thread) => thread.pullRequestNumber), [2]);
  assert.ok(bundle.collection.warnings.some((warning) => warning.includes('review threads for PR #2 were truncated')));
  assert.ok(bundle.collection.warnings.some((warning) => warning.includes('review comments for PR #2')));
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

  // Match the command prefix, not the whole argument string: extra flags such as
  // `--repo owner/name --body text` must not hide a mutating command.
  const mutating = /^(?:pr (?:create|merge|close|edit|review|comment)\b|issue (?:create|close|edit|comment)\b|release (?:create|delete|edit)\b|run (?:cancel|rerun|delete)\b|repo (?:create|delete|edit|fork)\b|workflow (?:run|disable|enable)\b)/;
  for (const [command, ...args] of calls) {
    if (command !== 'gh') continue;
    assert.ok(!mutating.test(args.join(' ')), `mutating gh command: gh ${args.join(' ')}`);
    if (args[0] === 'api') assert.ok(args[1] === 'graphql' || args[1].startsWith('repos/'));
  }
});
