#Requires -Version 7.0

<#
.SYNOPSIS
    Reports whether a newer release of open-ai-tooling is available than the
    one currently vendored into ai-tooling/core/.

.DESCRIPTION
    Read-only check. Never modifies the repository. Compares
    ai-tooling/version.json against the latest release of the source
    repository and prints the exact command to run if an update is
    available.

    Requires the GitHub CLI (`gh`), authenticated against the source
    repository.

    Designed for:
      - Windows x64 / ARM64
      - macOS x64 / ARM64
      - Linux x64 / ARM64

    Requires PowerShell 7+ (pwsh).

.PARAMETER Root
    Optional explicit repository root.

    When omitted, the script first searches upward from its own directory
    and then from the current working directory until it finds .git.

.PARAMETER Source
    The GitHub "owner/repo" to check against.

.PARAMETER FailIfUpdateAvailable
    Exit with a non-zero code when an update is available, for use in CI.

.EXAMPLE
    pwsh ./ai-tooling/scripts/check-ai-tooling-update.ps1 -Source LeighdePaor/ai-tooling

.EXAMPLE
    pwsh ./ai-tooling/scripts/check-ai-tooling-update.ps1 -Source LeighdePaor/ai-tooling -FailIfUpdateAvailable
#>

[CmdletBinding()]
param(
    [Parameter()]
    [string]$Root,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$Source,

    [Parameter()]
    [switch]$FailIfUpdateAvailable
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# Repository root discovery (same convention as the other scripts)
# ---------------------------------------------------------------------------

function Find-GitRepositoryRoot {
    param(
        [Parameter(Mandatory)]
        [string]$StartPath
    )

    $current = [System.IO.Path]::GetFullPath($StartPath)

    if (Test-Path -LiteralPath $current -PathType Leaf) {
        $current = Split-Path -Parent $current
    }

    while ($true) {
        $gitPath = Join-Path -Path $current -ChildPath '.git'

        if (Test-Path -LiteralPath $gitPath) {
            return $current
        }

        $parent = [System.IO.Directory]::GetParent($current)

        if ($null -eq $parent) {
            return $null
        }

        $current = $parent.FullName
    }
}

function Resolve-RepositoryRoot {
    param(
        [Parameter()]
        [string]$ExplicitRoot
    )

    if (-not [string]::IsNullOrWhiteSpace($ExplicitRoot)) {
        $candidate = [System.IO.Path]::GetFullPath($ExplicitRoot)

        if (-not (Test-Path -LiteralPath $candidate -PathType Container)) {
            throw "Specified repository root does not exist: $candidate"
        }

        return $candidate
    }

    if (-not [string]::IsNullOrWhiteSpace($PSScriptRoot)) {
        $discovered = Find-GitRepositoryRoot -StartPath $PSScriptRoot

        if ($null -ne $discovered) {
            return $discovered
        }
    }

    $discovered = Find-GitRepositoryRoot -StartPath (Get-Location).Path

    if ($null -ne $discovered) {
        return $discovered
    }

    throw @"
Unable to determine the Git repository root.

The script searched upward for a .git directory or file but none was found.

Run this script from somewhere inside a Git repository, or specify the
repository root explicitly:

  pwsh ./check-ai-tooling-update.ps1 -Root <repository-path>
"@
}

$Root = Resolve-RepositoryRoot -ExplicitRoot $Root

# ---------------------------------------------------------------------------
# Read the installed version
# ---------------------------------------------------------------------------

$versionPath = Join-Path -Path $Root -ChildPath 'ai-tooling/version.json'

if (-not (Test-Path -LiteralPath $versionPath -PathType Leaf)) {
    Write-Host ""
    Write-Host "No ai-tooling/version.json found — ai-tooling has not been installed via"
    Write-Host "update-ai-tooling.ps1 yet."
    Write-Host ""
    Write-Host "Run:"
    Write-Host "  pwsh ./ai-tooling/scripts/update-ai-tooling.ps1"
    exit 1
}

$installed = Get-Content -LiteralPath $versionPath -Raw | ConvertFrom-Json

# ---------------------------------------------------------------------------
# Resolve the latest release
# ---------------------------------------------------------------------------

if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
    throw @"
The GitHub CLI (gh) is required and was not found on PATH.

Install it from https://cli.github.com/ and run 'gh auth login' before
retrying.
"@
}

$latest = gh release view --repo $Source --json tagName -q '.tagName'

if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($latest)) {
    throw "Unable to determine the latest release of $Source."
}

Write-Host ""
Write-Host "Installed: $($installed.version)  ($($installed.commit))"
Write-Host "Latest:    $latest"
Write-Host ""

if ($installed.version -eq $latest) {
    Write-Host "AI tooling is up to date."
    exit 0
}

Write-Host "AI tooling update available."
Write-Host ""
Write-Host "Recent releases of ${Source}:"
Write-Host ""

gh release list --repo $Source --limit 10

Write-Host ""
Write-Host "Run:"
Write-Host "  pwsh ./ai-tooling/scripts/update-ai-tooling.ps1 -Version $latest"
Write-Host ""
Write-Host "Review the release notes above (or 'gh release view <tag> --repo $Source') before updating."

if ($FailIfUpdateAvailable) {
    exit 1
}

exit 0
