#Requires -Version 7.0

<#
.SYNOPSIS
    Regression tests for update-ai-tooling.ps1 release lookup and harvest paths.

.DESCRIPTION
    Uses a local gh stub so no network access is required. Covers a transient
    releases lookup failure, a confirmed empty releases list, and the
    review-feedback-loop harvest corpus paths.

    Exit codes:
      0 - all tests passed
      1 - one or more tests failed
#>

[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:Failures = 0
$script:Passes = 0

function Assert-True {
    param(
        [Parameter(Mandatory)]
        [bool]$Condition,

        [Parameter(Mandatory)]
        [string]$Message
    )

    if ($Condition) {
        Write-Host "PASS  $Message"
        $script:Passes++
    }
    else {
        Write-Host "FAIL  $Message"
        $script:Failures++
    }
}

function Write-Utf8NoBom {
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$Content
    )

    $parent = Split-Path -Parent $Path

    if (-not [string]::IsNullOrWhiteSpace($parent) -and -not (Test-Path -LiteralPath $parent)) {
        $null = New-Item -ItemType Directory -Path $parent -Force
    }

    [System.IO.File]::WriteAllText($Path, $Content, [System.Text.UTF8Encoding]::new($false))
}

function New-TempDirectory {
    $path = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('ai-tooling-update-script-test-' + [guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $path -Force
    return $path
}

function New-GhStub {
    param(
        [Parameter(Mandatory)]
        [string]$StubDirectory,

        [Parameter(Mandatory)]
        [ValidateSet('lookup-failure', 'empty-releases')]
        [string]$Mode
    )

    $null = New-Item -ItemType Directory -Path $StubDirectory -Force
    $stubScript = Join-Path -Path $StubDirectory -ChildPath 'gh-stub.ps1'

    Write-Utf8NoBom -Path $stubScript -Content @"
Set-StrictMode -Version Latest
`$ErrorActionPreference = 'Stop'
`$mode = '$Mode'
`$argv = @(`$args)

if (2 -le `$argv.Count -and 'auth' -eq `$argv[0] -and 'status' -eq `$argv[1]) {
    exit 0
}

if (2 -le `$argv.Count -and 'release' -eq `$argv[0] -and 'view' -eq `$argv[1]) {
    [Console]::Error.WriteLine('HTTP 502: Bad Gateway')
    exit 1
}

if (2 -le `$argv.Count -and 'api' -eq `$argv[0]) {
    `$endpoint = [string]`$argv[1]

    if (`$endpoint -like 'repos/*/releases*') {
        if ('lookup-failure' -eq `$mode) {
            [Console]::Error.WriteLine('HTTP 502: Bad Gateway')
            exit 1
        }

        Write-Output '[]'
        exit 0
    }

    if ('empty-releases' -eq `$mode) {
        Write-Output 'main'
        exit 0
    }

    Write-Output 'main'
    exit 0
}

if (2 -le `$argv.Count -and 'repo' -eq `$argv[0] -and 'clone' -eq `$argv[1]) {
    [Console]::Error.WriteLine('clone is not expected in this regression test')
    exit 1
}

[Console]::Error.WriteLine('unexpected gh invocation: ' + (`$argv -join ' '))
exit 1
"@

    if ($IsWindows) {
        $cmdPath = Join-Path -Path $StubDirectory -ChildPath 'gh.cmd'
        Write-Utf8NoBom -Path $cmdPath -Content @"
@echo off
pwsh -NoLogo -NoProfile -NonInteractive -File "%~dp0gh-stub.ps1" %*
"@
    }
    else {
        $ghPath = Join-Path -Path $StubDirectory -ChildPath 'gh'
        Write-Utf8NoBom -Path $ghPath -Content @"
#!/usr/bin/env bash
set -euo pipefail
exec pwsh -NoLogo -NoProfile -NonInteractive -File "`$(dirname "`$0")/gh-stub.ps1" "`$@"
"@
        & chmod +x $ghPath
        if (0 -ne $LASTEXITCODE) {
            throw "Unable to mark gh stub executable: $ghPath"
        }
    }
}

function Invoke-UpdateAiTooling {
    param(
        [Parameter(Mandatory)]
        [string]$RepoRoot,

        [Parameter(Mandatory)]
        [string]$UpdateScript,

        [Parameter(Mandatory)]
        [string]$StubDirectory
    )

    $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
    $startInfo.FileName = 'pwsh'
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.UseShellExecute = $false
    $startInfo.WorkingDirectory = $RepoRoot

    foreach ($argument in @(
            '-NoLogo',
            '-NoProfile',
            '-NonInteractive',
            '-File', $UpdateScript,
            '-Root', $RepoRoot,
            '-Source', 'LeighdePaor/ai-tooling'
        )) {
        [void]$startInfo.ArgumentList.Add($argument)
    }

    $pathSeparator = [System.IO.Path]::PathSeparator
    $existingPath = [string]$startInfo.Environment['PATH']
    $startInfo.Environment['PATH'] = $StubDirectory + $pathSeparator + $existingPath

    $process = [System.Diagnostics.Process]::Start($startInfo)
    try {
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        $process.WaitForExit()
        $stdout = $stdoutTask.GetAwaiter().GetResult()
        $stderr = $stderrTask.GetAwaiter().GetResult()
        $exitCode = $process.ExitCode
    }
    finally {
        $process.Dispose()
    }

    return [pscustomobject]@{
        ExitCode = $exitCode
        StdOut   = $stdout
        StdErr   = $stderr
        Combined = ($stdout + $stderr)
    }
}

$updateScript = Join-Path -Path $PSScriptRoot -ChildPath 'update-ai-tooling.ps1'
$skillPath = Join-Path -Path $PSScriptRoot -ChildPath '../skills/review-feedback-loop/SKILL.md'
Assert-True -Condition (Test-Path -LiteralPath $updateScript -PathType Leaf) -Message 'update-ai-tooling.ps1 exists'
Assert-True -Condition (Test-Path -LiteralPath $skillPath -PathType Leaf) -Message 'review-feedback-loop/SKILL.md exists'

$skill = [System.IO.File]::ReadAllText($skillPath)
Assert-True -Condition ($skill -match 'Maintain `\.ai/metrics/review-trends\.md` with:') -Message 'harvest skill maintains .ai/metrics/review-trends.md'
Assert-True -Condition ($skill -match '`\.ai/review-history/yyyy-mm-dd-pr123\.md`') -Message 'harvest skill keeps .ai/review-history/yyyy-mm-dd-pr123.md'
Assert-True -Condition ($skill -notmatch 'ai-tooling/work/review-history') -Message 'harvest skill does not reference ai-tooling/work/review-history'

$repoRoot = (Resolve-Path -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath '../..')).Path
$pipelineModule = Join-Path -Path $repoRoot -ChildPath '.github/scripts/lib/ReviewPipeline.psm1'
Assert-True -Condition (Test-Path -LiteralPath $pipelineModule -PathType Leaf) -Message 'ReviewPipeline.psm1 exists'

$workRoot = New-TempDirectory

try {
    $historyOnlyRoot = Join-Path -Path $workRoot -ChildPath 'history-only'
    $null = New-Item -ItemType Directory -Path (Join-Path $historyOnlyRoot '.ai/review-history') -Force
    $null = New-Item -ItemType Directory -Path (Join-Path $historyOnlyRoot '.ai/metrics') -Force
    $null = New-Item -ItemType Directory -Path (Join-Path $historyOnlyRoot 'ai-tooling/docs/review') -Force

    Push-Location -LiteralPath $historyOnlyRoot
    try {
        Import-Module -Name $pipelineModule -Force
        Assert-True -Condition ('ai-tooling/docs/review' -eq (Get-ReviewHarvestRoot)) -Message 'history-only .ai/ keeps the tooling-source harvest root'
        [System.IO.File]::WriteAllText((Join-Path $historyOnlyRoot '.ai/review-lessons.md'), '# lessons')
        Assert-True -Condition ('.ai' -eq (Get-ReviewHarvestRoot)) -Message 'a .ai harvest corpus becomes the harvest root'
    }
    finally {
        Pop-Location
    }

    $repoRoot = Join-Path -Path $workRoot -ChildPath 'repo'
    $null = New-Item -ItemType Directory -Path (Join-Path $repoRoot '.git') -Force

    $failureStub = Join-Path -Path $workRoot -ChildPath 'stub-lookup-failure'
    New-GhStub -StubDirectory $failureStub -Mode 'lookup-failure'
    $failureResult = Invoke-UpdateAiTooling -RepoRoot $repoRoot -UpdateScript $updateScript -StubDirectory $failureStub
    Assert-True -Condition ($failureResult.ExitCode -ne 0) -Message 'transient release lookup failure exits non-zero'
    Assert-True -Condition ($failureResult.Combined -match 'Unable to look up GitHub releases of LeighdePaor/ai-tooling\.') -Message 'transient release lookup failure throws Unable to look up GitHub releases'
    Assert-True -Condition ($failureResult.Combined -notmatch 'Installing default branch') -Message 'transient release lookup failure does not install the default branch'

    $emptyStub = Join-Path -Path $workRoot -ChildPath 'stub-empty-releases'
    New-GhStub -StubDirectory $emptyStub -Mode 'empty-releases'
    $emptyResult = Invoke-UpdateAiTooling -RepoRoot $repoRoot -UpdateScript $updateScript -StubDirectory $emptyStub
    Assert-True -Condition ($emptyResult.Combined -match 'No GitHub Release found\. Installing default branch main\.') -Message 'confirmed empty releases list falls back to the default branch'
    Assert-True -Condition ($emptyResult.Combined -notmatch 'Unable to look up GitHub releases') -Message 'confirmed empty releases list does not report a lookup failure'
}
finally {
    Remove-Item -LiteralPath $workRoot -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ""
Write-Host "Update-ai-tooling tests: $($script:Passes) passed, $($script:Failures) failed"

if ($script:Failures -gt 0) {
    exit 1
}

exit 0
