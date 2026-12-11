param(
    # 'true' or 'false' as rendered by the workflow expression.
    [string]$CommitResults = 'true'
)
Import-Module (Join-Path $PSScriptRoot '..' 'lib' 'ReviewPipeline.psm1') -Force

$pr = [int]$env:PR_NUMBER
Add-PrLabel -Pr $pr -Name 'ready-for-feedback-loop'
Update-PipelineStatus -Pr $pr -Reviewer 'feedback-loop' -Status 'running' -Next 'harvesting review lessons'

try {
    Invoke-FeedbackLoop -Pr $pr -CommitResults:($CommitResults -eq 'true')
}
finally {
    Remove-PrLabel -Pr $pr -Name 'ready-for-feedback-loop'
}
