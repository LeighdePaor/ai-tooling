/**
 * Read-only evidence collection for the ai-roi-audit skill.
 *
 * Every external command issued here is a read:
 *   git  - log, rev-list, tag, branch, remote, show
 *   gh   - api (GET), pr list, issue list, release list, run list
 *
 * The module never writes to the repository, never prints environment
 * variables, and never stores author email addresses. Emails are used
 * in-memory for attribution only and are dropped before serialisation.
 */
import { execFile } from 'node:child_process';
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { classifyCommit } from './lib/agents.mjs';
import { isTestPath } from './lib/classify.mjs';
import {
  asString,
  canonicalJson,
  redactSensitive,
  sha256Hex,
  toArray,
  truncate,
  unique,
} from './lib/util.mjs';

export const EVIDENCE_SCHEMA_VERSION = '1.0.0';

const REVIEW_THREAD_QUERY = `query($owner: String!, $name: String!, $after: String) {
  repository(owner: $owner, name: $name) {
    pullRequests(first: 25, after: $after, states: [OPEN, MERGED, CLOSED]) {
      pageInfo { hasNextPage endCursor }
      nodes {
        number
        files(first: 100) {
          pageInfo { hasNextPage }
          nodes { path additions deletions changeType }
        }
        reviewThreads(first: 100) {
          pageInfo { hasNextPage }
          nodes {
            isResolved
            isOutdated
            path
            line
            comments(first: 25) {
              pageInfo { hasNextPage }
              nodes { author { login __typename } body createdAt }
            }
          }
        }
      }
    }
  }
}`;

const DISCUSSIONS_QUERY = `query($owner: String!, $name: String!, $after: String) {
  repository(owner: $owner, name: $name) {
    discussions(first: 50, after: $after) {
      pageInfo { hasNextPage endCursor }
      nodes {
        number
        title
        createdAt
        closedAt
        author { login }
        category { name }
        comments { totalCount }
      }
    }
  }
}`;

export class CollectorError extends Error {
  constructor(message) {
    super(message);
    this.name = 'CollectorError';
  }
}

/**
 * Wrap child_process.execFile in a promise that never echoes the
 * environment and redacts anything token-shaped from error messages.
 */
export function createRunner({ execFileImpl = execFile, env = process.env } = {}) {
  return function run(command, args, { cwd, timeoutMs = 120_000 } = {}) {
    return new Promise((resolve, reject) => {
      execFileImpl(
        command,
        args,
        { cwd, windowsHide: true, timeout: timeoutMs, maxBuffer: 64 * 1024 * 1024, env },
        (error, stdout, stderr) => {
          if (error) {
            const detail = redactSensitive(asString(stderr) || error.message);
            const wrapped = new Error(`${command} ${args[0] ?? ''} failed: ${truncate(detail, 400)}`);
            wrapped.code = error.code;
            reject(wrapped);
            return;
          }
          resolve(asString(stdout));
        },
      );
    });
  };
}

export function parseRepoFromRemote(remoteUrl) {
  const value = asString(remoteUrl).trim();
  if (!value) return null;
  const patterns = [
    /^https?:\/\/[^/]+\/(?<owner>[^/]+)\/(?<name>[^/]+?)(?:\.git)?\/?$/i,
    /^git@[^:]+:(?<owner>[^/]+)\/(?<name>[^/]+?)(?:\.git)?$/i,
    /^ssh:\/\/[^/]+\/(?<owner>[^/]+)\/(?<name>[^/]+?)(?:\.git)?$/i,
  ];
  for (const pattern of patterns) {
    const match = value.match(pattern);
    if (match?.groups) return { owner: match.groups.owner, name: match.groups.name };
  }
  return null;
}

function countOf(value) {
  if (Array.isArray(value)) return value.length;
  if (value === null || value === undefined) return 0;
  if (typeof value === 'object' && Array.isArray(value.nodes)) return value.nodes.length;
  return 1;
}

async function attempt(sources, warnings, source, fn) {
  try {
    const value = await fn();
    sources.push({ source, ok: true, count: countOf(value) });
    return value;
  } catch (error) {
    const detail = truncate(redactSensitive(error.message), 300);
    sources.push({ source, ok: false, count: 0, detail });
    warnings.push(`${source} unavailable: ${detail}`);
    return null;
  }
}

async function toolAvailable(run, command, args = ['--version']) {
  try {
    const output = await run(command, args, { timeoutMs: 15_000 });
    return { available: true, version: truncate(asString(output).split('\n')[0], 120) };
  } catch {
    return { available: false, version: null };
  }
}

export function normalizeAuthor(value, fallback = {}) {
  const source = value ?? {};
  const login = asString(source.login ?? fallback.login);
  const type = asString(source.type ?? source.__typename ?? fallback.type);
  return {
    login: login || null,
    name: asString(source.name ?? fallback.name) || null,
    type: type || (login && /\[bot\]$/i.test(login) ? 'Bot' : 'User'),
  };
}

function normalizeChangeType(value) {
  const type = asString(value).toLowerCase();
  if (type === 'deleted' || type === 'removed') return 'removed';
  if (type === 'added' || type === 'renamed') return type;
  return type || 'modified';
}

function normalizeFiles(files) {
  return toArray(files)
    .map((file) => ({
      path: asString(file.path ?? file.filename ?? file),
      additions: Number(file.additions) || 0,
      deletions: Number(file.deletions) || 0,
      changeType: normalizeChangeType(file.changeType ?? file.status),
    }))
    .filter((file) => file.path);
}

function normalizeReviews(reviews, prNumber) {
  return toArray(reviews).map((review) => ({
    pullRequestNumber: prNumber,
    author: normalizeAuthor(review.author),
    state: asString(review.state) || 'COMMENTED',
    body: truncate(redactSensitive(asString(review.body)), 4000),
    submittedAt: review.submittedAt ?? null,
    commitId: review.commitId ?? null,
  }));
}

function normalizePrComments(comments, prNumber) {
  return toArray(comments).map((comment) => ({
    pullRequestNumber: prNumber,
    kind: 'pr-comment',
    author: normalizeAuthor(comment.author),
    body: truncate(redactSensitive(asString(comment.body)), 4000),
    createdAt: comment.createdAt ?? null,
    path: null,
  }));
}

// Agents are serialised with the fields the audit uses to rehydrate them:
// `role` keeps the activity distinction and `evidence` explains the match.
function serializeAgents(agents) {
  return toArray(agents).map((agent) => ({
    agentId: agent.agentId,
    label: agent.label,
    vendor: agent.vendor ?? 'Unknown',
    role: agent.role,
    confidence: agent.confidence,
    evidence: toArray(agent.evidence).map((item) => ({ type: item.type, detail: item.detail })),
  }));
}

function normalizePrCommits(commits, prNumber) {
  return toArray(commits).map((commit) => {
    const author = normalizeAuthor(toArray(commit.authors)[0]);
    const sha = asString(commit.oid ?? commit.sha);
    // Classify the full message before truncation: AI markers often live only
    // in the body, and the exported copy is cut at 2000 characters.
    const fullMessage =
      [asString(commit.messageHeadline), asString(commit.messageBody)].filter(Boolean).join('\n\n') ||
      asString(commit.message);
    const classification = classifyCommit({ sha, author, authorName: author.name, message: fullMessage });
    return {
      sha,
      pullRequestNumber: prNumber,
      author,
      authorName: author.name,
      date: commit.committedDate ?? commit.authoredDate ?? null,
      // Keep the headline as the subject, but retain the body for attribution.
      subject: truncate(asString(commit.messageHeadline ?? commit.message), 300),
      message: truncate(redactSensitive(fullMessage), 2000),
      agents: serializeAgents(classification.agents),
      files: [],
      source: 'github',
    };
  });
}

function normalizePr(raw) {
  const number = Number(raw.number);
  return {
    number,
    title: asString(raw.title),
    state: asString(raw.state).toUpperCase(),
    isDraft: Boolean(raw.isDraft),
    author: normalizeAuthor(raw.author),
    createdAt: raw.createdAt ?? null,
    updatedAt: raw.updatedAt ?? null,
    closedAt: raw.closedAt ?? null,
    mergedAt: raw.mergedAt ?? null,
    mergedBy: raw.mergedBy ? normalizeAuthor(raw.mergedBy) : null,
    mergeCommit: asString(raw.mergeCommit?.oid ?? raw.mergeCommit) || null,
    baseRefName: asString(raw.baseRefName),
    headRefName: asString(raw.headRefName),
    body: truncate(redactSensitive(asString(raw.body)), 8000),
    labels: toArray(raw.labels).map((label) => asString(label.name ?? label)),
    additions: Number(raw.additions) || 0,
    deletions: Number(raw.deletions) || 0,
    changedFiles: Number(raw.changedFiles) || normalizeFiles(raw.files).length,
    reviewDecision: asString(raw.reviewDecision) || null,
    files: normalizeFiles(raw.files),
    reviews: normalizeReviews(raw.reviews, number),
    comments: normalizePrComments(raw.comments, number),
    commits: normalizePrCommits(raw.commits, number),
  };
}

function normalizeIssue(raw) {
  const number = Number(raw.number);
  return {
    number,
    title: asString(raw.title),
    state: asString(raw.state).toUpperCase(),
    author: normalizeAuthor(raw.author),
    createdAt: raw.createdAt ?? null,
    closedAt: raw.closedAt ?? null,
    labels: toArray(raw.labels).map((label) => asString(label.name ?? label)),
    body: truncate(redactSensitive(asString(raw.body)), 4000),
    comments: toArray(raw.comments).map((comment) => ({
      author: normalizeAuthor(comment.author),
      body: truncate(redactSensitive(asString(comment.body)), 2000),
      createdAt: comment.createdAt ?? null,
    })),
  };
}

function normalizeRelease(raw, index) {
  return {
    id: asString(raw.id ?? raw.tagName ?? `release-${index}`),
    tagName: asString(raw.tagName ?? raw.tag_name),
    name: asString(raw.name),
    createdAt: raw.createdAt ?? raw.created_at ?? null,
    publishedAt: raw.publishedAt ?? raw.published_at ?? null,
    isPrerelease: Boolean(raw.isPrerelease ?? raw.prerelease),
    author: normalizeAuthor(raw.author),
  };
}

function normalizeWorkflowRun(raw) {
  return {
    id: raw.databaseId ?? raw.id ?? null,
    name: asString(raw.name ?? raw.workflowName),
    workflowName: asString(raw.workflowName ?? raw.name),
    event: asString(raw.event),
    status: asString(raw.status),
    conclusion: asString(raw.conclusion),
    createdAt: raw.createdAt ?? null,
    updatedAt: raw.updatedAt ?? null,
    headBranch: asString(raw.headBranch),
    headSha: asString(raw.headSha),
  };
}

function parseGitLog(output) {
  const commits = [];
  for (const record of asString(output).split('\x1e')) {
    const trimmed = record.replace(/^\s*\n/, '');
    if (!trimmed.trim()) continue;
    const fields = trimmed.split('\x1f');
    if (fields.length < 8) continue;
    const [sha, name, email, date, parents, subject, body, filesBlock] = fields;
    const files = filesBlock
      .split('\n')
      .map((line) => line.trim())
      .filter(Boolean);
    commits.push({
      sha,
      author: { login: null, name, type: 'User' },
      authorEmailForClassification: email,
      date,
      parents: parents.split(' ').filter(Boolean),
      subject,
      message: [subject, body.trim()].filter(Boolean).join('\n\n'),
      files,
      source: 'git',
    });
  }
  return commits;
}

function normaliseCommit(commit) {
  const report = classifyCommit({
    sha: commit.sha,
    // The email is used for attribution only and is never copied into the
    // returned object.
    author: { ...commit.author, email: commit.authorEmailForClassification },
    message: commit.message,
    authorName: commit.author?.name,
    // A classification made from the full message before truncation wins over
    // one redone from the truncated export.
    agents: commit.agents,
  });
  return {
    sha: commit.sha,
    pullRequestNumber: commit.pullRequestNumber ?? null,
    date: commit.date ?? null,
    subject: commit.subject ?? '',
    // Keep the message (redacted and truncated) so the audit can re-detect
    // body-only AI markers. Emails are replaced before serialisation.
    message: truncate(redactSensitive(asString(commit.message)), 2000),
    files: toArray(commit.files),
    source: commit.source ?? 'git',
    author: report.author,
    kind: report.kind,
    agents: serializeAgents(report.agents),
  };
}

async function collectGit({ run, cwd, since, maxCommits, sources, warnings }) {
  const topLevel = await attempt(sources, warnings, 'git:worktree', async () =>
    (await run('git', ['rev-parse', '--show-toplevel'], { cwd })).trim(),
  );

  const args = ['log', `--max-count=${maxCommits}`, '--date=iso-strict', '--pretty=format:%x1e%H%x1f%an%x1f%ae%x1f%aI%x1f%P%x1f%s%x1f%b%x1f', '--name-only'];
  if (since) args.push(`--since=${since}`);

  const logOutput = await attempt(sources, warnings, 'git:log', () => run('git', args, { cwd }));
  const rawCommits = logOutput ? parseGitLog(logOutput) : [];

  const commitCount = await attempt(sources, warnings, 'git:commit-count', async () =>
    Number((await run('git', ['rev-list', '--count', 'HEAD'], { cwd })).trim()),
  );

  const firstCommitDate = await attempt(sources, warnings, 'git:history-start', async () => {
    const output = await run('git', ['log', '--max-parents=0', '--format=%aI'], { cwd });
    const dates = output.split('\n').map((line) => line.trim()).filter(Boolean);
    return dates.length ? dates.sort()[0] : null;
  });

  const tags = (await attempt(sources, warnings, 'git:tags', () =>
    run('git', ['tag', '--sort=-creatordate'], { cwd }),
  )) ?? '';
  const branches = (await attempt(sources, warnings, 'git:branches', () =>
    run('git', ['branch', '-a', '--no-color'], { cwd }),
  )) ?? '';
  const remote = (await attempt(sources, warnings, 'git:remote', () =>
    run('git', ['remote', 'get-url', 'origin'], { cwd }),
  )) ?? '';

  const commits = rawCommits;
  const activeMonths = unique(
    commits.map((commit) => (commit.date ? commit.date.slice(0, 7) : null)).filter(Boolean),
  ).sort();

  return {
    topLevel: topLevel ? topLevel.trim() : null,
    remoteUrl: remote.trim() || null,
    parsedRemote: parseRepoFromRemote(remote),
    commits,
    commitCount: commitCount ?? commits.length,
    firstCommitDate: firstCommitDate ?? null,
    tags: tags.split('\n').map((tag) => tag.trim()).filter(Boolean),
    branches: branches
      .split('\n')
      .map((branch) => branch.replace(/^\*?\s*/, '').trim())
      .filter(Boolean),
    activeMonths,
  };
}

async function ghJson(run, endpointArgs, cwd) {
  const output = await run('gh', endpointArgs, { cwd });
  return JSON.parse(output);
}

async function collectGitHub({ run, repo, cwd, since, maxPrs, includeDiscussions, includeActions, includeReviewThreads, sources, warnings }) {
  const owner = repo.owner;
  const name = repo.name;

  const metadata = await attempt(sources, warnings, 'gh:repository', () =>
    ghJson(run, ['api', `repos/${owner}/${name}`], cwd),
  );

  const languages = await attempt(sources, warnings, 'gh:languages', () =>
    ghJson(run, ['api', `repos/${owner}/${name}/languages`], cwd),
  );

  const prFields =
    'number,title,state,isDraft,author,createdAt,updatedAt,closedAt,mergedAt,mergedBy,mergeCommit,baseRefName,headRefName,body,labels,additions,deletions,changedFiles,reviewDecision,files,reviews,comments,commits';
  const leanPrFields =
    'number,title,state,isDraft,author,createdAt,updatedAt,closedAt,mergedAt,mergedBy,mergeCommit,baseRefName,headRefName,body,labels,additions,deletions,changedFiles,reviewDecision';

  let rawPrs = await attempt(sources, warnings, 'gh:pull-requests', () =>
    ghJson(
      run,
      ['pr', 'list', '--repo', `${owner}/${name}`, '--state', 'all', '--limit', String(maxPrs), '--json', prFields],
      cwd,
    ),
  );
  if (!rawPrs) {
    rawPrs = await attempt(sources, warnings, 'gh:pull-requests:lean', () =>
      ghJson(
        run,
        ['pr', 'list', '--repo', `${owner}/${name}`, '--state', 'all', '--limit', String(maxPrs), '--json', leanPrFields],
        cwd,
      ),
    );
    if (rawPrs) {
      warnings.push('pull request files, reviews and commits unavailable; re-run with a token that can read them');
    }
  }
  const sinceTime = since ? Date.parse(since) : null;
  const withinSince = (value) => {
    if (!sinceTime) return true;
    const time = Date.parse(value ?? '');
    return Number.isFinite(time) ? time >= sinceTime : true;
  };
  const pullRequests = toArray(rawPrs)
    .map(normalizePr)
    .filter((pr) => {
      if (!sinceTime) return true;
      // A completed PR is valued in the window where it was created or
      // merged; a later label or metadata update must not re-credit it.
      if (pr.mergedAt) return withinSince(pr.createdAt) || withinSince(pr.mergedAt);
      return withinSince(pr.createdAt) || withinSince(pr.updatedAt);
    });
  for (const pr of pullRequests) {
    // gh pr list pages the PR list, not the nested connections: first 100
    // entries each. Say so instead of presenting the export as complete.
    if (pr.files.length >= 100) warnings.push(`PR #${pr.number}: file list truncated at 100; file-based estimates may be incomplete`);
    if (pr.reviews.length >= 100) warnings.push(`PR #${pr.number}: review list truncated at 100`);
    if (pr.commits.length >= 100) warnings.push(`PR #${pr.number}: commit list truncated at 100`);
    if (pr.comments.length >= 100) warnings.push(`PR #${pr.number}: comment list truncated at 100`);
  }
  const selectedPrNumbers = new Set(pullRequests.map((pr) => Number(pr.number)));

  const issues = await attempt(sources, warnings, 'gh:issues', () =>
    ghJson(
      run,
      [
        'issue', 'list', '--repo', `${owner}/${name}`,
        '--state', 'all', '--limit', String(Math.max(maxPrs, 100)),
        '--json', 'number,title,state,author,createdAt,closedAt,labels,body,comments',
      ],
      cwd,
    ),
  );

  const releases = await attempt(sources, warnings, 'gh:releases', () =>
    ghJson(run, ['api', `repos/${owner}/${name}/releases?per_page=100`], cwd),
  );

  let workflowRuns = null;
  if (includeActions) {
    workflowRuns = await attempt(sources, warnings, 'gh:actions-runs', () =>
      ghJson(
        run,
        [
          'run', 'list', '--repo', `${owner}/${name}`, '--limit', '200',
          '--json', 'databaseId,name,workflowName,event,status,conclusion,createdAt,updatedAt,headBranch,headSha',
        ],
        cwd,
      ),
    );
  }

  const contributors = await attempt(sources, warnings, 'gh:contributors', () =>
    ghJson(run, ['api', `repos/${owner}/${name}/contributors?per_page=100`], cwd),
  );

  let discussions = null;
  if (includeDiscussions) {
    discussions = [];
    let after = null;
    for (let page = 0; page < 10; page += 1) {
      const args = ['api', 'graphql', '-f', `query=${DISCUSSIONS_QUERY}`, '-f', `owner=${owner}`, '-f', `name=${name}`];
      if (after) args.push('-f', `after=${after}`);
      const response = await attempt(sources, warnings, `gh:discussions:${page}`, () => ghJson(run, args, cwd));
      if (!response) break;
      const connection = response?.data?.repository?.discussions;
      discussions.push(...toArray(connection?.nodes));
      if (!connection?.pageInfo?.hasNextPage) break;
      after = connection.pageInfo.endCursor;
    }
  }

  const reviewThreads = [];
  const inlineComments = [];
  const fileStatusByPr = new Map();
  const coveredPrNumbers = new Set();
  if (includeReviewThreads && selectedPrNumbers.size > 0) {
    let after = null;
    const maxPages = Math.max(20, Math.ceil(selectedPrNumbers.size / 25) + 2);
    for (let page = 0; page < maxPages; page += 1) {
      const args = ['api', 'graphql', '-f', `query=${REVIEW_THREAD_QUERY}`, '-f', `owner=${owner}`, '-f', `name=${name}`];
      if (after) args.push('-f', `after=${after}`);
      const response = await attempt(sources, warnings, `gh:review-threads:${page}`, () => ghJson(run, args, cwd));
      if (!response) break;
      const connection = response?.data?.repository?.pullRequests;
      for (const pr of toArray(connection?.nodes)) {
        if (!selectedPrNumbers.has(Number(pr.number))) continue;
        coveredPrNumbers.add(Number(pr.number));
        if (pr.files?.pageInfo?.hasNextPage) {
          warnings.push(`file list for PR #${pr.number} was truncated at 100 in the review-thread query`);
        }
        const statuses = new Map(
          toArray(pr.files?.nodes).map((file) => [asString(file.path), normalizeChangeType(file.changeType)]),
        );
        if (statuses.size > 0) fileStatusByPr.set(Number(pr.number), statuses);
        if (pr.reviewThreads?.pageInfo?.hasNextPage) {
          warnings.push(`review threads for PR #${pr.number} were truncated at 100; findings may be missing`);
        }
        for (const thread of toArray(pr.reviewThreads?.nodes)) {
          const comments = toArray(thread.comments?.nodes);
          if (thread.comments?.pageInfo?.hasNextPage) {
            warnings.push(`review comments for PR #${pr.number} ${thread.path ?? ''} were truncated at 25; replies may be missing`);
          }
          reviewThreads.push({
            pullRequestNumber: pr.number,
            path: thread.path ?? null,
            line: thread.line ?? null,
            isResolved: Boolean(thread.isResolved),
            isOutdated: Boolean(thread.isOutdated),
            comments: comments.map((comment) => ({
              author: normalizeAuthor(comment.author),
              body: truncate(redactSensitive(asString(comment.body)), 2000),
              createdAt: comment.createdAt ?? null,
            })),
          });
          comments.forEach((comment, index) => {
            inlineComments.push({
              pullRequestNumber: pr.number,
              kind: 'review-comment',
              author: normalizeAuthor(comment.author),
              body: truncate(redactSensitive(asString(comment.body)), 2000),
              createdAt: comment.createdAt ?? null,
              path: thread.path ?? null,
              line: thread.line ?? null,
              isThreadResolved: Boolean(thread.isResolved),
              commentIndex: index,
            });
          });
        }
      }
      if (!connection?.pageInfo?.hasNextPage) break;
      after = connection.pageInfo.endCursor;
    }
    if (coveredPrNumbers.size < selectedPrNumbers.size) {
      warnings.push(
        `review evidence covered ${coveredPrNumbers.size} of ${selectedPrNumbers.size} selected pull requests`,
      );
    }
    for (const pr of pullRequests) {
      const statuses = fileStatusByPr.get(Number(pr.number));
      if (!statuses) continue;
      // gh pr list may omit per-file status; the GraphQL pass restores it so
      // deletions are not credited as modifications.
      pr.files = pr.files.map((file) => ({ ...file, changeType: statuses.get(file.path) ?? file.changeType }));
    }
  }

  const codeowners = readCodeowners(cwd);

  return {
    metadata,
    languages,
    pullRequests,
    issues: toArray(issues)
      .map(normalizeIssue)
      .filter((issue) => withinSince(issue.closedAt ?? issue.createdAt)),
    releases: toArray(releases)
      .map(normalizeRelease)
      .filter((release) => withinSince(release.publishedAt ?? release.createdAt)),
    workflowRuns: toArray(workflowRuns)
      .map(normalizeWorkflowRun)
      .filter((runRecord) => withinSince(runRecord.createdAt)),
    contributors: toArray(contributors).map((contributor) => ({
      login: asString(contributor.login),
      type: asString(contributor.type) || 'User',
      contributions: Number(contributor.contributions) || 0,
    })),
    discussions: toArray(discussions)
      .map((discussion) => ({
        number: discussion.number,
        title: asString(discussion.title),
        createdAt: discussion.createdAt ?? null,
        closedAt: discussion.closedAt ?? null,
        author: normalizeAuthor(discussion.author),
        category: asString(discussion.category?.name),
        commentCount: Number(discussion.comments?.totalCount) || 0,
      }))
      .filter((discussion) => withinSince(discussion.createdAt)),
    reviewThreads,
    inlineComments,
    codeowners,
  };
}

function readCodeowners(cwd) {
  if (!cwd) return [];
  const candidates = ['.github/CODEOWNERS', 'CODEOWNERS', 'docs/CODEOWNERS'];
  for (const candidate of candidates) {
    const file = path.join(cwd, candidate);
    if (!existsSync(file)) continue;
    const lines = readFileSync(file, 'utf8').split(/\r?\n/);
    const owners = [];
    for (const line of lines) {
      const value = line.replace(/#.*$/, '').trim();
      if (!value) continue;
      const tokens = value.split(/\s+/).slice(1);
      for (const token of tokens) {
        const cleaned = token.replace(/^@/, '');
        // Keep user and org/team handles; drop emails and anything else.
        if (/^[A-Za-z0-9-]+(?:\/[A-Za-z0-9-]+)?$/.test(cleaned)) owners.push(cleaned);
      }
    }
    return unique(owners).sort();
  }
  return [];
}

/**
 * Count workspace-level metadata without reading file contents.
 *
 * Walks the working tree once, bounded by maxFiles, skipping dependency and
 * build directories. Used for the metadata section of the report only - none
 * of these counts drive ROI.
 */
export function collectWorkspaceMetrics({ cwd, maxFiles = 20_000 } = {}) {
  if (!cwd || !existsSync(cwd)) {
    return { available: false, reason: 'working directory not found' };
  }

  const skipDirs = new Set([
    '.git', 'node_modules', 'dist', 'build', '.venv', 'venv', 'vendor', 'target',
    'coverage', '.next', 'out', '.gradle', '.terraform', '__pycache__', '.idea',
    '.vscode', 'bin', 'obj', 'Pods', '.mypy_cache', '.pytest_cache',
  ]);

  const projectManifests = new Set([
    'pom.xml', 'build.gradle', 'build.gradle.kts', 'settings.gradle', 'settings.gradle.kts',
    'go.mod', 'Cargo.toml', 'pyproject.toml', 'composer.json', 'Gemfile', 'mix.exs',
    'pubspec.yaml', 'CMakeLists.txt',
  ]);
  const projectExtensions = new Set(['csproj', 'sln', 'fsproj', 'vbproj']);
  const serviceDescriptors = new Set([
    'dockerfile', 'serverless.yml', 'serverless.yaml', 'procfile', 'app.yaml', 'fly.toml',
  ]);

  const metrics = {
    available: true,
    filesScanned: 0,
    truncated: false,
    packageCount: 0,
    projectRoots: new Set(),
    serviceDescriptors: 0,
    documentation: { files: 0, bytes: 0 },
    testSuite: { files: 0, bytes: 0 },
    manifests: {},
  };

  const stack = [cwd];
  walk: while (stack.length > 0) {
    if (metrics.filesScanned >= maxFiles) {
      metrics.truncated = true;
      break;
    }
    const dir = stack.pop();
    let entries;
    try {
      entries = readdirSync(dir, { withFileTypes: true });
    } catch {
      continue;
    }
    for (const entry of entries) {
      if (entry.isSymbolicLink()) continue;
      const full = path.join(dir, entry.name);
      if (entry.isDirectory()) {
        if (skipDirs.has(entry.name)) continue;
        stack.push(full);
        continue;
      }
      if (!entry.isFile()) continue;
      if (metrics.filesScanned >= maxFiles) {
        metrics.truncated = true;
        break walk;
      }

      metrics.filesScanned += 1;
      const relative = path.relative(cwd, full).replace(/\\/g, '/');
      const lower = entry.name.toLowerCase();
      const ext = lower.includes('.') ? lower.split('.').pop() : '';
      let size = 0;
      try {
        size = statSync(full).size;
      } catch {
        size = 0;
      }

      metrics.manifests[ext || lower] = (metrics.manifests[ext || lower] ?? 0) + 1;

      if (lower === 'package.json') metrics.packageCount += 1;

      if (projectManifests.has(entry.name) || projectExtensions.has(ext)) {
        metrics.projectRoots.add(path.dirname(relative) || '.');
      }
      if (serviceDescriptors.has(lower) || /^docker-compose.*\.ya?ml$/.test(lower)) {
        metrics.serviceDescriptors += 1;
      }

      if (/\.(md|mdx|rst|adoc)$/.test(lower)) {
        metrics.documentation.files += 1;
        metrics.documentation.bytes += size;
      }
      if (isTestPath(relative)) {
        metrics.testSuite.files += 1;
        metrics.testSuite.bytes += size;
      }
    }
  }

  return {
    available: true,
    filesScanned: metrics.filesScanned,
    truncated: metrics.truncated,
    packageCount: metrics.packageCount,
    projectCount: metrics.projectRoots.size,
    serviceCount: metrics.serviceDescriptors,
    documentation: metrics.documentation,
    testSuite: metrics.testSuite,
    manifests: Object.fromEntries(
      Object.entries(metrics.manifests).sort(([a], [b]) => a.localeCompare(b)),
    ),
  };
}

/**
 * Collect an evidence bundle.
 *
 * Returns a plain object suitable for JSON serialisation. Callers can run
 * it online (git + gh), git-only, or through a fake runner in tests.
 */
export async function collectEvidence({
  repo = null,
  cwd = process.cwd(),
  since = null,
  maxPrs = 200,
  maxCommits = 2000,
  includeDiscussions = true,
  includeActions = true,
  includeReviewThreads = true,
  includeWorkspace = true,
  maxWorkspaceFiles = 20_000,
  gitOnly = false,
  runner = createRunner(),
  now = new Date(),
} = {}) {
  const sources = [];
  const warnings = [];
  const requestedRepo = repo;

  const gitTool = await toolAvailable(runner, 'git');
  const ghTool = gitOnly ? { available: false, version: null } : await toolAvailable(runner, 'gh');

  const git = gitTool.available
    ? await collectGit({ run: runner, cwd, since, maxCommits, sources, warnings })
    : null;

  if (!gitTool.available) warnings.push('git is not available; local history was not inspected');

  let resolvedRepo = repo;
  if (!resolvedRepo && git?.parsedRemote) resolvedRepo = git.parsedRemote;
  if (typeof resolvedRepo === 'string') resolvedRepo = parseRepoFromString(resolvedRepo);

  const requested = typeof requestedRepo === 'string' ? parseRepoFromString(requestedRepo) : requestedRepo;
  const explicitRemote = Boolean(requested?.owner && requested?.name);
  // For an explicit remote audit, local evidence is trusted only when the
  // checkout is verifiably that repository; --git-only is an intentional
  // local-history workflow.
  const localRepoMatches =
    !explicitRemote ||
    gitOnly ||
    (git?.parsedRemote
      ? requested.owner.toLowerCase() === git.parsedRemote.owner.toLowerCase() &&
        requested.name.toLowerCase() === git.parsedRemote.name.toLowerCase()
      : false);

  let github = null;
  if (!gitOnly && ghTool.available && resolvedRepo?.owner && resolvedRepo?.name) {
    github = await collectGitHub({
      run: runner,
      repo: resolvedRepo,
      cwd,
      since,
      maxPrs,
      includeDiscussions,
      includeActions,
      includeReviewThreads,
      sources,
      warnings,
    });
  } else if (!gitOnly && !ghTool.available) {
    warnings.push('gh is not available; GitHub data was skipped and only local git evidence was collected');
  } else if (!gitOnly && !resolvedRepo) {
    warnings.push('no GitHub owner/name could be resolved; pass --repo owner/name or set a git remote');
  }

  const metadata = github?.metadata ?? null;
  const repository = {
    owner: resolvedRepo?.owner ?? metadata?.owner?.login ?? '',
    name: resolvedRepo?.name ?? metadata?.name ?? '',
    fullName:
      resolvedRepo?.owner && resolvedRepo?.name
        ? `${resolvedRepo.owner}/${resolvedRepo.name}`
        : asString(metadata?.full_name),
    createdAt: metadata?.created_at ?? (localRepoMatches ? git?.firstCommitDate : null) ?? null,
    updatedAt: metadata?.updated_at ?? null,
    defaultBranch: metadata?.default_branch ?? null,
    isPrivate: metadata?.private ?? null,
    archived: metadata?.archived ?? null,
    stars: Number(metadata?.stargazers_count) || 0,
    forks: Number(metadata?.forks_count) || 0,
    openIssues: Number(metadata?.open_issues_count) || 0,
    primaryLanguage: metadata?.language ?? null,
    languages: github?.languages ?? {},
    sizeKb: Number(metadata?.size) || 0,
    codeowners: localRepoMatches ? (github?.codeowners ?? []) : [],
  };

  const workspace =
    includeWorkspace && localRepoMatches
      ? collectWorkspaceMetrics({ cwd, maxFiles: maxWorkspaceFiles })
      : {
          available: false,
          reason: localRepoMatches ? 'workspace scan disabled' : 'local checkout does not match the requested repository',
        };

  const prCommits = toArray(github?.pullRequests).flatMap((pr) => pr.commits);
  let gitCommits = toArray(git?.commits);
  if (!localRepoMatches) {
    gitCommits = [];
    warnings.push(
      `local checkout could not be verified as ${requested.owner}/${requested.name}; local commits were excluded from the audit and local metadata was ignored`,
    );
  }
  const commitBySha = new Map();
  for (const commit of [...gitCommits, ...prCommits]) {
    if (!commit.sha) continue;
    const existing = commitBySha.get(commit.sha);
    if (!existing) {
      commitBySha.set(commit.sha, commit);
      continue;
    }
    // Keep the richer record: local git knows the file list and full message,
    // GitHub knows the pull request number and the account identity.
    const preferredAuthor = existing.author?.login ? existing.author : commit.author?.login ? commit.author : existing.author;
    const otherAuthor = preferredAuthor === existing.author ? commit.author : existing.author;
    commitBySha.set(commit.sha, {
      ...existing,
      pullRequestNumber: existing.pullRequestNumber ?? commit.pullRequestNumber ?? null,
      files: toArray(existing.files).length > 0 ? existing.files : toArray(commit.files),
      message: existing.message ?? commit.message,
      author: {
        ...preferredAuthor,
        login: preferredAuthor?.login ?? otherAuthor?.login ?? null,
        name: preferredAuthor?.name ?? otherAuthor?.name ?? null,
        type: preferredAuthor?.type ?? otherAuthor?.type ?? null,
      },
    });
  }
  const commits = [...commitBySha.values()].map(normaliseCommit);

  const reviews = toArray(github?.pullRequests).flatMap((pr) => pr.reviews);
  const prComments = toArray(github?.pullRequests).flatMap((pr) => pr.comments);
  const reviewComments = [
    // Thread-derived copies come first so deduplication keeps the copy that
    // carries threadIndex.
    ...toArray(github?.reviewThreads).flatMap((thread, threadIndex) =>
      toArray(thread.comments).map((comment, index) => ({
        pullRequestNumber: thread.pullRequestNumber,
        kind: 'review-comment',
        author: comment.author,
        body: comment.body,
        createdAt: comment.createdAt,
        path: thread.path,
        line: thread.line,
        isThreadResolved: thread.isResolved,
        threadIndex,
        commentIndex: index,
      })),
    ),
    ...toArray(github?.inlineComments),
  ];
  const dedupedReviewComments = [];
  const seenComments = new Set();
  for (const comment of reviewComments) {
    // Line is part of the identity: two findings with the same text on
    // different lines are distinct comments.
    const key = `${comment.pullRequestNumber}|${comment.author?.login}|${comment.path ?? ''}|${comment.line ?? ''}|${comment.createdAt}|${comment.body}`;
    if (seenComments.has(key)) continue;
    seenComments.add(key);
    dedupedReviewComments.push(comment);
  }

  const bundle = {
    schemaVersion: EVIDENCE_SCHEMA_VERSION,
    generatedAt: now.toISOString(),
    repository,
    workspace,
    git: {
      topLevel: localRepoMatches ? (git?.topLevel ?? null) : null,
      commitCount: localRepoMatches ? (git?.commitCount ?? commits.length) : 0,
      firstCommitDate: localRepoMatches ? (git?.firstCommitDate ?? null) : null,
      tags: localRepoMatches ? (git?.tags ?? []) : [],
      branches: localRepoMatches ? (git?.branches ?? []) : [],
      activeMonths: localRepoMatches ? (git?.activeMonths ?? []) : [],
    },
    pullRequests: toArray(github?.pullRequests).map((pr) => ({
      ...pr,
      reviews: undefined,
      comments: undefined,
      commits: undefined,
    })),
    issues: toArray(github?.issues),
    discussions: toArray(github?.discussions),
    releases: toArray(github?.releases),
    workflowRuns: toArray(github?.workflowRuns),
    contributors: toArray(github?.contributors),
    commits,
    reviews,
    reviewComments: dedupedReviewComments,
    issueComments: prComments,
    reviewThreads: toArray(github?.reviewThreads),
    collection: {
      mode: github ? 'online' : git ? 'git-only' : 'offline',
      collectedAt: now.toISOString(),
      since,
      maxPrs,
      tools: { git: gitTool, gh: ghTool },
      sources,
      warnings: unique(warnings.map((warning) => truncate(redactSensitive(warning), 400))),
    },
  };

  bundle.evidenceSha256 = sha256Hex(canonicalJson(bundle));
  return bundle;
}

export function parseRepoFromString(value) {
  const match = asString(value).match(/^(?<owner>[A-Za-z0-9-]+)\/(?<name>[A-Za-z0-9._-]+)$/);
  if (!match?.groups) return null;
  return { owner: match.groups.owner, name: match.groups.name };
}

function parseCliArgs(argv) {
  const options = {
    repo: null,
    cwd: process.cwd(),
    since: null,
    maxPrs: 200,
    maxCommits: 2000,
    out: null,
    gitOnly: false,
    noDiscussions: false,
    noActions: false,
    noReviewThreads: false,
    help: false,
  };
  for (let index = 0; index < argv.length; index += 1) {
    const arg = argv[index];
    const next = () => {
      index += 1;
      if (index >= argv.length) throw new Error(`${arg} requires a value`);
      return argv[index];
    };
    switch (arg) {
      case '--repo': options.repo = next(); break;
      case '--cwd': options.cwd = next(); break;
      case '--since': options.since = next(); break;
      case '--max-prs': options.maxPrs = Number(next()); break;
      case '--max-commits': options.maxCommits = Number(next()); break;
      case '--out': options.out = next(); break;
      case '--git-only': options.gitOnly = true; break;
      case '--no-discussions': options.noDiscussions = true; break;
      case '--no-actions': options.noActions = true; break;
      case '--no-review-threads': options.noReviewThreads = true; break;
      case '--help': case '-h': options.help = true; break;
      default: throw new Error(`unknown argument: ${arg}`);
    }
  }
  return options;
}

export const COLLECT_USAGE = `Usage: node collect.mjs [options]

Read-only collection of git and GitHub evidence.

Options:
  --repo <owner/name>   Repository to query (default: parsed from the git remote)
  --cwd <path>          Local repository path (default: current directory)
  --since <ISO date>    Limit git and GitHub collection to this date
  --max-prs <n>         Maximum pull requests to fetch (default: 200)
  --max-commits <n>     Maximum local commits to inspect (default: 2000)
  --out <file>          Write the evidence bundle to a file (default: stdout)
  --git-only            Skip GitHub entirely and use local git history
  --no-discussions      Skip GitHub Discussions
  --no-actions          Skip GitHub Actions runs
  --no-review-threads   Skip inline review threads (GraphQL)
  -h, --help            Show this help

No command in this script mutates the repository or GitHub.`;

async function cli() {
  const options = parseCliArgs(process.argv.slice(2));
  if (options.help) {
    process.stdout.write(`${COLLECT_USAGE}\n`);
    return;
  }
  const bundle = await collectEvidence({
    repo: options.repo,
    cwd: options.cwd,
    since: options.since,
    maxPrs: options.maxPrs,
    maxCommits: options.maxCommits,
    includeDiscussions: !options.noDiscussions,
    includeActions: !options.noActions,
    includeReviewThreads: !options.noReviewThreads,
    gitOnly: options.gitOnly,
  });
  const text = `${JSON.stringify(bundle, null, 2)}\n`;
  if (options.out) {
    const { writeFileSync, mkdirSync } = await import('node:fs');
    mkdirSync(path.dirname(path.resolve(options.out)), { recursive: true });
    writeFileSync(options.out, text, 'utf8');
    process.stdout.write(
      `evidence written: ${options.out} (${bundle.pullRequests.length} PRs, ${bundle.commits.length} commits, ${bundle.collection.sources.filter((s) => s.ok).length}/${bundle.collection.sources.length} sources ok)\n`,
    );
  } else {
    process.stdout.write(text);
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  cli().catch((error) => {
    process.stderr.write(`${redactSensitive(error.message)}\n`);
    process.exitCode = 2;
  });
}
