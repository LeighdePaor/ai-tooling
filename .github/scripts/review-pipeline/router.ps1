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
    $route = "manual:$Reviewer"
    $reviewers = @($Reviewer)
}

$info = Get-PrInfo -Pr $pr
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
    route          = $route
    reviewers      = ($reviewers -join ',')
    first_reviewer = $reviewers[0]
    production     = $isProduction
    base           = $base
    head           = $info.headRefOid
}
Write-GithubSummary ("### Review route`n`n- Branch: ``$base`` -> **$route**`n- Reviewers: " + ($reviewers -join ' -> '))
