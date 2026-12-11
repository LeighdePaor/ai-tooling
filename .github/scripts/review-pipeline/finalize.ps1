param(
    [Parameter(Mandatory)][string]$Reviewers
)
Import-Module (Join-Path $PSScriptRoot '..' 'lib' 'ReviewPipeline.psm1') -Force

$pr = [int]$env:PR_NUMBER
$info = Get-PrInfo -Pr $pr
$labels = Get-PrLabelNames -Pr $pr
$list = @($Reviewers -split ',' | Where-Object { $_ })

# A pass only counts for the commit it was given on: a later fix commit must
# not inherit an earlier reviewer's pass.
$short = Get-ShortCommit $info.headRefOid
$missing = @()
foreach ($reviewer in $list) {
    if ($labels -notcontains "fixed:$reviewer@$short") {
        $missing += $reviewer
    }
}

if ($missing.Count -gt 0) {
    Update-PipelineStatus -Pr $pr -Reviewer 'finalize' -Status 'failed' -Next "missing passes for head ${short}: $($missing -join ', ')"
    throw "Not ready for merge: $($missing -join ', ') have no pass for head commit $short. Re-run those reviewers."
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
