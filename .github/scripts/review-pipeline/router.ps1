param(
    # Optional manual reviewer (workflow_dispatch); empty means branch routing.
    [string]$Reviewer = ''
)
Import-Module (Join-Path $PSScriptRoot '..' 'lib' 'ReviewPipeline.psm1') -Force

$pr = [int]$env:PR_NUMBER
$base = $env:BASE_REF
if (-not $base) { $base = (Get-PrInfo -Pr $pr).baseRefName }
$production = @(($env:PRODUCTION_BRANCHES -split '[,\s]+') | Where-Object { $_ })
if ($production.Count -eq 0) { $production = @('prod') }
$isProduction = $production -contains $base
$reviewers = if ($isProduction) { @('gemini', 'copilot') } else { @('greptile', 'coderabbit') }
$route = if ($isProduction) { 'production' } else { 'non-production' }

if ($Reviewer) {
    $Reviewer = $Reviewer.Trim().ToLowerInvariant()
    if (@('greptile', 'coderabbit', 'gemini', 'copilot') -notcontains $Reviewer) {
        throw "Unknown reviewer '$Reviewer'. Use greptile, coderabbit, gemini or copilot."
    }
    $route = "manual:$Reviewer"
    $reviewers = @($Reviewer)
}

$info = Get-PrInfo -Pr $pr
# A new head invalidates earlier passes and approvals: clear them so finalize
# cannot mark an unreviewed or rejected commit ready to merge. A same-head
# re-run (manual single reviewer) keeps its existing passes. A base change
# reroutes the PR without moving the head, so it invalidates readiness too.
$previous = Get-PipelineStatus -Pr $pr
$previousHead = if ($previous -and $previous.State) { $previous.State.head } else { '' }
$previousBase = if ($previous -and $previous.State) { $previous.State.base } else { '' }
$routeChanged = [bool]($previousBase -and $previousBase -ne $base)
if ($previousHead -ne $info.headRefOid -or $routeChanged) {
    $stale = @(@($info.labels) | Where-Object { $_ } | ForEach-Object { $_.name } | Where-Object {
            @('approved:ai', 'ready-for-merge', 'ready-for-feedback-loop') -contains $_ -or $_ -like 'fixed:*'
        })
    foreach ($label in $stale) { Remove-PrLabel -Pr $pr -Name $label }
}
# Label and status writes are best-effort: a fork PR's token is read-only.
# Routing and the state file below are the mandatory outputs; finalize fails
# closed on a missing pass label, so a lost label cannot pass the pipeline.
Add-PrLabel -Pr $pr -Name 'ai-review:enabled'
foreach ($reviewer in $reviewers) {
    Add-PrLabel -Pr $pr -Name "review:$reviewer"
}

$index = 0
foreach ($reviewer in $reviewers) {
    $next = if ($index -eq 0) { 'request review' } else { "wait for $($reviewers[$index - 1])" }
    Update-PipelineStatus -Pr $pr -Reviewer $reviewer -Status 'waiting' -Next $next `
        -Route $route -Base $base -Head $info.headRefOid
    $index++
}

@{
    route     = $route
    base      = $base
    head      = $info.headRefOid
    reviewers = $reviewers
} | ConvertTo-Json -Depth 5 | Out-File -FilePath (Get-PipelineStatePath) -Encoding utf8

Write-GithubOutput @{
    route           = $route
    reviewers       = ($reviewers -join ',')
    first_reviewer  = $reviewers[0]
    production      = $isProduction
    base            = $base
    head            = $info.headRefOid
    # Resolved from the API, not from the event payload, so a manual dispatch
    # pointing at a fork PR is classified correctly.
    same_repository = (-not $info.isCrossRepository).ToString().ToLowerInvariant()
}
Write-GithubSummary ("### Review route`n`n- Branch: ``$base`` -> **$route**`n- Reviewers: " + ($reviewers -join ' -> '))
