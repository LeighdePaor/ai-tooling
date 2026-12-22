# Review contract (Mode B)

Use repository-root paths. Resolve them from the repository root, not from the
directory of the instructions file.

Before writing or changing code — including the first commit of a pull request
and every later fix round:

1. If `.ai/ai-prompt-summary.md` exists, read it first.
2. Read `.ai/coding-standards.md` and `.ai/architecture-rules.md` when they
   exist and the change needs them.
3. If those `.ai/` files are absent, read the in-repo review docs named by the
   canonical instructions:
   - tooling source repository: `ai-tooling/docs/review/`
   - never treat `ai-tooling/core/docs/review/` as a consuming repository's
     standards; that tree is the vendored template.
4. Put a `Review lessons applied:` line in the pull request body.
5. For each new branch, ask: what fails if I revert the new branch?
