param(
    [Parameter(Mandatory)][string]$Actor
)
Import-Module (Join-Path $PSScriptRoot '..' 'lib' 'ReviewPipeline.psm1') -Force

$pr = [int]$env:PR_NUMBER
if (-not ((Get-PrLabelNames -Pr $pr) -contains 'override:review')) {
    Write-GithubSummary 'Override label is not present - nothing to record.'
    exit 0
}

# Bind the approval to the label event this run was queued for. A delayed run
# for an earlier application must not approve a later one: the actor of the
# latest override:review label event has to be this run's actor. A later
# application by someone else therefore blocks the stale run.
$latest = Get-LatestOverrideEvent -Pr $pr
if ($latest -and $latest.Actor -ne $Actor) {
    Write-GithubSummary "Override by @$Actor ignored: a newer ``override:review`` event by @$($latest.Actor) superseded this run."
    Write-GithubOutput @{ authorized = 'false' }
    exit 0
}

$permission = Invoke-Gh -AllowFailure -Arguments @(
    'api', "repos/$(Get-Repo)/collaborators/$Actor/permission", '--jq', '.permission'
) | ForEach-Object { "$_".Trim() }
$lookupFailed = $LASTEXITCODE -ne 0

if ($lookupFailed -or -not $permission) {
    # A failed lookup is not a denial: leave the label and the PR untouched.
    Write-GithubSummary "Could not read @$Actor's permission - override not recorded."
    Write-GithubOutput @{ authorized = 'false' }
    exit 1
}

if (@('admin', 'maintain', 'write') -notcontains $permission) {
    # Remove the label as well: leaving it in place would let the rejected
    # actor keep trying to satisfy the override gate.
    Remove-PrLabel -Pr $pr -Name 'override:review'
    Invoke-Gh -Quiet -Arguments @(
        'pr', 'comment', "$pr", '--body',
        "``override:review`` was applied by @$Actor, who does not have maintainer permission (``$permission``). The override is ignored and the label has been removed."
    )
    Write-GithubSummary "Override by @$Actor rejected: permission ``$permission``."
    Write-GithubOutput @{ authorized = 'false' }
    exit 0
}

$marker = '<!-- ai-review-override-approved -->'
$stamp = $((Get-Date).ToUniversalTime().ToString('o'))
$cursor = if ($latest) { "$($latest.CreatedAt)|$($latest.Actor)" } else { 'unknown' }
Invoke-Gh -Quiet -Arguments @(
    'pr', 'comment', "$pr", '--body',
    "$marker`nOverride recorded: ``override:review`` applied by maintainer @$Actor at $stamp for label event ``$cursor``. Remaining AI review findings are waived for this pull request."
)
Write-OverrideAudit -Pr $pr -Actor $Actor -Detail 'override label confirmed by maintainer'
Add-PrLabel -Pr $pr -Name 'approved:ai'
Update-PipelineStatus -Pr $pr -Reviewer 'override' -Status 'overridden' -Next 'maintainer override recorded'
Write-GithubOutput @{ authorized = 'true' }
Write-GithubSummary "Override recorded for @$Actor (permission ``$permission``)."
