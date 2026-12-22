---
name: shared-async-primitives
description: "Language-agnostic guidance for turning repeat async error-boundary and stale-state review rules into shared client or service primitives instead of prose-only compliance at each call site."
---

# Shared async primitives

Repeat review findings about deadlines, auth-versus-outage classification, and stale async
writes are cheaper to enforce in one helper than to restate at every call site. Keep the
helper in the consuming repository's own stack. This document names the invariants only; it
does not prescribe a framework, URL, or product module.

## When to introduce a helper

Introduce or extend a shared primitive when the same async rule has already been written by
hand at more than one call site, or when a harvested lesson says the rule keeps recurring.
Do not invent a helper for a single isolated request.

## Deadline and timeout

- Every outbound call has an explicit deadline. A missing timeout is a defect, not a default.
- The same error boundary covers the network call, status handling, and response parsing.
- A timeout or abort is classified as unavailable, never as an authentication failure.

## Denied versus unavailable

Keep these two outcomes separate in the helper's return type or error class:

| Class | Typical signals | Caller obligation |
| --- | --- | --- |
| Denied | HTTP 401 or 403, or an explicit unauthorized payload | The session may be cleared. Surface a recovery action. |
| Unavailable | Timeout, abort, DNS/connect failure, HTTP 0, HTTP 5xx, parse failure after a transport error | Keep the session. Retry or show an outage. Do not treat this as "login required". |

A late unauthorized response stays denied. A dependency outage never becomes denied because
the client timed out while waiting.

## Stale-state and generation guards

- Give each in-flight request or session a monotonic generation (counter, revision, or
  request id).
- After every `await`, write results only when the generation is still current.
- Concurrent requests keep independent error slots. A later success on one request must not
  clear another request's failure.
- Monotonic values such as expiry or revision only move forward.

## Tests for the helper

For each branch — success, denied, unavailable, timeout, stale overwrite — add a test that
fails if that branch is removed. Ask: **what fails if I revert the new branch?**

Stub only the external boundary. Do not re-implement the helper inside the test.

## What this repository does not ship

This tooling stays project-agnostic. Consuming repositories add the helper in their own
language and wire their call sites to it. Do not copy another product's fetch wrapper,
route names, or environment variables into this repository.
