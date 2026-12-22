#Requires -Version 7.0

<#
.SYNOPSIS
    Fixture tests for repository contract checks.

.DESCRIPTION
    Proves that broken Markdown links, invalid-character link targets,
    args.map(String) in tests, git check-ignore without --no-index, an
    oversized prompt summary, and a UTF-8 BOM prompt summary are handled,
    and that a clean fixture passes. Requires PowerShell 7+.
#>

[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$helper = Join-Path -Path $PSScriptRoot -ChildPath 'check-repo-contracts.ps1'

if (-not (Test-Path -LiteralPath $helper -PathType Leaf)) {
    throw "Missing helper: $helper"
}

. $helper

$fixtureRoot = Join-Path -Path (Split-Path -Parent $PSScriptRoot) -ChildPath 'tests'
$fixtureRoot = Join-Path -Path $fixtureRoot -ChildPath 'fixtures'
$fixtureRoot = Join-Path -Path $fixtureRoot -ChildPath 'repo-contracts'

$failures = 0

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
    }
    else {
        Write-Host "FAIL  $Message"
        $script:failures++
    }
}

function Get-FixtureFindings {
    param(
        [Parameter(Mandatory)]
        [string]$Name
    )

    $path = Join-Path -Path $fixtureRoot -ChildPath $Name
    return @(Get-AiToolingRepoContractFindings -RootPath $path)
}

$clean = @(Get-FixtureFindings -Name 'clean')
Assert-True -Condition ($clean.Count -eq 0) -Message 'clean fixture produces no findings'

$broken = @(Get-FixtureFindings -Name 'broken-link')
Assert-True -Condition (($broken -join '; ') -like '*broken markdown link*does-not-exist.md*') -Message 'broken Markdown link is reported'

$invalidLinkThrew = $false
$invalidLink = @()
try {
    $invalidLink = @(Get-FixtureFindings -Name 'invalid-link')
}
catch {
    $invalidLinkThrew = $true
}
Assert-True -Condition (-not $invalidLinkThrew) -Message 'invalid-character Markdown link does not crash the checker'
Assert-True -Condition (($invalidLink -join '; ') -like '*broken markdown link*missing-*.md*') -Message 'invalid-character Markdown link is reported as unresolved'

$mapString = @(Get-FixtureFindings -Name 'map-string')
Assert-True -Condition (($mapString -join '; ') -like '*args.map(String)*') -Message 'args.map(String) in a test is reported'

$checkIgnore = @(Get-FixtureFindings -Name 'check-ignore')
Assert-True -Condition (($checkIgnore -join '; ') -like '*git check-ignore without --no-index*') -Message 'git check-ignore without --no-index is reported'

$budget = @(Get-FixtureFindings -Name 'prompt-budget')
Assert-True -Condition (($budget -join '; ') -like '*ai-prompt-summary.md has*lines*') -Message 'prompt summary over 100 lines is reported'

$bomSummary = Join-Path -Path $fixtureRoot -ChildPath 'prompt-bom'
$bomSummary = Join-Path -Path $bomSummary -ChildPath '.ai'
$bomSummary = Join-Path -Path $bomSummary -ChildPath 'ai-prompt-summary.md'
$bomBytes = [System.IO.File]::ReadAllBytes($bomSummary)
$bomText = [System.IO.File]::ReadAllText($bomSummary, [System.Text.Encoding]::UTF8)
Assert-True -Condition ($bomBytes.Length -ge 3 -and $bomBytes[0] -eq 0xEF -and $bomBytes[1] -eq 0xBB -and $bomBytes[2] -eq 0xBF) -Message 'BOM fixture starts with a UTF-8 BOM'
Assert-True -Condition (-not $bomText.StartsWith([char]0xFEFF)) -Message 'ReadAllText strips the UTF-8 BOM from the prompt summary'
$bomFindings = @(Get-FixtureFindings -Name 'prompt-bom')
Assert-True -Condition ($bomFindings.Count -eq 0) -Message 'UTF-8 BOM prompt summary within budget produces no findings'

if ($failures -gt 0) {
    Write-Host "Repository contract tests FAILED ($failures)."
    exit 1
}

Write-Host 'Repository contract tests PASSED.'
exit 0
