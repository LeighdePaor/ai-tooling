param(
    [Parameter(Mandatory)][string]$Reviewer,
    [int]$MaxAttempts = 3,
    [int]$TimeoutMinutes = 30,
    [ValidateSet('severity', 'approval')][string]$BlockingPolicy = 'severity'
)
Import-Module (Join-Path $PSScriptRoot '..' 'lib' 'ReviewPipeline.psm1') -Force

$pr = [int]$env:PR_NUMBER

function Complete-Stage {
    param([bool]$Blocking, [bool]$Exhausted, [int]$Attempt, [string]$State, [string]$Reason = '')
    Write-GithubOutput @{
        blocking  = $Blocking.ToString().ToLowerInvariant()
        exhausted = $Exhausted.ToString().ToLowerInvariant()
        attempts  = $Attempt
    }
    $summary = @(
        "### $Reviewer remediation",
        '',
        "- Attempts used: $Attempt of $MaxAttempts",
        "- Blocking: $Blocking",
        "- Exhausted: $Exhausted",
        "- Final review state: $State"
    )
    if ($Reason) { $summary += "- Stop reason: $Reason" }
    Write-GithubSummary ($summary -join "`n")
}

$info = Get-PrInfo -Pr $pr
$evaluation = Get-ReviewEvaluation -Pr $pr -Reviewer $Reviewer -HeadSha $info.headRefOid -BlockingPolicy $BlockingPolicy

# PENDING means no completed review exists for this head: never pass it on the
# severity policy alone.
if (-not $evaluation.Blocking -and $evaluation.ReviewState -ne 'PENDING') {
    Set-ReviewerLabels -Pr $pr -Reviewer $Reviewer -Passed $true -Commit $info.headRefOid
    Update-PipelineStatus -Pr $pr -Reviewer $Reviewer -Status 'passed' -Blocking 0 -Attempt 0 -Next 'advance to next stage'
    Complete-Stage -Blocking $false -Exhausted $false -Attempt 0 -State $evaluation.ReviewState
    exit 0
}

if (Test-OverrideMarker -Pr $pr) {
    Write-OverrideAudit -Pr $pr -Actor $env:GITHUB_ACTOR -Detail "override honoured at $Reviewer remediation"
    Set-ReviewerLabels -Pr $pr -Reviewer $Reviewer -Passed $true -Commit $info.headRefOid
    Update-PipelineStatus -Pr $pr -Reviewer $Reviewer -Status 'overridden' -Attempt 0 -Next 'override approved by maintainer'
    Complete-Stage -Blocking $false -Exhausted $false -Attempt 0 -State 'OVERRIDDEN'
    exit 0
}

$attempt = 0
$stopReason = ''
while ($attempt -lt $MaxAttempts -and $evaluation.Blocking) {
    $attempt++
    Update-PipelineStatus -Pr $pr -Reviewer $Reviewer -Status 'remediating' -Blocking $evaluation.BlockingCount `
        -Attempt $attempt -Next "agent fixing findings (attempt $attempt of $MaxAttempts)"

    $outcome = Invoke-Remediation -Pr $pr -Reviewer $Reviewer -Evaluation $evaluation -Attempt $attempt -MaxAttempts $MaxAttempts
    if ($outcome -ne 'pushed') {
        $stopReason = "agent outcome '$outcome'"
        break
    }

    $info = Get-PrInfo -Pr $pr
    Update-PipelineStatus -Pr $pr -Reviewer $Reviewer -Status 'remediating' -Attempt $attempt `
        -Next 'waiting for re-review of the fix commit'
    try {
        Request-Reviewer -Pr $pr -Reviewer $Reviewer | Out-Null
        $review = Wait-ReviewerReview -Pr $pr -Reviewer $Reviewer -HeadSha $info.headRefOid -TimeoutMinutes $TimeoutMinutes -StopOnOverride
        if (Test-OverrideMarker -Pr $pr) {
            Write-OverrideAudit -Pr $pr -Actor $env:GITHUB_ACTOR -Detail "override honoured during $Reviewer remediation wait"
            Set-ReviewerLabels -Pr $pr -Reviewer $Reviewer -Passed $true -Commit $info.headRefOid
            Update-PipelineStatus -Pr $pr -Reviewer $Reviewer -Status 'overridden' -Attempt $attempt -Next 'override approved by maintainer'
            Complete-Stage -Blocking $false -Exhausted $false -Attempt $attempt -State 'OVERRIDDEN'
            exit 0
        }
        $evaluation = Get-ReviewEvaluation -Pr $pr -Reviewer $Reviewer -HeadSha $info.headRefOid -BlockingPolicy $BlockingPolicy
    }
    catch {
        $stopReason = "remediation wait failed: $($_.Exception.Message)"
        Write-Warning $_
        break
    }
}

if ($evaluation.Blocking) {
    # 'exhausted' means the attempt limit was reached; a break out of the loop
    # (no changes, agent failure, wait error) is an early stop and must not
    # claim the limit was exhausted.
    $exhausted = (-not $stopReason) -and ($attempt -ge $MaxAttempts)
    $reason = if ($exhausted) { 'attempt limit exhausted' } elseif ($stopReason) { "stopped early: $stopReason" } else { 'stopped early' }
    Set-ReviewerLabels -Pr $pr -Reviewer $Reviewer -Passed $false
    Update-PipelineStatus -Pr $pr -Reviewer $Reviewer -Status 'failed' -Blocking $evaluation.BlockingCount `
        -Attempt $attempt -Next "$reason - human action required"
    Invoke-Gh -AllowFailure -Quiet -Arguments @(
        'pr', 'comment', "$pr", '--body',
        "❌ $Reviewer remediation failed after $attempt of $MaxAttempts attempts ($reason). $($evaluation.BlockingCount) blocking finding(s) remain (critical $($evaluation.Counts['critical']), high $($evaluation.Counts['high']), unclassified $($evaluation.Counts['unknown'])). A human must resolve them or apply ``override:review``."
    )
    Complete-Stage -Blocking $true -Exhausted $exhausted -Attempt $attempt -State $evaluation.ReviewState -Reason $reason
    exit 1
}

# Publish a pass only for a head that was actually reviewed: a push during
# the wait must not inherit a pass for an older commit, and a PENDING head
# (no completed review) must never pass on the severity policy alone.
$current = Get-PrInfo -Pr $pr
if ($current.headRefOid -ne $info.headRefOid) {
    Set-ReviewerLabels -Pr $pr -Reviewer $Reviewer -Passed $false
    Update-PipelineStatus -Pr $pr -Reviewer $Reviewer -Status 'failed' -Attempt $attempt -Next 'head moved during review - re-run this reviewer'
    Complete-Stage -Blocking $true -Exhausted $false -Attempt $attempt -State $evaluation.ReviewState
    exit 1
}
if ($evaluation.ReviewState -eq 'PENDING') {
    Set-ReviewerLabels -Pr $pr -Reviewer $Reviewer -Passed $false
    Update-PipelineStatus -Pr $pr -Reviewer $Reviewer -Status 'failed' -Attempt $attempt -Next 'no completed review for the current head - re-run this reviewer'
    Complete-Stage -Blocking $true -Exhausted $false -Attempt $attempt -State $evaluation.ReviewState
    exit 1
}

Set-ReviewerLabels -Pr $pr -Reviewer $Reviewer -Passed $true -Commit $info.headRefOid
Update-PipelineStatus -Pr $pr -Reviewer $Reviewer -Status 'passed' -Blocking 0 -Attempt $attempt -Next 'advance to next stage'
Complete-Stage -Blocking $false -Exhausted $false -Attempt $attempt -State $evaluation.ReviewState
