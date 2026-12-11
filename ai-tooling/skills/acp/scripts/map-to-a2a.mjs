// Map ACP/1 messages to A2A JSON and back.
// Usage: node scripts/map-to-a2a.mjs <to-a2a|to-acp> <file>
import { readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const OPERATION_BY_TYPE = {
  TSK: 'SendMessage',
  STS: 'TaskStatusUpdateEvent',
  UPD: 'TaskStatusUpdateEvent',
  ART: 'TaskArtifactUpdateEvent',
  CAN: 'CancelTask',
  INP: 'TaskState',
  AUT: 'TaskState',
  ERR: 'Error',
};

const STATE_BY_TYPE = {
  INP: 'TASK_STATE_INPUT_REQUIRED',
  AUT: 'TASK_STATE_AUTH_REQUIRED',
};

const ERROR_CODE = {
  TaskNotFoundError: { jsonrpc: -32001, http: 404 },
  TaskNotCancelableError: { jsonrpc: -32002, http: 400 },
  PushNotificationNotSupportedError: { jsonrpc: -32003, http: 400 },
  UnsupportedOperationError: { jsonrpc: -32004, http: 400 },
  ContentTypeNotSupportedError: { jsonrpc: -32005, http: 400 },
  InvalidAgentResponseError: { jsonrpc: -32006, http: 500 },
  ExtendedAgentCardNotConfiguredError: { jsonrpc: -32007, http: 400 },
  ExtensionSupportRequiredError: { jsonrpc: -32008, http: 400 },
  VersionNotSupportedError: { jsonrpc: -32009, http: 400 },
};

function metadataFor(header) {
  const metadata = {};
  if (header.ver) metadata['a2a-version'] = header.ver;
  if (header.ext) metadata['a2a-extensions'] = header.ext;
  return Object.keys(metadata).length > 0 ? metadata : undefined;
}

export function toA2A(message) {
  if (!message || message.acp !== '1.0') throw new Error('not an ACP/1 message');
  const { hdr, pay = {}, val = {}, ctx } = message;
  const operation = OPERATION_BY_TYPE[hdr.typ];
  if (!operation) throw new Error(`unknown ACP type "${hdr.typ}"`);
  const metadata = metadataFor(hdr);

  if (operation === 'SendMessage') {
    const messageObject = {
      messageId: hdr.id,
      role: 'ROLE_USER',
      parts: [{ data: pay }],
    };
    if (hdr.ctx) messageObject.contextId = hdr.ctx;
    if (hdr.ref) messageObject.referenceTaskIds = hdr.ref;
    if (metadata) messageObject.metadata = metadata;
    if (ctx?.hist !== undefined) messageObject.metadata = { ...(messageObject.metadata ?? {}), historyLength: ctx.hist };
    return { operation, acp: hdr.typ, params: { message: messageObject } };
  }

  if (operation === 'TaskStatusUpdateEvent') {
    const status = { state: val.st ?? 'TASK_STATE_WORKING' };
    if (val.sum || pay) {
      status.message = { messageId: `${hdr.id}-sts`, role: 'ROLE_AGENT', parts: [{ text: val.sum ?? JSON.stringify(pay) }] };
    }
    const event = { taskId: hdr.id, contextId: hdr.ctx ?? '', status, final: ['TASK_STATE_COMPLETED', 'TASK_STATE_FAILED', 'TASK_STATE_CANCELED', 'TASK_STATE_REJECTED'].includes(status.state) };
    if (metadata) event.metadata = metadata;
    return { operation, acp: hdr.typ, params: event };
  }

  if (operation === 'TaskArtifactUpdateEvent') {
    const artifact = {
      artifactId: `${hdr.id}-art`,
      parts: [{ data: val }],
      metadata: { acp: { sev: val.sev ?? 'I' } },
    };
    const event = { taskId: hdr.id, contextId: hdr.ctx ?? '', artifact };
    if (pay.append !== undefined) event.append = Boolean(pay.append);
    if (pay.lastChunk !== undefined) event.lastChunk = Boolean(pay.lastChunk);
    if (metadata) event.metadata = metadata;
    return { operation, acp: hdr.typ, params: event };
  }

  if (operation === 'CancelTask') {
    return { operation, acp: hdr.typ, params: { id: hdr.id, ...(metadata ? { metadata } : {}) } };
  }

  if (operation === 'TaskState') {
    return { operation, acp: hdr.typ, params: { id: hdr.id, state: STATE_BY_TYPE[hdr.typ] } };
  }

  const err = val.err ?? 'InvalidAgentResponseError';
  const codes = ERROR_CODE[err] ?? ERROR_CODE.InvalidAgentResponseError;
  return {
    operation,
    acp: hdr.typ,
    params: { id: hdr.id, error: { name: err, code: codes.jsonrpc, httpStatus: codes.http, message: val.sum ?? err } },
  };
}

export function toAcp(a2a, defaults = {}) {
  const operation = a2a.operation ?? inferOperation(a2a);
  const params = a2a.params ?? a2a;
  const frm = defaults.frm ?? 'agent';
  const base = (typ, hdr, extra = {}) => ({
    acp: '1.0',
    hdr: { id: hdr.id, frm, to: defaults.to ?? 'peer', typ, ts: hdr.ts ?? '1970-01-01T00:00:00Z', ...(hdr.ctx ? { ctx: hdr.ctx } : {}), ...(hdr.ref ? { ref: hdr.ref } : {}) },
    ...extra,
  });

  if (operation === 'SendMessage') {
    const message = params.message ?? params;
    return base('TSK', { id: message.messageId ?? message.taskId, ctx: message.contextId, ref: message.referenceTaskIds }, { pay: message.parts?.[0]?.data ?? {} });
  }
  if (operation === 'TaskStatusUpdateEvent') {
    return base('STS', { id: params.taskId, ctx: params.contextId }, { val: { st: params.status?.state, sum: params.status?.message?.parts?.[0]?.text ?? '' } });
  }
  if (operation === 'TaskArtifactUpdateEvent') {
    const val = params.artifact?.parts?.[0]?.data ?? {};
    return base('ART', { id: params.taskId, ctx: params.contextId }, { pay: { append: params.append ?? false, lastChunk: params.lastChunk ?? false }, val });
  }
  if (operation === 'CancelTask') {
    return base('CAN', { id: params.id });
  }
  if (operation === 'TaskState') {
    const typ = params.state === 'TASK_STATE_AUTH_REQUIRED' ? 'AUT' : 'INP';
    return base(typ, { id: params.id });
  }
  if (operation === 'Error') {
    return base('ERR', { id: params.id }, { val: { err: params.error?.name, sum: params.error?.message } });
  }
  throw new Error(`unsupported A2A operation "${operation}"`);
}

function inferOperation(a2a) {
  if (a2a.message) return 'SendMessage';
  if (a2a.status) return 'TaskStatusUpdateEvent';
  if (a2a.artifact) return 'TaskArtifactUpdateEvent';
  if (a2a.error) return 'Error';
  if (a2a.state) return 'TaskState';
  if (a2a.id) return 'CancelTask';
  throw new Error('cannot infer the A2A operation');
}

const isMain = process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  const [mode, file] = process.argv.slice(2);
  if (!['to-a2a', 'to-acp'].includes(mode) || !file) {
    console.error('usage: node scripts/map-to-a2a.mjs <to-a2a|to-acp> <file>');
    process.exit(2);
  }
  const document = JSON.parse(readFileSync(file, 'utf8'));
  const mapped = mode === 'to-a2a' ? toA2A(document) : toAcp(document);
  console.log(JSON.stringify(mapped, null, 2));
}
