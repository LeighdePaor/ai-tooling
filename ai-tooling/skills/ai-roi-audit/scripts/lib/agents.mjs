import {
  asString,
  clamp,
  isBotLogin,
  looksAutomatedLogin,
  redactSensitive,
  round,
  slugify,
  stableSort,
  toArray,
  truncate,
  unique,
} from './util.mjs';

/**
 * Evidence weights. A single signal never proves AI involvement; independent
 * signals are combined with a probabilistic OR and capped below certainty.
 */
export const EVIDENCE_WEIGHTS = Object.freeze({
  botAccount: 0.3,
  login: 0.75,
  name: 0.4,
  emailDomain: 0.5,
  commitMarker: 0.55,
  coAuthorTrailer: 0.6,
  prBodyMarker: 0.45,
  prBodyAssistance: 0.7,
  reviewMarker: 0.5,
  workflowMarker: 0.45,
  unknownBot: 0.2,
  aiLikeName: 0.2,
});

export const MAX_ATTRIBUTION_CONFIDENCE = 0.95;

/**
 * Registry of known AI coding and review agents.
 *
 * `roles` decides which activity a match is allowed to explain:
 *   - `coding`  - authored commits / pull requests
 *   - `review`  - submitted reviews / review comments
 *
 * A vendor account can appear in both roles (for example a Claude bot that
 * both opens PRs and reviews them), so entries are filtered by the activity
 * being classified rather than by identity alone.
 */
export const AI_AGENTS = Object.freeze([
  // ---------------------------------------------------------------- coding
  {
    id: 'grok-build',
    label: 'Grok Build',
    vendor: 'xAI',
    roles: ['coding'],
    logins: [/grok[-_.]?build/i],
    names: [/grok build/i],
    commitMarkers: [/grok build/i, /co-authored-by:\s*grok/i],
    prBodyMarkers: [/grok build/i],
  },
  {
    id: 'grok-code',
    label: 'Grok Code',
    vendor: 'xAI',
    roles: ['coding'],
    logins: [/grok[-_.]?code/i, /^grok(?:\[bot\])?$/i],
    names: [/grok code/i],
    commitMarkers: [/grok code/i, /generated (?:by|with) grok/i],
    prBodyMarkers: [/grok code/i],
  },
  {
    id: 'cursor-agent',
    label: 'Cursor Agent',
    vendor: 'Cursor',
    roles: ['coding'],
    logins: [/cursor[-_.]?agent/i, /^cursor(?:\[bot\])?$/i],
    names: [/cursor agent/i],
    commitMarkers: [/made[- ]with:?\s*cursor/i, /cursor agent/i],
    prBodyMarkers: [/cursor agent/i],
  },
  {
    id: 'cursor-composer',
    label: 'Cursor Composer',
    vendor: 'Cursor',
    roles: ['coding'],
    logins: [/cursor[-_.]?composer/i],
    names: [/cursor composer/i],
    commitMarkers: [/cursor composer/i, /composer \(cursor\)/i],
    prBodyMarkers: [/cursor composer/i],
  },
  {
    id: 'cursor-background-agent',
    label: 'Cursor Background Agent',
    vendor: 'Cursor',
    roles: ['coding'],
    logins: [/cursor[-_.]?background/i],
    names: [/cursor background/i],
    commitMarkers: [/cursor background agent/i],
    prBodyMarkers: [/cursor background agent/i],
  },
  {
    id: 'subq-savant',
    label: 'SubQ Savant',
    vendor: 'SubQ',
    roles: ['coding'],
    logins: [/subq/i],
    names: [/subq savant/i],
    commitMarkers: [/subq savant/i, /co-authored-by:\s*subq/i],
    prBodyMarkers: [/subq savant/i],
  },
  {
    id: 'github-copilot',
    label: 'GitHub Copilot',
    vendor: 'GitHub',
    roles: ['coding'],
    logins: [/copilot/i],
    names: [/github copilot/i, /\bcopilot\b/i],
    commitMarkers: [
      /co-authored-by:\s*copilot/i,
      /generated (?:by|with) copilot/i,
      /copilot-swe-agent/i,
    ],
    prBodyMarkers: [/copilot/i],
    workflowMarkers: [/copilot/i],
  },
  {
    id: 'claude-code',
    label: 'Claude Code',
    vendor: 'Anthropic',
    roles: ['coding'],
    // "Claude Code Action" is a different product: leave its full name to the
    // more specific registry entry below.
    logins: [/claude(?![-_.]?code[-_.]?action)/i, /anthropic/i],
    names: [/claude code(?! action)/i],
    commitMarkers: [
      /generated with \[claude code\]/i,
      /co-authored-by:\s*claude(?! code action)/i,
      /claude\.ai\/code/i,
    ],
    prBodyMarkers: [/claude code(?! action)/i],
  },
  {
    id: 'claude-code-action',
    label: 'Claude Code Action',
    vendor: 'Anthropic',
    roles: ['coding'],
    logins: [/claude-code-action/i],
    names: [/claude code action/i],
    commitMarkers: [/claude code action/i],
    prBodyMarkers: [/claude code action/i],
    workflowMarkers: [/claude-code-action/i],
  },
  {
    id: 'openhands',
    label: 'OpenHands',
    vendor: 'All Hands AI',
    roles: ['coding'],
    logins: [/openhands/i, /all-hands/i],
    names: [/openhands/i],
    commitMarkers: [/openhands/i],
    prBodyMarkers: [/openhands/i],
  },
  {
    id: 'openclaw',
    label: 'OpenClaw',
    vendor: 'OpenClaw',
    roles: ['coding'],
    logins: [/openclaw/i],
    names: [/openclaw/i],
    commitMarkers: [/openclaw/i],
    prBodyMarkers: [/openclaw/i],
  },
  {
    id: 'cline',
    label: 'Cline',
    vendor: 'Cline',
    roles: ['coding'],
    logins: [/\bcline\b/i],
    names: [/\bcline\b/i],
    commitMarkers: [/co-authored-by:\s*cline/i, /generated (?:by|with) cline/i, /made with cline/i],
    prBodyMarkers: [/\bcline\b/i],
  },
  {
    id: 'aider',
    label: 'Aider',
    vendor: 'Aider',
    roles: ['coding'],
    logins: [/\baider\b/i],
    names: [/\baider\b/i],
    commitMarkers: [/^aider:/im, /co-authored-by:\s*aider/i, /aider: /i],
    prBodyMarkers: [/\baider\b/i],
  },
  {
    id: 'codex',
    label: 'Codex',
    vendor: 'OpenAI',
    roles: ['coding'],
    logins: [/codex/i, /openai-codex/i],
    names: [/\bcodex\b/i],
    commitMarkers: [
      /co-authored-by:\s*codex/i,
      /generated (?:by|with) codex/i,
      /codex-cli/i,
    ],
    prBodyMarkers: [/\bcodex\b/i],
  },
  {
    id: 'gemini-code-assist',
    label: 'Gemini Code Assist',
    vendor: 'Google',
    roles: ['coding'],
    logins: [/gemini-code-assist/i],
    names: [/gemini code assist/i],
    commitMarkers: [/gemini code assist/i],
    prBodyMarkers: [/gemini code assist/i],
    workflowMarkers: [/gemini/i],
  },

  // ---------------------------------------------------------------- review
  {
    id: 'gemini-review',
    label: 'Gemini Review',
    vendor: 'Google',
    roles: ['review'],
    logins: [/gemini-code-assist/i, /gemini[-_.]?review/i],
    names: [/gemini/i],
    reviewMarkers: [/gemini code assist/i, /gemini review/i],
    workflowMarkers: [/gemini/i],
  },
  {
    id: 'greptile',
    label: 'Greptile',
    vendor: 'Greptile',
    roles: ['review'],
    logins: [/greptile/i],
    names: [/greptile/i],
    reviewMarkers: [/greptile/i],
  },
  {
    id: 'copilot-review',
    label: 'Copilot Review',
    vendor: 'GitHub',
    roles: ['review'],
    logins: [/copilot-pull-request-reviewer/i, /copilot[-_.]?review/i, /copilot/i],
    names: [/copilot/i],
    reviewMarkers: [/copilot review/i, /github copilot/i],
    workflowMarkers: [/copilot/i],
  },
  {
    id: 'coderabbit',
    label: 'CodeRabbit',
    vendor: 'CodeRabbit',
    roles: ['review'],
    logins: [/coderabbit/i],
    names: [/coderabbit/i],
    reviewMarkers: [/coderabbit/i],
  },
  {
    id: 'sonarcloud',
    label: 'SonarCloud',
    vendor: 'SonarSource',
    roles: ['review'],
    logins: [/sonarcloud/i],
    names: [/sonarcloud/i],
    reviewMarkers: [/sonarcloud/i],
    workflowMarkers: [/sonarcloud/i],
  },
  {
    id: 'sonarqube',
    label: 'SonarQube',
    vendor: 'SonarSource',
    roles: ['review'],
    logins: [/sonarqube/i, /sonar-qube/i],
    names: [/sonarqube/i],
    reviewMarkers: [/sonarqube/i],
    workflowMarkers: [/sonarqube|sonar-scanner/i],
  },
  {
    id: 'claude-review',
    label: 'Claude Review',
    vendor: 'Anthropic',
    roles: ['review'],
    logins: [/claude/i, /anthropic/i],
    names: [/claude/i],
    reviewMarkers: [/claude review/i, /claude code/i],
  },
  {
    id: 'openai-review',
    label: 'OpenAI Reviewer',
    vendor: 'OpenAI',
    roles: ['review'],
    logins: [/openai/i, /chatgpt/i, /codex-connector/i],
    names: [/openai/i, /chatgpt/i],
    reviewMarkers: [/openai/i, /chatgpt/i],
  },
]);

const GENERIC_REVIEW_BOT = Object.freeze({
  id: 'custom-review-bot',
  label: 'Custom review bot',
  vendor: 'Unknown',
  roles: ['review'],
});

const GENERIC_CODING_BOT = Object.freeze({
  id: 'unknown-coding-bot',
  label: 'Unknown coding bot',
  vendor: 'Unknown',
  roles: ['coding'],
});

export const MANUAL_QA_KEYWORDS = Object.freeze([
  /manual(?:ly)? (?:test|verify|check|qa)/i,
  /\bqa\b/i,
  /tested on/i,
  /\breproduced\b/i,
  /smoke test/i,
  /on (?:a|the) (?:device|emulator)/i,
]);

export const RELEASE_KEYWORDS = Object.freeze([/release/i, /deploy/i, /publish/i, /ship/i]);

export function agentById(id) {
  return AI_AGENTS.find((agent) => agent.id === id) ?? null;
}

export function listAgentsByRole(role) {
  return AI_AGENTS.filter((agent) => agent.roles.includes(role));
}

function matchPattern(patterns, value) {
  if (!value) return null;
  for (const pattern of toArray(patterns)) {
    const match = String(value).match(pattern);
    if (match) return match[0];
  }
  return null;
}

function addEvidence(evidence, type, agent, detail) {
  const weight = EVIDENCE_WEIGHTS[type] ?? 0;
  if (weight <= 0) return;
  evidence.push({
    type,
    weight,
    agentId: agent.id,
    agentLabel: agent.label,
    detail: truncate(redactSensitive(detail), 160),
  });
}

const ASSISTANCE_CLAIM = /\b(?:generated|written|created|authored|implemented|built|made)\s+(?:by|with)\b/gi;
// How far the agent name may sit after the claim verb and still be part of it.
const ASSISTANCE_CLAIM_MAX_GAP = 60;

/**
 * True only when the assistance wording itself names this agent:
 * "Generated by Copilot" claims assistance, "Generated by our template;
 * updated Copilot settings" merely mentions the tool.
 */
function claimsAssistance(body, marker) {
  const needle = asString(marker).toLowerCase();
  if (!needle) return false;
  for (const claim of body.matchAll(ASSISTANCE_CLAIM)) {
    const afterClaim = body.slice(claim.index + claim[0].length);
    // The claim ends at the next sentence or clause boundary.
    const clause = afterClaim.split(/[.!?;\n]/)[0].slice(0, ASSISTANCE_CLAIM_MAX_GAP);
    if (clause.toLowerCase().includes(needle)) return true;
  }
  return false;
}

function collectAgentEvidence(agent, identity, role, context) {
  const evidence = [];
  const login = asString(identity.login);
  const name = asString(identity.name);

  const loginMatch = matchPattern(agent.logins, login);
  if (loginMatch) addEvidence(evidence, 'login', agent, `login matches "${loginMatch}"`);

  const nameMatch = matchPattern(agent.names, name);
  if (nameMatch) addEvidence(evidence, 'name', agent, `display name matches "${nameMatch}"`);

  if (identity.email) {
    const domainMatch = matchPattern(agent.emailDomains, identity.email);
    if (domainMatch) {
      addEvidence(evidence, 'emailDomain', agent, 'author email domain matches this vendor');
    }
  }

  if (context.commitMessage) {
    const message = asString(context.commitMessage);
    // Trailers are their own signal: matching them once per agent avoids both
    // double-counting a trailer as a generic marker and missing a trailer that
    // is not the first one in the message.
    const trailers = [...message.matchAll(/co-authored-by:\s*([^\n]+)/gi)].map((match) => match[1]);
    const trailer = trailers.find((value) => matchPattern([...toArray(agent.names), ...toArray(agent.logins)], value));
    if (trailer) {
      addEvidence(evidence, 'coAuthorTrailer', agent, `co-author trailer "${truncate(trailer, 80)}"`);
    }

    const markersOnly = message.replace(/co-authored-by:\s*[^\n]+/gi, '');
    const marker = matchPattern(agent.commitMarkers, markersOnly);
    if (marker) addEvidence(evidence, 'commitMarker', agent, `commit message contains "${marker}"`);
  }

  if (context.prBody) {
    const body = asString(context.prBody);
    const marker = matchPattern(agent.prBodyMarkers, body);
    if (marker) {
      const assistance = claimsAssistance(body, marker);
      addEvidence(
        evidence,
        assistance ? 'prBodyAssistance' : 'prBodyMarker',
        agent,
        `pull request body ${assistance ? 'claims assistance from' : 'mentions'} "${marker}"`,
      );
    }
  }

  if (context.reviewText) {
    const marker = matchPattern(agent.reviewMarkers, context.reviewText);
    if (marker) addEvidence(evidence, 'reviewMarker', agent, `review text mentions "${marker}"`);
  }

  if (context.workflowText) {
    const marker = matchPattern(agent.workflowMarkers, context.workflowText);
    if (marker) addEvidence(evidence, 'workflowMarker', agent, `workflow metadata mentions "${marker}"`);
  }

  return { agentId: agent.id, label: agent.label, role, evidence };
}

export function combineConfidence(evidences) {
  const weights = toArray(evidences)
    .map((item) => clamp(item.weight ?? item, 0, 0.99))
    .filter((weight) => weight > 0);
  if (weights.length === 0) return 0;
  const remaining = weights.reduce((product, weight) => product * (1 - weight), 1);
  return round(Math.min(MAX_ATTRIBUTION_CONFIDENCE, 1 - remaining), 4);
}

/**
 * Classify one identity for one role ('coding' | 'review').
 *
 * Returns every agent with at least one piece of evidence plus the combined
 * confidence for each. A non-bot identity with no AI markers is `human`.
 * Bot identities that no registry entry explains are surfaced as unknown
 * agents rather than silently attributed to a known vendor.
 */
export function classifyIdentity(identity, { role = 'coding', context = {} } = {}) {
  const normalized = {
    login: asString(identity.login),
    name: asString(identity.name),
    email: asString(identity.email),
    type: asString(identity.type),
  };

  // An explicit account type is authoritative; the login heuristics only fill
  // in when the type is unknown.
  const accountType = normalized.type.toLowerCase();
  const bot =
    accountType === 'bot'
      ? true
      : accountType === 'user'
        ? false
        : isBotLogin(normalized.login) || looksAutomatedLogin(normalized.login);

  const candidates = listAgentsByRole(role);
  const matches = [];

  for (const agent of candidates) {
    const result = collectAgentEvidence(agent, normalized, role, context);
    if (result.evidence.length > 0) {
      matches.push({
        ...result,
        confidence: combineConfidence(result.evidence),
        vendor: agent.vendor,
      });
    }
  }

  if (bot) {
    for (const match of matches) {
      match.evidence.push({
        type: 'botAccount',
        weight: EVIDENCE_WEIGHTS.botAccount,
        agentId: match.agentId,
        agentLabel: match.label,
        detail: 'identity is a bot or automation account',
      });
      match.confidence = combineConfidence(match.evidence);
    }
  } else {
    // A human account that merely contains a vendor word - in its name, its
    // email domain or a PR body that mentions a tool - is weak evidence.
    // Only explicit assistance markers (commit trailers, reviews, workflow
    // metadata) are strong enough to keep their combined confidence.
    const weakEvidenceTypes = new Set(['login', 'name', 'aiLikeName', 'prBodyMarker', 'reviewMarker', 'emailDomain']);
    for (const match of matches) {
      const weakOnly = match.evidence.every((item) => weakEvidenceTypes.has(item.type));
      if (weakOnly) match.confidence = Math.min(match.confidence, 0.3);
    }
  }

  if (matches.length === 0 && bot) {
    const generic = role === 'review' ? GENERIC_REVIEW_BOT : GENERIC_CODING_BOT;
    matches.push({
      agentId: generic.id,
      label: generic.label,
      role,
      vendor: generic.vendor,
      evidence: [
        {
          type: 'unknownBot',
          weight: EVIDENCE_WEIGHTS.unknownBot,
          agentId: generic.id,
          agentLabel: generic.label,
          detail: 'automation account with no matching known agent',
        },
      ],
      confidence: combineConfidence([{ weight: EVIDENCE_WEIGHTS.unknownBot }]),
    });
  }

  if (!bot && matches.length === 0) {
    const aiLike = matchPattern(
      /\b(ai|copilot|claude|cursor|codex|grok|gemini|aider|cline|openhands|devin|agent)\b/i,
      `${normalized.login} ${normalized.name}`,
    );
    if (aiLike) {
      matches.push({
        agentId: 'suspected-ai-identity',
        label: `Suspected AI identity (${aiLike})`,
        role,
        vendor: 'Unknown',
        evidence: [
          {
            type: 'aiLikeName',
            weight: EVIDENCE_WEIGHTS.aiLikeName,
            agentId: 'suspected-ai-identity',
            agentLabel: 'Suspected AI identity',
            detail: 'name or login contains an AI-tool keyword but the account is not a bot',
          },
        ],
        confidence: combineConfidence([{ weight: EVIDENCE_WEIGHTS.aiLikeName }]),
      });
    }
  }

  const sorted = stableSort(matches, (a, b) => b.confidence - a.confidence || a.agentId.localeCompare(b.agentId));

  return {
    // Exported identity only: redact anything sensitive (for example a Git
    // author whose display name is their email address). Matching above still
    // used the raw values.
    identity: { login: normalized.login, name: redactSensitive(normalized.name), type: bot ? 'bot' : 'human' },
    kind: bot ? 'bot' : sorted.length > 0 ? 'suspected-ai' : 'human',
    agents: sorted,
    confidence: sorted.length > 0 ? sorted[0].confidence : 0,
  };
}

export function classifyCommit(commit) {
  const author = commit.author ?? {};
  const identityResult = classifyIdentity(
    { login: author.login, name: author.name ?? commit.authorName, email: author.email, type: author.type },
    { role: 'coding', context: { commitMessage: commit.message ?? commit.subject } },
  );

  // A collected commit already carries its classification, made from the full
  // message before display truncation. Reuse it instead of reclassifying the
  // truncated copy and losing body-only markers, but merge it over the fresh
  // classification so fields the saved record does not serialise (its role)
  // are not lost.
  const stored = toArray(commit.agents).filter((agent) => agent && agent.agentId);
  const freshById = new Map(identityResult.agents.map((agent) => [agent.agentId, agent]));
  const agents =
    stored.length > 0
      ? stored.map((agent) => {
          const fresh = freshById.get(agent.agentId);
          // classifyCommit only ever runs for coding activity.
          return { ...fresh, ...agent, role: agent.role ?? fresh?.role ?? 'coding' };
        })
      : identityResult.agents;
  const confidence =
    stored.length > 0
      ? Math.max(...stored.map((agent) => agent.confidence ?? 0))
      : agents.length > 0
        ? agents[0].confidence
        : 0;

  return {
    sha: commit.sha,
    // The exported identity is redacted and uses lower-case account types.
    author: identityResult.identity,
    kind: commit.kind ?? identityResult.kind,
    agents,
    confidence,
  };
}

export const MIN_PR_AGENT_CONFIDENCE = 0.35;

function maxConfidence(agents) {
  return agents.reduce((max, agent) => Math.max(max, agent.confidence ?? 0), 0);
}

function mergeAgentEvidence(target, agents) {
  for (const agent of toArray(agents)) {
    if (!agent.agentId && !agent.id) continue;
    if ((agent.confidence ?? 0) < MIN_PR_AGENT_CONFIDENCE) continue;
    const id = agent.agentId ?? agent.id;
    const existing = target.get(id);
    if (!existing) {
      target.set(id, {
        agentId: id,
        label: agent.label,
        vendor: agent.vendor ?? 'Unknown',
        role: agent.role,
        confidence: agent.confidence ?? 0,
        evidence: [...(agent.evidence ?? [])],
        occurrences: 1,
      });
      continue;
    }
    // Mutate the mapped entry instead of copying the accumulated evidence on
    // every additional finding.
    existing.evidence.push(...(agent.evidence ?? []));
    existing.confidence = Math.max(existing.confidence, agent.confidence ?? 0);
    existing.occurrences += 1;
  }
}

/**
 * Attribute one pull request.
 *
 * Coding agents are matched from the PR author, the PR body and the commits
 * on the PR. Review agents are matched from review authors and review comment
 * authors. Human reviewers are every non-bot identity that reviewed.
 */
export function attributePullRequest(pr, { commits = [], reviews = [], reviewComments = [], issueComments = [] } = {}) {
  const codingAgents = new Map();
  const reviewAgents = new Map();

  const authorIdentity = pr.author ?? {};
  const author = classifyIdentity(
    { login: authorIdentity.login, name: authorIdentity.name, type: authorIdentity.type },
    { role: 'coding', context: { prBody: pr.body } },
  );
  mergeAgentEvidence(codingAgents, author.agents);

  const commitReports = commits.map((commit) => classifyCommit(commit));
  for (const report of commitReports) mergeAgentEvidence(codingAgents, report.agents);

  const humanReviewers = new Set();
  const botReviewers = new Set();

  for (const review of reviews) {
    const reviewAuthor = review.author ?? {};
    const result = classifyIdentity(
      { login: reviewAuthor.login, name: reviewAuthor.name, type: reviewAuthor.type },
      { role: 'review', context: { reviewText: review.body, prBody: pr.body } },
    );
    mergeAgentEvidence(reviewAgents, result.agents);
    // Partition by the classified account type, not by a weak AI-name guess.
    if (reviewAuthor.login) {
      (result.identity.type === 'bot' ? botReviewers : humanReviewers).add(reviewAuthor.login);
    }
  }

  for (const comment of reviewComments) {
    const commentAuthor = comment.author ?? {};
    const result = classifyIdentity(
      { login: commentAuthor.login, name: commentAuthor.name, type: commentAuthor.type },
      { role: 'review', context: { reviewText: comment.body } },
    );
    mergeAgentEvidence(reviewAgents, result.agents);
    if (commentAuthor.login) {
      (result.identity.type === 'bot' ? botReviewers : humanReviewers).add(commentAuthor.login);
    }
  }

  for (const comment of issueComments) {
    const commentAuthor = comment.author ?? {};
    const result = classifyIdentity(
      { login: commentAuthor.login, name: commentAuthor.name, type: commentAuthor.type },
      { role: 'review', context: { reviewText: comment.body } },
    );
    mergeAgentEvidence(reviewAgents, result.agents);
    if (commentAuthor.login) {
      (result.identity.type === 'bot' ? botReviewers : humanReviewers).add(commentAuthor.login);
    }
  }

  const coding = stableSort(
    [...codingAgents.values()],
    (a, b) => b.confidence - a.confidence || a.agentId.localeCompare(b.agentId),
  );
  const reviewing = stableSort(
    [...reviewAgents.values()],
    (a, b) => b.confidence - a.confidence || a.agentId.localeCompare(b.agentId),
  );

  return {
    number: pr.number,
    codingAgents: coding,
    reviewAgents: reviewing,
    humanReviewers: [...humanReviewers].sort(),
    botReviewers: [...botReviewers].sort(),
    codingConfidence: round(maxConfidence(coding), 4),
    reviewConfidence: round(maxConfidence(reviewing), 4),
    commitAttribution: commitReports.map((report) => ({
      sha: report.sha,
      agents: report.agents.map((agent) => ({ agentId: agent.agentId, confidence: agent.confidence })),
    })),
  };
}

export function attributeRepository(bundle) {
  const prs = toArray(bundle.pullRequests);
  const commits = toArray(bundle.commits);
  const commitsByPr = new Map();
  for (const commit of commits) {
    const prNumber = commit.pullRequestNumber ?? commit.pr;
    if (prNumber === null || prNumber === undefined) continue;
    if (!commitsByPr.has(prNumber)) commitsByPr.set(prNumber, []);
    commitsByPr.get(prNumber).push(commit);
  }
  const reviewsByPr = groupByNumber(bundle.reviews);
  const reviewCommentsByPr = groupByNumber(bundle.reviewComments);
  const issueCommentsByPr = groupByNumber(bundle.issueComments);

  const pullRequests = prs.map((pr) =>
    attributePullRequest(pr, {
      commits: commitsByPr.get(pr.number) ?? [],
      reviews: reviewsByPr.get(pr.number) ?? [],
      reviewComments: reviewCommentsByPr.get(pr.number) ?? [],
      issueComments: issueCommentsByPr.get(pr.number) ?? [],
    }),
  );

  const commitAgentTotals = new Map();
  let aiAttributedCommits = 0;
  let commitConfidenceSum = 0;
  for (const commit of commits) {
    const report = classifyCommit(commit);
    // Same credit threshold as PR attribution: weak identity guesses stay
    // visible in discovery but do not count as AI-attributed commits.
    const credited = report.agents.filter((agent) => (agent.confidence ?? 0) >= MIN_PR_AGENT_CONFIDENCE);
    if (credited.length === 0) continue;
    aiAttributedCommits += 1;
    commitConfidenceSum += Math.max(...credited.map((agent) => agent.confidence ?? 0));
    for (const agent of credited) {
      const existing = commitAgentTotals.get(agent.agentId);
      if (!existing) {
        commitAgentTotals.set(agent.agentId, {
          agentId: agent.agentId,
          label: agent.label,
          vendor: agent.vendor,
          commits: 1,
          maxConfidence: agent.confidence,
        });
      } else {
        existing.commits += 1;
        existing.maxConfidence = Math.max(existing.maxConfidence, agent.confidence);
      }
    }
  }

  return {
    pullRequests,
    ...summariseAttribution(pullRequests),
    commitAttribution: {
      commitsAnalyzed: commits.length,
      aiAttributedCommits,
      meanConfidence: aiAttributedCommits > 0 ? round(commitConfidenceSum / aiAttributedCommits, 4) : 0,
      agents: stableSort(
        [...commitAgentTotals.values()],
        (a, b) => b.commits - a.commits || a.agentId.localeCompare(b.agentId),
      ),
    },
  };
}

/**
 * Aggregate per-PR attribution into the report-level agent table and summary.
 * Exported so callers that amend PR attribution afterwards can rebuild them
 * instead of leaving stale totals.
 */
export function summariseAttribution(pullRequests) {
  const agentTotals = new Map();
  for (const pr of pullRequests) {
    for (const agent of [...pr.codingAgents, ...pr.reviewAgents]) {
      const existing = agentTotals.get(agent.agentId);
      if (!existing) {
        agentTotals.set(agent.agentId, {
          agentId: agent.agentId,
          label: agent.label,
          vendor: agent.vendor,
          roles: new Set([agent.role ?? 'unknown']),
          pullRequests: 1,
          maxConfidence: agent.confidence,
        });
      } else {
        existing.pullRequests += 1;
        existing.maxConfidence = Math.max(existing.maxConfidence, agent.confidence);
        if (agent.role) existing.roles.add(agent.role);
      }
    }
  }

  const agents = stableSort(
    [...agentTotals.values()].map((agent) => ({
      ...agent,
      roles: [...agent.roles].sort(),
      maxConfidence: round(agent.maxConfidence, 4),
    })),
    (a, b) => b.pullRequests - a.pullRequests || a.agentId.localeCompare(b.agentId),
  );

  const codingPrs = pullRequests.filter((pr) => pr.codingConfidence > 0);
  const reviewPrs = pullRequests.filter((pr) => pr.reviewConfidence > 0);
  const confidences = pullRequests
    .map((pr) => Math.max(pr.codingConfidence, pr.reviewConfidence))
    .filter((value) => value > 0);

  return {
    agents,
    summary: {
      pullRequestsAnalyzed: pullRequests.length,
      pullRequestsWithCodingAgent: codingPrs.length,
      pullRequestsWithReviewAgent: reviewPrs.length,
      distinctAgents: agents.length,
      meanAttributionConfidence:
        confidences.length === 0
          ? 0
          : round(confidences.reduce((a, b) => a + b, 0) / confidences.length, 4),
    },
  };
}

function groupByNumber(items) {
  const groups = new Map();
  for (const item of toArray(items)) {
    const number = item.pullRequestNumber ?? item.pr;
    if (number === null || number === undefined) continue;
    if (!groups.has(number)) groups.set(number, []);
    groups.get(number).push(item);
  }
  return groups;
}

function isReleasePr(pr) {
  const text = [pr.title, pr.headRefName, ...toArray(pr.labels)].filter(Boolean).join(' ');
  return RELEASE_KEYWORDS.some((pattern) => pattern.test(text));
}

/**
 * Identify human roles from activity. Reports aggregate by default; the
 * identity list is returned for the machine-readable output only when the
 * caller opts in.
 */
export function identifyHumanRoles(bundle, { maintainerMergeThreshold = 3 } = {}) {
  const activity = new Map();

  // Accept an author object when the collector supplies one so an explicit
  // bot account type is honoured, and a bare login for CODEOWNERS-style data.
  const touch = (author, role, weight = 1) => {
    const isObject = author !== null && typeof author === 'object';
    const key = asString(isObject ? author.login : author);
    const type = isObject ? asString(author.type).toLowerCase() : '';
    if (!key) return;
    if (type === 'bot') return;
    if (type !== 'user' && (isBotLogin(key) || looksAutomatedLogin(key))) return;
    if (!activity.has(key)) {
      activity.set(key, { login: key, roles: new Set(), mergedPrs: 0, approvals: 0, reviews: 0, qaSignals: 0 });
    }
    const record = activity.get(key);
    // The maintainer role is assigned after counting, once the merge
    // threshold is known; merging one PR does not make someone a maintainer.
    if (role !== 'maintainer') record.roles.add(role);
    if (role === 'maintainer') record.mergedPrs += weight;
    if (role === 'approver') record.approvals += weight;
    if (role === 'reviewer') record.reviews += weight;
    if (role === 'manual-qa') record.qaSignals += weight;
  };

  for (const pr of toArray(bundle.pullRequests)) {
    // The merger is not necessarily the author.
    if (pr.mergedAt && pr.mergedBy?.login) touch(pr.mergedBy, 'maintainer');
    const releasePr = isReleasePr(pr);
    for (const review of toArray(bundle.reviews).filter((r) => (r.pullRequestNumber ?? r.pr) === pr.number)) {
      touch(review.author, 'reviewer');
      if (review.state && /approved/i.test(review.state)) {
        touch(review.author, 'approver');
        // A release PR approval is release oversight even when the export has
        // no release record for it; an ordinary PR approval is not.
        if (releasePr) touch(review.author, 'release-approver');
      }
      if (MANUAL_QA_KEYWORDS.some((pattern) => pattern.test(asString(review.body)))) {
        touch(review.author, 'manual-qa');
      }
    }
  }

  for (const comment of toArray(bundle.reviewComments).concat(toArray(bundle.issueComments))) {
    if (MANUAL_QA_KEYWORDS.some((pattern) => pattern.test(asString(comment.body)))) {
      touch(comment.author, 'manual-qa');
    }
  }

  for (const release of toArray(bundle.releases)) {
    if (release.author?.login) touch(release.author, 'release-approver');
  }

  const codeownerTeams = new Set();
  for (const owner of toArray(bundle.repository?.codeowners)) {
    if (asString(owner).includes('/')) {
      codeownerTeams.add(owner);
      continue;
    }
    touch(owner, 'owner');
  }

  const people = [...activity.values()].map((person) => {
    const roles = new Set(person.roles);
    if (person.mergedPrs >= maintainerMergeThreshold || person.approvals >= maintainerMergeThreshold) {
      roles.add('maintainer');
    }
    if (person.mergedPrs >= maintainerMergeThreshold * 2) roles.add('owner');
    return {
      login: person.login,
      roles: [...roles].sort(),
      mergedPrs: person.mergedPrs,
      approvals: person.approvals,
      reviews: person.reviews,
      qaSignals: person.qaSignals,
    };
  });

  const byRole = {};
  for (const role of ['reviewer', 'maintainer', 'owner', 'approver', 'release-approver', 'manual-qa']) {
    byRole[role] = people.filter((person) => person.roles.includes(role)).length;
  }

  return {
    summary: {
      humanReviewers: byRole.reviewer,
      maintainers: byRole.maintainer,
      owners: byRole.owner,
      releaseApprovers: byRole['release-approver'],
      manualQa: byRole['manual-qa'],
      codeownerTeams: codeownerTeams.size,
      totalHumans: people.length,
    },
    people: stableSort(people, (a, b) => a.login.localeCompare(b.login)),
  };
}

/**
 * Surface automation accounts and AI-like identities that the registry does
 * not explain, so new agents are discovered instead of being misfiled as
 * humans or as a known vendor.
 */
export function discoverUnknownAgents(identityReports) {
  const candidates = new Map();
  for (const report of toArray(identityReports)) {
    const identity = report.identity ?? {};
    for (const agent of toArray(report.agents)) {
      if (!/^(?:unknown|suspected|custom)/.test(agent.agentId ?? agent.id ?? '')) continue;
      const id = agent.agentId ?? agent.id;
      const existing = candidates.get(id);
      const reasons = toArray(agent.evidence).map((item) => item.detail);
      if (existing) {
        existing.occurrences += 1;
        existing.reasons = unique([...existing.reasons, ...reasons]);
        existing.confidence = Math.max(existing.confidence, agent.confidence ?? 0);
      } else {
        candidates.set(id, {
          agentId: id,
          label: agent.label,
          vendor: agent.vendor ?? 'Unknown',
          role: agent.role ?? report.role ?? 'unknown',
          confidence: agent.confidence ?? 0,
          occurrences: 1,
          reasons: unique(reasons),
        });
      }
    }
  }

  return stableSort(
    [...candidates.values()],
    (a, b) => b.confidence - a.confidence || a.agentId.localeCompare(b.agentId),
  );
}

export function syntheticAgentId(label) {
  return `unknown-${slugify(label)}`;
}
