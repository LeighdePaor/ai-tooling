# [Feature Name]

> Copy to `ai-tooling/work/plans/<feature>.md` and fill in. `ai-tooling/work/plans/` is gitignored,
> except the committed backlog ledger `backlog.md`.

## Context
[1–2 paragraphs: what this adds/changes and why. Name the closest existing analogs to mirror
(plumbing + shape), so the implementer reuses patterns instead of inventing them.]

## Track
[Production | Spike]
- Production: Done = this project's matching `<stack>-verify` skill (see `ai-tooling/skills/`)
  reports `BUILD: SUCCESS` and `COVERAGE: SUCCESS` — or, if no matching skill exists yet, the
  project's native test command passes. Update any client-facing request collection/smoke script
  where the interface changes.
- Spike: skip tests, leave `// TODO(spike):` markers, keep it building/compiling.

## Scope
[What's in. Call out explicitly what's **out** so scope doesn't creep — e.g. "do not refactor X;
noted as follow-up."]

## Approach
[The design. Name the closest existing analog in this codebase and how this mirrors or diverges
from it.]

### Files
- [Entry point / API surface, e.g. controller/handler/route]: [path — what changes]
- [Business logic layer]: [path — what changes]
- [Data access layer]: [path — what changes]
- [Schema/contract definition, if any — OpenAPI/proto/GraphQL]: [path — regenerate any generated
  code that depends on it]
- [Client-facing collection/smoke script, if any]: [what to add]

### Tests
- Unit: [per layer — what's covered, what's mocked]
- Integration: [full-flow coverage — happy path, validation, auth, empty-result cases]

## Acceptance Criteria
> Concrete and testable — each maps to a test. (Keep AC numbering **in this doc only**, never in source.)
- [observable behavior / given–when–then]
- [...]

## Verification
Run this project's matching `<stack>-verify` skill (e.g. `gradle-verify`) until it reports
`BUILD: SUCCESS` and `COVERAGE: SUCCESS`. If no matching skill exists yet, run the project's native
test/build command directly.
