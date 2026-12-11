---
name: coding-standards
description: "Promoted coding standards distilled from recurring review findings: rules that cleared the three-occurrence threshold and should be applied before writing or reviewing code."
---

# Coding standards

Rules promoted from [`review-lessons.md`](review-lessons.md) once the same underlying finding
recurred three or more times across independent changes. Every rule keeps its source record
there.

## Apply scope and time filters uniformly

When a command accepts a scope — repository, pull request set, or date window — pass it to
every query of that scope, and filter any result set that cannot carry the scope into
membership of the selected set. Exclude local evidence that does not belong to the selected
repository.

- Mixed windows or repositories mislabel one project's work as another's, which is worse than
  an empty report because it looks plausible.
- Example: `collectGitHub({ since })` must filter pull requests, issues, releases, runs and
  discussions, not just local `git log`.
