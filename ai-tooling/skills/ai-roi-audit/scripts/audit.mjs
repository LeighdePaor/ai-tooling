#!/usr/bin/env node
/**
 * ai-roi-audit CLI.
 *
 * Reads an evidence bundle (online collection or an offline export), applies
 * the ROI model, and writes the executive, engineering and JSON reports under
 * the configured reports directory. Never mutates source code, never prints
 * credentials, and never sends data anywhere.
 */
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { collectEvidence } from './collect.mjs';
import { ConfigError, loadConfig } from './lib/config.mjs';
import { renderEngineering, renderExecutive, renderJson } from './lib/render.mjs';
import { createRunId, historyEntry, mergeHistory, runAudit } from './lib/roi.mjs';
import {
  formatHours,
  formatMoney,
  formatPercent,
  parseDate,
  redactSensitive,
  toArray,
} from './lib/util.mjs';

export const AUDIT_USAGE = `Usage: node audit.mjs (--offline <evidence.json> | --online) [options]

Estimate AI-generated engineering, review, testing, documentation and
defect-prevention value for a repository, with evidence and confidence scores.

Input:
  --offline <file>       Read a cached evidence export (no network)
  --online               Collect evidence with git and gh first
  --repo <owner/name>    Repository for --online (default: git remote)
  --cwd <path>           Local repository for --online (default: current dir)
  --since <ISO date>     Limit --online collection to this date
  --max-prs <n>          Maximum pull requests for --online (default: 200)
  --git-only             With --online, skip GitHub and use local git only
  --save-evidence <file> With --online, also write the collected evidence bundle

Configuration:
  --config <file>        Configuration JSON (default: ai-roi-audit.config.json)
  --root <path>          Repository root for relative paths (default: current dir)

Output:
  --out <dir>            Output directory (default: <root>/<output.reportsDir>/<runId>)
  --dry-run              Print the selected report to stdout; write nothing
  --format <name>        With --dry-run: executive (default), engineering or json
  --no-history           Do not append to .ai-roi-history.json
  --run-id <id>          Override the timestamped run id
  --now <ISO date>       Override the clock (reproducible reports)
  -h, --help             Show this help

Exit codes: 0 success, 2 usage or configuration error.`;

export function parseCliArgs(argv) {
  const options = {
    offline: null,
    online: false,
    repo: null,
    cwd: process.cwd(),
    root: process.cwd(),
    since: null,
    maxPrs: 200,
    gitOnly: false,
    saveEvidence: null,
    config: null,
    out: null,
    dryRun: false,
    format: 'executive',
    noHistory: false,
    runId: null,
    now: null,
    help: false,
  };
  for (let index = 0; index < argv.length; index += 1) {
    const arg = argv[index];
    const next = () => {
      index += 1;
      if (index >= argv.length) throw new Error(`${arg} requires a value`);
      const value = argv[index];
      // A following option is a missing operand, not a path named "--x".
      if (value.startsWith('--')) throw new Error(`${arg} requires a value, got option ${value}`);
      return value;
    };
    switch (arg) {
      case '--offline': options.offline = next(); break;
      case '--online': options.online = true; break;
      case '--repo': options.repo = next(); break;
      case '--cwd': options.cwd = next(); break;
      case '--root': options.root = next(); break;
      case '--since': options.since = next(); break;
      case '--max-prs': options.maxPrs = Number(next()); break;
      case '--git-only': options.gitOnly = true; break;
      case '--save-evidence': options.saveEvidence = next(); break;
      case '--config': options.config = next(); break;
      case '--out': options.out = next(); break;
      case '--dry-run': options.dryRun = true; break;
      case '--format': options.format = next(); break;
      case '--no-history': options.noHistory = true; break;
      case '--run-id': options.runId = next(); break;
      case '--now': options.now = next(); break;
      case '--help': case '-h': options.help = true; break;
      default: throw new Error(`unknown argument: ${arg}`);
    }
  }
  if (!['executive', 'engineering', 'json'].includes(options.format)) {
    throw new Error('--format must be executive, engineering or json');
  }
  if (!Number.isInteger(options.maxPrs) || options.maxPrs <= 0) {
    throw new Error('--max-prs must be a positive integer');
  }
  if (options.since !== null && Number.isNaN(Date.parse(options.since))) {
    throw new Error('--since must be an ISO date');
  }
  if (options.now !== null && Number.isNaN(Date.parse(options.now))) {
    throw new Error('--now must be an ISO date');
  }
  return options;
}

function normalizeEvidence(raw) {
  const bundle = raw && typeof raw === 'object' ? raw : {};
  return {
    ...bundle,
    pullRequests: toArray(bundle.pullRequests),
    issues: toArray(bundle.issues),
    discussions: toArray(bundle.discussions),
    releases: toArray(bundle.releases),
    workflowRuns: toArray(bundle.workflowRuns),
    contributors: toArray(bundle.contributors),
    commits: toArray(bundle.commits),
    reviews: toArray(bundle.reviews),
    reviewComments: toArray(bundle.reviewComments),
    issueComments: toArray(bundle.issueComments),
    reviewThreads: toArray(bundle.reviewThreads),
    collection: bundle.collection ?? { mode: 'offline', sources: [], warnings: [] },
    repository: bundle.repository ?? {},
  };
}

function readJsonFile(filePath) {
  return JSON.parse(readFileSync(filePath, 'utf8'));
}

function summaryLine(result) {
  const currency = result.costs?.currency ?? 'USD';
  const roi = result.roi;
  const cost =
    roi.aiToolCost === null
      ? 'cost not configured'
      : `cost ${formatMoney(roi.aiToolCost, currency)}`;
  const multiple = roi.roiMultiple === null ? 'multiple withheld' : `${roi.roiMultiple}x`;
  return [
    `run ${result.run.runId}`,
    `value ${formatMoney(roi.totalValue, currency)} (${formatHours(roi.totalHours)})`,
    cost,
    multiple,
    roi.roiPercentage === null ? null : formatPercent(roi.roiPercentage),
    `confidence ${result.confidence.overall.score}/100 ${result.confidence.overall.bandLabel}`,
  ]
    .filter(Boolean)
    .join(' | ');
}

export const REPORT_FILENAMES = Object.freeze([
  'ai-roi-executive.md',
  'ai-roi-engineering.md',
  'ai-roi-report.json',
]);

// A repeated --run-id (or --out) must not replace earlier reports: the history
// file keeps only summaries, so the detailed result would be lost.
export function assertOutputAvailable(outDir) {
  const existing = REPORT_FILENAMES.map((name) => path.join(outDir, name)).filter((file) =>
    existsSync(file),
  );
  if (existing.length > 0) {
    throw new Error(
      `refusing to overwrite existing reports in ${outDir} (${existing
        .map((file) => path.basename(file))
        .join(', ')}); choose another --run-id or --out`,
    );
  }
}

function writeReports({ result, outDir, historyPath, writeHistory, historyLimit }) {
  assertOutputAvailable(outDir);
  mkdirSync(outDir, { recursive: true });
  const files = {
    executive: path.join(outDir, 'ai-roi-executive.md'),
    engineering: path.join(outDir, 'ai-roi-engineering.md'),
    json: path.join(outDir, 'ai-roi-report.json'),
  };
  writeFileSync(files.executive, renderExecutive(result), 'utf8');
  writeFileSync(files.engineering, renderEngineering(result), 'utf8');
  writeFileSync(files.json, renderJson(result), 'utf8');

  let historyWritten = null;
  if (writeHistory) {
    let existing = null;
    if (existsSync(historyPath)) {
      try {
        existing = readJsonFile(historyPath);
      } catch (error) {
        // Refuse to overwrite a file we cannot read: it may still hold
        // recoverable trend records.
        throw new Error(`cannot read existing history at ${historyPath}: ${error.message}`);
      }
    }
    const history = mergeHistory(existing, historyEntry(result), { limit: historyLimit });
    mkdirSync(path.dirname(historyPath), { recursive: true });
    writeFileSync(historyPath, `${JSON.stringify(history, null, 2)}\n`, 'utf8');
    historyWritten = historyPath;
  }

  return { files, historyWritten };
}

export async function main(argv = process.argv.slice(2)) {
  const options = parseCliArgs(argv);
  if (options.help) {
    process.stdout.write(`${AUDIT_USAGE}\n`);
    return 0;
  }
  if (!options.offline && !options.online) {
    throw new Error('one of --offline <evidence.json> or --online is required');
  }
  if (options.offline && options.online) {
    throw new Error('use either --offline or --online, not both');
  }
  if (options.dryRun && options.saveEvidence) {
    throw new Error('--save-evidence cannot be combined with --dry-run');
  }

  const root = path.resolve(options.root);
  const loaded = loadConfig(options.config, { root });
  const config = loaded.config;

  const now = options.now ? parseDate(options.now) : new Date();
  if (!now) throw new Error('--now must be an ISO date');

  let bundle;
  if (options.offline) {
    bundle = normalizeEvidence(readJsonFile(path.resolve(root, options.offline)));
  } else {
    bundle = await collectEvidence({
      repo: options.repo,
      cwd: path.resolve(options.cwd),
      since: options.since ?? config.since ?? null,
      maxPrs: options.maxPrs,
      gitOnly: options.gitOnly,
    });
    if (options.saveEvidence) {
      const target = path.resolve(root, options.saveEvidence);
      mkdirSync(path.dirname(target), { recursive: true });
      writeFileSync(target, `${JSON.stringify(bundle, null, 2)}\n`, 'utf8');
    }
  }

  const runId = options.runId ?? createRunId(now);
  const relativeConfigPath =
    loaded.path && !path.relative(root, loaded.path).startsWith('..')
      ? path.relative(root, loaded.path).replace(/\\/g, '/')
      : loaded.path;
  const result = runAudit({
    bundle,
    config,
    now,
    runId,
    configPath: relativeConfigPath,
    configHashValue: loaded.hash,
  });

  if (options.dryRun) {
    if (options.format === 'json') process.stdout.write(renderJson(result));
    else if (options.format === 'engineering') process.stdout.write(renderEngineering(result));
    else process.stdout.write(renderExecutive(result));
    return 0;
  }

  const reportsRoot = path.resolve(root, config.output.reportsDir);
  const outDir = options.out ? path.resolve(root, options.out) : path.join(reportsRoot, runId);
  const historyPath = path.join(reportsRoot, '.ai-roi-history.json');
  const { files, historyWritten } = writeReports({
    result,
    outDir,
    historyPath,
    writeHistory: !options.noHistory && config.output.writeHistory,
    historyLimit: config.output.historyLimit,
  });

  process.stdout.write(`${summaryLine(result)}\n`);
  process.stdout.write(`executive: ${files.executive}\n`);
  process.stdout.write(`engineering: ${files.engineering}\n`);
  process.stdout.write(`json: ${files.json}\n`);
  if (historyWritten) process.stdout.write(`history: ${historyWritten}\n`);
  return 0;
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  main()
    .then((code) => {
      process.exitCode = code;
    })
    .catch((error) => {
      const message = error instanceof ConfigError
        ? [error.message, ...toArray(error.details)].join('\n  ')
        : error.message;
      process.stderr.write(`ai-roi-audit: ${redactSensitive(message)}\n`);
      process.exitCode = 2;
    });
}
