# ACP skill on A2A: model-agnostic agent-to-agent communication

> Plan only. No files under `ai-tooling/` are created until the user replies GO.

## Context

Agent-to-agent (A2A) communication currently has no reusable contract in this repository: every
multi-agent workflow (review pipeline spans, coordinator/worker agents) invents its own message
shape. This adds one: **ACP** - a compact, model-agnostic envelope layered on the A2A protocol
(v1.0.0, `https://a2a-protocol.org/latest/specification/`) so agents built on different frameworks
can exchange tasks with minimal tokens while remaining interoperable with standard A2A peers.

Inputs:

- User-provided ACP v1 reference: `work/plans/A2A/` (`README.md`, `examples.json`,
  `schemas/acp-message.schema.json`, `schemas/agent.schema.json`, `skill/SKILL.md`,
  `skill/system-prompt.md`).
- A2A v1.0.0 specification: data model (`Task`, `Message`, `Part`, `Artifact`, `AgentCard`,
  `TaskStatusUpdateEvent`, `TaskArtifactUpdateEvent`), operations (`SendMessage`,
  `SendStreamingMessage`, `GetTask`, `ListTasks`, `CancelTask`, `SubscribeToTask`, push
  notification configs, `GetExtendedAgentCard`), bindings (JSON-RPC, gRPC, HTTP+JSON), error types
  and the security model.

ACP maps onto A2A rather than replacing it (see Mapping below): ACP `hdr` fields correspond to
A2A `Message`/`Task` fields, ACP `pay` is an A2A `Part` (`data`), ACP `val` is an A2A `Artifact`,
and the ACP `agent` descriptor is a subset of the A2A `AgentCard`.

## Track

Production. Done means: skill documents validate (`validate-ai-tooling.ps1`), JSON schemas are
valid Draft 2020-12, the compactor/validator scripts pass their `node --test` suite, and every
example validates against the schemas.

## Scope

**In:**

- `ai-tooling/skills/acp/` - the ACP skill (protocol guidance, envelope, mapping, efficiency rules).
- Machine-readable schemas and two small deterministic scripts (compact, validate).
- Examples that map ACP to A2A messages/tasks.
- Documentation index entries and a `README-SKILLS.md` entry.

**Out:**

- A full A2A server or client implementation, SDK vendoring, transports (HTTP/SSE/gRPC) - the skill
  describes the protocol and produces/validates messages; it does not run a network service.
- Changes to `.github/` review automation.
- Rewriting the existing pipeline to use ACP.

## Approach

The skill is a **runtime instruction contract** (per `ai-tooling/skill-style-guide.md`): compact
envelope rules, a strict mapping to A2A, and deterministic scripts for the mechanical parts. The
envelope shape follows the user's ACP reference; the semantics follow A2A so a standard A2A peer can
consume what ACP produces.

### Envelope (ACP/1)

Short keys are deliberate - they are the token-efficiency mechanism:

```json
{
  "acp": "1.0",
  "hdr": {
    "id": "tsk-1", "frm": "orch", "to": "review", "typ": "TSK",
    "ts": "2026-12-11T12:00:00Z", "ctx": "ctx-1", "ref": ["msg-7"], "ver": "1.0"
  },
  "pay": { "objective": "review_pr", "in": [], "mode": "text|data" },
  "ctx": { "hist": 5 },
  "val": { "sev": "M", "st": "done", "sum": "...", "art": [] }
}
```

- `hdr.typ`: `TSK` (task request), `STS` (status), `ART` (artifact), `UPD` (update), `CAN`
  (cancel), `ERR` (error), `INP` (input required), `AUT` (auth required).
- `val.sev`: A2A has no severity field - ACP defines `C,H,M,L,I` and records it in
  `Artifact.metadata.acp.sev`.
- Unknown keys are ignored (A2A forward-compatibility rule) and ACP keys that duplicate an A2A
  field MUST agree with it.

### Mapping ACP -> A2A (normative table in the skill)

| ACP | A2A |
| --- | --- |
| `hdr.id` (task) | `Task.id` / `Message.taskId` |
| `hdr.ctx` | `contextId` |
| `hdr.frm` / `hdr.to` | AgentCard identity / `tenant` routing or webhook target |
| `hdr.typ` = `TSK` | `SendMessage` with `Message(role=ROLE_USER, parts=[data pay])` |
| `hdr.typ` = `STS`/`UPD` | `TaskStatusUpdateEvent.status` |
| `hdr.typ` = `ART` | `TaskArtifactUpdateEvent.artifact` |
| `hdr.typ` = `CAN` | `CancelTask` |
| `hdr.typ` = `INP`/`AUT` | `TASK_STATE_INPUT_REQUIRED` / `TASK_STATE_AUTH_REQUIRED` |
| `hdr.typ` = `ERR` | A2A error type in `val.err` plus the binding's status |
| `pay` | `Part.data` (structured) or `Part.text` |
| `val` | `Artifact(parts=[data val])` |
| `hdr.ref` | `Message.referenceTaskIds` |
| `agent` descriptor | subset of `AgentCard` (`id`->`name`, `role`->`skills`, `skills`->`AgentSkill.id`) |

### Efficiency rules ("hyper efficient")

1. Send deltas: `UPD`/`ART` carry only changed fields, never the full task.
2. Reference, don't repeat: `hdr.ref` and context ids replace quoted history.
3. Prefer `pay.data` over prose; text is for humans and for `INP`.
4. One message per state change; batch artifact parts with `append`/`lastChunk` semantics.
5. Omit defaults; the receiver fills them from the AgentCard.
6. Cap history with `ctx.hist` rather than sending full history.

### Files

- `ai-tooling/skills/acp/SKILL.md` - name/description frontmatter, AI provenance fields and banner
  (AI-authored, per the style guide), envelope, mapping table, efficiency rules, lifecycle
  (receive -> validate -> dispatch -> execute -> respond -> archive from the user's reference),
  error handling, and "do NOT use for" notes.
- `ai-tooling/skills/acp/schemas/acp-message.schema.json` - Draft 2020-12, `acp: const 1.0`,
  required `hdr.id/frm/to/typ/ts`, `pay` object, optional `ctx`/`val`; `additionalProperties: false`
  for ACP keys with documented extension via `hdr.ext`/`val.ext`.
- `ai-tooling/skills/acp/schemas/acp-agent.schema.json` - `id`, `role`, optional `skills`,
  `capabilities`, `interfaces` (url + binding + version, mirroring `AgentInterface`).
- `ai-tooling/skills/acp/schemas/acp-to-a2a.schema.json` - the mapping record an adapter emits
  (operation, params, metadata) so a test can assert the mapping.
- `ai-tooling/skills/acp/scripts/validate.mjs` - validates a message/agent file against the
  schemas without third-party dependencies (a small Draft 2020-12 subset checker), with clear
  errors.
- `ai-tooling/skills/acp/scripts/map-to-a2a.mjs` - converts an ACP message to the A2A JSON shape
  (HTTP+JSON binding fields) and back, covering every `typ` in the table.
- `ai-tooling/skills/acp/scripts/test/acp.test.mjs` - `node --test` coverage for both scripts.
- `ai-tooling/skills/acp/examples/request.json`, `update.json`, `artifact.json`, `error.json`,
  `agent-card-subset.json` - valid examples, each also shown mapped to A2A.
- `ai-tooling/skills/README.md` - one-line entry.
- `ai-tooling/instructions.md` - nothing unless the validator requires the new docs indexed (it
  checks `docs/`, not skills).
- `README-SKILLS.md` - entry under "Platform and infrastructure".

### Tests

- Unit (`node --test`): schema validation accepts every example and rejects missing `hdr.id`,
  wrong `acp` version, unknown `typ`, non-ISO `ts`; the mapper round-trips every `typ`, preserves
  `ctx`/`ref`, and emits `data` parts only where specified.
- Integration: validate all files under `examples/` in one pass.
- Repository: `pwsh ai-tooling/scripts/validate-ai-tooling.ps1`.

## Acceptance Criteria

- AC1: `acp-message.schema.json` and `acp-agent.schema.json` are valid Draft 2020-12 and enforce the
  required ACP fields.
- AC2: Every file in `examples/` validates, and a deliberately broken example fails with a message
  naming the field.
- AC3: `map-to-a2a.mjs` maps each `hdr.typ` to the A2A operation in the table, and the inverse
  mapping recovers the ACP fields.
- AC4: The skill documents the A2A version it targets (1.0.0), links the canonical spec, and states
  that A2A is the interoperability layer while ACP is the compact exchange format.
- AC5: `node --test ai-tooling/skills/acp/scripts/test` passes and
  `validate-ai-tooling.ps1` passes with the new skill indexed.

## Verification

- `node --test ai-tooling/skills/acp/scripts/test`
- `node ai-tooling/skills/acp/scripts/validate.mjs ai-tooling/skills/acp/examples/*.json`
- `pwsh ai-tooling/scripts/validate-ai-tooling.ps1`

## Risks and rollback

- **Schema drift from A2A**: pin the spec version in the skill and keep the mapping table the
  single source; a spec bump is one documented edit.
- **Scope creep into a server implementation**: the plan deliberately stops at message
  generation/validation.
- Rollback: the change adds new files only; reverting the commit removes it cleanly.

## Open decisions (defaults chosen, all reversible)

1. Skill name `acp` (matches the user's reference) - alternative `acp-a2a`.
2. Scripts in Node `.mjs` (the repository's skill-tooling convention) rather than PowerShell.
3. Validation uses a dependency-free subset checker rather than adding a JSON-schema package.

Reply **GO** to implement, or name any changes first.
