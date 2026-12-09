param(
    [Parameter(Mandatory)][string]$Reviewers
)
Import-Module (Join-Path $PSScriptRoot '..' 'lib' 'ReviewPipeline.psm1') -Force

$pr = [int]$env:PR_NUMBER
$info = Get-PrInfo -Pr $pr
$labels = @($info.labels.name)
$list = @($Reviewers -split ',' | Where-Object { $_ })

$missing = @()
foreach ($reviewer in $list) {
    if ($labels -notcontains "fixed:$reviewer") {
        $missing += $reviewer
    }
}

if ($missing.Count -gt 0) {
    Update-PipelineStatus -Pr $pr -Reviewer 'finalize' -Status 'failed' -Next "missing fixed labels: $($missing -join ', ')"
    throw "Not ready for merge: missing fixed:$($missing -join ', fixed:') labels."
}

Add-PrLabel -Pr $pr -Name 'approved:ai'
Add-PrLabel -Pr $pr -Name 'ready-for-merge'
Remove-PrLabel -Pr $pr -Name 'ready-for-feedback-loop'
Update-PipelineStatus -Pr $pr -Reviewer 'finalize' -Status 'passed' -Next 'ready for human review and merge'

Write-GithubSummary (@(
        '### Ready for merge',
        '',
        "- Reviewers passed: $($list -join ', ')",
        '- Labels: `approved:ai`, `ready-for-merge`',
        '- Next: human review and merge.'
    ) -join "`n")
