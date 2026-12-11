import {
  asString,
  clamp,
  fileExtension,
  median,
  parseDate,
  round,
  stableSort,
  toArray,
} from './util.mjs';

/**
 * Finding categories, in priority order. The first category whose keywords
 * match wins, so a security-flavoured comment is never downgraded to style.
 */
export const FINDING_CATEGORIES = Object.freeze([
  {
    id: 'security',
    label: 'Security',
    keywords: [
      /\bsecurity\b/i, /\bvulnerab/i, /\binjection\b/i, /\bxss\b/i, /\bcsrf\b/i,
      /\bauth(?:entication|orization)?\b/i, /\bsecret\b/i, /\bcredential/i,
      /\bsaniti[sz]/i, /\bdeserializ/i, /\bcve-\d+/i, /\bpermission/i, /\bencrypt/i,
      /\bsql\b.*\b(?:concat|string)/i, /\bpath traversal/i, /\bunsafe\b/i,
    ],
  },
  {
    id: 'reliability',
    label: 'Reliability',
    keywords: [
      /\bnull\b/i, /\bundefined\b/i, /\brace condition\b/i, /\bdeadlock\b/i,
      /\bretry\b/i, /\btimeout\b/i, /\bcrash/i, /\bexception\b/i, /\berror handling\b/i,
      /\bresource leak\b/i, /\bunhandled\b/i, /\bidempoten/i, /\bpanic\b/i,
    ],
  },
  {
    id: 'performance',
    label: 'Performance',
    keywords: [
      /\bperformance\b/i, /\bo\(n\^?2\)/i, /\bmemory\b/i, /\bslow\b/i,
      /\bcache\b/i, /\bindex(?:es)?\b/i, /\bn\+1\b/i, /\bhot path\b/i, /\bthroughput\b/i,
      /\blatency\b/i,
    ],
  },
  {
    id: 'architecture',
    label: 'Architecture',
    keywords: [
      /\barchitecture\b/i, /\bcoupling\b/i, /\blayer\b/i, /\babstraction\b/i,
      /\bdesign\b/i, /\binterface\b/i, /\bdependency\b/i, /\bmodular/i, /\bseparation of concerns\b/i,
    ],
  },
  {
    id: 'testing',
    label: 'Testing',
    keywords: [
      /\btests?\b/i, /\btesting\b/i, /\bcoverage\b/i, /\bmocks?\b/i, /\bfixtures?\b/i, /\bassert/i,
      /\bflaky\b/i, /\bunit test\b/i, /\bintegration test\b/i,
    ],
  },
  {
    id: 'documentation',
    label: 'Documentation',
    keywords: [
      /\bdoc(?:umentation|string|block)?\b/i, /\breadme\b/i, /\bcomment\b/i,
      /\bjsdoc\b/i, /\bchangelog\b/i, /\btypo\b/i,
    ],
  },
  {
    id: 'maintainability',
    label: 'Maintainability',
    keywords: [
      /\bduplicat/i, /\bcomplex/i, /\brefactor\b/i, /\bdead code\b/i, /\bnaming\b/i,
      /\bunused\b/i, /\bmagic number\b/i, /\bconsistency\b/i,
    ],
  },
  {
    id: 'style',
    label: 'Style',
    keywords: [
      /\bstyle\b/i, /\blint\b/i, /\bformat/i, /\bnit\b/i, /\bwhitespace\b/i,
      /\bprettier\b/i, /\beslint\b/i,
    ],
  },
]);

const DEFAULT_CATEGORY = { id: 'maintainability', label: 'Maintainability', keywords: [] };

const FINDING_INDICATOR =
  /\b(?:bug|issue|error|security|vulnerab|null|race|performance|should|consider|suggest|fix|missing|incorrect|wrong|leak|deprecated|breaking|test|coverage)\b/i;

// Review summaries are prose, so length alone says nothing about whether they
// contain a finding. Look for actionable language instead.
const ACTIONABLE_INDICATOR =
  /\b(?:bug|issue|error|security|vulnerab|null|race|performance|should|consider|suggest|fix|missing|incorrect|wrong|leak|deprecated|breaking|test|coverage|restore|revert|remove|drop|authoriz|must|need|fail|break|crash|regression)\b/i;

/**
 * PR conversation comments are noisy ("approved", "thanks"). Only treat one
 * as a review finding when it reads like one; inline comments are findings by
 * construction and review summaries when they contain actionable text.
 */
export function isFindingLike({ channel, body }) {
  const text = asString(body).trim();
  if (!text) return false;
  if (channel === 'review-comment') return true;
  if (channel === 'review-summary') return text.length >= 20 && ACTIONABLE_INDICATOR.test(text);
  return text.length >= 40 && FINDING_INDICATOR.test(text);
}

const SEVERITY_KEYWORDS = Object.freeze([
  {
    severity: 'critical',
    patterns: [
      /\bcritical\b/i, /\bblocker\b/i, /\bdata loss\b/i, /\bsecurity\b/i,
      /\bremote code execution\b/i, /\brce\b/i, /\bproduction outage\b/i,
    ],
  },
  {
    severity: 'high',
    patterns: [/\bhigh\b/i, /\bmajor\b/i, /\bsevere\b/i, /\bmust fix\b/i, /\bbreaking\b/i],
  },
  {
    severity: 'low',
    patterns: [/\bnit\b/i, /\bminor\b/i, /\boptional\b/i, /\bsuggestion\b/i, /\bstyle\b/i, /\bconsider\b/i],
  },
]);

const REJECTION_PHRASES = Object.freeze([
  /won'?t fix/i, /\bnot a bug\b/i, /\bfalse positive\b/i, /\bby design\b/i,
  /\bintentional(?:ly)?\b/i, /\bdisagree\b/i, /\bnot applicable\b/i, /\bn\/a\b/i,
  /\bno change needed\b/i, /\balready handled\b/i, /\bout of scope\b/i,
]);

// Acknowledgments ("thanks", "good catch") do not confirm a fix; only an
// affirmative statement that the change was applied does.
const ACCEPTANCE_PHRASES = Object.freeze([
  /\bfixed\b/i, /\baddressed\b/i, /\bupdated\b/i, /\bdone\b/i, /\bapplied\b/i, /\bresolved\b/i,
]);

const NEGATED_ACCEPTANCE = Object.freeze([
  /\b(?:not|isn'?t|wasn'?t|never|yet)\s+(?:been\s+)?(?:fixed|addressed|resolved|updated|done|applied)\b/i,
  /\bno\s+(?:fix|change)\b/i,
]);

export function classifyFinding(text, { path = '' } = {}) {
  const body = `${asString(text)} ${asString(path)}`;

  const category =
    FINDING_CATEGORIES.find((candidate) => candidate.keywords.some((pattern) => pattern.test(body))) ??
    DEFAULT_CATEGORY;

  let severity = 'medium';
  for (const rule of SEVERITY_KEYWORDS) {
    if (rule.patterns.some((pattern) => pattern.test(body))) {
      severity = rule.severity;
      break;
    }
  }

  if (severity === 'medium' && category.id === 'style') severity = 'low';

  const matchedKeywords = [
    ...category.keywords.filter((pattern) => pattern.test(body)).map((pattern) => String(pattern)),
    ...SEVERITY_KEYWORDS.flatMap((rule) =>
      rule.severity === severity
        ? rule.patterns.filter((pattern) => pattern.test(body)).map((pattern) => String(pattern))
        : [],
    ),
  ];

  return {
    category: category.id,
    categoryLabel: category.label,
    severity,
    rationale: `category from keyword match in ${category.label.toLowerCase()}; severity ${severity}`,
    matchedKeywordCount: matchedKeywords.length,
  };
}

function threadComments(thread) {
  return toArray(thread?.comments);
}

function normalizeRepoPath(value) {
  return asString(value).replace(/\\/g, '/').replace(/^\.\//, '').replace(/^\/+/, '');
}

function laterCommitTouchedPath(laterCommits, path) {
  const target = normalizeRepoPath(path);
  if (!target) return false;
  return toArray(laterCommits).some((commit) =>
    toArray(commit.files).some((file) => normalizeRepoPath(file.path ?? file) === target),
  );
}

/**
 * Decide what happened to a review finding.
 *
 * Outcomes, from strongest to weakest evidence:
 *   accepted   - a later commit touched the file, or a reply acknowledges it
 *   rejected   - a reply or resolution says it was not applied
 *   unresolved - thread still open with no later change
 *   unknown    - no thread, reply, or file history available
 */
export function classifyFindingOutcome({
  comment,
  thread,
  laterCommits = [],
  replies = [],
} = {}) {
  const path = asString(thread?.path ?? comment?.path);
  const comments = threadComments(thread);
  // The first comment is the finding itself; only later comments can
  // acknowledge or reject it. Without timestamps, assume thread order.
  // Exclude the finding by identity and keep thread order: a reply with an
  // equal or missing timestamp is still evidence, and a timestamp filter would
  // silently drop it.
  const findingId = comment?.id;
  const laterComments = comments
    .slice(1)
    .filter((entry) => findingId == null || entry.id !== findingId);
  const authorLogin = asString(comment?.author?.login).toLowerCase();
  const allReplies = [...laterComments, ...toArray(replies)]
    // A reviewer confirming its own finding is not independent evidence, but
    // its explicit retraction is: a self-withdrawal must still reject the
    // finding instead of leaving a later unrelated change to earn credit.
    .filter((reply) => {
      const replyAuthor = asString(reply.author?.login).toLowerCase();
      if (!authorLogin || !replyAuthor || replyAuthor !== authorLogin) return true;
      return REJECTION_PHRASES.some((pattern) => pattern.test(asString(reply.body)));
    })
    .sort((a, b) => {
      const left = parseDate(a.createdAt);
      const right = parseDate(b.createdAt);
      if (!left || !right) return 0; // stable sort keeps thread order
      return left - right;
    });

  // The latest decisive reply wins: a maintainer can reverse an earlier
  // decision ("won't fix" then "fixed", or the other way round).
  let latestDecision = null;
  for (const reply of allReplies) {
    const text = asString(reply.body);
    if (REJECTION_PHRASES.some((pattern) => pattern.test(text))) latestDecision = 'rejected';
    else if (
      !NEGATED_ACCEPTANCE.some((pattern) => pattern.test(text)) &&
      ACCEPTANCE_PHRASES.some((pattern) => pattern.test(text))
    ) {
      latestDecision = 'accepted';
    }
  }
  const rejectedByText = latestDecision === 'rejected';
  const acceptedByText = latestDecision === 'accepted';
  const changedLater = laterCommitTouchedPath(laterCommits, path);

  if (thread?.isResolved === true) {
    if (rejectedByText) {
      return { outcome: 'rejected', confidence: 0.7, evidence: ['thread resolved and a reply rejected the finding'] };
    }
    if (changedLater) {
      return { outcome: 'accepted', confidence: 0.85, evidence: ['thread resolved and the file changed later'] };
    }
    if (acceptedByText) {
      return { outcome: 'accepted', confidence: 0.7, evidence: ['thread resolved and a reply acknowledged the finding'] };
    }
    return {
      outcome: 'rejected',
      confidence: 0.4,
      evidence: ['thread resolved without a later change or acknowledgement'],
    };
  }

  // An explicit rejection outranks a later commit that merely touched the
  // same file, otherwise unrelated changes would credit a rejected finding.
  if (rejectedByText) {
    return { outcome: 'rejected', confidence: 0.6, evidence: ['a reply rejected the finding'] };
  }

  if (changedLater) {
    return {
      outcome: 'accepted',
      confidence: thread?.isResolved === false ? 0.6 : 0.45,
      evidence: ['a later commit touched the commented file'],
    };
  }

  if (acceptedByText) {
    return { outcome: 'accepted', confidence: 0.55, evidence: ['a reply acknowledged the finding'] };
  }

  if (thread && thread.isResolved === false) {
    return { outcome: 'unresolved', confidence: 0.5, evidence: ['thread is still open'] };
  }

  return { outcome: 'unknown', confidence: 0.2, evidence: ['no thread state or file history available'] };
}

/** Credit multiplier for a finding outcome. Rejected findings earn zero. */
export function outcomeCredit(outcome, { unresolvedCreditFactor = 0.25 } = {}) {
  switch (outcome) {
    case 'accepted':
      return 1;
    case 'unresolved':
      return clamp(unresolvedCreditFactor, 0, 1);
    case 'rejected':
      return 0;
    default:
      return clamp(unresolvedCreditFactor / 2, 0, 1);
  }
}

export function isTestPath(path) {
  const raw = asString(path);
  const value = raw.toLowerCase();
  if (!value) return false;
  const ext = fileExtension(value);
  return (
    /(?:^|\/)(?:test|tests|spec|specs|__tests__|e2e|integration-tests?)(?:\/|$)/.test(value) ||
    /\.(?:test|spec|e2e)\.[a-z0-9]+$/.test(value) ||
    /(?:^|\/)test_[^/]+\.py$/.test(value) ||
    /_test\.(?:go|py|rb|exs?)$/.test(value) ||
    /(?:test|tests)\.(?:java|kt|cs|php)$/.test(value) ||
    // The conventional JUnit suffix is uppercase IT; lowercasing would make
    // any filename ending in "...it.java" look like a test.
    /[^/]IT\.(?:java|kt|cs|php)$/.test(raw) ||
    (['feature'].includes(ext) && /\.feature$/.test(value))
  );
}

export function isMockPath(path) {
  const value = asString(path).toLowerCase();
  return /(?:^|\/)(?:mocks?|__mocks__|stubs?|fakes?)(?:\/|\.|$)/.test(value) || /\.mock\.[a-z0-9]+$/.test(value);
}

export function isFixturePath(path) {
  const value = asString(path).toLowerCase();
  return /(?:^|\/)(?:fixtures?|testdata|test-data|golden|snapshots?|__snapshots__)(?:\/|\.|$)/.test(value);
}

export function isCiPath(path) {
  const value = asString(path).toLowerCase();
  return (
    /^\.github\/workflows\//.test(value) ||
    /(?:^|\/)(?:jenkinsfile|\.gitlab-ci\.ya?ml|azure-pipelines\.ya?ml|buildkite)/.test(value) ||
    /\.tf$/.test(value) ||
    /(?:^|\/)(?:dockerfile|docker-compose[^/]*)$/.test(value) ||
    /(?:^|\/)infra(?:structure)?\//.test(value)
  );
}

export function classifyDocFile(path) {
  const value = asString(path).toLowerCase();
  if (/(?:^|\/)readme(?:\.[a-z0-9]+)?$/.test(value)) return 'readme';
  if (/(?:^|\/)changelog|release-notes|releases?\.md$/.test(value)) return 'changelog';
  if (/(?:^|\/)(?:architecture|adr|design|decisions?)(?:\/|\.|$)/.test(value)) return 'architecture';
  if (/(?:^|\/)(?:contributing|onboarding|getting-started|development|setup)(?:\/|\.|$)/.test(value)) {
    return 'onboarding';
  }
  // API documentation, not API implementation code: either an OpenAPI-style
  // file name or an api directory that is itself documentation.
  if (/(?:^|\/)(?:openapi|swagger)(?:\/|\.|$)/.test(value)) return 'api';
  if (/(?:^|\/)docs?\//.test(value) && /(?:^|\/)api(?:\/|\.|$)/.test(value)) return 'api';
  if (/(?:^|\/)(?:docs?|documentation)\//.test(value) || /\.mdx?$/.test(value)) return 'other';
  return null;
}

export function isDocsPath(path) {
  return classifyDocFile(path) !== null;
}

export function inferAdoptionDate(pullRequests, { minAiPrs = 3 } = {}) {
  const dates = toArray(pullRequests)
    .filter((pr) => pr.mergedAt && pr.aiInvolved)
    .map((pr) => parseDate(pr.mergedAt))
    .filter(Boolean)
    .sort((a, b) => a - b);
  if (dates.length === 0) return { date: null, basis: 'no AI-attributed merged pull requests', confidence: 0 };
  if (dates.length < minAiPrs) {
    return {
      date: dates[0].toISOString(),
      basis: `earliest of only ${dates.length} AI-attributed merged pull requests`,
      confidence: 0.3,
    };
  }
  const anchor = dates[Math.min(dates.length - 1, Math.floor(dates.length * 0.1))];
  return {
    date: anchor.toISOString(),
    basis: `10th percentile of ${dates.length} AI-attributed merged pull requests`,
    confidence: 0.55,
  };
}

export function medianLeadTimeHours(pullRequests) {
  const values = toArray(pullRequests)
    .map((pr) => {
      const created = parseDate(pr.createdAt);
      const merged = parseDate(pr.mergedAt);
      return created && merged ? (merged.getTime() - created.getTime()) / 3_600_000 : null;
    })
    .filter((value) => value !== null && Number.isFinite(value) && value >= 0);
  // No valid sample means the lead time is unavailable, not a measured zero.
  if (values.length === 0) return null;
  return round(median(values), 2);
}

export function rankReviewSources(findings) {
  const groups = new Map();
  for (const finding of toArray(findings)) {
    const key = finding.sourceId ?? finding.agentId ?? 'unknown';
    if (!groups.has(key)) {
      groups.set(key, {
        sourceId: key,
        label: finding.sourceLabel ?? key,
        kind: finding.sourceKind ?? 'ai',
        findings: 0,
        accepted: 0,
        rejected: 0,
        unresolved: 0,
        unknown: 0,
        hours: 0,
        defectValue: 0,
        confidenceSum: 0,
      });
    }
    const group = groups.get(key);
    group.findings += 1;
    group[groupKeyForOutcome(finding.outcome)] += 1;
    group.hours += Number(finding.hours ?? 0);
    group.defectValue += Number(finding.defectValue ?? 0);
    group.confidenceSum += Number(finding.confidence ?? 0);
  }

  return stableSort(
    [...groups.values()].map((group) => ({
      ...group,
      hours: round(group.hours, 2),
      defectValue: round(group.defectValue, 0),
      acceptedRate: group.findings ? round((group.accepted / group.findings) * 100, 1) : 0,
      meanConfidence: group.findings ? round(group.confidenceSum / group.findings, 4) : 0,
    })),
    (a, b) => b.findings - a.findings || a.sourceId.localeCompare(b.sourceId),
  );
}

function groupKeyForOutcome(outcome) {
  if (outcome === 'accepted') return 'accepted';
  if (outcome === 'rejected') return 'rejected';
  if (outcome === 'unresolved') return 'unresolved';
  return 'unknown';
}
