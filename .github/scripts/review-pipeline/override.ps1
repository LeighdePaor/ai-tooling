param(
    [Parameter(Mandatory)][string]$Actor
)
Import-Module (Join-Path $PSScriptRoot '..' 'lib' 'ReviewPipeline.psm1') -Force

$pr = [int]$env:PR_NUMBER
$info = Get-PrInfo -Pr $pr
if (-not (@($info.labels.name) -contains 'override:review')) {
    Write-GithubSummary 'Override label is not present - nothing to record.'
    exit 0
}

$permission = Invoke-Gh -AllowFailure -Arguments @(
    'api', "repos/$(Get-Repo)/collaborators/$Actor/permission", '--jq', '.permission'
) | ForEach-Object { "$_".Trim() }

if (@('admin', 'maintain', 'write') -notcontains $permission) {
    Invoke-Gh -Quiet -Arguments @(
        'pr', 'comment', "$pr", '--body',
        "``override:review`` was applied by @$Actor, who does not have maintainer permission (``$permission``). The override is ignored."
    )
    Write-GithubSummary "Override by @$Actor rejected: permission ``$permission``."
    Write-GithubOutput @{ authorized = 'false' }
    exit 0
}

$marker = '<!-- ai-review-override-approved -->'
Invoke-Gh -Quiet -Arguments @(
    'pr', 'comment', "$pr", '--body',
    "$marker`nOverride recorded: ``override:review`` applied by maintainer @$Actor at $((Get-Date).ToString('o')). Remaining AI review findings are waived for this pull request."
)
Write-OverrideAudit -Pr $pr -Actor $Actor -Detail 'override label confirmed by maintainer'
Add-PrLabel -Pr $pr -Name 'approved:ai'
Update-PipelineStatus -Pr $pr -Reviewer 'override' -Status 'overridden' -Next 'maintainer override recorded'
Write-GithubOutput @{ authorized = 'true' }
Write-GithubSummary "Override recorded for @$Actor (permission ``$permission``)."
