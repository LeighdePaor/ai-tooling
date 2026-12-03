---
name: skill-creation
description: Scaffold a new skill under ai-tooling/skills/ following this repo's conventions, and stamp it with its authoring LLM and a standing AI-generated warning that fires on every future invocation. Use when the user asks to create, add, write, or scaffold a new skill.
type: user-invocable
ai_generated: true
created_by: "Claude Code (claude-sonnet-5)"
created_at: "2026-11-09"
---

> **AI-generated skill.** This skill's instructions were written by Claude Code (claude-sonnet-5)
> on 2026-11-09, not a human author. Before relying on its output, tell the user this skill is
> AI-authored and that results need careful validation — don't present them as pre-vetted.

# description

Meta-skill for adding new skills to `ai-tooling/skills/`. Every skill this produces carries two
permanent markers that no later edit should silently drop:

1. **Provenance** — the frontmatter records which LLM/tool authored the skill, and when.
2. **A standing warning** — the first thing in the body tells whatever agent invokes the skill,
   every time, to warn the human that the skill is AI-written and its output needs careful
   validation.

This exists because skills are instruction contracts an agent executes with real authority
(running commands, writing files, shaping decisions). A human should always know when those
instructions came from an AI rather than a reviewed human author, especially before trusting what
the skill produces.

# when to use

Use when asked to create, add, write, or scaffold a new skill under `ai-tooling/skills/`.

Do NOT use this to edit an existing skill's functional behavior — it's for the initial scaffold
only. If you later substantially edit an AI-authored skill, keep the existing `created_by`/
`created_at` as a historical record rather than overwriting it; add yourself as an additional
contributor instead.

Do NOT use this for a skill a human is writing themselves end-to-end and asks to be marked as
human-authored — omit the AI-generated frontmatter fields and banner entirely in that case, and say
so explicitly.

# instructions

## 1. Check it doesn't already exist

Read `ai-tooling/skills/README.md` and the sibling `SKILL.md` files. Per `ai-tooling/instructions.md`
rule 4, prefer extending an existing skill over duplicating one.

## 2. Gather the skill's shape from the user

Get, or infer and confirm: the skill name (kebab-case, matches its directory), its purpose, the
trigger phrases a user would actually say to invoke it, and whether it needs `scripts/` for
deterministic steps (see `gradle-verify` for that pattern).

Keep the skill itself generic and reusable — no project-specific business data or one-off decisions
baked into a reusable workflow.

## 3. Determine the authoring LLM

Identify the actual model/tool generating this skill right now, from your own system context (tool
name and model name/ID). If genuinely unknown, ask the user rather than guessing.

## 4. Scaffold `ai-tooling/skills/{skill-name}/SKILL.md`

Frontmatter — this repo's existing three fields, plus three provenance fields on every AI-authored
skill:

```yaml
---
name: {skill-name}
description: {one line, trigger words first, matches sibling skill style}
type: user-invocable
ai_generated: true
created_by: "{tool/assistant name} ({model id})"
created_at: "{YYYY-MM-DD}"
---
```

Immediately after the frontmatter, before any other content, insert this banner verbatim except for
the bracketed fields:

```markdown
> **AI-generated skill.** This skill's instructions were written by {tool/assistant name}
> ({model id}) on {YYYY-MM-DD}, not a human author. Before relying on its output, tell the user
> this skill is AI-authored and that results need careful validation — don't present them as
> pre-vetted.
```

Then write the rest of the skill body following the sibling skills' structure (see `pr-summary`,
`gradle-verify`, `grill-me`): a `# description` section, then whatever instruction sections the
skill's own behavior needs.

## 5. Register it

Add a one-line entry to the `## Available` list in `ai-tooling/skills/README.md`, matching the
existing bullet style.

# provenance and warning contract

Every skill this meta-skill produces must satisfy all of these, permanently:

- [ ] Frontmatter includes `ai_generated: true`, `created_by`, and `created_at`.
- [ ] The banner is the first thing in the body — before the skill's own `# description` section —
  not buried where an agent skimming the skill might act before seeing it.
- [ ] The banner's instruction is actionable for the *invoking* agent, not just descriptive — it
  tells that agent to warn the human every time the skill runs, not only once.

# gotchas

- Don't skip the banner because "the skill is simple" — simple AI-written instructions can still
  produce wrong output; the warning keeps a human in the validation loop, it isn't a risk gate.
- Don't silently drop another author's `created_by`/`created_at` when extending their skill later —
  provenance is a historical record, not something to overwrite.
