#Requires -Version 7.0

<#
.SYNOPSIS
    Regression tests for first-time ai-tooling install MCP verification.

.DESCRIPTION
    Runs update-ai-tooling.ps1 against temporary Git repositories using a
    local gh stub that copies this checkout instead of cloning a published
    release. Covers a clean install, a fresh install with a pre-existing
    adapter MCP config, and a later update that must still fail closed.
    Requires PowerShell 7+.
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
        [ValidateNotNullOrEmpty()]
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
    $path = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('ai-tooling-fresh-install-' + [guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $path -Force
    return $path
}

function Initialize-GitRepository {
    param(
        [Parameter(Mandatory)]
        [string]$Root
    )

    $null = New-Item -ItemType Directory -Path $Root -Force
    & git -C $Root init --quiet
    if ($LASTEXITCODE -ne 0) {
        throw "Unable to initialize Git repository: $Root"
    }

    & git -C $Root config user.email 'fresh-install-test@example.test'
    & git -C $Root config user.name 'fresh-install-test'
}

function New-GhStub {
    param(
        [Parameter(Mandatory)]
        [string]$StubDirectory,

        [Parameter(Mandatory)]
        [string]$SourceRoot
    )

    $null = New-Item -ItemType Directory -Path $StubDirectory -Force
    $stubScript = Join-Path -Path $StubDirectory -ChildPath 'gh-stub.ps1'
    $escapedSource = $SourceRoot.Replace("'", "''")

    Write-Utf8NoBom -Path $stubScript -Content @"
Set-StrictMode -Version Latest
`$ErrorActionPreference = 'Stop'
`$sourceRoot = '$escapedSource'
`$argv = @(`$args)

if (`$argv.Count -ge 2 -and `$argv[0] -eq 'auth' -and `$argv[1] -eq 'status') {
    exit 0
}

if (`$argv.Count -ge 2 -and `$argv[0] -eq 'release' -and `$argv[1] -eq 'view') {
    Write-Output 'v0.0.0-test'
    exit 0
}

if (`$argv.Count -ge 4 -and `$argv[0] -eq 'repo' -and `$argv[1] -eq 'clone') {
    `$destination = [string]`$argv[3]
    if (Test-Path -LiteralPath `$destination) {
        Remove-Item -LiteralPath `$destination -Recurse -Force
    }

    `$null = New-Item -ItemType Directory -Path `$destination -Force
    foreach (`$entry in @(Get-ChildItem -LiteralPath `$sourceRoot -Force)) {
        if (`$entry.Name -eq '.git') {
            continue
        }

        Copy-Item -LiteralPath `$entry.FullName -Destination `$destination -Recurse -Force
    }

    & git -C `$destination init --quiet
    if (`$LASTEXITCODE -ne 0) { exit 1 }
    & git -C `$destination config user.email 'fresh-install-test@example.test'
    & git -C `$destination config user.name 'fresh-install-test'
    & git -C `$destination add -A
    & git -C `$destination commit --quiet -m 'fresh-install test snapshot'
    if (`$LASTEXITCODE -ne 0) { exit 1 }
    exit 0
}

Write-Error ('Unexpected gh invocation: ' + (`$argv -join ' '))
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
        if ($LASTEXITCODE -ne 0) {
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
            '-Version', 'v0.0.0-test',
            '-Source', 'example/ai-tooling'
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

function Invoke-McpVerify {
    param(
        [Parameter(Mandatory)]
        [string]$RepoRoot
    )

    $scriptPath = Join-Path -Path $RepoRoot -ChildPath 'ai-tooling/scripts/check-mcp-tools.ps1'
    $output = & pwsh -NoLogo -NoProfile -NonInteractive -File $scriptPath -Root $RepoRoot -Verify 2>&1
    return [pscustomobject]@{
        ExitCode = $LASTEXITCODE
        Output   = @($output | ForEach-Object { "$_" }) -join "`n"
    }
}

function Test-ScaffoldComplete {
    param(
        [Parameter(Mandatory)]
        [string]$RepoRoot
    )

    $required = @(
        'ai-tooling/core/instructions.md',
        'ai-tooling/local/instructions.md',
        'ai-tooling/mcp-servers.json',
        'ai-tooling/scripts/check-mcp-tools.ps1',
        'ai-tooling/scripts/update-ai-tooling.ps1',
        'ai-tooling/version.json',
        'AGENTS.md',
        'CLAUDE.md',
        'GEMINI.md'
    )

    foreach ($relative in $required) {
        $path = $RepoRoot
        foreach ($part in ($relative -split '/')) {
            $path = Join-Path -Path $path -ChildPath $part
        }

        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            return $false
        }
    }

    return $true
}

$sourceRoot = [System.IO.Path]::GetFullPath((Join-Path -Path $PSScriptRoot -ChildPath '../..'))
$updateScript = Join-Path -Path $PSScriptRoot -ChildPath 'update-ai-tooling.ps1'
$workRoot = New-TempDirectory
$stubDirectory = Join-Path -Path $workRoot -ChildPath 'stub-bin'

try {
    New-GhStub -StubDirectory $stubDirectory -SourceRoot $sourceRoot

    # -------------------------------------------------------------------
    # Fresh install into a clean empty repository
    # -------------------------------------------------------------------
    $cleanRoot = Join-Path -Path $workRoot -ChildPath 'clean'
    Initialize-GitRepository -Root $cleanRoot
    $cleanInstall = Invoke-UpdateAiTooling -RepoRoot $cleanRoot -UpdateScript $updateScript -StubDirectory $stubDirectory
    $cleanVerify = Invoke-McpVerify -RepoRoot $cleanRoot
    Assert-True -Condition ($cleanInstall.ExitCode -eq 0) -Message 'fresh install into a clean repository exits 0'
    Assert-True -Condition (Test-ScaffoldComplete -RepoRoot $cleanRoot) -Message 'fresh install into a clean repository scaffolds core, local, adapters, and version.json'
    Assert-True -Condition ($cleanVerify.ExitCode -eq 0 -and $cleanVerify.Output -match 'MCP tool verification PASSED') -Message 'check-mcp-tools.ps1 -Verify passes after a clean fresh install'
    Assert-True -Condition ($cleanInstall.Combined -notmatch 'MCP tool-definition verification failed') -Message 'clean fresh install does not report MCP verification failure'

    # -------------------------------------------------------------------
    # Fresh install into a repository that already declares terraform
    # -------------------------------------------------------------------
    $adapterRoot = Join-Path -Path $workRoot -ChildPath 'preexisting-adapter'
    Initialize-GitRepository -Root $adapterRoot
    $cursorDir = Join-Path -Path $adapterRoot -ChildPath '.cursor'
    $null = New-Item -ItemType Directory -Path $cursorDir -Force
    Write-Utf8NoBom -Path (Join-Path -Path $cursorDir -ChildPath 'mcp.json') -Content @'
{
  "mcpServers": {
    "terraform": {
      "command": "npx",
      "args": ["-y", "terraform-mcp-server"]
    }
  }
}
'@
    $adapterInstall = Invoke-UpdateAiTooling -RepoRoot $adapterRoot -UpdateScript $updateScript -StubDirectory $stubDirectory
    Assert-True -Condition ($adapterInstall.ExitCode -eq 0) -Message 'fresh install with a pre-existing terraform adapter config exits 0'
    Assert-True -Condition (Test-ScaffoldComplete -RepoRoot $adapterRoot) -Message 'fresh install with a pre-existing adapter config still finishes scaffolding'
    Assert-True -Condition ($adapterInstall.Combined -match "undeclared server 'terraform'") -Message 'fresh install warning names the undeclared terraform server'
    Assert-True -Condition ($adapterInstall.Combined -match '\.cursor/mcp\.json') -Message 'fresh install warning names the adapter config path'
    Assert-True -Condition ($adapterInstall.Combined -match 'WARN') -Message 'fresh install prints a WARN for undeclared adapter servers'
    Assert-True -Condition ($adapterInstall.Combined -match 'check-mcp-tools\.ps1 -Update') -Message 'fresh install warning includes the check-mcp-tools.ps1 -Update follow-up'
    Assert-True -Condition ($adapterInstall.Combined -match 'check-mcp-tools\.ps1 -Verify') -Message 'fresh install warning includes the check-mcp-tools.ps1 -Verify follow-up'
    Assert-True -Condition (Test-Path -LiteralPath (Join-Path -Path $adapterRoot -ChildPath 'ai-tooling/local/instructions.md') -PathType Leaf) -Message 'fresh install with adapter config writes ai-tooling/local/instructions.md'
    Assert-True -Condition (Test-Path -LiteralPath (Join-Path -Path $adapterRoot -ChildPath 'ai-tooling/version.json') -PathType Leaf) -Message 'fresh install with adapter config writes ai-tooling/version.json'

    $adapterVerify = Invoke-McpVerify -RepoRoot $adapterRoot
    Assert-True -Condition ($adapterVerify.ExitCode -ne 0 -and $adapterVerify.Output -match "undeclared server 'terraform'") -Message 'strict -Verify still fails after the warned fresh install until terraform is declared'

    # -------------------------------------------------------------------
    # Later update keeps the strict security gate
    # -------------------------------------------------------------------
    $strictUpdate = Invoke-UpdateAiTooling -RepoRoot $adapterRoot -UpdateScript $updateScript -StubDirectory $stubDirectory
    Assert-True -Condition ($strictUpdate.ExitCode -ne 0) -Message 'subsequent update exits non-zero when mcp-servers.json already exists and an adapter server is undeclared'
    Assert-True -Condition ($strictUpdate.Combined -match "undeclared server 'terraform'") -Message 'subsequent update still reports the undeclared terraform server'
    Assert-True -Condition ($strictUpdate.Combined -match 'MCP tool-definition verification failed after update') -Message 'subsequent update throws the MCP verification failure'

    # -------------------------------------------------------------------
    # Malformed adapter JSON still fails a fresh install
    # -------------------------------------------------------------------
    $malformedRoot = Join-Path -Path $workRoot -ChildPath 'malformed-adapter'
    Initialize-GitRepository -Root $malformedRoot
    Write-Utf8NoBom -Path (Join-Path -Path $malformedRoot -ChildPath '.mcp.json') -Content "{ not-json`n"
    $malformedInstall = Invoke-UpdateAiTooling -RepoRoot $malformedRoot -UpdateScript $updateScript -StubDirectory $stubDirectory
    Assert-True -Condition ($malformedInstall.ExitCode -ne 0) -Message 'fresh install fails when a pre-existing adapter MCP config is malformed JSON'
    Assert-True -Condition ($malformedInstall.Combined -match 'not valid JSON') -Message 'fresh install reports invalid adapter JSON'
}
finally {
    if (Test-Path -LiteralPath $workRoot) {
        Remove-Item -LiteralPath $workRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ""
Write-Host "Fresh-install tests: $($script:Passes) passed, $($script:Failures) failed"

if ($script:Failures -gt 0) {
    exit 1
}

exit 0
