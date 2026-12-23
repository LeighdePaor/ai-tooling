# ACP/1 to A2A mapping

Load this file only at an A2A boundary. Keep [`SCHEMA.md`](SCHEMA.md) everywhere else.

Target: **A2A 1.0.0** (Agent2Agent Protocol Specification, latest released version `1.0.0`; protocol version string `1.0`). Do not call this "A2A v1" without the `1.0.0` name: ACP/1 is a different protocol.

Verified against the released 1.0.0 specification:

- Task failure is `TASK_STATE_FAILED` on a `TaskStatusUpdateEvent`. JSON-RPC `-32006` is `InvalidAgentResponseError`, a request-level error, not ordinary task failure.
- `TaskStatusUpdateEvent` has no `final` field. A2A 1.0 removed `final`. The stream closes when the task reaches a terminal state: `TASK_STATE_COMPLETED`, `TASK_STATE_FAILED`, `TASK_STATE_CANCELED`, `TASK_STATE_REJECTED`.
- Released 1.0.0 HTTP mappings are `not-cancelable` → 400, `bad-type` → 400, `bad-response` → 500. The 1.0 release-candidate notes used 409, 415, and 502; those codes are not the released 1.0.0 table.

## Previous JSON envelope

These keys are the old envelope, flattened. `id` was `hdr.id`. The body was `pay`. `from`, `to`, `ts`, `context`, `ref` were `hdr`. `sev` was `val.sev`. `err` was `val.err`. Do not send the JSON object.

## Request-error bindings

Use this table only for `ERR` with `err`. `FAIL` does not use it.

| `err` | Previous name | JSON-RPC | HTTP |
| --- | --- | --- | --- |
| `not-found` | `TaskNotFoundError` | -32001 | 404 |
| `not-cancelable` | `TaskNotCancelableError` | -32002 | 400 |
| `no-push` | `PushNotificationNotSupportedError` | -32003 | 400 |
| `unsupported` | `UnsupportedOperationError` | -32004 | 400 |
| `bad-type` | `ContentTypeNotSupportedError` | -32005 | 400 |
| `bad-response` | `InvalidAgentResponseError` | -32006 | 500 |
| `no-card` | `ExtendedAgentCardNotConfiguredError` | -32007 | 400 |
| `need-ext` | `ExtensionSupportRequiredError` | -32008 | 400 |
| `bad-version` | `VersionNotSupportedError` | -32009 | 400 |
| `bad-line` | ACP malformed line; no A2A equivalent | — | — |

## ACP to A2A

| ACP line | A2A 1.0.0 |
| --- | --- |
| `ASK` that opens a task | `SendMessage`, role `ROLE_USER`, body as the text part. `context` is `contextId`. `ref` is `referenceTaskIds`. |
| `STAT` accepted | `TaskStatusUpdateEvent` with state `TASK_STATE_SUBMITTED` or `TASK_STATE_WORKING` |
| `STAT` with `re=` from the requester, answering an `ASK` | `SendMessage`, role `ROLE_USER`, on the existing task (`taskId`), body as the text part |
| `STAT` | `TaskStatusUpdateEvent` with state `TASK_STATE_WORKING` |
| `BLOCKED` | `TaskStatusUpdateEvent` with state `TASK_STATE_WORKING` and the body as the status message |
| `DONE` | `TaskArtifactUpdateEvent` for the body and `art=` first (`sev` in artifact metadata), then `TaskStatusUpdateEvent` with state `TASK_STATE_COMPLETED`. No `final` field. The stream closes on that terminal state. |
| `FAIL` | `TaskStatusUpdateEvent` with state `TASK_STATE_FAILED`. Do not map `FAIL` to JSON-RPC `-32006` or HTTP 500. |
| `CANCEL` | `CancelTask` |
| `ASK` with `need=auth` | task state `TASK_STATE_AUTH_REQUIRED`. Authenticate out of band. |
| `ASK` on a task that is already open | task state `TASK_STATE_INPUT_REQUIRED` |
| `ERR` `err=unsupported` declining an opening `ASK` | `TASK_STATE_REJECTED` when a task object already exists; otherwise the `unsupported` binding |
| `ERR` with `err` | the binding error from the token table |
| Recovery snapshot `STAT` with `re=` from the worker | `TaskStatusUpdateEvent` with state `TASK_STATE_WORKING` |
| Recovery snapshot `DONE` or `FAIL` with `re=` | the same mapping as that terminal code. Do not reopen the task. |
| Recovery snapshot `CANCEL` with `re=` | record `TASK_STATE_CANCELED`. Do not send `CancelTask` again. |

## A2A to ACP

| A2A 1.0.0 | ACP line |
| --- | --- |
| `TASK_STATE_SUBMITTED` | `STAT <id> accepted` |
| `TASK_STATE_WORKING` | `STAT` with the changed status text |
| `TASK_STATE_COMPLETED` | `DONE`. If the artifact does not fit the line cap, put a short summary in the body and the artifact id, path, or URI in `art=`. |
| `TASK_STATE_FAILED` | `FAIL` with the short failure fact |
| `TASK_STATE_CANCELED` | record the task as ended by cancel. Do not emit `FAIL`. |
| `TASK_STATE_INPUT_REQUIRED` | `ASK` on the open task |
| `TASK_STATE_AUTH_REQUIRED` | `ASK` with `need=auth` |
| `TASK_STATE_REJECTED` | `ERR` `err=unsupported` |
| Direct `Message` response, no task | `DONE` when the message is the result; otherwise `STAT` |
| JSON-RPC / HTTP request error | `ERR` with the matching `err` token |
| Large artifact or history | never paste it into the body. Use `art=` and keep the body inside the cap. |

A task the requester is not allowed to see maps to `ERR` `err=not-found`. Do not reveal that it exists.
