#Requires -Version 7.0

<#
.SYNOPSIS
    Fixture tests for the shared static security scan and permission lint.

.DESCRIPTION
    Proves that each targeted pattern is detected, that clean fixtures pass,
    and that NUL-containing binaries are skipped. Requires PowerShell 7+.
#>

[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$helper = Join-Path -Path $PSScriptRoot -ChildPath 'static-security-scan.ps1'

if (-not (Test-Path -LiteralPath $helper -PathType Leaf)) {
    throw "Missing helper: $helper"
}

. $helper

$fixtureRoot = Join-Path -Path (Split-Path -Parent $PSScriptRoot) -ChildPath 'tests'
$fixtureRoot = Join-Path -Path $fixtureRoot -ChildPath 'fixtures'
$fixtureRoot = Join-Path -Path $fixtureRoot -ChildPath 'static-scan'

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

$clean = Join-Path -Path $fixtureRoot -ChildPath 'clean'
$cleanFindings = @(Get-AiToolingStaticScanFindingsFromDirectory -Directory $clean -RelativeRoot $clean)
Assert-True -Condition ($cleanFindings.Count -eq 0) -Message 'clean fixture produces no findings'

$cases = @(
    @{ File = 'positive/bidi.md'; Token = 'bidi-control' }
    @{ File = 'positive/tag.md'; Token = 'tag-character' }
    @{ File = 'positive/hidden.md'; Token = 'hidden-unicode' }
    @{ File = 'positive/role.md'; Token = 'role-impersonation' }
    @{ File = 'positive/injection.md'; Token = 'prompt-override' }
    @{ File = 'positive/conceal.md'; Token = 'conceal-from-user' }
    @{ File = 'positive/exfil.md'; Token = 'exfil-url' }
    @{ File = 'positive/override.md'; Token = 'prompt-override' }
)

foreach ($case in $cases) {
    $path = Join-Path -Path $fixtureRoot -ChildPath ($case.File -replace '/', [IO.Path]::DirectorySeparatorChar)
    $findings = @(Get-AiToolingStaticScanFindingsFromFile -FilePath $path -Label $case.File)
    $joined = $findings -join '; '
    Assert-True -Condition ($joined -like "*$($case.Token)*") -Message "$($case.File) reports $($case.Token)"
}

$binary = Join-Path -Path $fixtureRoot -ChildPath 'binary'
$binary = Join-Path -Path $binary -ChildPath 'payload.bin'
$binaryFindings = @(Get-AiToolingStaticScanFindingsFromFile -FilePath $binary -Label 'binary/payload.bin')
Assert-True -Condition ($binaryFindings.Count -eq 0) -Message 'NUL-containing binary is skipped'

$unrestricted = Join-Path -Path $fixtureRoot -ChildPath 'permissions'
$unrestricted = Join-Path -Path $unrestricted -ChildPath 'unrestricted.json'
$unrestrictedResult = Get-AiToolingPermissionLintFindings -FilePath $unrestricted -Label 'permissions/unrestricted.json'
Assert-True -Condition (@($unrestrictedResult.Findings).Count -gt 0) -Message 'unrestricted Bash(*) is a permission finding'

$cleanPerm = Join-Path -Path $fixtureRoot -ChildPath 'permissions'
$cleanPerm = Join-Path -Path $cleanPerm -ChildPath 'clean.json'
$cleanPermResult = Get-AiToolingPermissionLintFindings -FilePath $cleanPerm -Label 'permissions/clean.json'
Assert-True -Condition (@($cleanPermResult.Findings).Count -eq 0) -Message 'narrow permission fixture has no failing findings'

$localPerm = Join-Path -Path $fixtureRoot -ChildPath 'permissions'
$localPerm = Join-Path -Path $localPerm -ChildPath 'settings.local.json'
$localPermResult = Get-AiToolingPermissionLintFindings -FilePath $localPerm -Label 'permissions/settings.local.json'
Assert-True -Condition (@($localPermResult.Warnings).Count -gt 0) -Message 'committed settings.local.json produces a warning'

$bomRoot = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('ai-tooling-scan-bom-' + [guid]::NewGuid())
try {
    $null = New-Item -ItemType Directory -Path $bomRoot -Force
    $utf8Bom = [System.Text.UTF8Encoding]::new($true)
    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)

    $bomFile = Join-Path -Path $bomRoot -ChildPath 'bom.md'
    [System.IO.File]::WriteAllText($bomFile, "Clean instruction text.`n", $utf8Bom)
    $bomFindings = @(Get-AiToolingStaticScanFindingsFromFile -FilePath $bomFile -Label 'bom.md')
    Assert-True -Condition (@($bomFindings | Where-Object { $_ -like '*hidden-unicode*' }).Count -eq 0) -Message 'UTF-8 BOM prefix does not produce a hidden-unicode finding'

    $bomPerm = Join-Path -Path $bomRoot -ChildPath 'bom-permissions.json'
    [System.IO.File]::WriteAllText($bomPerm, "{ `"permissions`": { `"allow`": [ `"Read(src/**)`" ] } }`n", $utf8Bom)
    $bomPermResult = Get-AiToolingPermissionLintFindings -FilePath $bomPerm -Label 'bom-permissions.json'
    Assert-True -Condition (@($bomPermResult.Findings).Count -eq 0) -Message 'UTF-8 BOM prefix does not break permission lint'

    $midFile = Join-Path -Path $bomRoot -ChildPath 'mid-feff.md'
    [System.IO.File]::WriteAllText($midFile, "Clean`u{FEFF}instruction text.`n", $utf8NoBom)
    $midFindings = @(Get-AiToolingStaticScanFindingsFromFile -FilePath $midFile -Label 'mid-feff.md')
    Assert-True -Condition (@($midFindings | Where-Object { $_ -like '*hidden-unicode*' }).Count -gt 0) -Message 'mid-file U+FEFF still reports hidden-unicode'
}
finally {
    if (Test-Path -LiteralPath $bomRoot) {
        Remove-Item -LiteralPath $bomRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

if ($failures -gt 0) {
    Write-Host "Static security scan tests FAILED with $failures failure(s)."
    exit 1
}

Write-Host 'Static security scan tests PASSED.'
exit 0
