# Evidence collection

Read-only. Never run a mutating `git` or `gh` command. Never read, print, or store a token. Redact free text before it is written down. Author emails may be used in memory to match a vendor domain, then discarded. They are never written into the bundle or a report.

Save the bundle as YAML at `.ai-tooling/evidence/ai-roi-audit/evidence.yaml`. Record `collection.mode` as `online` when GitHub data was read, `git-only` when only local git was read, or `offline` when neither was available.

## Scope

Confirm the repository (`owner/name`), the `since` instant, and the caps: 200 pull requests, 2000 commits, unless the user sets another positive integer. Pass that same repository and `since` to every query. Drop a result that cannot be filtered by membership in the selected set.

Local git, workspace counts, and CODEOWNERS count only when the checkout is that repository, or when the user asked for git-only. Compare `owner` and `name` case-insensitively with the `origin` remote. If an explicit remote does not match, exclude local commits and local metadata and record a warning. Do not mix one checkout into a report about another repository.

A source that fails is skipped. Record `ok: false` and a warning. Missing data lowers confidence later. Do not guess the missing rows.

## Commands

Run only these reads.

Git, from the checkout:

- `git rev-parse --show-toplevel`
- `git log --max-count=<cap> --date=iso-strict --pretty=format:<record> --name-only`, plus `--since=<iso>` when `since` is set. Keep subject and body.
- `git rev-list --count HEAD`
- `git log --max-parents=0 --format=%aI` for the earliest root-commit date
- `git tag --sort=-creatordate`
- `git branch -a --no-color`
- `git remote get-url origin`

GitHub, for `owner/name`:

- `gh api repos/owner/name`
- `gh api repos/owner/name/languages`
- `gh pr list --repo owner/name --state all --limit <cap> --json` with number, title, state, isDraft, author, createdAt, updatedAt, closedAt, mergedAt, mergedBy, mergeCommit, baseRefName, headRefName, body, labels, additions, deletions, changedFiles, reviewDecision, files, reviews, comments, commits. If that field set fails, retry without files, reviews, comments, and commits, and warn that file and review data is missing.
- `gh issue list --repo owner/name --state all --limit <at least 100> --json number,title,state,author,createdAt,closedAt,labels,body,comments`
- `gh api repos/owner/name/releases?per_page=100`
- `gh run list --repo owner/name --limit 200 --json databaseId,name,workflowName,event,status,conclusion,createdAt,updatedAt,headBranch,headSha` unless the user skips Actions
- `gh api repos/owner/name/contributors?per_page=100`
- Discussions and inline review threads via `gh api graphql`, paged, unless the user skips them. Page threads enough to cover the selected pull requests (at least 20 pages, or one page per 25 selected pull requests plus 2). Warn when a page reports another page of files, threads, or replies, and when the covered pull-request count is below the selected count.

`gh pr list` returns at most the first 100 nested files, reviews, commits, or comments. When a list length is 100, warn that the list is truncated and that file-based estimates may be incomplete.

## Window

Apply `since` after normalising each record:

- A merged pull request is in the window when `createdAt` or `mergedAt` is at or after `since`. A later label edit does not pull it in. An unmerged pull request is in the window when `createdAt` or `updatedAt` is.
- Issues: `closedAt`, otherwise `createdAt`.
- Releases: `publishedAt`, otherwise `createdAt`.
- Workflow runs and discussions: `createdAt`.

## Normalise

- Compare a file change type case-insensitively and store the lowercase form. `deleted`, `DELETED`, and `removed` all stay `removed`. `ADDED` and `RENAMED` stay `added` and `renamed`. An empty status is `modified`. Any other non-empty type is kept in lowercase (`modified`, `copied`, and so on).
- `gh pr list` often omits per-file status. After the review-thread query, copy each file's change type from that query onto the pull-request file list, then run the mapping above again so a raw `DELETED` becomes `removed` before any test or documentation classification. A deletion must not be credited as a modification.
- Redact before save: `gh*` and `github_pat_*` tokens, `Bearer` secrets, email addresses, and AWS access-key ids (`AKIA` / `ASIA` plus 16 characters) become `[redacted-token]`, `[redacted-email]`, or `[redacted-key]`.
- Classify a commit from its full message and store the resulting agents on the commit before the saved message is cut. Then save a redacted message of at most 2000 characters. If a `co-authored-by` trailer would be cut off, keep that trailer and shorten the prefix instead. A later pass must reuse the stored agents and must not reclassify the truncated copy over them.
- Other limits, after redaction: pull-request bodies 8000 characters, review summaries and pull-request conversation comments and issue bodies 4000, inline review comments 2000, commit subjects 300, warnings 400.
- Account type: an explicit `Bot` or `User` wins. Otherwise a login ending in `[bot]`, or containing `bot`, `automation`, `automated`, or `ci` as a dash/underscore/dot token, is a bot.
- Do not write emails. A display name that is an email is redacted.
- CODEOWNERS: read the first of `.github/CODEOWNERS`, `CODEOWNERS`, `docs/CODEOWNERS`. Keep `@user` and `@org/team` handles. Drop emails. Teams (the handle contains `/`) are team counts, not people.

## Review comments

Build review comments from thread comments first, then from any other inline list. Deduplicate on pull-request number, author login, path, line, timestamp, and body. The line is part of the identity: the same text on two lines is two comments. Keep the first copy, which is the thread copy, so thread index and reply order survive.

Store `isResolved` from the review thread on the thread and on each of its comments. Keep three states: `true`, `false`, and absent. Do not turn a missing field into `false`. GraphQL returns a boolean when the field was requested; if that query did not run, leave the field absent.

Only the first comment in a thread (`commentIndex` 0) is a finding. Later comments are replies.

## Commits

Merge a local commit and a GitHub commit with the same SHA field by field. Keep a non-empty value from either side. Prefer the file list and message that are non-empty. Prefer the author object that has a login, and fill blank login, name, and type from the other side. Keep `pullRequestNumber` from whichever side has it.

A squash or merge commit links to its pull request by merge SHA, or by `(#N)`, `Merge pull request #N`, or `PR #N` in the message, only when that pull request was actually collected.

## Workspace inventory

Optional. Walk the tree up to 20,000 files. Skip symlinks and these directories: `.git`, `node_modules`, `dist`, `build`, `.venv`, `venv`, `vendor`, `target`, `coverage`, `.next`, `out`, `.gradle`, `.terraform`, `__pycache__`, `.idea`, `.vscode`, `bin`, `obj`, `Pods`, `.mypy_cache`, `.pytest_cache`.

Count package manifests (`package.json`), project roots (Gradle, Maven, Go, Cargo, Python, Composer, Ruby, Elixir, Dart, CMake, `.csproj`, `.sln`, `.fsproj`, `.vbproj`), service descriptors (`Dockerfile`, `docker-compose*.yml`, `serverless.yml`, `Procfile`, `app.yaml`, `fly.toml`), documentation bytes (`.md`, `.mdx`, `.rst`, `.adoc`), and test-file counts using the test patterns in `classify.yaml`. Do not read file contents. These counts are inventory. They never enter a value formula.

## Digest

After the bundle is complete, except for the digest field itself, hash it. Canonical form: JSON, object keys sorted recursively, UTF-8, no insignificant whitespace. SHA-256 hex of that text is `evidenceSha256`. On a later audit, recompute the digest. If the stored digest still matches, reuse it. If the evidence was edited, replace it.
