param(
    [Parameter(Mandatory)][string]$Reviewer,
    [int]$TimeoutMinutes = 30,
    [ValidateSet('severity', 'approval')][string]$BlockingPolicy = 'severity'
)
Import-Module (Join-Path $PSScriptRoot '..' 'lib' 'ReviewPipeline.psm1') -Force

$pr = [int]$env:PR_NUMBER
$info = Get-PrInfo -Pr $pr
$head = $info.headRefOid

if (Test-OverrideMarker -Pr $pr) {
    Set-ReviewerLabels -Pr $pr -Reviewer $Reviewer -Passed $true -Commit $head
    Update-PipelineStatus -Pr $pr -Reviewer $Reviewer -Status 'overridden' -Next 'override approved by maintainer'
    Write-GithubOutput @{ blocking = 'false'; overridden = 'true'; review_state = 'OVERRIDDEN'; blocking_count = 0 }
    Write-GithubSummary "### $Reviewer review`n`nOverride approved by a maintainer - stage marked as passed."
    exit 0
}

# Capture existing reviews first: on an unchanged head the waiter must not
# accept a review that predates this request.
$knownReviewIds = @(Get-Reviews -Pr $pr | ForEach-Object { [string]$_.id })
$requestResult = Request-Reviewer -Pr $pr -Reviewer $Reviewer
Write-Host $requestResult
Update-PipelineStatus -Pr $pr -Reviewer $Reviewer -Status 'waiting' -Next 'review in progress'

$review = Wait-ReviewerReview -Pr $pr -Reviewer $Reviewer -HeadSha $head -TimeoutMinutes $TimeoutMinutes -KnownReviewIds $knownReviewIds -StopOnOverride
if (-not $review) {
    Set-ReviewerLabels -Pr $pr -Reviewer $Reviewer -Passed $true -Commit $head
    Update-PipelineStatus -Pr $pr -Reviewer $Reviewer -Status 'overridden' -Next 'override approved by maintainer'
    Write-GithubOutput @{ blocking = 'false'; overridden = 'true'; review_state = 'OVERRIDDEN'; blocking_count = 0 }
    exit 0
}

$evaluation = Get-ReviewEvaluation -Pr $pr -Reviewer $Reviewer -HeadSha $head -BlockingPolicy $BlockingPolicy
Set-ReviewerLabels -Pr $pr -Reviewer $Reviewer -Passed (-not $evaluation.Blocking) -Commit $head

$next = if ($evaluation.Blocking) {
    "remediate $($evaluation.BlockingCount) blocking finding(s)"
}
else {
    'advance to next stage'
}
$status = if ($evaluation.Blocking) { 'failed' } else { 'passed' }
Update-PipelineStatus -Pr $pr -Reviewer $Reviewer -Status $status -Blocking $evaluation.BlockingCount `
    -Next $next

if ($info.isCrossRepository -and $evaluation.Blocking) {
    # The remediate job is skipped for forks because it holds agent secrets.
    # Record the hand-off here, where no privileged step runs.
    Add-PrLabel -Pr $pr -Name 'needs:human-remediation'
}

$counts = $evaluation.Counts
Write-GithubOutput @{
    blocking        = $evaluation.Blocking.ToString().ToLowerInvariant()
    blocking_count  = $evaluation.BlockingCount
    critical        = $counts['critical']
    high            = $counts['high']
    medium          = $counts['medium']
    low             = $counts['low']
    unknown         = $counts['unknown']
    review_state    = $evaluation.ReviewState
    review_url      = $evaluation.ReviewUrl
    approved        = $evaluation.Approved.ToString().ToLowerInvariant()
    same_repository = (-not $info.isCrossRepository).ToString().ToLowerInvariant()
}

if ($info.isCrossRepository -and $evaluation.Blocking) {
    # Remediation is skipped for forks, so keep the stage failed after the
    # handoff instead of letting the pipeline continue to lesson harvesting.
    Write-GithubSummary "### $Reviewer review`n`nBlocking findings on a fork PR - remediation skipped. A maintainer must apply fixes (``needs:human-remediation``)."
    exit 1
}

$summary = @(
    "### $Reviewer review",
    '',
    "- State: ``$($evaluation.ReviewState)``",
    "- Blocking findings: **$($evaluation.BlockingCount)** (critical $($counts['critical']) · high $($counts['high']) · medium $($counts['medium']) · low $($counts['low']) · unknown $($counts['unknown']))",
    "- Blocking policy: ``$BlockingPolicy``",
    ''
)
if ($evaluation.Findings.Count -gt 0) {
    $summary += '| Severity | File | Finding |'
    $summary += '| --- | --- | --- |'
    foreach ($finding in $evaluation.Findings) {
        $firstLine = ($finding.Body -split "`n")[0]
        $firstLine = $firstLine.Substring(0, [Math]::Min(120, $firstLine.Length)) -replace '\|', '\|'
        $summary += "| $($finding.Severity) | $($finding.Path):$($finding.Line) | $firstLine |"
    }
}
Write-GithubSummary ($summary -join "`n")
