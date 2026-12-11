import test from 'node:test';
import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { validate } from '../lib/schema.mjs';
import { validateDocument } from '../validate.mjs';
import { toA2A, toAcp } from '../map-to-a2a.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const examples = path.resolve(here, '../../examples');
const schemas = path.resolve(here, '../../schemas');

const schema = (name) => JSON.parse(readFileSync(path.join(schemas, name), 'utf8'));
const example = (name) => JSON.parse(readFileSync(path.join(examples, name), 'utf8'));

test('every example validates against its schema', () => {
  for (const file of readdirSync(examples).filter((entry) => entry.endsWith('.json'))) {
    const errors = validateDocument(example(file));
    assert.deepEqual(errors, [], `${file}: ${errors.join('; ')}`);
  }
});

test('a message missing hdr.id is rejected', () => {
  const message = example('request.json');
  delete message.hdr.id;
  const errors = validateDocument(message);
  assert.ok(errors.some((error) => /missing required property "id"/.test(error)), errors.join('; '));
});

test('a wrong protocol version is rejected', () => {
  const message = { ...example('request.json'), acp: '2.0' };
  const errors = validateDocument(message);
  assert.ok(errors.some((error) => /expected constant "1.0"/.test(error)), errors.join('; '));
});

test('an unknown message type is rejected', () => {
  const message = example('request.json');
  message.hdr.typ = 'XYZ';
  const errors = validateDocument(message);
  assert.ok(errors.some((error) => /hdr\.typ/.test(error)), errors.join('; '));
});

test('a non-ISO timestamp is rejected', () => {
  const message = example('request.json');
  message.hdr.ts = 'yesterday';
  const errors = validateDocument(message);
  assert.ok(errors.some((error) => /hdr\.ts/.test(error)), errors.join('; '));
});

test('an undeclared top-level property is rejected', () => {
  const message = { ...example('request.json'), body: 'not ACP' };
  const errors = validateDocument(message);
  assert.ok(errors.some((error) => /unexpected property "body"/.test(error)), errors.join('; '));
});

test('an agent descriptor requires id and role', () => {
  const agent = { ...example('agent.json') };
  delete agent.role;
  const errors = validateDocument(agent);
  assert.ok(errors.some((error) => /missing required property "role"/.test(error)), errors.join('; '));
});

test('the validator rejects an unsupported schema keyword', () => {
  assert.throws(() => validate({ oneOf: [] }, {}), /unsupported schema keyword "oneOf"/);
});

test('an inherited property name does not bypass additionalProperties: false', () => {
  const errors = validate(
    { type: 'object', properties: { id: { type: 'string' } }, additionalProperties: false },
    { id: 'x', constructor: 'y' },
  );
  assert.ok(errors.some((error) => /unexpected property "constructor"/.test(error)), errors.join('; '));
});

test('additionalProperties: null is treated as absent', () => {
  const errors = validate(
    { type: 'object', properties: { id: { type: 'string' } }, additionalProperties: null },
    { id: 'x', extra: 1 },
  );
  assert.deepEqual(errors, []);
});

test('TSK maps to SendMessage with a data part and context', () => {
  const mapped = toA2A(example('request.json'));
  assert.equal(mapped.operation, 'SendMessage');
  assert.equal(mapped.params.message.role, 'ROLE_USER');
  assert.equal(mapped.params.message.contextId, 'ctx-1');
  assert.deepEqual(mapped.params.message.parts, [{ data: { objective: 'review_pr', pr: 4 } }]);
  const back = toAcp(mapped);
  assert.equal(back.hdr.typ, 'TSK');
  assert.equal(back.hdr.id, 'tsk-1');
  assert.equal(back.hdr.ctx, 'ctx-1');
  assert.deepEqual(back.pay, { objective: 'review_pr', pr: 4 });
});

test('UPD maps to a TaskStatusUpdateEvent and back', () => {
  const mapped = toA2A(example('update.json'));
  assert.equal(mapped.operation, 'TaskStatusUpdateEvent');
  assert.equal(mapped.params.taskId, 'tsk-1');
  assert.equal(mapped.params.status.state, 'TASK_STATE_WORKING');
  const back = toAcp(mapped);
  assert.equal(back.hdr.typ, 'STS');
  assert.equal(back.val.st, 'TASK_STATE_WORKING');
});

test('ART maps to a TaskArtifactUpdateEvent carrying severity in metadata', () => {
  const mapped = toA2A(example('artifact.json'));
  assert.equal(mapped.operation, 'TaskArtifactUpdateEvent');
  assert.equal(mapped.params.artifact.metadata.acp.sev, 'H');
  assert.equal(mapped.params.lastChunk, true);
  const back = toAcp(mapped);
  assert.equal(back.hdr.typ, 'ART');
  assert.equal(back.val.sev, 'H');
});

test('ERR maps to an A2A error with the binding codes', () => {
  const mapped = toA2A(example('error.json'));
  assert.equal(mapped.operation, 'Error');
  assert.equal(mapped.params.error.name, 'TaskNotFoundError');
  assert.equal(mapped.params.error.code, -32001);
  assert.equal(mapped.params.error.httpStatus, 404);
  const back = toAcp(mapped);
  assert.equal(back.hdr.typ, 'ERR');
  assert.equal(back.val.err, 'TaskNotFoundError');
});

test('INP and AUT map to the interrupted task states', () => {
  const input = toA2A({ acp: '1.0', hdr: { id: 't', frm: 'a', to: 'b', typ: 'INP', ts: '2026-12-11T12:00:00Z' }, pay: {} });
  assert.equal(input.params.state, 'TASK_STATE_INPUT_REQUIRED');
  const auth = toA2A({ acp: '1.0', hdr: { id: 't', frm: 'a', to: 'b', typ: 'AUT', ts: '2026-12-11T12:00:00Z' }, pay: {} });
  assert.equal(auth.params.state, 'TASK_STATE_AUTH_REQUIRED');
});

test('CAN maps to CancelTask', () => {
  const mapped = toA2A({ acp: '1.0', hdr: { id: 't', frm: 'a', to: 'b', typ: 'CAN', ts: '2026-12-11T12:00:00Z' }, pay: {} });
  assert.equal(mapped.operation, 'CancelTask');
  assert.equal(mapped.params.id, 't');
});

test('extensions and protocol version travel in A2A metadata', () => {
  const message = example('request.json');
  message.hdr.ver = '1.0';
  message.hdr.ext = ['https://example.com/ext/v1'];
  const mapped = toA2A(message);
  assert.deepEqual(mapped.params.message.metadata, {
    'a2a-version': '1.0',
    'a2a-extensions': ['https://example.com/ext/v1'],
  });
});

test('the mapping record matches its schema', () => {
  const recordSchema = schema('acp-to-a2a.schema.json');
  for (const file of ['request.json', 'update.json', 'artifact.json', 'error.json']) {
    const mapped = toA2A(example(file));
    assert.deepEqual(validate(recordSchema, mapped), [], file);
  }
});

test('a TSK follow-up carries the task id and reverse-maps to the task', () => {
  const initial = toA2A(example('request.json'));
  assert.equal(initial.params.message.messageId, 'tsk-1');
  assert.equal(initial.params.message.taskId, undefined);

  const followUp = {
    acp: '1.0',
    hdr: { id: 'msg-2', task: 'tsk-1', frm: 'orch', to: 'review', typ: 'TSK', ts: '2026-12-11T12:00:00Z' },
    pay: { objective: 'review_pr' },
  };
  const mapped = toA2A(followUp);
  assert.equal(mapped.params.message.taskId, 'tsk-1');
  assert.notEqual(mapped.params.message.messageId, 'msg-2');
  assert.ok(mapped.params.message.messageId.length > 0);

  const back = toAcp(mapped);
  assert.equal(back.hdr.typ, 'TSK');
  assert.equal(back.hdr.id, 'tsk-1');
  assert.equal(back.hdr.task, 'tsk-1');
});

test('UPD keeps structured pay alongside the summary when mapped to A2A', () => {
  const mapped = toA2A(example('update.json'));
  assert.deepEqual(mapped.params.status.message.parts, [
    { text: 'reviewed 2 of 4 files' },
    { data: { progress: 50 } },
  ]);
  const back = toAcp(mapped);
  assert.equal(back.val.sum, 'reviewed 2 of 4 files');
  assert.deepEqual(back.pay, { progress: 50 });
});

test('every reverse-mapped type carries pay and validates against the ACP schema', () => {
  const messages = [
    ...['request.json', 'update.json', 'artifact.json', 'error.json'].map(example),
    { acp: '1.0', hdr: { id: 't', frm: 'a', to: 'b', typ: 'STS', ts: '2026-12-11T12:00:00Z' }, val: { st: 'TASK_STATE_WORKING' } },
    { acp: '1.0', hdr: { id: 't', frm: 'a', to: 'b', typ: 'CAN', ts: '2026-12-11T12:00:00Z' }, pay: {} },
    { acp: '1.0', hdr: { id: 't', frm: 'a', to: 'b', typ: 'INP', ts: '2026-12-11T12:00:00Z' }, pay: {} },
    { acp: '1.0', hdr: { id: 't', frm: 'a', to: 'b', typ: 'AUT', ts: '2026-12-11T12:00:00Z' }, pay: {} },
  ];
  for (const message of messages) {
    const back = toAcp(toA2A(message));
    assert.ok(Object.hasOwn(back, 'pay'), `${message.hdr.typ} must carry pay`);
    const errors = validateDocument(back);
    assert.deepEqual(errors, [], `${message.hdr.typ}: ${errors.join('; ')}`);
  }
});

test('toAcp preserves every supported part and rejects unsupported ones', () => {
  const mixed = toAcp({
    operation: 'SendMessage',
    params: { message: { messageId: 'm-1', role: 'ROLE_USER', parts: [{ text: 'hello' }, { data: { a: 1 } }, { text: 'world' }] } },
  });
  assert.deepEqual(mixed.pay, { a: 1, text: 'hello\nworld' });

  const textOnly = toAcp({ operation: 'SendMessage', params: { message: { messageId: 'm-2', role: 'ROLE_USER', parts: [{ text: 'just prose' }] } } });
  assert.deepEqual(textOnly.pay, { text: 'just prose' });

  assert.throws(
    () => toAcp({ operation: 'SendMessage', params: { message: { messageId: 'm-3', role: 'ROLE_USER', parts: [{ file: { uri: 'x' } }] } } }),
    /unsupported A2A part/,
  );

  const artifact = toAcp({ operation: 'TaskArtifactUpdateEvent', params: { taskId: 't', artifact: { parts: [{ text: 'chunk' }, { data: { sev: 'H' } }] } } });
  assert.equal(artifact.val.sum, 'chunk');
  assert.equal(artifact.val.sev, 'H');
});

test('toAcp recognises a raw A2A Message and Task', () => {
  const message = toAcp({ messageId: 'm-1', role: 'ROLE_USER', parts: [{ data: { objective: 'x' } }], contextId: 'ctx-1' });
  assert.equal(message.hdr.typ, 'TSK');
  assert.equal(message.hdr.id, 'm-1');
  assert.equal(message.hdr.ctx, 'ctx-1');
  assert.deepEqual(message.pay, { objective: 'x' });

  const interrupt = toAcp({
    id: 'task-1',
    contextId: 'ctx-2',
    status: { state: 'TASK_STATE_INPUT_REQUIRED', message: { parts: [{ text: 'need a repo' }] } },
  });
  assert.equal(interrupt.hdr.typ, 'INP');
  assert.equal(interrupt.hdr.id, 'task-1');
  assert.equal(interrupt.val.st, 'TASK_STATE_INPUT_REQUIRED');
  assert.equal(interrupt.val.sum, 'need a repo');
  assert.deepEqual(validateDocument(interrupt), []);

  const working = toAcp({ id: 'task-2', status: { state: 'TASK_STATE_WORKING' } });
  assert.equal(working.hdr.typ, 'STS');
  assert.equal(working.val.st, 'TASK_STATE_WORKING');
});

test('toAcp resolves params before inferring the operation', () => {
  const back = toAcp({ params: { message: { messageId: 'm-1', role: 'ROLE_USER', parts: [{ data: { objective: 'x' } }] } } });
  assert.equal(back.hdr.typ, 'TSK');
  assert.equal(back.hdr.id, 'm-1');
  assert.deepEqual(back.pay, { objective: 'x' });
});

test('a status update without a summary or payload gets no status message', () => {
  const empty = toA2A({ acp: '1.0', hdr: { id: 't', frm: 'a', to: 'b', typ: 'STS', ts: '2026-12-11T12:00:00Z' }, pay: {} });
  assert.equal(empty.params.status.message, undefined);

  const summary = toA2A({ acp: '1.0', hdr: { id: 't', frm: 'a', to: 'b', typ: 'STS', ts: '2026-12-11T12:00:00Z' }, pay: {}, val: { sum: 'done' } });
  assert.deepEqual(summary.params.status.message.parts, [{ text: 'done' }]);
});
