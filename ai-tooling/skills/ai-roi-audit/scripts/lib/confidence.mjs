import { isFindingLike } from './classify.mjs';
import { clamp, monthsBetween, parseDate, round, toArray } from './util.mjs';

export const CONFIDENCE_BANDS = Object.freeze([
  { id: 'high', min: 75, label: 'High' },
  { id: 'medium', min: 50, label: 'Medium' },
  { id: 'low', min: 25, label: 'Low' },
  { id: 'very-low', min: 0, label: 'Very low' },
]);

export function bandFor(score) {
  const value = clamp(score, 0, 100);
  return CONFIDENCE_BANDS.find((band) => value >= band.min) ?? CONFIDENCE_BANDS.at(-1);
}

function normaliseWeights(weights, defaults) {
  // Only the factors the scorer actually uses participate in normalisation;
  // an unknown (for example misspelled) key must not skew the denominator.
  const merged = { ...defaults };
  for (const key of Object.keys(defaults)) {
    if (weights?.[key] !== undefined && weights?.[key] !== null) merged[key] = Number(weights[key]) || 0;
  }
  const entries = Object.entries(merged).map(([key, value]) => [
    key,
    Number.isFinite(Number(value)) ? Number(value) : 0,
  ]);
  // Scale by the largest weight before summing: five weights of 1e308 would
  // otherwise overflow to Infinity and normalise every factor to zero.
  const largest = entries.reduce((max, [, value]) => Math.max(max, value), 0);
  if (!(largest > 0)) return defaults;
  const scaledTotal = entries.reduce((total, [, value]) => total + value / largest, 0);
  if (!(scaledTotal > 0)) return defaults;
  return Object.fromEntries(entries.map(([key, value]) => [key, value / largest / scaledTotal]));
}

function prFiles(pr) {
  return toArray(pr.files).length;
}

function scoreDataCompleteness(bundle) {
  const prs = toArray(bundle.pullRequests);
  const checks = [
    { id: 'pull requests', weight: 0.2, present: prs.length > 0, detail: `${prs.length} pull requests` },
    { id: 'reviews', weight: 0.15, present: toArray(bundle.reviews).length > 0, detail: `${toArray(bundle.reviews).length} reviews` },
    {
      id: 'review comments',
      weight: 0.1,
      present: toArray(bundle.reviewComments).length > 0,
      detail: `${toArray(bundle.reviewComments).length} review comments`,
    },
    { id: 'commits', weight: 0.15, present: toArray(bundle.commits).length > 0, detail: `${toArray(bundle.commits).length} commits` },
    {
      id: 'changed files',
      weight: 0.1,
      present: prs.some((pr) => prFiles(pr) > 0),
      detail: 'per-file change data',
    },
    { id: 'issues', weight: 0.1, present: toArray(bundle.issues).length > 0, detail: `${toArray(bundle.issues).length} issues` },
    {
      id: 'workflow runs',
      weight: 0.05,
      present: toArray(bundle.workflowRuns).length > 0,
      detail: `${toArray(bundle.workflowRuns).length} workflow runs`,
    },
    { id: 'releases', weight: 0.05, present: toArray(bundle.releases).length > 0, detail: `${toArray(bundle.releases).length} releases` },
    {
      id: 'discussions',
      weight: 0.05,
      present: toArray(bundle.discussions).length > 0,
      detail: `${toArray(bundle.discussions).length} discussions`,
    },
    {
      id: 'contributors',
      weight: 0.05,
      present: toArray(bundle.contributors).length > 0,
      detail: `${toArray(bundle.contributors).length} contributors`,
    },
  ];

  const score = checks.reduce((total, check) => total + (check.present ? check.weight : 0), 0);
  const missing = checks.filter((check) => !check.present).map((check) => check.id);

  return {
    id: 'dataCompleteness',
    label: 'Data completeness',
    score: round(clamp(score, 0, 1), 4),
    reason:
      missing.length === 0
        ? 'all expected evidence sources were present'
        : `missing evidence: ${missing.join(', ')}`,
    detail: checks,
  };
}

function scoreAttributionCertainty(attribution) {
  const prs = toArray(attribution?.pullRequests);
  const withSignal = prs.filter((pr) => Math.max(pr.codingConfidence ?? 0, pr.reviewConfidence ?? 0) > 0);
  const commits = attribution?.commitAttribution ?? {};
  const aiCommits = Number(commits.aiAttributedCommits) || 0;
  const commitMean = Number(commits.meanConfidence) || 0;

  if (withSignal.length === 0 && aiCommits === 0) {
    return {
      id: 'attributionCertainty',
      label: 'Attribution certainty',
      score: 0,
      reason: 'no pull request or commit carried an AI-agent signal, so nothing can be attributed',
    };
  }

  const prMean =
    withSignal.length > 0
      ? withSignal.reduce(
          (total, pr) => total + Math.max(pr.codingConfidence ?? 0, pr.reviewConfidence ?? 0),
          0,
        ) / withSignal.length
      : 0;
  const prCoverage = prs.length > 0 ? withSignal.length / prs.length : 0;
  const prScore = prMean * (0.7 + 0.3 * prCoverage);

  // Commit evidence can carry the estimate when no pull request data exists,
  // but it never outweighs solid PR attribution.
  const commitScore = commitMean * clamp(aiCommits / 20, 0, 1);
  const prWeight = withSignal.length > 0 ? 0.7 : 0;
  const commitWeight = aiCommits > 0 ? 1 - prWeight : 0;
  const score = prWeight * prScore + commitWeight * commitScore;

  return {
    id: 'attributionCertainty',
    label: 'Attribution certainty',
    score: round(clamp(score, 0, 1), 4),
    reason: [
      withSignal.length > 0
        ? `mean agent-match confidence ${round(prMean * 100, 1)} across ${withSignal.length} of ${prs.length} pull requests`
        : null,
      aiCommits > 0
        ? `mean commit-agent confidence ${round(commitMean * 100, 1)} across ${aiCommits} AI-attributed commits`
        : null,
    ]
      .filter(Boolean)
      .join('; '),
  };
}

function scoreRepositoryMaturity(bundle, now = new Date()) {
  const repository = bundle.repository ?? {};
  const prs = toArray(bundle.pullRequests);
  const ageMonths = monthsBetween(repository.createdAt ?? bundle.git?.firstCommitDate, now) ?? 0;
  const activeMonths = toArray(bundle.git?.activeMonths).length;
  const contributors = toArray(bundle.contributors).length;
  const releases = toArray(bundle.releases).length;

  const parts = [
    { label: 'repository age', value: clamp(ageMonths / 24, 0, 1), reason: `${round(ageMonths, 1)} months of history` },
    { label: 'pull request volume', value: clamp(prs.length / 100, 0, 1), reason: `${prs.length} pull requests` },
    { label: 'active months', value: clamp(activeMonths / 12, 0, 1), reason: `${activeMonths} active months in the commit window` },
    { label: 'contributors', value: clamp(contributors / 10, 0, 1), reason: `${contributors} contributors` },
    { label: 'releases', value: clamp(releases / 5, 0, 1), reason: `${releases} releases` },
  ];

  return {
    id: 'repositoryMaturity',
    label: 'Repository maturity',
    score: round(parts.reduce((total, part) => total + part.value, 0) / parts.length, 4),
    reason: parts
      .filter((part) => part.value < 0.5)
      .map((part) => `${part.label}: ${part.reason}`)
      .join('; ') || 'history, volume and release data are mature enough for stable estimates',
  };
}

function scoreSampleSize(bundle, attribution) {
  const prs = toArray(bundle.pullRequests).length;
  const findings = toArray(bundle.reviews).length + toArray(bundle.reviewComments).length;
  const aiPrs = toArray(attribution?.pullRequests).filter(
    (pr) => Math.max(pr.codingConfidence ?? 0, pr.reviewConfidence ?? 0) > 0,
  ).length;

  const scale = (value, ceiling) => clamp(Math.log10(1 + value) / Math.log10(1 + ceiling), 0, 1);
  const prScore = scale(prs, 200);
  const findingScore = scale(findings, 500);
  const aiScore = scale(aiPrs, 50);
  const score = (prScore + findingScore + aiScore) / 3;

  return {
    id: 'sampleSize',
    label: 'Sample size',
    score: round(score, 4),
    reason: `${prs} pull requests, ${findings} review findings, ${aiPrs} AI-attributed pull requests`,
  };
}

function scoreHistoricalCoverage(bundle, adoptionDate) {
  const dates = toArray(bundle.pullRequests)
    .flatMap((pr) => [parseDate(pr.createdAt), parseDate(pr.mergedAt)])
    .filter(Boolean)
    .sort((a, b) => a - b);
  const spanMonths = dates.length > 1 ? monthsBetween(dates[0], dates.at(-1)) ?? 0 : 0;
  const adoption = parseDate(adoptionDate);

  const preAi = adoption
    ? toArray(bundle.pullRequests).some((pr) => parseDate(pr.mergedAt) && parseDate(pr.mergedAt) < adoption)
    : false;
  const postAi = adoption
    ? toArray(bundle.pullRequests).some((pr) => parseDate(pr.mergedAt) && parseDate(pr.mergedAt) >= adoption)
    : false;

  const score = clamp(spanMonths / 6, 0, 1) * 0.5 + (preAi ? 0.25 : 0) + (postAi ? 0.25 : 0);
  return {
    id: 'historicalCoverage',
    label: 'Historical coverage',
    score: round(score, 4),
    reason: `${round(spanMonths, 1)} months of pull request history; ${preAi ? 'pre-AI' : 'no pre-AI'} and ${
      postAi ? 'post-AI' : 'no post-AI'
    } comparison periods`,
  };
}

/**
 * Compute the confidence score and the list of caps that were applied.
 *
 * A cap is not a penalty hidden in a weight: it is an explicit ceiling that
 * fires when a source needed for the estimate is missing entirely.
 */
export function computeConfidence(bundle, attribution, config, { adoptionDate = null, now = new Date() } = {}) {
  const defaults = {
    dataCompleteness: 0.3,
    attributionCertainty: 0.3,
    repositoryMaturity: 0.15,
    sampleSize: 0.15,
    historicalCoverage: 0.1,
  };
  const weights = normaliseWeights(config?.confidence?.weights, defaults);
  const caps = config?.confidence?.caps ?? {};

  const factors = [
    scoreDataCompleteness(bundle),
    scoreAttributionCertainty(attribution),
    scoreRepositoryMaturity(bundle, now),
    scoreSampleSize(bundle, attribution),
    scoreHistoricalCoverage(bundle, adoptionDate),
  ].map((factor) => ({ ...factor, weight: weights[factor.id] ?? 0 }));

  const weighted = factors.reduce((total, factor) => total + factor.score * factor.weight, 0);
  let score = weighted * 100;

  const appliedCaps = [];
  const prs = toArray(bundle.pullRequests);
  const actionableIssueComments = toArray(bundle.issueComments).filter((comment) =>
    isFindingLike({ channel: 'pr-comment', body: comment.body }),
  );
  const hasReviewData =
    toArray(bundle.reviews).length > 0 ||
    toArray(bundle.reviewComments).length > 0 ||
    actionableIssueComments.length > 0;
  // changedFiles alone proves nothing about which files changed; the
  // file-dependent models need actual file entries.
  const hasFiles = prs.some((pr) => prFiles(pr) > 0);
  const hasAttribution =
    toArray(attribution?.pullRequests).some(
      (pr) => Math.max(pr.codingConfidence ?? 0, pr.reviewConfidence ?? 0) > 0,
    ) || (attribution?.commitAttribution?.aiAttributedCommits ?? 0) > 0;
  const aiPrCount = toArray(attribution?.pullRequests).filter(
    (pr) => Math.max(pr.codingConfidence ?? 0, pr.reviewConfidence ?? 0) > 0,
  ).length;
  const findingCount =
    toArray(bundle.reviews).length + toArray(bundle.reviewComments).length + actionableIssueComments.length;

  const capRules = [
    {
      applies: prs.length === 0 && toArray(bundle.commits).length === 0,
      value: caps.noPullRequests,
      reason: 'no pull request or commit data',
    },
    {
      applies: prs.length > 0 && !hasReviewData,
      value: caps.noReviews,
      reason: 'no review or review-comment data',
    },
    {
      applies: prs.length > 0 && !hasFiles,
      value: caps.noFiles,
      reason: 'no changed-file data',
    },
    { applies: !hasAttribution, value: caps.noAttribution, reason: 'no AI-agent attribution' },
    { applies: bundle.collection?.mode === 'git-only', value: caps.gitOnly, reason: 'git-only collection' },
    {
      applies:
        bundle.collection?.mode === 'offline' &&
        toArray(bundle.collection?.sources).some((source) => source.ok === false),
      value: caps.offlineLimited,
      reason: 'offline export with failed sources',
    },
    {
      applies: aiPrCount < 10 || findingCount < 10,
      value: caps.smallSample,
      reason: `small sample (${aiPrCount} AI-attributed pull requests, ${findingCount} review findings)`,
    },
  ];

  for (const rule of capRules) {
    if (!rule.applies || rule.value === undefined || rule.value === null) continue;
    appliedCaps.push({ cap: rule.value, reason: rule.reason });
    score = Math.min(score, rule.value);
  }

  // Round for publication, but never above the tightest applied cap.
  const raw = clamp(score, 0, 100);
  const ceiling = appliedCaps.reduce((min, cap) => Math.min(min, Number(cap.cap)), Infinity);
  const rounded = round(raw, 1);
  score = Number.isFinite(ceiling) && rounded > ceiling ? Math.floor(ceiling * 10) / 10 : rounded;
  const band = bandFor(score);

  return {
    score,
    band: band.id,
    bandLabel: band.label,
    factors,
    capsApplied: appliedCaps,
    summary:
      appliedCaps.length > 0
        ? `Confidence ${score}/100 (${band.label}) limited by: ${appliedCaps.map((cap) => cap.reason).join('; ')}`
        : `Confidence ${score}/100 (${band.label})`,
  };
}

function estimateScore(factors, weights) {
  const byId = new Map(factors.map((factor) => [factor.id, factor]));
  let total = 0;
  let weightTotal = 0;
  const reasons = [];
  for (const [id, weight] of Object.entries(weights)) {
    const factor = byId.get(id);
    if (!factor) continue;
    total += factor.score * weight;
    weightTotal += weight;
    if (factor.score < 0.6) reasons.push(`${factor.label.toLowerCase()}: ${factor.reason}`);
  }
  const score = round(clamp(weightTotal > 0 ? (total / weightTotal) * 100 : 0, 0, 100), 1);
  return { score, band: bandFor(score).id, bandLabel: bandFor(score).label, reasons };
}

/**
 * Per-estimate confidence. Each estimate leans on different factors;
 * an estimate whose inputs are absent is capped rather than reported high.
 */
export function computeEstimateConfidences(confidence, context = {}) {
  const factors = confidence.factors;
  const hasReviews = context.hasReviews !== false;
  const hasFiles = context.hasFiles !== false;
  const hasDeliverySamples = context.hasDeliverySamples !== false;

  const estimates = {
    engineering: estimateScore(factors, {
      attributionCertainty: 0.45,
      dataCompleteness: 0.3,
      sampleSize: 0.15,
      historicalCoverage: 0.1,
    }),
    review: estimateScore(factors, {
      attributionCertainty: 0.4,
      dataCompleteness: 0.3,
      sampleSize: 0.2,
      historicalCoverage: 0.1,
    }),
    testing: estimateScore(factors, {
      dataCompleteness: 0.4,
      attributionCertainty: 0.3,
      sampleSize: 0.2,
      historicalCoverage: 0.1,
    }),
    documentation: estimateScore(factors, {
      dataCompleteness: 0.4,
      attributionCertainty: 0.3,
      sampleSize: 0.2,
      historicalCoverage: 0.1,
    }),
    defectPrevention: estimateScore(factors, {
      attributionCertainty: 0.45,
      dataCompleteness: 0.25,
      sampleSize: 0.2,
      historicalCoverage: 0.1,
    }),
    delivery: estimateScore(factors, {
      sampleSize: 0.35,
      historicalCoverage: 0.3,
      dataCompleteness: 0.2,
      attributionCertainty: 0.15,
    }),
  };

  if (!hasReviews) {
    estimates.review.score = Math.min(estimates.review.score, 10);
    estimates.review.band = bandFor(estimates.review.score).id;
    estimates.review.bandLabel = bandFor(estimates.review.score).label;
    estimates.review.reasons.push('no review data was collected');
    estimates.defectPrevention.score = Math.min(estimates.defectPrevention.score, 15);
    estimates.defectPrevention.band = bandFor(estimates.defectPrevention.score).id;
    estimates.defectPrevention.bandLabel = bandFor(estimates.defectPrevention.score).label;
    estimates.defectPrevention.reasons.push('no review data was collected');
  }

  if (!hasFiles) {
    for (const id of ['testing', 'documentation']) {
      estimates[id].score = Math.min(estimates[id].score, 15);
      estimates[id].band = bandFor(estimates[id].score).id;
      estimates[id].bandLabel = bandFor(estimates[id].score).label;
      estimates[id].reasons.push('no changed-file data was collected');
    }
  }

  if (context.deliveryEnabled === false) {
    estimates.delivery.score = 0;
    estimates.delivery.band = bandFor(0).id;
    estimates.delivery.bandLabel = bandFor(0).label;
    estimates.delivery.reasons.push('delivery model is disabled in configuration');
  } else if (!hasDeliverySamples) {
    estimates.delivery.score = Math.min(estimates.delivery.score, 20);
    estimates.delivery.band = bandFor(estimates.delivery.score).id;
    estimates.delivery.bandLabel = bandFor(estimates.delivery.score).label;
    estimates.delivery.reasons.push('too few merged pull requests on both sides of the adoption date');
  } else if (context.deliverySamples && (context.deliverySamples.before < 10 || context.deliverySamples.after < 10)) {
    estimates.delivery.score = Math.min(estimates.delivery.score, 35);
    estimates.delivery.band = bandFor(estimates.delivery.score).id;
    estimates.delivery.bandLabel = bandFor(estimates.delivery.score).label;
    estimates.delivery.reasons.push('lead-time comparison has fewer than 10 pull requests on one side');
  }

  return estimates;
}

