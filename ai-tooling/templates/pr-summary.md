# PR summary template

Output shape for the `pr-summary` skill. The skill owns the *judgement* (what's worth a bullet);
this file owns the *shape*.

## Structure

1. **Bullet list** (dashes). First bullet is a one-line `Implementation for the <feature>.`
   (or `Fix for …` / `Change to …`). Then an API path bullet (`API: POST /path/to/resource`) if it's
   an endpoint. Then the behavior / override / difference bullets. Then any cross-cutting fix bullets
   last. Include a `Review lessons applied:` line that names the harvested rules this change
   followed. For each new branch, the summary or the verification notes should answer: what fails
   if I revert the new branch?
2. **For a new or changed endpoint only** — a `Request sample:` section: a fenced block with a full,
   runnable request (curl, httpie, or whatever client the project's own docs/tests use) including any
   required headers and a complete request body — populate every field the endpoint actually accepts,
   using `null`/`[]`/sensible defaults for anything unused, so a reviewer can run it as-is.
3. **`Response Sample:`** — a fenced block with a real response (JSON or otherwise). Trail it with
   `....` **only** if it's genuinely truncated; a complete small payload gets no `....`.

## Fencing (non-negotiable — this is what keeps breaking)

Both the request and the response MUST be wrapped in their own triple-backtick fence — a ``` line
immediately BEFORE the snippet and a ``` line immediately AFTER it, each on its own line. Don't
indent the fences. Don't merge the request and the response into one block. Each snippet renders as:

- a line that is exactly ` ``` ` (optionally with a language hint, `bash` or `json`)
- the snippet body
- a closing line that is exactly ` ``` `

The request block MUST start with the literal client command (e.g. `curl --request POST \`) — never
omit the client binary itself. Verify before printing: the request block begins with the client
command, and both blocks have a matching open + close fence.

## Reference example — illustrates the shape, not a fixed field contract

The COMPLETE expected output shape: bullets, then a fenced request, then a fenced response. Copy this
structure exactly, fences included; adapt the fields/headers/client to whatever the actual project
uses. (The outer 4-backtick wrapper is only so the inner ``` fences show literally here; real output
uses plain ``` fences.)

````
- Implementation for the order-export endpoint.
- API: POST /api/v1/orders/export
- one export record per order line, grouped by warehouse
- format is always overridden to CSV for this endpoint in the backend, regardless of the Accept header
- unlike the other export endpoints this one paginates server-side (cursor, not offset)
- this change also includes a fix to the timestamp formatter to include the timezone offset — was 2024-01-01T10:00:00, now 2024-01-01T10:00:00-05:00 — which applies to all export endpoints

Request sample:

```bash
curl --request POST \
  --url http://localhost:8080/api/v1/orders/export \
  --header 'Content-Type: application/json' \
  --header 'Authorization: Bearer <token>' \
  --data '{
    "warehouseId": "WH-204",
    "startDate": "2024-01-01",
    "endDate": "2024-01-31",
    "format": null,
    "cursor": null
  }'
```

Response Sample:

```json
{
  "records": [
    { "orderId": "ORD-18234", "warehouseId": "WH-204", "exportedAt": "2024-01-01T10:00:00-05:00" }
  ],
  "nextCursor": "eyJvZmZzZXQiOjUwfQ=="
}
....
```
````

Note in the target: the request block opens with ``` and starts with the client command; the response
block opens with its own ``` and ends with `....` only when truncated, then a closing ```. Both blocks
are separately fenced — never omit the client command and never drop a fence.
