import { createHash } from 'node:crypto';

export const SCHEMA_VERSION = '1.0.0';

export function clamp(value, min, max) {
  const number = Number(value);
  if (!Number.isFinite(number)) return min;
  return Math.min(max, Math.max(min, number));
}

export function round(value, digits = 2) {
  const number = Number(value);
  if (!Number.isFinite(number)) return 0;
  const factor = 10 ** digits;
  return Math.round((number + Number.EPSILON) * factor) / factor;
}

export function mean(values) {
  const numbers = toArray(values).filter((v) => Number.isFinite(Number(v))).map(Number);
  if (numbers.length === 0) return 0;
  return numbers.reduce((a, b) => a + b, 0) / numbers.length;
}

export function sum(values) {
  return toArray(values)
    .filter((v) => Number.isFinite(Number(v)))
    .reduce((total, value) => total + Number(value), 0);
}

export function median(values) {
  const numbers = toArray(values)
    .filter((v) => Number.isFinite(Number(v)))
    .map(Number)
    .sort((a, b) => a - b);
  if (numbers.length === 0) return 0;
  const middle = Math.floor(numbers.length / 2);
  if (numbers.length % 2 === 1) return numbers[middle];
  return (numbers[middle - 1] + numbers[middle]) / 2;
}

export function percentile(values, p) {
  const numbers = toArray(values)
    .filter((v) => Number.isFinite(Number(v)))
    .map(Number)
    .sort((a, b) => a - b);
  if (numbers.length === 0) return 0;
  const rank = clamp(p, 0, 1) * (numbers.length - 1);
  const lower = Math.floor(rank);
  const upper = Math.ceil(rank);
  if (lower === upper) return numbers[lower];
  const weight = rank - lower;
  return numbers[lower] * (1 - weight) + numbers[upper] * weight;
}

export function groupBy(items, keyFn) {
  const groups = new Map();
  for (const item of toArray(items)) {
    const key = keyFn(item);
    if (!groups.has(key)) groups.set(key, []);
    groups.get(key).push(item);
  }
  return groups;
}

export function uniqueBy(items, keyFn) {
  const seen = new Set();
  const result = [];
  for (const item of toArray(items)) {
    const key = keyFn(item);
    if (seen.has(key)) continue;
    seen.add(key);
    result.push(item);
  }
  return result;
}

export function unique(values) {
  return [...new Set(toArray(values))];
}

export function stableSort(items, compareFn) {
  return toArray(items)
    .map((item, index) => ({ item, index }))
    .sort((a, b) => compareFn(a.item, b.item) || a.index - b.index)
    .map(({ item }) => item);
}

function sortValue(value) {
  if (Array.isArray(value)) return value.map(sortValue);
  if (value && typeof value === 'object') {
    const sorted = {};
    for (const key of Object.keys(value).sort()) {
      if (value[key] === undefined) continue;
      sorted[key] = sortValue(value[key]);
    }
    return sorted;
  }
  return value;
}

export function canonicalJson(value) {
  return JSON.stringify(sortValue(value));
}

export function sha256Hex(text) {
  return createHash('sha256').update(String(text), 'utf8').digest('hex');
}

export function formatMoney(value, currency = 'USD') {
  if (value === null || value === undefined || !Number.isFinite(Number(value))) return 'not estimated';
  try {
    return new Intl.NumberFormat('en-US', {
      style: 'currency',
      currency,
      maximumFractionDigits: 0,
    }).format(Number(value));
  } catch {
    return `${round(value, 0)} ${currency}`;
  }
}

export function formatHours(value) {
  if (value === null || value === undefined || !Number.isFinite(Number(value))) return 'not estimated';
  return `${round(value, 1)} h`;
}

export function formatPercent(value, digits = 1) {
  if (value === null || value === undefined || !Number.isFinite(Number(value))) return 'n/a';
  return `${round(value, digits)}%`;
}

export function asString(value, fallback = '') {
  if (typeof value === 'string') return value;
  if (value === null || value === undefined) return fallback;
  return String(value);
}

export function truncate(text, max = 280) {
  const value = asString(text);
  if (value.length <= max) return value;
  return `${value.slice(0, Math.max(0, max - 3))}...`;
}

export function parseDate(value) {
  if (value instanceof Date) return Number.isNaN(value.getTime()) ? null : value;
  if (typeof value !== 'string' || value.trim() === '') return null;
  const date = new Date(value);
  return Number.isNaN(date.getTime()) ? null : date;
}

export function daysBetween(earlier, later) {
  const a = parseDate(earlier);
  const b = parseDate(later);
  if (!a || !b) return null;
  return (b.getTime() - a.getTime()) / 86_400_000;
}

export function hoursBetween(earlier, later) {
  const days = daysBetween(earlier, later);
  return days === null ? null : days * 24;
}

export function monthsBetween(earlier, later) {
  const days = daysBetween(earlier, later);
  return days === null ? null : days / 30.44;
}

export function toIsoDay(date) {
  const parsed = parseDate(date);
  if (!parsed) return null;
  return parsed.toISOString().slice(0, 10);
}

export function isBotLogin(login) {
  return /\[bot\]$/i.test(asString(login));
}

export function looksAutomatedLogin(login) {
  const value = asString(login);
  return (
    isBotLogin(value) ||
    /(?:^|[-_.])(bot|automation|automated|ci)(?:[-_.]|$)/i.test(value)
  );
}

export function redactSensitive(text) {
  return asString(text)
    .replace(/\bgh[pousr]_[A-Za-z0-9]{20,}\b/g, '[redacted-token]')
    .replace(/\bgithub_pat_[A-Za-z0-9_]{20,}\b/g, '[redacted-token]')
    .replace(/\bBearer\s+[A-Za-z0-9._~+/=-]{10,}/gi, 'Bearer [redacted-token]')
    .replace(/\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b/g, '[redacted-email]')
    .replace(/\b(?:AKIA|ASIA)[A-Z0-9]{16}\b/g, '[redacted-key]');
}

export function escapeMarkdownCell(value) {
  return asString(value).replace(/\|/g, '\\|').replace(/\r?\n/g, ' ').trim();
}

export function slugify(value) {
  return asString(value)
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '') || 'unknown';
}

export function toArray(value) {
  if (Array.isArray(value)) return value;
  if (value === null || value === undefined) return [];
  return [value];
}

export function fileExtension(path) {
  const value = asString(path);
  const match = value.match(/\.([A-Za-z0-9]+)$/);
  return match ? match[1].toLowerCase() : '';
}

export function topSegments(path, depth = 2) {
  const parts = asString(path).split('/').filter(Boolean);
  return parts.slice(0, depth).join('/');
}

export function percent(part, whole, digits = 1) {
  if (!whole) return 0;
  return round((part / whole) * 100, digits);
}
