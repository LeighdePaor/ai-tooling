// Validate ACP message/agent JSON files against the schemas in ../schemas.
// Usage: node scripts/validate.mjs <file...>
// Exits 1 on the first invalid file, naming the failing field.
import { readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { validate } from './lib/schema.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const schemaDirectory = path.resolve(here, '../schemas');

function loadSchema(name) {
  return JSON.parse(readFileSync(path.join(schemaDirectory, name), 'utf8'));
}

// Messages always carry `acp`/`hdr`; anything else with an agent-ish field is
// treated as an agent descriptor so its own required fields are reported.
export function schemaFor(document) {
  const isObject = document && typeof document === 'object' && !Array.isArray(document);
  const looksLikeAgent =
    isObject && !('acp' in document) && !('hdr' in document) && ('role' in document || 'id' in document);
  return looksLikeAgent
    ? { name: 'acp-agent.schema.json', schema: loadSchema('acp-agent.schema.json') }
    : { name: 'acp-message.schema.json', schema: loadSchema('acp-message.schema.json') };
}

export function validateDocument(document) {
  const { name, schema } = schemaFor(document);
  return validate(schema, document).map((error) => `${name} ${error}`);
}

const isMain = process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  const files = process.argv.slice(2);
  if (files.length === 0) {
    console.error('usage: node scripts/validate.mjs <file...>');
    process.exit(2);
  }
  let failed = 0;
  for (const file of files) {
    let document;
    try {
      document = JSON.parse(readFileSync(file, 'utf8'));
    } catch (error) {
      console.error(`${file}: not valid JSON (${error.message})`);
      failed++;
      continue;
    }
    const errors = validateDocument(document);
    if (errors.length > 0) {
      failed++;
      console.error(`${file}: INVALID`);
      for (const error of errors) console.error(`  ${error}`);
    } else {
      console.log(`${file}: valid`);
    }
  }
  process.exit(failed > 0 ? 1 : 0);
}
