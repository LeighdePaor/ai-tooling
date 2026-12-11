import {
  attributeRepository,
  classifyCommit,
  classifyIdentity,
  discoverUnknownAgents,
  identifyHumanRoles,
  MIN_PR_AGENT_CONFIDENCE,
  summariseAttribution,
} from './agents.mjs';
import {
  classifyDocFile,
  classifyFinding,
  classifyFindingOutcome,
  inferAdoptionDate,
  isFindingLike,
  isFixturePath,
  isMockPath,
  isTestPath,
  medianLeadTimeHours,
  outcomeCredit,
  rankReviewSources,
} from './classify.mjs';
import { computeConfidence, computeEstimateConfidences } from './confidence.mjs';
import { resolveBlendedRate, resolveToolCost } from './config.mjs';
import {
  asString,
  canonicalJson,
  clamp,
  mean,
  median,
  monthsBetween,
  parseDate,
  percent,
  round,
  SCHEMA_VERSION,
  sha256Hex,
  stableSort,
  sum,
  toArray,
  topSegments,
} from './util.mjs';

export const TOOL_VERSION = '1.0.0';

const BUG_LABEL = /bug|defect|incident|regression|outage|sev[0-9-]/i;
const DEPLOY_WORKFLOW = /deploy|release|publish|production|prod|\bcd\b/i;

function prNumberOf(item) {
  const value = item?.pullRequestNumber ?? item?.pr;
  if (value === null || value === undefined || value === '') return null;
  const number = Number(value);
  return Number.isFinite(number) ? number : null;
}

function prMatches(item, prNumber) {
  const number = prNumberOf(item);
  return number !== null && number === Number(prNumber);
}

function prReviews(prNumber, reviews) {
  return reviews.filter((review) => prMatches(review, prNumber));
}

function prReviewComments(prNumber, reviewComments) {
  return reviewComments.filter((comment) => prMatches(comment, prNumber));
}

function prIssueComments(prNumber, issueComments) {
  return issueComments.filter((comment) => prMatches(comment, prNumber));
}

function filePaths(pr) {
  return toArray(pr.files).map((file) => asString(file.path ?? file)).filter(Boolean);
}

export function estimateExpectedManualHours(pr, { reviewCycles = 0, commentCount = 0 } = {}, config) {
  const effort = config.effortModel;
  const files = filePaths(pr);
  // The aggregate count can exceed the (possibly truncated) file list; never
  // let a partial list shrink the effort estimate.
  const filesChanged = Math.max(files.length, Number(pr.changedFiles) || 0);
  const modules = new Set(files.map((file) => topSegments(file, 2))).size;

  const fileComponent = Number(effort.hoursPerChangedFile) * Math.min(filesChanged, Number(effort.maxFilesCounted));
  const moduleComponent = Number(effort.hoursPerModule) * Math.min(modules, Number(effort.maxModulesCounted));
  const reviewComponent = Number(effort.reviewCycleHours) * Math.min(reviewCycles, Number(effort.maxReviewCyclesCounted));
  const commentComponent = Number(effort.commentHours) * Math.min(commentCount, 40);

  const total =
    Number(effort.basePrHours) + fileComponent + moduleComponent + reviewComponent + commentComponent;

  return {
    hours: round(clamp(total, 0, Number(effort.maxPrHours)), 2),
    inputs: {
      filesChanged,
      modules,
      reviewCycles,
      commentCount,
    },
    formula:
      'basePrHours + hoursPerChangedFile*min(files,cap) + hoursPerModule*min(modules,cap) + reviewCycleHours*min(cycles,cap) + commentHours*min(comments,40), capped at maxPrHours',
  };
}

export function codingLeverage({ codingConfidence = 0, reviewConfidence = 0 }, config) {
  const effort = config.effortModel;
  const raw =
    clamp(codingConfidence, 0, 1) * Number(effort.codingLeverage) +
    clamp(reviewConfidence, 0, 1) * Number(effort.reviewLeverage);
  const capped = Math.min(Number(effort.maxAiLeverage), raw);
  return {
    raw: round(raw, 4),
    capped: round(capped, 4),
    credited: round(capped * Number(effort.calibrationFactor), 4),
    capApplied: raw > Number(effort.maxAiLeverage),
  };
}

function severityMultiplier(severity, config) {
  const value = config.reviewModel?.severityMultiplier?.[severity];
  // An explicit zero disables credit for that severity; only an absent value
  // falls back to the neutral multiplier.
  return value === undefined || value === null ? 1 : Number(value);
}

function severityValue(severity, config) {
  return Number(config.defectModel?.severityValue?.[severity]) || 0;
}

function defectProbability(category, config) {
  return Number(config.defectModel?.defectProbability?.[category]) || 0;
}

function sourceForAuthor(author) {
  const hasIdentity = Boolean(asString(author?.login) || asString(author?.name));
  if (!hasIdentity) {
    // An anonymous comment is not evidence of a human reviewer.
    return { sourceId: 'unknown-review-source', sourceLabel: 'Unknown review source', sourceKind: 'unknown', confidence: 0.1 };
  }
  const result = classifyIdentity(
    { login: author?.login, name: author?.name, type: author?.type },
    { role: 'review' },
  );
  const top = result.agents[0];
  if (result.kind === 'bot') {
    if (top && (top.confidence ?? 0) >= MIN_PR_AGENT_CONFIDENCE) {
      return { sourceId: top.agentId, sourceLabel: top.label, sourceKind: 'ai', confidence: top.confidence };
    }
    // Generic automation (e.g. a rules-based lint bot) is not AI review.
    return {
      sourceId: 'automation-review-source',
      sourceLabel: 'Unclassified automation',
      sourceKind: 'automation',
      confidence: top?.confidence ?? 0.1,
    };
  }
  if (top && (top.confidence ?? 0) >= MIN_PR_AGENT_CONFIDENCE) {
    return { sourceId: top.agentId, sourceLabel: top.label, sourceKind: 'ai', confidence: top.confidence };
  }
  return { sourceId: 'human-reviewers', sourceLabel: 'Human reviewers', sourceKind: 'human', confidence: 0.9 };
}

function findThread(comment, threads) {
  const list = toArray(threads);
  // Collected threads keep their original order index on each comment, which
  // identifies the thread even when two threads repeat the same finding text.
  if (Number.isInteger(comment.threadIndex) && list[comment.threadIndex]) {
    const thread = list[comment.threadIndex];
    if (prMatches(thread, comment.pullRequestNumber)) return thread;
  }
  const body = asString(comment.body);
  const matches = list.filter(
    (thread) =>
      prMatches(thread, comment.pullRequestNumber) &&
      (thread.path ?? null) === (comment.path ?? null) &&
      toArray(thread.comments).some((entry) => asString(entry.body) === body),
  );
  if (matches.length === 1) return matches[0];
  if (matches.length > 1) {
    // Ambiguous text match: use the line when it identifies exactly one thread.
    const byLine = matches.filter((thread) => thread.line === comment.line);
    if (byLine.length === 1) return byLine[0];
    return null;
  }
  if (comment.isThreadResolved !== undefined) {
    return { isResolved: comment.isThreadResolved, path: comment.path ?? null, comments: [] };
  }
  return null;
}

function threadReplies(comment, thread) {
  if (!thread) return [];
  const comments = toArray(thread.comments);
  if (Number.isInteger(comment.commentIndex)) {
    return comments.slice(comment.commentIndex + 1);
  }
  const index = comments.findIndex((entry) => asString(entry.body) === asString(comment.body));
  return index >= 0 ? comments.slice(index + 1) : [];
}

function laterPrCommits(comment, commitsByPr) {
  const created = parseDate(comment.createdAt);
  // Without a timestamp on the finding, commit order cannot prove that a
  // commit came later; fall back to thread and reply evidence instead.
  if (!created) return [];
  const prNumber = prNumberOf(comment);
  if (prNumber === null) return [];
  return toArray(commitsByPr.get(prNumber)).filter((commit) => {
    const date = parseDate(commit.date);
    return date !== null && date.getTime() > created.getTime();
  });
}

function indexCommitsByPr(commits) {
  const index = new Map();
  for (const commit of toArray(commits)) {
    const prNumber = prNumberOf(commit);
    if (prNumber === null) continue;
    if (!index.has(prNumber)) index.set(prNumber, []);
    index.get(prNumber).push(commit);
  }
  return index;
}

function normalisePathReference(value) {
  return asString(value).replace(/\\/g, '/').replace(/^\.\//, '');
}

function referencesCompletePath(body, target) {
  const wanted = normalisePathReference(target);
  if (!wanted) return false;
  const tokens = asString(body).match(/[^\s`'"()<>[\],;]+/g) ?? [];
  return tokens.some((token) => {
    const reference = normalisePathReference(token)
      .replace(/:\d+(?::\d+)?$/, '')
      .replace(/[.:]+$/, '');
    return reference === wanted;
  });
}

export function findLinkedDefects(issues, finding) {
  const bugIssues = toArray(issues).filter(
    (issue) =>
      toArray(issue.labels).some((label) => BUG_LABEL.test(asString(label))) ||
      BUG_LABEL.test(asString(issue.title)),
  );
  const prReference = new RegExp(`#${finding.pullRequestNumber}\\b`);
  return bugIssues.filter((issue) => {
    const body = `${asString(issue.title)} ${asString(issue.body)}`;
    if (prReference.test(body)) return true;
    // Only a complete path reference links the defect: a mention of
    // test/src/a.ts must not boost a finding on src/a.ts.
    if (finding.path && referencesCompletePath(body, finding.path)) return true;
    return false;
  });
}

function buildFindingCandidates(bundle) {
  const candidates = [];
  for (const comment of toArray(bundle.reviewComments)) {
    // Thread replies keep informing the outcome check, but only the original
    // comment is a finding.
    if (Number(comment.commentIndex) > 0) continue;
    const pullRequestNumber = prNumberOf(comment);
    candidates.push({
      id: `review-comment:${pullRequestNumber ?? 'unknown'}:${comment.path ?? '-'}:${comment.createdAt ?? '-'}:${candidates.length}`,
      channel: 'review-comment',
      pullRequestNumber,
      author: comment.author,
      body: asString(comment.body),
      path: comment.path ?? null,
      line: comment.line ?? null,
      createdAt: comment.createdAt ?? null,
      isThreadResolved: comment.isThreadResolved,
      threadIndex: comment.threadIndex,
      commentIndex: comment.commentIndex,
    });
  }
  for (const comment of toArray(bundle.issueComments)) {
    const pullRequestNumber = prNumberOf(comment);
    candidates.push({
      id: `pr-comment:${pullRequestNumber ?? 'unknown'}:${comment.createdAt ?? '-'}:${candidates.length}`,
      channel: 'pr-comment',
      pullRequestNumber,
      author: comment.author,
      body: asString(comment.body),
      path: null,
      createdAt: comment.createdAt ?? null,
    });
  }
  for (const review of toArray(bundle.reviews)) {
    const pullRequestNumber = prNumberOf(review);
    candidates.push({
      id: `review-summary:${pullRequestNumber ?? 'unknown'}:${review.submittedAt ?? '-'}:${candidates.length}`,
      channel: 'review-summary',
      pullRequestNumber,
      author: review.author,
      body: asString(review.body),
      path: null,
      createdAt: review.submittedAt ?? null,
    });
  }
  return candidates.filter(isFindingLike);
}

export function computeFindings(bundle, config) {
  const candidates = buildFindingCandidates(bundle);
  const threads = toArray(bundle.reviewThreads);
  const commitsByPr = indexCommitsByPr(bundle.commits);
  const issues = toArray(bundle.issues);
  const maxPerPrPerAgent = Number(config.reviewModel?.maxFindingsPerPrPerAgent) || 10;

  const enriched = candidates.map((candidate) => {
    const source = sourceForAuthor(candidate.author);
    const classification = classifyFinding(candidate.body, { path: candidate.path ?? '' });
    const thread = candidate.channel === 'review-comment' ? findThread(candidate, threads) : null;
    const replies = threadReplies(candidate, thread);
    const outcome = classifyFindingOutcome({
      comment: candidate,
      thread,
      laterCommits: laterPrCommits(candidate, commitsByPr),
      replies,
    });
    const credit = outcomeCredit(outcome.outcome, {
      unresolvedCreditFactor: config.reviewModel?.unresolvedCreditFactor,
    });
    const linkedDefects = findLinkedDefects(issues, candidate);
    const confidence = round(
      clamp(source.confidence, 0, 1) * clamp(0.4 + outcome.confidence * 0.6, 0, 1),
      4,
    );

    const hours =
      Number(config.reviewModel?.effortPerFindingHours?.[classification.category] ?? 0) *
      severityMultiplier(classification.severity, config) *
      credit *
      confidence;

    const defectValue =
      severityValue(classification.severity, config) *
      defectProbability(classification.category, config) *
      credit *
      confidence *
      (linkedDefects.length > 0 ? Number(config.defectModel?.linkedDefectBoost) || 1 : 1);

    return {
      id: candidate.id,
      pullRequestNumber: candidate.pullRequestNumber,
      channel: candidate.channel,
      path: candidate.path,
      createdAt: candidate.createdAt,
      sourceId: source.sourceId,
      sourceLabel: source.sourceLabel,
      sourceKind: source.sourceKind,
      sourceConfidence: source.confidence,
      category: classification.category,
      categoryLabel: classification.categoryLabel,
      severity: classification.severity,
      outcome: outcome.outcome,
      outcomeConfidence: outcome.confidence,
      outcomeEvidence: outcome.evidence,
      credit: round(credit, 4),
      confidence,
      hours: round(hours, 2),
      defectValue: round(defectValue, 2),
      linkedDefects: linkedDefects.map((issue) => issue.number),
    };
  });

  // Cap per pull request per source so a chatty bot cannot dominate the model.
  const groups = new Map();
  for (const finding of enriched) {
    const key = `${finding.pullRequestNumber}|${finding.sourceId}`;
    if (!groups.has(key)) groups.set(key, []);
    groups.get(key).push(finding);
  }
  const capped = [];
  for (const group of groups.values()) {
    capped.push(
      ...stableSort(group, (a, b) =>
        asString(a.createdAt).localeCompare(asString(b.createdAt)) || a.id.localeCompare(b.id),
      ).slice(0, maxPerPrPerAgent),
    );
  }

  return stableSort(capped, (a, b) =>
    a.pullRequestNumber - b.pullRequestNumber ||
    asString(a.path).localeCompare(asString(b.path)) ||
    asString(a.createdAt).localeCompare(asString(b.createdAt)) ||
    a.sourceId.localeCompare(b.sourceId) ||
    a.id.localeCompare(b.id),
  );
}

function summariseFindings(findings, config) {
  const ai = findings.filter((finding) => finding.sourceKind === 'ai');
  const human = findings.filter((finding) => finding.sourceKind === 'human');
  const countBy = (items, keyFn) => {
    const counts = {};
    for (const item of items) {
      const key = keyFn(item);
      counts[key] = (counts[key] ?? 0) + 1;
    }
    return counts;
  };
  const accepted = (items) => items.filter((item) => item.outcome === 'accepted').length;
  const rejected = (items) => items.filter((item) => item.outcome === 'rejected').length;
  const unresolved = (items) => items.filter((item) => item.outcome === 'unresolved').length;
  const unknown = (items) => items.filter((item) => item.outcome === 'unknown').length;

  const aiAccuracyDenominator = accepted(ai) + rejected(ai);
  const aiAccuracy =
    aiAccuracyDenominator > 0 ? round((accepted(ai) / aiAccuracyDenominator) * 100, 1) : null;

  return {
    aiFindings: ai.length,
    aiAccepted: accepted(ai),
    aiRejected: rejected(ai),
    aiUnresolved: unresolved(ai),
    aiUnknown: unknown(ai),
    aiHours: round(sum(ai.map((finding) => finding.hours)), 2),
    aiDefectValue: round(sum(ai.map((finding) => finding.defectValue)), 0),
    aiLinkedToDefects: ai.filter((finding) => toArray(finding.linkedDefects).length > 0).length,
    humanFindings: human.length,
    humanAccepted: accepted(human),
    humanRejected: rejected(human),
    humanUnresolved: unresolved(human),
    humanHours: round(sum(human.map((finding) => finding.hours)), 2),
    humanDefectValue: round(sum(human.map((finding) => finding.defectValue)), 0),
    humanLinkedToDefects: human.filter((finding) => toArray(finding.linkedDefects).length > 0).length,
    humanValidationRate:
      human.length > 0 ? round((accepted(human) / human.length) * 100, 1) : null,
    humanOverrideRate: ai.length > 0 ? round((rejected(ai) / ai.length) * 100, 1) : null,
    aiAccuracyEstimate: aiAccuracy,
    aiAccuracyConfidence:
      aiAccuracyDenominator >= 20 ? 'medium' : aiAccuracyDenominator >= 5 ? 'low' : 'very-low',
    byCategory: countBy(findings, (finding) => finding.category),
    bySeverity: countBy(findings, (finding) => finding.severity),
    byOutcome: countBy(findings, (finding) => finding.outcome),
    byAgent: rankReviewSources(findings),
  };
}

function classifyTestFiles(files) {
  const buckets = { test: [], mock: [], fixture: [] };
  for (const file of files) {
    const path = asString(file.path ?? file);
    if (!path) continue;
    if (asString(file.changeType).toLowerCase() === 'removed') continue;
    // Specific fixture and mock rules win over the general test-directory rule.
    if (isFixturePath(path)) buckets.fixture.push(path);
    else if (isMockPath(path)) buckets.mock.push(path);
    else if (isTestPath(path)) buckets.test.push(path);
  }
  return buckets;
}

function estimateTesting(pullRequests, attributionByNumber, config, blendedRate) {
  const model = config.testingModel;
  let hours = 0;
  const contributions = [];
  for (const pr of pullRequests) {
    const attribution = attributionByNumber.get(pr.number);
    if (!attribution || attribution.codingConfidence <= 0) continue;
    const buckets = classifyTestFiles(toArray(pr.files));
    const prHours =
      buckets.test.length * Number(model.hoursPerTestFile) +
      buckets.mock.length * Number(model.hoursPerMockFile) +
      buckets.fixture.length * Number(model.hoursPerFixtureFile);
    const credited = prHours * attribution.codingConfidence * Number(model.calibrationFactor);
    if (credited <= 0) continue;
    hours += credited;
    contributions.push({
      pullRequestNumber: pr.number,
      testFiles: buckets.test.length,
      mockFiles: buckets.mock.length,
      fixtureFiles: buckets.fixture.length,
      confidence: attribution.codingConfidence,
      hours: round(credited, 2),
    });
  }
  return {
    hours: round(hours, 2),
    value: round(hours * blendedRate, 2),
    contributions,
  };
}

function estimateDocumentation(pullRequests, attributionByNumber, config, blendedRate) {
  const model = config.documentationModel;
  let hours = 0;
  const rawByType = {};
  const contributions = [];
  for (const pr of pullRequests) {
    const attribution = attributionByNumber.get(pr.number);
    if (!attribution || attribution.codingConfidence <= 0) continue;
    for (const file of toArray(pr.files)) {
      if (asString(file.changeType).toLowerCase() === 'removed') continue;
      const path = asString(file.path ?? file);
      const docType = classifyDocFile(path);
      if (!docType) continue;
      const credited =
        Number(model.hoursPerDocType?.[docType] ?? 0) *
        attribution.codingConfidence *
        Number(model.calibrationFactor);
      if (credited <= 0) continue;
      hours += credited;
      rawByType[docType] = (rawByType[docType] ?? 0) + credited;
      contributions.push({ pullRequestNumber: pr.number, path, docType, hours: round(credited, 2) });
    }
  }
  return {
    hours: round(hours, 2),
    value: round(hours * blendedRate, 2),
    byType: Object.fromEntries(
      Object.entries(rawByType).map(([docType, value]) => [docType, round(value, 2)]),
    ),
    contributions,
  };
}

/**
 * A squash or merge commit belongs to its pull request but is not one of the
 * PR's branch commits, so PR attribution never sees it. Attach its coding
 * evidence to the PR before the commit list excludes it, so the signal earns
 * PR credit once instead of being dropped.
 */
function attachSquashCommitAttribution(pullRequests, attributionByNumber, commits) {
  const prByMergeSha = new Map();
  for (const pr of toArray(pullRequests)) {
    for (const sha of [pr.mergeCommit, pr.mergeCommitSha, pr.squashCommit]) {
      if (sha) prByMergeSha.set(String(sha), Number(pr.number));
    }
  }
  for (const commit of toArray(commits)) {
    const prNumber = prByMergeSha.get(asString(commit.sha));
    if (prNumber === undefined) continue;
    const attribution = attributionByNumber.get(prNumber);
    if (!attribution) continue;
    const report = classifyCommit(commit);
    const credited = report.agents.filter(
      (agent) => (agent.confidence ?? 0) >= MIN_PR_AGENT_CONFIDENCE,
    );
    if (credited.length === 0) continue;
    for (const agent of credited) {
      const existing = attribution.codingAgents.find((entry) => entry.agentId === agent.agentId);
      if (existing) {
        existing.confidence = Math.max(existing.confidence, agent.confidence ?? 0);
        existing.occurrences = (existing.occurrences ?? 1) + 1;
      } else {
        attribution.codingAgents.push({ ...agent, role: agent.role ?? 'coding', occurrences: 1 });
      }
    }
    attribution.codingAgents = stableSort(
      attribution.codingAgents,
      (a, b) => b.confidence - a.confidence || a.agentId.localeCompare(b.agentId),
    );
    attribution.codingConfidence = round(
      attribution.codingAgents.reduce((max, agent) => Math.max(max, agent.confidence ?? 0), 0),
      4,
    );
  }
}

function estimateEngineering(pullRequests, attributionByNumber, reviews, reviewComments, issueComments, commits, config, blendedRate) {
  const perPullRequest = [];
  let hours = 0;
  for (const pr of pullRequests) {
    const attribution = attributionByNumber.get(pr.number);
    if (!attribution) continue;
    if (attribution.codingConfidence <= 0 && attribution.reviewConfidence <= 0) continue;
    const cycles = prReviews(pr.number, reviews).length;
    const commentCount =
      prReviewComments(pr.number, reviewComments).length + prIssueComments(pr.number, issueComments).length;
    const expected = estimateExpectedManualHours(pr, { reviewCycles: cycles, commentCount }, config);
    const leverage = codingLeverage(attribution, config);
    const saved = expected.hours * leverage.credited;
    hours += saved;
    perPullRequest.push({
      pullRequestNumber: pr.number,
      expectedManualHours: expected.hours,
      complexityInputs: expected.inputs,
      codingConfidence: attribution.codingConfidence,
      reviewConfidence: attribution.reviewConfidence,
      leverage: leverage.credited,
      leverageCapApplied: leverage.capApplied,
      hoursSaved: round(saved, 2),
    });
  }

  // Commits outside a pull request (direct pushes, squash-merged history,
  // git-only mode) are attribution evidence only: commit counts never drive
  // ROI. They are still classified and reported so a missing PR link stays
  // visible instead of silently disappearing. Their coding evidence is
  // attached to the matching PR before this list is formed.
  const prByMergeSha = new Map();
  const collectedPrNumbers = new Set();
  for (const pr of toArray(pullRequests)) {
    collectedPrNumbers.add(Number(pr.number));
    for (const sha of [pr.mergeCommit, pr.mergeCommitSha, pr.squashCommit]) {
      if (sha) prByMergeSha.set(String(sha), Number(pr.number));
    }
  }
  const linkedPrNumber = (commit) => {
    // A link only suppresses the unlinked record when that PR was actually
    // collected: an offline export can keep a commit linked to a missing PR.
    const direct = prNumberOf(commit);
    if (direct !== null && collectedPrNumbers.has(Number(direct))) return direct;
    const bySha = prByMergeSha.get(asString(commit.sha));
    if (bySha !== undefined) return bySha;
    const reference = asString(commit.message ?? commit.subject).match(/(?:\(#|Merge pull request #|PR #)(\d+)/i);
    if (reference && collectedPrNumbers.has(Number(reference[1]))) return Number(reference[1]);
    return null;
  };
  const unlinkedReports = toArray(commits)
    .filter((commit) => linkedPrNumber(commit) === null)
    .map((commit) => classifyCommit(commit));
  const attributed = unlinkedReports
    .filter((report) => report.agents.some((agent) => (agent.confidence ?? 0) >= MIN_PR_AGENT_CONFIDENCE))
    .map((report) => ({
      ...report,
      confidence: Math.max(
        ...report.agents
          .filter((agent) => (agent.confidence ?? 0) >= MIN_PR_AGENT_CONFIDENCE)
          .map((agent) => agent.confidence ?? 0),
      ),
    }));
  const commitMeanConfidence = attributed.length > 0 ? mean(attributed.map((report) => report.confidence)) : 0;

  return {
    hours: round(hours, 2),
    value: round(hours * blendedRate, 2),
    perPullRequest,
    commitFallback: {
      unlinkedCommitsAnalyzed: unlinkedReports.length,
      aiAttributedCommits: attributed.length,
      meanConfidence: round(commitMeanConfidence, 4),
      creditedHours: 0,
      note: 'Unlinked AI commits are attribution evidence only; commit counts never drive ROI.',
    },
  };
}

function estimateDelivery(bundle, pullRequests, attributionByNumber, adoption, config, blendedRate) {
  const model = config.deliveryModel;
  // Validate lead times before forming cohorts so gating, medians, multiplier,
  // confidence and reported sample counts all use the same samples.
  const merged = pullRequests.filter((pr) => {
    const created = parseDate(pr.createdAt);
    const mergedAt = parseDate(pr.mergedAt);
    return created !== null && mergedAt !== null && mergedAt.getTime() >= created.getTime();
  });
  const adoptionDate = parseDate(adoption.date);
  const before = adoptionDate ? merged.filter((pr) => parseDate(pr.mergedAt) < adoptionDate) : [];
  const after = adoptionDate
    ? merged.filter(
        (pr) =>
          parseDate(pr.mergedAt) >= adoptionDate &&
          (attributionByNumber.get(pr.number)?.codingConfidence ?? 0) +
            (attributionByNumber.get(pr.number)?.reviewConfidence ?? 0) >
            0,
      )
    : [];

  const medianBefore = medianLeadTimeHours(before);
  const medianAfter = medianLeadTimeHours(after);
  const minSample = Number(model.minSampleSize);

  let hours = 0;
  let reduction = null;
  let reason;
  if (!model.enabled) {
    reason = 'delivery model disabled in configuration';
  } else if (!adoptionDate) {
    reason = 'no adoption date could be configured or inferred';
  } else if (
    medianBefore === null ||
    medianAfter === null ||
    before.length < minSample ||
    after.length < minSample
  ) {
    reason = `insufficient samples (${before.length} before, ${after.length} after; minimum ${minSample} each)`;
  } else {
    reduction = Math.max(0, medianBefore - medianAfter);
    hours =
      reduction *
      after.length *
      Number(model.calibrationFactor) *
      clamp(adoption.confidence, 0, 1);
    if (medianAfter < medianBefore) {
      reason = `median lead time fell from ${medianBefore}h to ${medianAfter}h across ${after.length} AI-assisted pull requests (calibrated by adoption confidence ${adoption.confidence})`;
    } else if (medianAfter > medianBefore) {
      reason = `median lead time rose from ${medianBefore}h to ${medianAfter}h across ${after.length} AI-assisted pull requests, so no acceleration is credited`;
    } else {
      reason = `median lead time was unchanged at ${medianBefore}h across ${after.length} AI-assisted pull requests, so no acceleration is credited`;
    }
  }

  const dora = computeDora(bundle, adoptionDate, config);

  return {
    hours: round(hours, 2),
    value: round(hours * blendedRate, 2),
    adoptionDate: adoption.date,
    adoptionBasis: adoption.basis,
    adoptionConfidence: adoption.confidence,
    leadTime: {
      beforeHours: medianBefore,
      afterHours: medianAfter,
      reductionHours: reduction === null ? null : round(reduction, 2),
      beforeSamples: before.length,
      afterSamples: after.length,
      reason,
    },
    dora,
  };
}

function computeDora(bundle, adoptionDate, config) {
  const runs = toArray(bundle.workflowRuns);
  const deploys = runs.filter((run) => DEPLOY_WORKFLOW.test(`${run.name} ${run.workflowName}`));
  // Queued or in-progress runs have no outcome yet; they must not dilute the
  // change failure rate.
  const completedDeploys = deploys.filter((run) => asString(run.conclusion));
  const failed = completedDeploys.filter((run) => /failure|timed_out|startup_failure/i.test(asString(run.conclusion)));
  const dated = deploys.map((run) => parseDate(run.createdAt)).filter(Boolean).sort((a, b) => a - b);
  const spanDays = dated.length > 1 ? (dated.at(-1) - dated[0]) / 86_400_000 : 0;

  const incidents = toArray(bundle.issues).filter(
    (issue) =>
      toArray(issue.labels).some((label) => /incident|outage|sev[0-9-]/i.test(asString(label))) ||
      /\bincident\b|\boutage\b/i.test(asString(issue.title)),
  );
  const recoveryHours = incidents
    .map((issue) => {
      const created = parseDate(issue.createdAt);
      const closed = parseDate(issue.closedAt);
      return created && closed ? (closed.getTime() - created.getTime()) / 3_600_000 : null;
    })
    .filter((value) => value !== null && Number.isFinite(value) && value >= 0);

  const deploymentFrequencyPerWeek =
    spanDays > 0 ? round((deploys.length / spanDays) * 7, 2) : null;
  const changeFailureRate =
    completedDeploys.length > 0 ? round((failed.length / completedDeploys.length) * 100, 1) : null;
  const mttrHours = recoveryHours.length > 0 ? round(mean(recoveryHours), 2) : null;
  const testLikeRuns = runs.filter((run) => /test|ci|build|lint/i.test(`${run.name} ${run.workflowName}`));
  const failedTestRuns = testLikeRuns.filter((run) => /failure|timed_out|startup_failure/i.test(asString(run.conclusion)));

  const split = (items, dateOf) => {
    if (!adoptionDate) return { before: null, after: null };
    const before = items.filter((item) => {
      const date = parseDate(dateOf(item));
      return date && date < adoptionDate;
    });
    const after = items.filter((item) => {
      const date = parseDate(dateOf(item));
      return date && date >= adoptionDate;
    });
    return {
      before: before.length > 0 ? before.length : null,
      after: after.length > 0 ? after.length : null,
    };
  };

  const deploySplit = split(deploys, (run) => run.createdAt);
  const failureSplit = split(failed, (run) => run.createdAt);

  return {
    available: deploys.length > 0 || incidents.length > 0,
    leadTimeForChangesHours: medianLeadTimeHours(bundle.pullRequests),
    deploymentFrequencyPerWeek,
    changeFailureRate,
    meanTimeToRecoveryHours: mttrHours,
    deployRuns: deploys.length,
    failedDeployRuns: failed.length,
    workflowRuns: runs.length,
    failedWorkflowRuns: runs.filter((run) => /failure|timed_out|startup_failure/i.test(asString(run.conclusion))).length,
    testLikeRuns: testLikeRuns.length,
    failedTestRuns: failedTestRuns.length,
    incidentIssues: incidents.length,
    beforeAfter: {
      deployRuns: deploySplit,
      failedDeployRuns: failureSplit,
    },
    notes: [
      deploys.length === 0 ? 'no deploy-like workflow runs were found' : null,
      incidents.length === 0 ? 'no incident-labelled issues were found' : null,
      adoptionDate ? null : 'no adoption date, so before/after comparison is unavailable',
    ].filter(Boolean),
  };
}

function computePullRequestStats(pullRequests, reviews, reviewComments, issueComments) {
  const prs = toArray(pullRequests);
  const merged = prs.filter((pr) => pr.mergedAt);
  const closedUnmerged = prs.filter((pr) => !pr.mergedAt && pr.state === 'CLOSED');
  const open = prs.filter((pr) => pr.state === 'OPEN');
  const decided = merged.length + closedUnmerged.length;
  const cycles = prs.map((pr) => prReviews(pr.number, reviews).length);
  const discussion = prs.map(
    (pr) => prReviewComments(pr.number, reviewComments).length + prIssueComments(pr.number, issueComments).length,
  );
  return {
    total: prs.length,
    merged: merged.length,
    closedUnmerged: closedUnmerged.length,
    open: open.length,
    mergeRate: decided > 0 ? percent(merged.length, decided) : null,
    rejectionRate: decided > 0 ? percent(closedUnmerged.length, decided) : null,
    medianReviewCycles: round(median(cycles), 2),
    medianDiscussionComments: round(median(discussion), 2),
    medianLeadTimeHours: medianLeadTimeHours(prs),
  };
}

function computeIssueStats(issues) {
  const list = toArray(issues);
  const label = (issue, pattern) => toArray(issue.labels).some((value) => pattern.test(asString(value)));
  return {
    total: list.length,
    open: list.filter((issue) => issue.state === 'OPEN').length,
    closed: list.filter((issue) => issue.state === 'CLOSED').length,
    defectReports: list.filter((issue) => label(issue, BUG_LABEL) || BUG_LABEL.test(asString(issue.title))).length,
    enhancementRequests: list.filter((issue) => label(issue, /enhancement|feature/i)).length,
    incidents: list.filter((issue) => label(issue, /incident|outage|sev[0-9-]/i)).length,
    withLinkedPr: list.filter((issue) => /#\d+/.test(asString(issue.body))).length,
  };
}

function windowMonthsFor(bundle) {
  // The selected collection window is the most faithful cost period.
  const since = parseDate(bundle.collection?.since);
  const collectedAt = parseDate(bundle.collection?.collectedAt);
  if (since && collectedAt && collectedAt.getTime() > since.getTime()) {
    return clamp(monthsBetween(since, collectedAt) ?? 12, 1, 36);
  }
  const dates = [
    ...toArray(bundle.pullRequests).flatMap((pr) => [pr.createdAt, pr.mergedAt]),
    ...toArray(bundle.commits).map((commit) => commit.date),
    ...toArray(bundle.releases).map((release) => release.createdAt ?? release.publishedAt),
  ]
    .map(parseDate)
    .filter(Boolean)
    .sort((a, b) => a - b);
  if (dates.length < 2) return 12;
  return clamp(monthsBetween(dates[0], dates.at(-1)) ?? 12, 1, 36);
}

function buildAssumptions(config, blendedRate, toolCost, adoption) {
  return [
    `Engineering hours are valued at ${blendedRate} ${config.currency}/hour, derived from the configured role mix.`,
    `AI leverage per pull request is capped at ${Math.round(Number(config.effortModel.maxAiLeverage) * 100)}% of the expected manual effort and then multiplied by a ${Number(config.effortModel.calibrationFactor)} calibration factor.`,
    'Only accepted or resolved AI review findings earn full credit; unresolved findings earn the configured fraction and rejected findings earn none.',
    'Defect probabilities are configured priors by finding category, not observed incident rates.',
    `Tool cost is ${toolCost.total === null ? 'not configured, so ROI multiple is withheld' : `${toolCost.total} ${toolCost.currency} (${toolCost.basis})`}.`,
    `Adoption date: ${adoption.date ?? 'unknown'} (${adoption.basis}).`,
    'Lines of code, commit counts, story points and "percent AI-written" are deliberately excluded from every value calculation.',
    'Estimates use only evidence in the supplied bundle; missing sources lower confidence instead of being imputed.',
  ];
}

function buildLimitations(bundle, config, confidence) {
  const limitations = [
    'Does not prove causation: AI-assisted pull requests may differ from baseline work in scope, team, seniority or urgency, and no control group is constructed.',
    'Does not measure code quality, long-term maintainability, developer experience, learning or retention.',
    'Agent attribution is heuristic (bot accounts, logins, commit trailers, review text) and can miss agents that leave no trace or misattribute shared accounts.',
    'Defect values are configured severity priors, not observed incident or remediation costs.',
    'AI tool costs are configured list prices, not invoices, and no FX conversion is performed.',
    'Review findings that were never posted, never resolved and never followed by a file change are credited at the unresolved rate only.',
    'Delivery acceleration is an association between adoption and lead time, not an isolated effect.',
    'Offline or partial exports can only support estimates for the sections they contain.',
  ];
  if (bundle.collection?.mode !== 'online') {
    limitations.push(`Evidence was collected in "${bundle.collection?.mode}" mode; live GitHub data may differ.`);
  }
  if (confidence.capsApplied.length > 0) {
    limitations.push(
      `Confidence is capped by missing evidence: ${confidence.capsApplied.map((cap) => cap.reason).join('; ')}.`,
    );
  }
  if (toolCostMissing(config)) {
    limitations.push('No AI tool costs are configured, so only gross value is reported.');
  }
  return limitations;
}

function toolCostMissing(config) {
  return toArray(config.aiToolCosts?.tools).length === 0;
}

function evidenceDigest(bundle) {
  // The collector hashes the bundle before writing the digest into it, so the
  // digest field itself is excluded. A supplied digest is reused only when it
  // still matches the evidence; edited evidence gets a fresh digest.
  const { evidenceSha256, ...evidence } = bundle ?? {};
  const computed = sha256Hex(canonicalJson(evidence));
  return evidenceSha256 && evidenceSha256 === computed ? evidenceSha256 : computed;
}

export function runAudit({ bundle, config, now = new Date(), runId, configPath = null, configHashValue = null }) {
  const pullRequests = toArray(bundle.pullRequests);
  const reviews = toArray(bundle.reviews);
  const reviewComments = toArray(bundle.reviewComments);
  const issueComments = toArray(bundle.issueComments);
  const commits = toArray(bundle.commits);

  const attribution = attributeRepository(bundle);
  const attributionByNumber = new Map(attribution.pullRequests.map((pr) => [pr.number, pr]));
  attachSquashCommitAttribution(pullRequests, attributionByNumber, commits);
  // The attach step amends PR attribution after attributeRepository built its
  // aggregates, so rebuild them or the agent table and summary stay stale.
  Object.assign(attribution, summariseAttribution(attribution.pullRequests));

  const prsWithAi = pullRequests.map((pr) => {
    const attr = attributionByNumber.get(pr.number);
    return {
      ...pr,
      aiInvolved:
        attr !== undefined && Math.max(attr.codingConfidence ?? 0, attr.reviewConfidence ?? 0) > 0,
    };
  });

  const adoption = config.adoptionDate
    ? { date: new Date(config.adoptionDate).toISOString(), basis: 'configured adoptionDate', confidence: 1 }
    : inferAdoptionDate(prsWithAi, { minAiPrs: 3 });

  const humanRoles = identifyHumanRoles(bundle, {
    maintainerMergeThreshold: Number(config.maintainerMergeThreshold ?? 3),
  });

  const identityReports = [];
  for (const pr of pullRequests) {
    identityReports.push({
      role: 'coding',
      ...classifyIdentity(pr.author ?? {}, { role: 'coding', context: { prBody: pr.body } }),
    });
  }
  for (const comment of [...reviews, ...reviewComments, ...issueComments]) {
    identityReports.push({
      role: 'review',
      ...classifyIdentity(comment.author ?? {}, { role: 'review', context: { reviewText: comment.body } }),
    });
  }
  for (const commit of commits) {
    identityReports.push({
      role: 'coding',
      ...classifyIdentity(commit.author ?? {}, {
        role: 'coding',
        context: { commitMessage: commit.message ?? commit.subject },
      }),
    });
  }
  const unknownAgents = discoverUnknownAgents(identityReports);

  const findings = computeFindings(bundle, config);
  const findingSummary = summariseFindings(findings, config);
  const pullRequestStats = computePullRequestStats(pullRequests, reviews, reviewComments, issueComments);
  const issueStats = computeIssueStats(bundle.issues);

  const blendedRate = resolveBlendedRate(config);
  const windowMonths = windowMonthsFor(bundle);
  const toolCost = resolveToolCost(config, windowMonths);

  const engineering = estimateEngineering(
    pullRequests,
    attributionByNumber,
    reviews,
    reviewComments,
    issueComments,
    commits,
    config,
    blendedRate,
  );
  const review = {
    hours: findingSummary.aiHours,
    value: round(findingSummary.aiHours * blendedRate, 2),
    findings: findingSummary.aiFindings,
    accepted: findingSummary.aiAccepted,
    rejected: findingSummary.aiRejected,
  };
  const testing = estimateTesting(pullRequests, attributionByNumber, config, blendedRate);
  const documentation = estimateDocumentation(pullRequests, attributionByNumber, config, blendedRate);
  const delivery = estimateDelivery(bundle, prsWithAi, attributionByNumber, adoption, config, blendedRate);
  const defectPrevention = {
    hours: 0,
    value: findingSummary.aiDefectValue,
    findings: findingSummary.aiFindings,
    humanComparisonValue: findingSummary.humanDefectValue,
    combinedReviewValue: round(findingSummary.aiDefectValue + findingSummary.humanDefectValue, 2),
  };

  const confidence = computeConfidence(bundle, attribution, config, { adoptionDate: adoption.date, now });
  const estimateConfidences = computeEstimateConfidences(confidence, {
    hasReviews: reviews.length > 0 || reviewComments.length > 0,
    // Testing and documentation only consume files from coding-attributed
    // PRs; an unrelated human PR with files must not mask missing data.
    hasFiles: pullRequests.some((pr) => {
      const attribution = attributionByNumber.get(pr.number);
      return (attribution?.codingConfidence ?? 0) > 0 && filePaths(pr).length > 0;
    }),
    hasDeliverySamples:
      delivery.leadTime.beforeSamples >= Number(config.deliveryModel.minSampleSize) &&
      delivery.leadTime.afterSamples >= Number(config.deliveryModel.minSampleSize),
    deliveryEnabled: Boolean(config.deliveryModel.enabled),
    deliverySamples: { before: delivery.leadTime.beforeSamples, after: delivery.leadTime.afterSamples },
  });

  const categories = [
    { id: 'engineering', label: 'Engineering effort avoided', hours: engineering.hours, value: engineering.value },
    { id: 'review', label: 'Review effort avoided', hours: review.hours, value: review.value },
    { id: 'testing', label: 'Testing effort avoided', hours: testing.hours, value: testing.value },
    { id: 'documentation', label: 'Documentation effort avoided', hours: documentation.hours, value: documentation.value },
    { id: 'delivery', label: 'Delivery acceleration', hours: delivery.hours, value: delivery.value },
    { id: 'defectPrevention', label: 'Defect cost avoided', hours: 0, value: defectPrevention.value },
  ];

  const totalHours = round(sum(categories.map((category) => category.hours)), 2);
  const totalValue = round(sum(categories.map((category) => category.value)), 2);
  const cost = toolCost.total;
  const netBenefit = cost === null ? null : round(totalValue - cost, 2);
  const roiMultiple = cost && cost > 0 ? round(totalValue / cost, 2) : null;
  const roiPercentage = cost && cost > 0 ? round(((totalValue - cost) / cost) * 100, 1) : null;

  const assumptions = buildAssumptions(config, blendedRate, toolCost, adoption);
  const limitations = buildLimitations(bundle, config, confidence);

  return {
    schemaVersion: SCHEMA_VERSION,
    toolVersion: TOOL_VERSION,
    run: {
      runId,
      generatedAt: now.toISOString(),
      evidenceSha256: evidenceDigest(bundle),
      configHash: configHashValue,
      configPath,
      mode: bundle.collection?.mode ?? 'offline',
    },
    repository: {
      owner: bundle.repository?.owner ?? '',
      name: bundle.repository?.name ?? '',
      fullName: bundle.repository?.fullName ?? '',
      createdAt: bundle.repository?.createdAt ?? null,
      defaultBranch: bundle.repository?.defaultBranch ?? null,
      primaryLanguage: bundle.repository?.primaryLanguage ?? null,
      languages: bundle.repository?.languages ?? {},
      isPrivate: bundle.repository?.isPrivate ?? null,
    },
    collection: {
      mode: bundle.collection?.mode ?? 'offline',
      collectedAt: bundle.collection?.collectedAt ?? null,
      since: bundle.collection?.since ?? null,
      sources: toArray(bundle.collection?.sources),
      warnings: toArray(bundle.collection?.warnings),
      counts: {
        pullRequests: pullRequests.length,
        reviews: reviews.length,
        reviewComments: reviewComments.length,
        issueComments: issueComments.length,
        issues: toArray(bundle.issues).length,
        discussions: toArray(bundle.discussions).length,
        commits: commits.length,
        releases: toArray(bundle.releases).length,
        workflowRuns: toArray(bundle.workflowRuns).length,
        contributors: toArray(bundle.contributors).length,
        reviewThreads: toArray(bundle.reviewThreads).length,
      },
    },
    workspace: bundle.workspace ?? null,
    pullRequestStats,
    issueStats,
    attribution: {
      summary: attribution.summary,
      agents: attribution.agents,
      commitAttribution: attribution.commitAttribution,
      unknownAgents,
      humanRoles: {
        summary: humanRoles.summary,
        ...(config.privacy?.includeHumanIdentities ? { people: humanRoles.people } : {}),
      },
      method: [
        'automation account type or bot-suffixed login',
        'login and display-name patterns from the agent registry',
        'commit trailers and message markers (Co-authored-by, Made-with, Generated with)',
        'pull request body and workflow metadata markers',
        'review text markers for review agents',
        'unknown bots and AI-like non-bot identities are reported, not forced into a known vendor',
      ],
    },
    findings: {
      summary: findingSummary,
      byAgent: findingSummary.byAgent,
      items: findings.map((finding) => ({
        id: finding.id,
        pullRequestNumber: finding.pullRequestNumber,
        channel: finding.channel,
        path: finding.path,
        sourceId: finding.sourceId,
        sourceLabel: finding.sourceLabel,
        sourceKind: finding.sourceKind,
        category: finding.category,
        severity: finding.severity,
        outcome: finding.outcome,
        outcomeConfidence: finding.outcomeConfidence,
        outcomeEvidence: finding.outcomeEvidence,
        credit: finding.credit,
        confidence: finding.confidence,
        hours: finding.hours,
        defectValue: finding.defectValue,
        linkedDefects: finding.linkedDefects,
      })),
    },
    estimates: {
      engineering: {
        ...engineering,
        confidence: estimateConfidences.engineering,
        method:
          'expected manual hours per AI-assisted pull request x credited AI leverage x blended hourly rate',
      },
      review: {
        ...review,
        confidence: estimateConfidences.review,
        method: 'AI review findings x effort-per-finding by category and severity x outcome credit x attribution confidence',
      },
      testing: {
        ...testing,
        confidence: estimateConfidences.testing,
        method: 'AI-authored test, mock and fixture files x hours-per-file x coding attribution confidence',
      },
      documentation: {
        ...documentation,
        confidence: estimateConfidences.documentation,
        method: 'AI-authored documentation files by type x hours-per-type x coding attribution confidence',
      },
      delivery: {
        ...delivery,
        confidence: estimateConfidences.delivery,
        method: 'median lead-time reduction after adoption x AI-assisted merged pull requests x calibration x blended rate',
      },
      defectPrevention: {
        ...defectPrevention,
        confidence: estimateConfidences.defectPrevention,
        method: 'AI review findings x severity value x category defect probability x outcome credit',
      },
    },
    dora: delivery.dora,
    costs: {
      ...toolCost,
      blendedHourlyRate: blendedRate,
      windowMonths: round(windowMonths, 2),
    },
    roi: {
      categories,
      totalHours,
      totalValue,
      aiToolCost: cost,
      netBenefit,
      roiMultiple,
      roiPercentage,
      grossValueOnly: cost === null,
      confidence: confidence.score,
      confidenceBand: confidence.bandLabel,
    },
    confidence: {
      overall: confidence,
      estimates: estimateConfidences,
    },
    assumptions,
    limitations,
    secondaryMetadata: {
      note: 'Metadata only. Never used to compute value.',
      pullRequests: pullRequests.length,
      commits: commits.length,
      contributors: toArray(bundle.contributors).length,
      releases: toArray(bundle.releases).length,
      linesOfCode: null,
      storyPoints: null,
      percentAiWritten: null,
    },
    privacy: {
      humanIdentitiesIncluded: Boolean(config.privacy?.includeHumanIdentities),
      aggregation: 'Human activity is aggregated into roles by default; no email addresses are collected or reported.',
    },
  };
}

export function historyEntry(result) {
  return {
    runId: result.run.runId,
    generatedAt: result.run.generatedAt,
    repository: result.repository.fullName,
    mode: result.run.mode,
    evidenceSha256: result.run.evidenceSha256,
    configHash: result.run.configHash,
    confidence: result.confidence.overall.score,
    confidenceBand: result.confidence.overall.bandLabel,
    totalHours: result.roi.totalHours,
    totalValue: result.roi.totalValue,
    aiToolCost: result.roi.aiToolCost,
    roiMultiple: result.roi.roiMultiple,
    roiPercentage: result.roi.roiPercentage,
    byCategory: Object.fromEntries(
      result.roi.categories.map((category) => [category.id, { hours: category.hours, value: category.value }]),
    ),
  };
}

export function appendHistory(history, entry, { limit = 100 } = {}) {
  const entries = toArray(history?.entries).concat(entry);
  return {
    schemaVersion: SCHEMA_VERSION,
    updatedAt: entry.generatedAt,
    entries: entries.slice(-Math.max(1, limit)),
  };
}

export function mergeHistory(existing, entry, options) {
  const history = existing ?? { schemaVersion: SCHEMA_VERSION, entries: [] };
  return appendHistory(history, entry, options);
}

export function createRunId(now = new Date()) {
  // Keep milliseconds so two runs in the same second cannot overwrite each
  // other's reports.
  return `run-${now.toISOString().replace(/[-:]/g, '').replace(/\.(\d{3})Z$/, '$1Z')}`;
}

