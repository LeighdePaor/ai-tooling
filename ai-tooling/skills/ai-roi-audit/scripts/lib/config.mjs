import { readFileSync, existsSync } from 'node:fs';
import path from 'node:path';
import { canonicalJson, clamp, round, sha256Hex, toArray } from './util.mjs';

export class ConfigError extends Error {
  constructor(message, details = []) {
    super(message);
    this.name = 'ConfigError';
    this.details = details;
  }
}

export const CONFIG_FILENAME = 'ai-roi-audit.config.json';

export const DEFAULT_CONFIG = Object.freeze({
  repository: { owner: '', name: '' },
  currency: 'USD',
  since: null,
  adoptionDate: null,
  rates: {
    junior_hourly_rate: 45,
    mid_hourly_rate: 75,
    senior_hourly_rate: 110,
    principal_hourly_rate: 160,
    contractor_hourly_rate: 130,
    blended_hourly_rate: null,
  },
  roleMix: { junior: 0.15, mid: 0.35, senior: 0.35, principal: 0.1, contractor: 0.05 },
  aiToolCosts: {
    period: 'monthly',
    monthsInWindow: null,
    tools: [],
  },
  effortModel: {
    basePrHours: 1.5,
    hoursPerChangedFile: 0.75,
    hoursPerModule: 2,
    reviewCycleHours: 0.75,
    commentHours: 0.1,
    hoursPerCommit: 0.5,
    maxCommitsCounted: 200,
    maxPrHours: 80,
    maxFilesCounted: 40,
    maxModulesCounted: 10,
    maxReviewCyclesCounted: 10,
    codingLeverage: 0.22,
    reviewLeverage: 0.1,
    maxAiLeverage: 0.35,
    calibrationFactor: 0.8,
  },
  reviewModel: {
    effortPerFindingHours: {
      security: 1.5,
      reliability: 1,
      performance: 0.75,
      architecture: 1,
      testing: 0.75,
      documentation: 0.25,
      maintainability: 0.5,
      style: 0.1,
    },
    severityMultiplier: { critical: 1.5, high: 1.25, medium: 1, low: 0.5 },
    maxFindingsPerPrPerAgent: 10,
    unresolvedCreditFactor: 0.25,
  },
  testingModel: {
    hoursPerTestFile: 2.5,
    hoursPerMockFile: 0.75,
    hoursPerFixtureFile: 0.5,
    calibrationFactor: 0.8,
  },
  documentationModel: {
    hoursPerDocType: { readme: 3, changelog: 0.5, architecture: 4, onboarding: 2, api: 2, other: 1 },
    calibrationFactor: 0.8,
  },
  defectModel: {
    severityValue: { critical: 8000, high: 2500, medium: 500, low: 100 },
    defectProbability: {
      security: 0.25,
      reliability: 0.2,
      performance: 0.15,
      architecture: 0.15,
      testing: 0.1,
      maintainability: 0.08,
      documentation: 0.02,
      style: 0.01,
    },
    linkedDefectBoost: 1.5,
  },
  deliveryModel: {
    enabled: true,
    minSampleSize: 20,
    calibrationFactor: 0.5,
    deploymentValueHours: 2,
  },
  confidence: {
    weights: {
      dataCompleteness: 0.3,
      attributionCertainty: 0.3,
      repositoryMaturity: 0.15,
      sampleSize: 0.15,
      historicalCoverage: 0.1,
    },
    caps: {
      noPullRequests: 20,
      noReviews: 45,
      noFiles: 55,
      noAttribution: 25,
      gitOnly: 50,
      offlineLimited: 60,
      smallSample: 55,
    },
  },
  privacy: { includeHumanIdentities: false },
  maintainerMergeThreshold: 3,
  output: {
    reportsDir: '.ai-tooling/reports/ai-roi-audit',
    writeHistory: true,
    historyLimit: 100,
  },
});

export function isPlainObject(value) {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

export function deepMerge(base, override) {
  if (!isPlainObject(base)) return override === undefined ? base : override;
  if (override === undefined || override === null) return base;
  if (!isPlainObject(override)) return override;
  const result = { ...base };
  for (const [key, value] of Object.entries(override)) {
    if (value === undefined) continue;
    result[key] = isPlainObject(value) && isPlainObject(base[key]) ? deepMerge(base[key], value) : value;
  }
  return result;
}

function isFiniteNumber(value) {
  return typeof value === 'number' && Number.isFinite(value);
}

function isNonNegativeNumber(value) {
  return isFiniteNumber(value) && value >= 0;
}

function isPositiveNumber(value) {
  return isFiniteNumber(value) && value > 0;
}

function isIsoDateString(value) {
  if (typeof value !== 'string' || value.trim() === '') return false;
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return false;
  // Date parsing silently normalises impossible dates (2026-02-30 -> March 2),
  // so validate the written calendar date itself. Comparing it to the parsed
  // UTC date would reject valid timestamps whose offset crosses midnight.
  const match = value.match(/^(\d{4})-(\d{2})-(\d{2})(?:$|[T\s])/);
  if (!match) return true;
  const year = Number(match[1]);
  const month = Number(match[2]);
  const day = Number(match[3]);
  const calendar = new Date(0);
  calendar.setUTCFullYear(year, month - 1, day);
  return (
    calendar.getUTCFullYear() === year &&
    calendar.getUTCMonth() + 1 === month &&
    calendar.getUTCDate() === day
  );
}

export function validateConfig(config) {
  const errors = [];
  const warnings = [];

  if (!isPlainObject(config)) {
    return { valid: false, errors: ['configuration must be a JSON object'], warnings };
  }

  if (config.currency !== undefined && !/^[A-Z]{3}$/.test(String(config.currency))) {
    errors.push('currency must be a three-letter ISO code (e.g. "USD")');
  }

  if (config.since !== undefined && config.since !== null && !isIsoDateString(config.since)) {
    errors.push('since must be an ISO date string or null');
  }

  if (config.adoptionDate !== undefined && config.adoptionDate !== null && !isIsoDateString(config.adoptionDate)) {
    errors.push('adoptionDate must be an ISO date string or null');
  }

  const rates = config.rates ?? {};
  const rateKeys = [
    'junior_hourly_rate',
    'mid_hourly_rate',
    'senior_hourly_rate',
    'principal_hourly_rate',
    'contractor_hourly_rate',
  ];
  for (const key of rateKeys) {
    if (!isPositiveNumber(rates[key])) errors.push(`rates.${key} must be a positive number`);
  }
  if (rates.blended_hourly_rate !== null && rates.blended_hourly_rate !== undefined && !isPositiveNumber(rates.blended_hourly_rate)) {
    errors.push('rates.blended_hourly_rate must be a positive number or null');
  }

  const roleMix = config.roleMix ?? {};
  const mixKeys = ['junior', 'mid', 'senior', 'principal', 'contractor'];
  for (const key of mixKeys) {
    if (!isNonNegativeNumber(roleMix[key])) errors.push(`roleMix.${key} must be a non-negative number`);
  }
  const mixTotal = mixKeys.reduce((total, key) => total + (Number(roleMix[key]) || 0), 0);
  if (mixTotal <= 0) {
    errors.push('roleMix must contain at least one non-zero share');
  } else if (Math.abs(mixTotal - 1) > 0.01) {
    warnings.push(`roleMix shares sum to ${round(mixTotal, 3)} and will be normalised`);
  }

  const costs = config.aiToolCosts ?? {};
  if (!['monthly', 'annual'].includes(costs.period)) {
    errors.push('aiToolCosts.period must be "monthly" or "annual"');
  }
  if (costs.monthsInWindow !== null && costs.monthsInWindow !== undefined && !isPositiveNumber(costs.monthsInWindow)) {
    errors.push('aiToolCosts.monthsInWindow must be a positive number or null');
  }
  for (const [index, tool] of toArray(costs.tools).entries()) {
    if (!isPlainObject(tool)) {
      errors.push(`aiToolCosts.tools[${index}] must be an object`);
      continue;
    }
    if (!tool.id) errors.push(`aiToolCosts.tools[${index}].id is required`);
    if (!isNonNegativeNumber(tool.amount)) errors.push(`aiToolCosts.tools[${index}].amount must be a non-negative number`);
    if (tool.currency && tool.currency !== config.currency) {
      errors.push(
        `aiToolCosts.tools[${index}].currency (${tool.currency}) differs from currency (${config.currency}); no FX conversion is performed`,
      );
    }
  }

  const effort = config.effortModel ?? {};
  const positiveEffortKeys = [
    'basePrHours',
    'hoursPerChangedFile',
    'hoursPerModule',
    'reviewCycleHours',
    'commentHours',
    'hoursPerCommit',
    'maxCommitsCounted',
    'maxPrHours',
    'maxFilesCounted',
    'maxModulesCounted',
    'maxReviewCyclesCounted',
  ];
  for (const key of positiveEffortKeys) {
    if (!isNonNegativeNumber(effort[key])) errors.push(`effortModel.${key} must be a non-negative number`);
  }
  for (const key of ['codingLeverage', 'reviewLeverage', 'maxAiLeverage', 'calibrationFactor']) {
    if (!isNonNegativeNumber(effort[key]) || Number(effort[key]) > 1) {
      errors.push(`effortModel.${key} must be between 0 and 1`);
    }
  }
  if (Number(effort.codingLeverage) + Number(effort.reviewLeverage) > 1) {
    warnings.push('effortModel.codingLeverage + reviewLeverage exceeds 1; maxAiLeverage still caps the result');
  }

  const review = config.reviewModel ?? {};
  const categories = ['security', 'reliability', 'performance', 'architecture', 'testing', 'documentation', 'maintainability', 'style'];
  for (const category of categories) {
    if (!isNonNegativeNumber(review.effortPerFindingHours?.[category])) {
      errors.push(`reviewModel.effortPerFindingHours.${category} must be a non-negative number`);
    }
  }
  for (const severity of ['critical', 'high', 'medium', 'low']) {
    if (!isNonNegativeNumber(review.severityMultiplier?.[severity])) {
      errors.push(`reviewModel.severityMultiplier.${severity} must be a non-negative number`);
    }
    if (!isNonNegativeNumber(config.defectModel?.severityValue?.[severity])) {
      errors.push(`defectModel.severityValue.${severity} must be a non-negative number`);
    }
    if (!isNonNegativeNumber(config.defectModel?.defectProbability?.[severity]) && config.defectModel?.defectProbability?.[severity] !== undefined) {
      errors.push(`defectModel.defectProbability.${severity} must be a non-negative number`);
    }
  }
  for (const category of categories) {
    const probability = config.defectModel?.defectProbability?.[category];
    if (!isNonNegativeNumber(probability) || probability > 1) {
      errors.push(`defectModel.defectProbability.${category} must be between 0 and 1`);
    }
  }
  if (!isPositiveNumber(review.maxFindingsPerPrPerAgent)) {
    errors.push('reviewModel.maxFindingsPerPrPerAgent must be a positive number');
  }
  if (!isNonNegativeNumber(review.unresolvedCreditFactor) || review.unresolvedCreditFactor > 1) {
    errors.push('reviewModel.unresolvedCreditFactor must be between 0 and 1');
  }

  for (const key of ['hoursPerTestFile', 'hoursPerMockFile', 'hoursPerFixtureFile']) {
    if (!isNonNegativeNumber(config.testingModel?.[key])) errors.push(`testingModel.${key} must be a non-negative number`);
  }
  if (!isNonNegativeNumber(config.testingModel?.calibrationFactor) || config.testingModel.calibrationFactor > 1) {
    errors.push('testingModel.calibrationFactor must be between 0 and 1');
  }
  const docRates = config.documentationModel?.hoursPerDocType;
  if (docRates !== undefined && (docRates === null || typeof docRates !== 'object' || Array.isArray(docRates))) {
    errors.push('documentationModel.hoursPerDocType must be an object');
  } else {
    for (const [docType, hours] of Object.entries(docRates ?? {})) {
      if (!isNonNegativeNumber(hours)) errors.push(`documentationModel.hoursPerDocType.${docType} must be a non-negative number`);
    }
  }
  if (!isNonNegativeNumber(config.documentationModel?.calibrationFactor) || config.documentationModel.calibrationFactor > 1) {
    errors.push('documentationModel.calibrationFactor must be between 0 and 1');
  }
  if (!isNonNegativeNumber(config.defectModel?.linkedDefectBoost) || config.defectModel.linkedDefectBoost < 1) {
    errors.push('defectModel.linkedDefectBoost must be at least 1');
  }

  const delivery = config.deliveryModel ?? {};
  if (typeof delivery.enabled !== 'boolean') errors.push('deliveryModel.enabled must be a boolean');
  if (!isPositiveNumber(delivery.minSampleSize)) errors.push('deliveryModel.minSampleSize must be a positive number');
  if (!isNonNegativeNumber(delivery.calibrationFactor) || delivery.calibrationFactor > 1) {
    errors.push('deliveryModel.calibrationFactor must be between 0 and 1');
  }

  const weights = config.confidence?.weights ?? {};
  const weightKeys = ['dataCompleteness', 'attributionCertainty', 'repositoryMaturity', 'sampleSize', 'historicalCoverage'];
  let weightTotal = 0;
  for (const key of weightKeys) {
    if (!isPositiveNumber(weights[key])) errors.push(`confidence.weights.${key} must be a positive number`);
    else weightTotal += weights[key];
  }
  for (const key of Object.keys(weights)) {
    if (!weightKeys.includes(key)) errors.push(`confidence.weights.${key} is not a recognised factor`);
  }
  if (weightTotal > 0 && Math.abs(weightTotal - 1) > 0.01) {
    warnings.push(`confidence weights sum to ${round(weightTotal, 3)} and will be normalised`);
  }
  const caps = config.confidence?.caps;
  if (caps !== undefined && (caps === null || typeof caps !== 'object' || Array.isArray(caps))) {
    errors.push('confidence.caps must be an object');
  } else {
    for (const [key, value] of Object.entries(caps ?? {})) {
      if (!isNonNegativeNumber(value) || value > 100) {
        errors.push(`confidence.caps.${key} must be between 0 and 100`);
      }
    }
  }

  if (typeof config.privacy?.includeHumanIdentities !== 'boolean') {
    errors.push('privacy.includeHumanIdentities must be a boolean');
  }
  if (!isPositiveNumber(config.maintainerMergeThreshold)) {
    errors.push('maintainerMergeThreshold must be a positive number');
  }
  if (!config.output?.reportsDir || typeof config.output.reportsDir !== 'string') {
    errors.push('output.reportsDir must be a non-empty string');
  }
  if (typeof config.output?.writeHistory !== 'boolean') {
    errors.push('output.writeHistory must be a boolean');
  }
  if (!isPositiveNumber(config.output?.historyLimit)) {
    errors.push('output.historyLimit must be a positive number');
  }

  return { valid: errors.length === 0, errors, warnings };
}

export function findDefaultConfig(root = process.cwd()) {
  const candidates = [path.join(root, CONFIG_FILENAME), path.join(root, '.ai-tooling', CONFIG_FILENAME)];
  return candidates.find((candidate) => existsSync(candidate)) ?? null;
}

export function loadConfig(configPath, { root = process.cwd() } = {}) {
  const resolvedPath = configPath ? path.resolve(root, configPath) : findDefaultConfig(root);

  if (!resolvedPath) {
    const config = deepMerge(DEFAULT_CONFIG, {});
    return { config, path: null, hash: configHash(config) };
  }

  let raw;
  try {
    raw = JSON.parse(readFileSync(resolvedPath, 'utf8'));
  } catch (error) {
    throw new ConfigError(`cannot read configuration at ${resolvedPath}: ${error.message}`);
  }

  const config = deepMerge(DEFAULT_CONFIG, raw);
  const validation = validateConfig(config);
  if (!validation.valid) {
    throw new ConfigError(`invalid configuration at ${resolvedPath}`, validation.errors);
  }

  return {
    config,
    path: resolvedPath,
    hash: configHash(config),
    warnings: validation.warnings,
  };
}

export function configHash(config) {
  return sha256Hex(canonicalJson(config));
}

export function resolveBlendedRate(config) {
  const rates = config.rates ?? {};
  if (isPositiveNumber(rates.blended_hourly_rate)) return rates.blended_hourly_rate;

  const mix = config.roleMix ?? {};
  const mapping = {
    junior: rates.junior_hourly_rate,
    mid: rates.mid_hourly_rate,
    senior: rates.senior_hourly_rate,
    principal: rates.principal_hourly_rate,
    contractor: rates.contractor_hourly_rate,
  };
  const entries = Object.entries(mapping).filter(([key]) => (Number(mix[key]) || 0) > 0);
  const totalMix = entries.reduce((total, [key]) => total + Number(mix[key] || 0), 0);

  if (entries.length === 0 || totalMix <= 0) {
    const values = Object.values(mapping).filter(isPositiveNumber);
    return values.length ? round(values.reduce((a, b) => a + b, 0) / values.length, 2) : 0;
  }

  const weighted = entries.reduce((total, [key, rate]) => total + (Number(mix[key]) / totalMix) * rate, 0);
  return round(weighted, 2);
}

export function resolveToolCost(config, windowMonths = null) {
  const costs = config.aiToolCosts ?? {};
  const tools = toArray(costs.tools);
  const currency = config.currency ?? 'USD';

  if (tools.length === 0) {
    return {
      total: null,
      currency,
      basis: 'no AI tool costs configured',
      months: 0,
      breakdown: [],
    };
  }

  // An explicit monthsInWindow is honoured as configured; only the inferred
  // window is bounded to a sensible range.
  const months =
    costs.monthsInWindow !== undefined && costs.monthsInWindow !== null
      ? Number(costs.monthsInWindow)
      : clamp(windowMonths ?? 12, 1, 36);
  // Annual list prices are per year, so a multi-year evidence window needs
  // more than one year of subscription cost. Keep the fraction exact and
  // round only the final monetary amounts.
  const multiplier = costs.period === 'annual' ? months / 12 : months;

  const breakdown = tools.map((tool) => ({
    id: tool.id,
    label: tool.label ?? tool.id,
    amount: Number(tool.amount) || 0,
    period: costs.period,
    annualised: round((Number(tool.amount) || 0) * (costs.period === 'annual' ? 1 : 12), 2),
    attributed: round((Number(tool.amount) || 0) * multiplier, 2),
  }));

  const total = round(
    breakdown.reduce((sumValue, tool) => sumValue + tool.attributed, 0),
    2,
  );

  return {
    // Tools are configured, so a zero total is a real zero cost, not missing data.
    total,
    currency,
    basis:
      total > 0
        ? `${costs.period} list prices x ${multiplier} ${costs.period === 'annual' ? 'year(s)' : 'month(s)'}`
        : 'configured tool costs are zero',
    months,
    breakdown,
  };
}
