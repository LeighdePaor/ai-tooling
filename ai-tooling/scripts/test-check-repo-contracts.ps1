#Requires -Version 7.0

<#
.SYNOPSIS
    Fixture tests for repository contract checks.

.DESCRIPTION
    Proves that broken Markdown links, args.map(String) in tests,
    git check-ignore without --no-index, and an oversized prompt summary
    are reported, and that a clean fixture passes. Requires PowerShell 7+.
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

$mapString = @(Get-FixtureFindings -Name 'map-string')
Assert-True -Condition (($mapString -join '; ') -like '*args.map(String)*') -Message 'args.map(String) in a test is reported'

$checkIgnore = @(Get-FixtureFindings -Name 'check-ignore')
Assert-True -Condition (($checkIgnore -join '; ') -like '*git check-ignore without --no-index*') -Message 'git check-ignore without --no-index is reported'

$budget = @(Get-FixtureFindings -Name 'prompt-budget')
Assert-True -Condition (($budget -join '; ') -like '*ai-prompt-summary.md has*lines*') -Message 'prompt summary over 100 lines is reported'

if ($failures -gt 0) {
    Write-Host "Repository contract tests FAILED ($failures)."
    exit 1
}

Write-Host 'Repository contract tests PASSED.'
exit 0
