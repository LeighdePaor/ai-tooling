# Deploy rollback record template

The `deploy-env` skill writes this to
`ai-tooling/work/env-deploys/<target>/rollback-<YYYYMMDD-HHMMSS>.md` **before** deleting anything, so
the previous deploy can always be restored. `<target>` is `dev` or `qa`.

````markdown
# <target> deploy — <YYYY-MM-DD HH:MM:SS>

## Rollback target (<target> BEFORE this deploy)
- Commit: `<full-sha>`
- Short:  `<short-sha>` — <commit subject>
- Author: <author>
- Relation to main: <matches main | does NOT match main — N ahead / M behind `<main-short-sha>`>

## Deploying
- Branch: `<branch>`
- Commit: `<short-sha>` — <commit subject>

## Rollback
```bash
git push origin --delete <target>
git push origin <full-sha>:refs/heads/<target>
```
> This re-triggers the <target> pipeline; the environment reverts only after that CI+deploy cycle
> finishes. For an immediate revert, repoint the running container to the last-known-good image tag
> via `az webapp config container set`.
````
