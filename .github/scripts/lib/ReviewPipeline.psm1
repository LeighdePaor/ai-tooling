# Shared helpers for the AI review pipeline workflows.
# Every function here wraps GitHub state so the stage scripts stay small and
# deterministic: same inputs, same API calls, same verdict.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-Repo { return $env:GITHUB_REPOSITORY }

function Invoke-Gh {
    param(
        [Parameter(Mandatory)][string[]]$Arguments,
        [switch]$AllowFailure,
        [switch]$Quiet
    )
    # Keep stderr (diagnostics, hints) out of the returned data: callers parse
    # stdout as JSON.
    $errorFile = [System.IO.Path]::GetTempFileName()
    try {
        $output = & gh @Arguments 2>$errorFile
        $code = $LASTEXITCODE
        $diagnostics = (Get-Content -LiteralPath $errorFile -Raw -ErrorAction SilentlyContinue)
    }
    finally {
        Remove-Item -LiteralPath $errorFile -Force -ErrorAction SilentlyContinue
    }
    if ($code -ne 0 -and -not $AllowFailure) {
        throw "gh $($Arguments -join ' ') failed with exit code $code`: $diagnostics"
    }
    if (-not $Quiet) { return @($output) }
}

function Write-GithubOutput {
    param([hashtable]$Values)
    if (-not $env:GITHUB_OUTPUT) { return }
    foreach ($key in $Values.Keys) {
        "$key=$([string]$Values[$key])" | Out-File -LiteralPath $env:GITHUB_OUTPUT -Append -Encoding utf8
    }
}

function Write-GithubSummary {
    param([string]$Markdown)
    if (-not $env:GITHUB_STEP_SUMMARY) { Write-Host $Markdown; return }
    $Markdown | Out-File -LiteralPath $env:GITHUB_STEP_SUMMARY -Append -Encoding utf8
}

function Get-PrInfo {
    param([int]$Pr)
    $json = Invoke-Gh -Arguments @(
        'pr', 'view', "$Pr", '--json',
        'number,title,url,baseRefName,headRefName,headRefOid,headRepositoryOwner,isCrossRepository,isDraft,author,labels,state'
    )
    return (($json -join "`n") | ConvertFrom-Json)
}

# ---------------------------------------------------------------------------
# Labels
# ---------------------------------------------------------------------------

function Confirm-Label {
    param([string]$Name, [string]$Color = 'ededed', [string]$Description = '')
    # Mandatory string[] parameters reject empty elements, so omit an empty
    # description instead of passing ''.
    $arguments = @('label', 'create', $Name, '--force', '--color', $Color)
    if ($Description) { $arguments += @('--description', $Description) }
    Invoke-Gh -AllowFailure -Quiet -Arguments $arguments
}

function Add-PrLabel {
    param([int]$Pr, [string]$Name)
    Confirm-Label -Name $Name
    Invoke-Gh -AllowFailure -Quiet -Arguments @('pr', 'edit', "$Pr", '--add-label', $Name)
}

function Remove-PrLabel {
    param([int]$Pr, [string]$Name)
    Invoke-Gh -AllowFailure -Quiet -Arguments @('pr', 'edit', "$Pr", '--remove-label', $Name)
}

function Set-ReviewerLabels {
    param([int]$Pr, [string]$Reviewer, [bool]$Passed)
    if ($Passed) {
        Add-PrLabel -Pr $Pr -Name "fixed:$Reviewer"
        Remove-PrLabel -Pr $Pr -Name "review:$Reviewer"
    }
    else {
        Add-PrLabel -Pr $Pr -Name "review:$Reviewer"
        Remove-PrLabel -Pr $Pr -Name "fixed:$Reviewer"
    }
}

# ---------------------------------------------------------------------------
# Reviewers
# ---------------------------------------------------------------------------

$script:ReviewerPatterns = @{
    greptile   = 'greptile'
    coderabbit = 'coderabbit'
    gemini     = 'gemini'
    copilot    = 'copilot'
}

function Get-ReviewerPattern {
    param([string]$Reviewer)
    $key = $Reviewer.ToLowerInvariant()
    if (-not $script:ReviewerPatterns.ContainsKey($key)) { throw "Unknown reviewer '$Reviewer'" }
    return $script:ReviewerPatterns[$key]
}

function Request-Reviewer {
    param([int]$Pr, [string]$Reviewer)
    if ($Reviewer -eq 'copilot') {
        $login = if ($env:COPILOT_REVIEWER_LOGIN) { $env:COPILOT_REVIEWER_LOGIN } else { 'copilot-pull-request-reviewer[bot]' }
        $payload = @{ reviewers = @($login) } | ConvertTo-Json -Compress
        $result = $payload | & gh api "repos/$(Get-Repo)/pulls/$Pr/requested_reviewers" -X POST --input - 2>&1
        if ($LASTEXITCODE -eq 0) { return "requested Copilot review from $login" }
        Write-Warning "Copilot reviewer request failed ($($result -join ' ')); falling back to a comment"
    }
    $commands = @{
        greptile   = '@greptileai review'
        coderabbit = '@coderabbitai review'
        gemini     = '/gemini review'
        copilot    = '@github-copilot review'
    }
    $command = $commands[$Reviewer]
    if (-not $command) { throw "No review command configured for '$Reviewer'" }
    Invoke-Gh -Quiet -Arguments @(
        'pr', 'comment', "$Pr", '--body', "$command`n`n<!-- ai-review-request:$Reviewer -->"
    )
    return "posted review command ``$command``"
}

# ---------------------------------------------------------------------------
# Pull request data
# ---------------------------------------------------------------------------

function Get-Reviews {
    param([int]$Pr)
    $lines = Invoke-Gh -Arguments @(
        'api', "repos/$(Get-Repo)/pulls/$Pr/reviews?per_page=100", '--paginate', '--jq', '.[] | @json'
    )
    return @($lines | Where-Object { $_ -and "$_".Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
}

function Get-ReviewComments {
    param([int]$Pr)
    $lines = Invoke-Gh -Arguments @(
        'api', "repos/$(Get-Repo)/pulls/$Pr/comments?per_page=100", '--paginate', '--jq', '.[] | @json'
    )
    return @($lines | Where-Object { $_ -and "$_".Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
}

$script:ThreadsQuery = @'
query($owner: String!, $name: String!, $pr: Int!, $cursor: String) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $pr) {
      reviewThreads(first: 100, after: $cursor) {
        pageInfo { hasNextPage endCursor }
        nodes {
          id
          isResolved
          isOutdated
          path
          line
          comments(first: 20) {
            nodes {
              databaseId
              author { login }
              body
              createdAt
              url
            }
          }
        }
      }
    }
  }
}
'@

function Get-ReviewThreads {
    param([int]$Pr)
    $owner, $name = (Get-Repo) -split '/', 2
    $threads = @()
    $cursor = $null
    while ($true) {
        $arguments = @(
            'api', 'graphql', '-f', "query=$script:ThreadsQuery",
            '-F', "owner=$owner", '-F', "name=$name", '-F', "pr=$Pr"
        )
        if ($cursor) { $arguments += @('-F', "cursor=$cursor") }
        $raw = Invoke-Gh -Arguments $arguments
        $response = (($raw -join "`n") | ConvertFrom-Json)
        $connection = $response.data.repository.pullRequest.reviewThreads
        $threads += @($connection.nodes)
        if (-not $connection.pageInfo.hasNextPage) { break }
        $cursor = $connection.pageInfo.endCursor
    }
    return $threads
}

function Find-ReviewerReview {
    param([int]$Pr, [string]$Reviewer, [string]$HeadSha)
    $pattern = Get-ReviewerPattern $Reviewer
    $reviews = @(Get-Reviews -Pr $Pr | Where-Object {
            $_.user -and $_.user.login -match $pattern
        })
    $onHead = @($reviews | Where-Object { $_.commit_id -eq $HeadSha })
    if ($onHead.Count -gt 0) { return $onHead[-1] }
    return $null
}

function Get-ReviewerThreads {
    param([int]$Pr, [string]$Reviewer)
    $pattern = Get-ReviewerPattern $Reviewer
    $threads = Get-ReviewThreads -Pr $Pr
    return @($threads | Where-Object {
            $first = $_.comments.nodes[0]
            -not $_.isResolved -and
            $first -and
            $first.author -and
            $first.author.login -match $pattern
        })
}

function Get-SeverityFromText {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return 'unknown' }
    $value = $Text.ToLowerInvariant()
    if ($value -match '\[p0\]|\bcritical\b|\bblocker\b|\bsev[ -]?0\b') { return 'critical' }
    if ($value -match '\[p1\]|\bhigh\b|\bmajor\b|\bsev[ -]?1\b') { return 'high' }
    if ($value -match '\[p2\]|\bmedium\b|\bmoderate\b|\bminor\b|\bsev[ -]?2\b') { return 'medium' }
    if ($value -match '\[p3\]|\blow\b|\bnit\b|\binfo\b') { return 'low' }
    return 'unknown'
}

function Get-ReviewEvaluation {
    param(
        [int]$Pr,
        [string]$Reviewer,
        [string]$HeadSha,
        [string]$BlockingPolicy = 'severity'
    )
    $review = Find-ReviewerReview -Pr $Pr -Reviewer $Reviewer -HeadSha $HeadSha
    $threads = Get-ReviewerThreads -Pr $Pr -Reviewer $Reviewer
    $counts = [ordered]@{ critical = 0; high = 0; medium = 0; low = 0; unknown = 0 }
    $findings = @()
    foreach ($thread in $threads) {
        $body = (@($thread.comments.nodes) | ForEach-Object { $_.body }) -join "`n"
        $severity = Get-SeverityFromText -Text $body
        $counts[$severity] = $counts[$severity] + 1
        $findings += [pscustomobject]@{
            ThreadId = $thread.id
            Path     = $thread.path
            Line     = $thread.line
            Severity = $severity
            Body     = $body
            Url      = $thread.comments.nodes[0].url
        }
    }
    $severityBlocking = $counts['critical'] + $counts['high'] + $counts['unknown']
    $approved = [bool]($review -and $review.state -eq 'APPROVED')
    $changesRequested = [bool]($review -and $review.state -eq 'CHANGES_REQUESTED')
    if ($BlockingPolicy -eq 'approval') {
        $blocking = (-not $approved) -or ($severityBlocking -gt 0) -or $changesRequested
    }
    else {
        $blocking = ($severityBlocking -gt 0) -or $changesRequested
    }
    return [pscustomobject]@{
        Reviewer       = $Reviewer
        ReviewId       = if ($review) { $review.id } else { $null }
        ReviewState    = if ($review) { $review.state } else { 'PENDING' }
        ReviewUrl      = if ($review) { $review.html_url } else { $null }
        Counts         = $counts
        Findings       = $findings
        Blocking       = [bool]$blocking
        BlockingCount  = $severityBlocking
        Approved       = $approved
        BlockingPolicy = $BlockingPolicy
    }
}

function Wait-ReviewerReview {
    param(
        [int]$Pr,
        [string]$Reviewer,
        [string]$HeadSha,
        [int]$TimeoutMinutes = 30,
        [switch]$StopOnOverride
    )
    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
    while ((Get-Date) -lt $deadline) {
        if ($StopOnOverride -and (Test-OverrideMarker -Pr $Pr)) { return $null }
        $review = Find-ReviewerReview -Pr $Pr -Reviewer $Reviewer -HeadSha $HeadSha
        if ($review) { return $review }
        Start-Sleep -Seconds 30
    }
    throw "Timed out after $TimeoutMinutes minutes waiting for $Reviewer to review commit $HeadSha"
}

# ---------------------------------------------------------------------------
# Pipeline status comment (single comment, marker + JSON state)
# ---------------------------------------------------------------------------

$script:StatusMarker = 'ai-review-pipeline-state'

function Get-PipelineStatus {
    param([int]$Pr)
    $filter = '.[] | select(.body | contains("' + $script:StatusMarker + '")) | @json'
    $lines = Invoke-Gh -Arguments @(
        'api', "repos/$(Get-Repo)/issues/$Pr/comments?per_page=100", '--paginate', '--jq', $filter
    )
    $found = @($lines | Where-Object { $_ -and "$_".Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
    if ($found.Count -eq 0) { return $null }
    $comment = $found[-1]
    $match = [regex]::Match($comment.body, '<!-- ai-review-pipeline-state:(?<json>\{.*?\}) -->', 'Singleline')
    $state = if ($match.Success) { $match.Groups['json'].Value | ConvertFrom-Json } else { $null }
    return [pscustomobject]@{ Id = $comment.id; Body = $comment.body; State = $state }
}

function Format-PipelineStatus {
    param($State)
    $json = $State | ConvertTo-Json -Depth 10 -Compress
    $head = if ($State.head) { $State.head.Substring(0, [Math]::Min(7, $State.head.Length)) } else { '?' }
    $lines = @(
        "<!-- ai-review-pipeline-state:$json -->",
        '## AI review pipeline',
        '',
        "Route: **$($State.route)** · Base: ``$($State.base)`` · Head: ``$head``",
        '',
        '| # | Reviewer | Status | Blocking | Attempt | Next action |',
        '| --- | --- | --- | --- | --- | --- |'
    )
    $index = 1
    foreach ($stage in @($State.stages)) {
        $icon = switch ($stage.status) {
            'passed' { '✅' }
            'failed' { '❌' }
            'remediating' { '🛠️' }
            'overridden' { '⚠️' }
            default { '⏳' }
        }
        $lines += "| $index | $($stage.reviewer) | $icon $($stage.status) | $($stage.blocking) | $($stage.attempt) | $($stage.next) |"
        $index++
    }
    return ($lines -join "`n")
}

function Update-PipelineStatus {
    param(
        [int]$Pr,
        [string]$Reviewer,
        [string]$Status,
        [int]$Blocking = 0,
        [int]$Attempt = 0,
        [string]$Next = '',
        [string]$Route = '',
        [string]$Base = '',
        [string]$Head = ''
    )
    $existing = Get-PipelineStatus -Pr $Pr
    if ($existing -and $existing.State) {
        $state = [ordered]@{
            route  = $existing.State.route
            base   = $existing.State.base
            head   = $existing.State.head
            stages = @($existing.State.stages | ForEach-Object {
                    [ordered]@{ reviewer = $_.reviewer; status = $_.status; blocking = $_.blocking; attempt = $_.attempt; next = $_.next }
                })
        }
    }
    else {
        $state = [ordered]@{ route = $Route; base = $Base; head = $Head; stages = @() }
    }
    if ($Route) { $state.route = $Route }
    if ($Base) { $state.base = $Base }
    if ($Head) { $state.head = $Head }

    $stage = $state.stages | Where-Object { $_.reviewer -eq $Reviewer }
    if (-not $stage) {
        $state.stages = @($state.stages) + [ordered]@{
            reviewer = $Reviewer; status = $Status; blocking = $Blocking; attempt = $Attempt; next = $Next
        }
    }
    else {
        $stage.status = $Status
        $stage.blocking = $Blocking
        $stage.attempt = $Attempt
        $stage.next = $Next
    }

    $body = Format-PipelineStatus -State $state
    if ($existing) {
        $payload = @{ body = $body } | ConvertTo-Json -Compress
        $payload | & gh api "repos/$(Get-Repo)/issues/comments/$($existing.Id)" -X PATCH --input - | Out-Null
    }
    else {
        Invoke-Gh -Quiet -Arguments @('pr', 'comment', "$Pr", '--body', $body)
    }
}

# ---------------------------------------------------------------------------
# Overrides
# ---------------------------------------------------------------------------

function Test-OverrideMarker {
    param([int]$Pr)
    $info = Get-PrInfo -Pr $Pr
    if (-not (@($info.labels.name) -contains 'override:review')) { return $false }
    # The label alone is not enough: override-audit.yml posts this marker only
    # after confirming the person who applied it is a maintainer.
    $lines = Invoke-Gh -Arguments @(
        'api', "repos/$(Get-Repo)/issues/$Pr/comments?per_page=100", '--paginate', '--jq',
        '.[] | select(.body | contains("ai-review-override-approved")) | .id'
    )
    return (@($lines | Where-Object { $_ -and "$_".Trim() }).Count -gt 0)
}

function Write-OverrideAudit {
    param([int]$Pr, [string]$Actor, [string]$Detail)
    $logDirectory = 'ai-tooling/work/logs'
    New-Item -ItemType Directory -Force -Path $logDirectory | Out-Null
    $logFile = Join-Path $logDirectory ("override-audit-{0}.log" -f (Get-Date -Format 'yyyy-MM-dd'))
    "[{0}] PR #{1} override by {2}: {3}" -f (Get-Date -Format 'o'), $Pr, $Actor, $Detail |
        Out-File -FilePath $logFile -Append -Encoding utf8
}

# ---------------------------------------------------------------------------
# Agent + git
# ---------------------------------------------------------------------------

function Invoke-AiAgent {
    param([string]$PromptFile, [string]$LogFile, [string]$Label = 'agent')
    $template = $env:AGENT_COMMAND
    if ([string]::IsNullOrWhiteSpace($template)) {
        $template = "copilot -p (Get-Content -Raw '{promptFile}') --allow-all-tools"
    }
    $command = $template.Replace('{promptFile}', $PromptFile)
    $start = Get-Date
    Write-Host "::group::$Label - $command"
    $savedToken = $env:GH_TOKEN
    if ($env:AGENT_GH_TOKEN) { $env:GH_TOKEN = $env:AGENT_GH_TOKEN }
    try {
        $output = & pwsh -NoProfile -NonInteractive -Command $command 2>&1
        $exitCode = $LASTEXITCODE
    }
    finally {
        $env:GH_TOKEN = $savedToken
        Write-Host '::endgroup::'
    }
    $duration = (Get-Date) - $start
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $LogFile) | Out-Null
    @($output) | Out-File -FilePath $LogFile -Encoding utf8
    return [pscustomobject]@{ ExitCode = $exitCode; Duration = $duration; Output = (@($output) -join "`n") }
}

function Invoke-AgentCommit {
    param([string]$Branch, [string]$Message, [string[]]$ProtectedPaths = @())
    & git config user.name 'github-actions[bot]'
    & git config user.email '41898282+github-actions[bot]@users.noreply.github.com'
    foreach ($path in $ProtectedPaths) {
        & git checkout -- $path 2>$null
        & git clean -fd -- $path 2>$null
    }
    & git add -A
    $status = (@(& git status --porcelain) -join "`n")
    if (-not $status.Trim()) { return $false }
    & git commit -m $Message | Out-Host
    & git push origin "HEAD:$Branch" | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "git push to $Branch failed" }
    return $true
}

# ---------------------------------------------------------------------------
# Remediation
# ---------------------------------------------------------------------------

function Invoke-Remediation {
    param(
        [int]$Pr,
        [string]$Reviewer,
        $Evaluation,
        [int]$Attempt,
        [int]$MaxAttempts
    )
    $info = Get-PrInfo -Pr $Pr
    if ($info.isCrossRepository) {
        Invoke-Gh -AllowFailure -Quiet -Arguments @(
            'pr', 'comment', "$Pr", '--body',
            "Remediation skipped for $Reviewer`: the pull request comes from a fork, so the workflow token cannot push fixes. A maintainer must apply them. Label: ``needs:human-remediation``."
        )
        Add-PrLabel -Pr $Pr -Name 'needs:human-remediation'
        return 'stopped'
    }

    $directory = 'ai-tooling/work/reviews'
    New-Item -ItemType Directory -Force -Path $directory | Out-Null
    $promptPath = Join-Path $directory "remediation-pr$Pr-$Reviewer-attempt$Attempt.md"

    $standards = @(
        'ai-tooling/docs/review/review-rubric.md',
        'ai-tooling/docs/review/coding-standards.md',
        'ai-tooling/docs/review/review-lessons.md'
    ) | Where-Object { Test-Path -LiteralPath $_ } | ForEach-Object { "- ``$_``" }

    $findingBlocks = @()
    foreach ($finding in @($Evaluation.Findings)) {
        $excerpt = (@($finding.Body -split "`n") | Select-Object -First 12) -join "`n"
        $findingBlocks += @"
### [$($finding.Severity)] $($finding.Path):$($finding.Line)

Link: $($finding.Url)

``````text
$excerpt
``````
"@
    }

    $prompt = @"
# Remediation task

Fix the blocking $Reviewer review findings on pull request #$Pr (attempt $Attempt of $MaxAttempts).

Read these repository standards before changing code:

$($standards -join "`n")

## Blocking findings

$($findingBlocks -join "`n`n")

## Rules

- Fix the blocking findings above and keep the change scoped to them.
- Do not modify ``.github/workflows/`` or ``.github/scripts/`` in this change.
- Do not touch ``ai-tooling/work/handover/``.
- Run the relevant tests or build for the files you change, and update tests for behaviour changes.
- Do not run ``git commit`` or ``git push``: the workflow commits and pushes your edits.
- If a finding is wrong or already fixed, say so in a short note instead of changing code.
"@
    $prompt | Out-File -FilePath $promptPath -Encoding utf8

    $logPath = "ai-tooling/work/logs/agent-remediation-$Reviewer-pr$Pr-attempt$Attempt.log"
    $result = Invoke-AiAgent -PromptFile $promptPath -LogFile $logPath -Label "remediation $Reviewer attempt $Attempt"

    $message = @(
        "fix(review): address $Reviewer findings (attempt $Attempt of $MaxAttempts)"
        ''
        'Co-authored-by: Copilot <223556219+Copilot@users.noreply.github.com>'
    ) -join "`n"
    $pushed = Invoke-AgentCommit -Branch $info.headRefName -Message $message `
        -ProtectedPaths @('.github/workflows', '.github/scripts', 'ai-tooling/work/handover')
    if (-not $pushed) {
        Invoke-Gh -AllowFailure -Quiet -Arguments @(
            'pr', 'comment', "$Pr", '--body',
            "The remediation agent produced no changes for $Reviewer (attempt $Attempt of $MaxAttempts, exit code $($result.ExitCode))."
        )
        return 'no-changes'
    }
    return 'pushed'
}

# ---------------------------------------------------------------------------
# Review feedback loop (delegates to the existing ai-tooling skill)
# ---------------------------------------------------------------------------

function Invoke-FeedbackLoop {
    param([int]$Pr, [switch]$CommitResults = $true)
    $info = Get-PrInfo -Pr $Pr
    $start = Get-Date
    $runUrl = if ($env:GITHUB_RUN_ID) { "https://github.com/$(Get-Repo)/actions/runs/$($env:GITHUB_RUN_ID)" } else { 'local' }
    $directory = 'ai-tooling/work/reviews'
    New-Item -ItemType Directory -Force -Path $directory | Out-Null

    $threads = Get-ReviewThreads -Pr $Pr
    $reviews = Get-Reviews -Pr $Pr
    $comments = Get-ReviewComments -Pr $Pr

    $diffPath = Join-Path $directory "feedback-loop-diff-pr$Pr.txt"
    (& gh pr diff $Pr) | Out-File -FilePath $diffPath -Encoding utf8
    $remediationCommits = (@(& git log --oneline --grep 'fix(review)' -n 50) -join "`n")

    $reviewerOutputs = @($reviews | ForEach-Object { "- $($_.user.login) [$($_.state)] $($_.html_url)" }) -join "`n"
    $threadLines = @($threads | ForEach-Object {
            $first = $_.comments.nodes[0]
            $state = if ($_.isResolved) { 'resolved' } else { 'unresolved' }
            "- [$state] $($_.path):$($_.line) by $($first.author.login) - $($first.url)"
        }) -join "`n"

    $bundlePath = Join-Path $directory "feedback-loop-input-pr$Pr.md"
    @(
        "# review-feedback-loop inputs - PR #$Pr",
        '',
        "- PR number: $Pr",
        "- PR title: $($info.title)",
        "- Source branch: $($info.headRefName)",
        "- Target branch: $($info.baseRefName)",
        "- Head commit: $($info.headRefOid)",
        "- Workflow run: $runUrl",
        "- Diff file: $diffPath",
        '',
        '## Reviewer outputs',
        '',
        $reviewerOutputs,
        '',
        '## Review threads',
        '',
        $threadLines,
        '',
        '## Remediation commits',
        '',
        '```text',
        $remediationCommits,
        '```',
        '',
        "## Inline review comments ($($comments.Count))",
        '',
        (@($comments | ForEach-Object { "- $($_.user.login) $($_.path):$($_.line) $($_.html_url)" }) -join "`n")
    ) | Out-File -FilePath $bundlePath -Encoding utf8

    $promptPath = Join-Path $directory "feedback-loop-prompt-pr$Pr.md"
    @"
# Execute the review-feedback-loop skill

Read ``ai-tooling/skills/review-feedback-loop/SKILL.md`` and execute it exactly as written.
Do not invent a new learning system: this skill is the single source of truth.

Inputs gathered by the workflow:

- Input bundle: ``$bundlePath``
- Final approved diff: ``$diffPath``
- PR #$Pr "``$($info.title)``" ($($info.headRefName) -> $($info.baseRefName)), head $($info.headRefOid), run $runUrl

Write outputs to the skill's documented locations:

- ``ai-tooling/docs/review/review-lessons.md``
- ``ai-tooling/docs/review/coding-standards.md`` (only on promotion, 3+ occurrences)
- ``ai-tooling/docs/review/architecture-rules.md`` (only on promotion, 3+ occurrences)
- ``ai-tooling/work/review-history/`` snapshot and ``.../metrics/review-trends.md``

Rules:

- Deduplicate: one lesson per underlying pattern, with an occurrence count.
- Ignore one-off bugs, typos and personal style preferences.
- Follow the existing entry format in each file and the repository-awareness gate.
- Do not modify anything outside the output locations above.
- If you cannot proceed, report ``ACTIONABLE_ERROR: <reason>``.
"@ | Out-File -FilePath $promptPath -Encoding utf8

    $logPath = "ai-tooling/work/logs/agent-feedback-loop-pr$Pr.log"
    $result = Invoke-AiAgent -PromptFile $promptPath -LogFile $logPath -Label 'review-feedback-loop'
    $duration = (Get-Date) - $start
    $actionable = ($result.Output -match 'ACTIONABLE_ERROR:')

    $historyPath = "ai-tooling/work/review-history/$(Get-Date -Format 'yyyy-MM-dd')-pr$Pr.md"
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $historyPath) | Out-Null
    @(
        "# Review feedback loop - PR #$Pr",
        '',
        "- Started: $($start.ToString('o'))",
        "- Duration: $($duration.ToString())",
        "- Agent exit code: $($result.ExitCode)",
        "- Actionable error: $actionable",
        "- Run: $runUrl",
        "- Inputs: $bundlePath",
        ''
    ) | Out-File -FilePath $historyPath -Encoding utf8

    $state = if ($actionable) { 'failed (actionable error)' } elseif ($result.ExitCode -eq 0) { 'completed' } else { 'completed with warnings' }
    Write-GithubSummary (@(
            '### review-feedback-loop',
            '',
            "- Started: $($start.ToString('o'))",
            "- Completed: $((Get-Date).ToString('o')) ($($duration.ToString()))",
            "- State: $state",
            ''
        ) -join "`n")

    if ($CommitResults -and $result.ExitCode -eq 0) {
        & git add -N ai-tooling/docs/review 2>$null
        $patch = (@(& git diff -- ai-tooling/docs/review) -join "`n")
        if (-not [string]::IsNullOrWhiteSpace($patch)) {
            $patchPath = Join-Path $env:RUNNER_TEMP 'review-lessons.patch'
            $patch | Out-File -FilePath $patchPath -Encoding utf8
            $target = "review-feedback/pr$Pr-$($env:GITHUB_RUN_ID)"
            & git checkout -f -B $target "origin/$($info.baseRefName)" | Out-Host
            & git apply --whitespace=nowarn $patchPath
            if ($LASTEXITCODE -eq 0) {
                & git add ai-tooling/docs/review
                & git commit -m "docs(review): harvest lessons from PR #$Pr`n`nCo-authored-by: Copilot <223556219+Copilot@users.noreply.github.com>" | Out-Host
                & git push origin $target | Out-Host
                $existing = (@(& gh pr list --head $target --json number --jq '.[0].number') -join '').Trim()
                if ($existing) {
                    Write-Host "Documentation PR #$existing already exists for $target."
                }
                else {
                    & gh pr create --base $info.baseRefName --head $target `
                        --title "docs(review): lessons from PR #$Pr" `
                        --body "Harvested by the review-feedback-loop skill from PR #$Pr. Review before merging." | Out-Host
                }
            }
            else {
                Write-Warning 'Could not apply the lessons patch to the base branch; changes were kept as artifacts only.'
            }
        }
        else {
            Write-Host 'review-feedback-loop produced no documentation changes.'
        }
    }

    if ($actionable) {
        $line = ($result.Output -split "`n" | Where-Object { $_ -match 'ACTIONABLE_ERROR:' } | Select-Object -First 1)
        throw "review-feedback-loop reported an actionable error: $line"
    }
}

# ---------------------------------------------------------------------------
# Shared state between steps in one job
# ---------------------------------------------------------------------------

function Get-PipelineStatePath {
    if ($env:PIPELINE_STATE_FILE) { return $env:PIPELINE_STATE_FILE }
    return (Join-Path $env:RUNNER_TEMP 'review-pipeline-state.json')
}

function Read-PipelineState {
    $path = Get-PipelineStatePath
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    return (Get-Content -LiteralPath $path -Raw | ConvertFrom-Json)
}

function Write-PipelineState {
    param($State)
    $State | ConvertTo-Json -Depth 10 | Out-File -FilePath (Get-PipelineStatePath) -Encoding utf8
}
