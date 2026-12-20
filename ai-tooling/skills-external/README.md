# External skills (curated)

Third-party skills vendored from an allowlisted upstream, isolated from first-party
skills in [`../skills/`](../skills/README.md). Nothing in this directory is loaded
unless it is declared in [`../external-skills.json`](../external-skills.json) and
indexed from [`../instructions.md`](../instructions.md).

The current pin is `sickn33/agentic-awesome-skills` release `v22.9.0` at commit `7ac54cd31352d4f75067adf8b01758478c8f93ec`. The allowlist is empty until a skill has been reviewed, license-gated, and synced.

Credit: this catalog is created and maintained by
[@sickn33](https://github.com/sickn33) at
[`sickn33/agentic-awesome-skills`](https://github.com/sickn33/agentic-awesome-skills).
Upstream tooling is MIT-licensed; original catalog prose is CC BY 4.0.
Individual vendored skills keep their own authors, source repositories, and
licenses. Full attribution lives in
[`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).

## Available

_No curated external skills yet._

## How to add, pin, verify, and upgrade

1. Review the upstream `SKILL.md` (and any sibling files) at the pinned commit.
   Reject `risk: offensive`, CC-BY-SA / unspecified licenses, and unreviewed
   executable scripts.
2. Add an allowlist entry under the matching source in
   [`../external-skills.json`](../external-skills.json) with `id`, `license`,
   `risk`, `allowScripts`, `reviewedBy`, and `reviewedAt`. Use `localName` when
   the upstream folder is not lowercase kebab-case.
3. Sync:

   ```powershell
   pwsh ./ai-tooling/scripts/sync-external-skills.ps1
   ```

4. Verify digests and gates without fetching:

   ```powershell
   pwsh ./ai-tooling/scripts/sync-external-skills.ps1 -Verify
   pwsh ./ai-tooling/scripts/validate-ai-tooling.ps1
   ```

5. Check for a newer upstream tag without changing local files:

   ```powershell
   pwsh ./ai-tooling/scripts/sync-external-skills.ps1 -CheckUpdates
   ```

6. Upgrade the pin only after reviewing the allowlisted skill diffs:

   ```powershell
   pwsh ./ai-tooling/scripts/sync-external-skills.ps1 -UpdatePin vX.Y.Z
   ```

The sync script never commits. Review `git diff ai-tooling/skills-external/`
before committing. If an upstream skill is renamed or removed, the script fails
and leaves the currently committed copy untouched.
