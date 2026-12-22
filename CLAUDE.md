# Claude Code Instructions

@ai-tooling/instructions.md

The line above is an import, not a suggestion: Claude Code expands `@` paths at
load time, so the canonical instructions are always in context. A path written
inside backticks is deliberately *not* imported.

Do not duplicate canonical instructions here. Claude-specific integration only.

Before writing or changing code, including the first commit of a pull request
and every later fix round: if `.ai/ai-prompt-summary.md` exists, read it, then
read `.ai/coding-standards.md` and `.ai/architecture-rules.md` as needed.
Include a `Review lessons applied:` line in the pull request body.
