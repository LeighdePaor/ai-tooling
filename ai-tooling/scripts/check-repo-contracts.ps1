#Requires -Version 7.0

<#
.SYNOPSIS
    Checks repeatable documentation and test traps that prose-only review
    rules do not catch.

.DESCRIPTION
    Scans a repository for:
      - broken repo-relative or file-relative Markdown links
      - args.map(String) in JavaScript/TypeScript tests
      - git check-ignore without --no-index in tests and scripts
      - an oversized .ai/ai-prompt-summary.md (more than 100 lines or 6 KiB)

    The scan is language- and project-agnostic. It skips VCS metadata,
    dependency trees, gitignored scratch, and vendored third-party trees.

    Exit codes:
      0 - no findings
      1 - one or more findings

.PARAMETER Root
    Optional explicit repository root. When omitted, the script walks upward
    for .git.

.EXAMPLE
    pwsh ./ai-tooling/scripts/check-repo-contracts.ps1
#>

[CmdletBinding()]
param(
    [Parameter()]
    [string]$Root
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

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

function Resolve-ContractRoot {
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

    throw 'Unable to determine the Git repository root.'
}

function Test-ContractSkipPath {
    param(
        [Parameter(Mandatory)]
        [string]$RelativePath
    )

    $normalized = ($RelativePath -replace '\\', '/')
    $skipPrefixes = @(
        '.git/',
        'node_modules/',
        'vendor/',
        'dist/',
        'coverage/',
        '.expo/',
        'work/tools/',
        'ai-tooling/work/',
        'ai-tooling/skills-external/',
        'ai-tooling/tests/fixtures/',
        '.ai/retro/',
        '.ai/review-history/'
    )

    foreach ($prefix in $skipPrefixes) {
        if ($normalized.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }

    if ($normalized -match '(^|/)(node_modules|vendor|dist|coverage)/') {
        return $true
    }

    return $false
}

function Get-ContractRelativePath {
    param(
        [Parameter(Mandatory)]
        [string]$RootPath,

        [Parameter(Mandatory)]
        [string]$FullPath
    )

    return (([System.IO.Path]::GetRelativePath($RootPath, $FullPath)) -replace '\\', '/')
}

function Remove-MarkdownCodeFences {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Content
    )

    return [regex]::Replace($Content, '(?ms)^```.*?^```', '')
}

function Get-ContractMarkdownLinkTargets {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Content
    )

    $stripped = Remove-MarkdownCodeFences -Content $Content
    $targets = @()

    foreach ($match in [regex]::Matches($stripped, '\]\(([^)\s]+)\)')) {
        $target = $match.Groups[1].Value

        if ($target -match '^(?:[a-z][a-z0-9+.-]*:|//|#)') {
            continue
        }

        $target = ($target -split '#')[0]

        if ([string]::IsNullOrWhiteSpace($target)) {
            continue
        }

        $targets += $target
    }

    return @($targets | Sort-Object -Unique)
}

function Test-ContractLinkResolves {
    param(
        [Parameter(Mandatory)]
        [string]$RootPath,

        [Parameter(Mandatory)]
        [string]$MarkdownFullPath,

        [Parameter(Mandatory)]
        [string]$Target
    )

    try {
        $fromFile = [System.IO.Path]::GetFullPath(
            (Join-Path -Path (Split-Path -Parent $MarkdownFullPath) -ChildPath $Target)
        )

        if (Test-Path -LiteralPath $fromFile) {
            return $true
        }

        $fromRoot = [System.IO.Path]::GetFullPath(
            (Join-Path -Path $RootPath -ChildPath $Target)
        )

        return (Test-Path -LiteralPath $fromRoot)
    }
    catch {
        return $false
    }
}

function Test-ContractIsJavaScriptTestFile {
    param(
        [Parameter(Mandatory)]
        [string]$RelativePath
    )

    $normalized = ($RelativePath -replace '\\', '/')

    if ($normalized -notmatch '\.(?:[cm]?js|tsx?)$') {
        return $false
    }

    return (
        $normalized -match '(^|/)(__tests__|tests?|specs?)/' -or
        $normalized -match '\.(?:test|spec)\.(?:[cm]?js|tsx?)$'
    )
}

function Test-ContractIsScriptOrTestFile {
    param(
        [Parameter(Mandatory)]
        [string]$RelativePath
    )

    $normalized = ($RelativePath -replace '\\', '/')

    if ($normalized -match '\.(?:ps1|psm1|sh|bash|zsh|py|rb|[cm]?js|tsx?)$') {
        if (Test-ContractIsJavaScriptTestFile -RelativePath $normalized) {
            return $true
        }

        if ($normalized -match '(^|/)(scripts?|tests?|specs?|__tests__)/') {
            return $true
        }

        if ($normalized -match '\.(?:ps1|psm1|sh|bash)$') {
            return $true
        }
    }

    return $false
}

function Get-AiToolingRepoContractFindings {
    param(
        [Parameter(Mandatory)]
        [string]$RootPath
    )

    $findings = New-Object System.Collections.Generic.List[string]
    $rootFull = [System.IO.Path]::GetFullPath($RootPath)

    $files = @(
        Get-ChildItem -LiteralPath $rootFull -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object {
                $relative = Get-ContractRelativePath -RootPath $rootFull -FullPath $_.FullName
                -not (Test-ContractSkipPath -RelativePath $relative)
            }
    )

    foreach ($file in $files) {
        $relative = Get-ContractRelativePath -RootPath $rootFull -FullPath $file.FullName
        $extension = $file.Extension.ToLowerInvariant()

        if ($extension -eq '.md') {
            $content = Get-Content -LiteralPath $file.FullName -Raw -ErrorAction SilentlyContinue

            if ($null -eq $content) {
                continue
            }

            foreach ($target in Get-ContractMarkdownLinkTargets -Content $content) {
                if (-not (Test-ContractLinkResolves -RootPath $rootFull -MarkdownFullPath $file.FullName -Target $target)) {
                    $findings.Add("broken markdown link in ${relative}: $target")
                }
            }
        }

        if (Test-ContractIsJavaScriptTestFile -RelativePath $relative) {
            $content = Get-Content -LiteralPath $file.FullName -Raw -ErrorAction SilentlyContinue

            if ($null -ne $content -and $content -match '(?i)\bargs\.map\(\s*String\s*\)') {
                $findings.Add("args.map(String) masks object values in ${relative}")
            }
        }

        if (Test-ContractIsScriptOrTestFile -RelativePath $relative) {
            $lines = @(Get-Content -LiteralPath $file.FullName -ErrorAction SilentlyContinue)

            for ($i = 0; $i -lt $lines.Count; $i++) {
                $line = $lines[$i]

                if ($line -match '^\s*#') {
                    continue
                }

                if ($line -match 'exited with code') {
                    continue
                }

                if ($line -match '(?:^|[\s&])git(?:\s+-C\s+\S+)?\s+check-ignore\b' -and $line -notmatch '--no-index') {
                    $findings.Add("git check-ignore without --no-index in ${relative}:$($i + 1)")
                }
            }
        }
    }

    $summaryPath = Join-Path -Path $rootFull -ChildPath '.ai/ai-prompt-summary.md'

    if (Test-Path -LiteralPath $summaryPath -PathType Leaf) {
        $summaryBytes = [System.IO.File]::ReadAllBytes($summaryPath)
        $summaryText = [System.IO.File]::ReadAllText($summaryPath, [System.Text.Encoding]::UTF8)
        $summaryLines = @($summaryText -split '\r?\n')

        if ($summaryText.EndsWith("`n") -and $summaryLines.Count -gt 0 -and [string]::IsNullOrEmpty($summaryLines[-1])) {
            $summaryLines = $summaryLines[0..($summaryLines.Count - 2)]
        }

        if ($summaryLines.Count -gt 100) {
            $findings.Add(".ai/ai-prompt-summary.md has $($summaryLines.Count) lines; budget is 100")
        }

        if ($summaryBytes.Length -gt 6KB) {
            $findings.Add(".ai/ai-prompt-summary.md is $($summaryBytes.Length) bytes; budget is 6144")
        }
    }

    return @($findings)
}

$isDotSourced = $MyInvocation.InvocationName -eq '.' -or $MyInvocation.Line -match '^\s*\.\s+'

if (-not $isDotSourced) {
    $resolvedRoot = Resolve-ContractRoot -ExplicitRoot $Root
    $findings = @(Get-AiToolingRepoContractFindings -RootPath $resolvedRoot)

    if ($findings.Count -eq 0) {
        Write-Host 'Repository contract checks PASSED.'
        exit 0
    }

    foreach ($finding in $findings) {
        Write-Host "FAIL  $finding"
    }

    Write-Host "Repository contract checks FAILED ($($findings.Count))."
    exit 1
}
