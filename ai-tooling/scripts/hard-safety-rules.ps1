#Requires -Version 7.0

<#
.SYNOPSIS
    Shared extract, sync and compare helpers for the canonical hard-safety-rules
    block.

.DESCRIPTION
    ai-tooling/instructions.md (or ai-tooling/core/instructions.md in a
    consuming repository) is the only human-edited source of the hard safety
    rules. Adapters that do not reliably expand `@` imports at load time
    receive a generated copy of that block.

    setup-ai-tooling.ps1, update-ai-tooling.ps1 and validate-ai-tooling.ps1
    all dot-source this file so extraction, marker text and LF comparison
    stay identical.

    Comparisons normalize CRLF to LF so Windows, macOS and Linux agree.

    Requires PowerShell 7+.
#>

Set-StrictMode -Version Latest

$script:HardSafetyCanonicalBegin = '<!-- BEGIN HARD SAFETY RULES -->'
$script:HardSafetyCanonicalEnd = '<!-- END HARD SAFETY RULES -->'
$script:HardSafetyGeneratedBegin = '<!-- BEGIN GENERATED HARD SAFETY RULES (DO NOT EDIT — synced from ai-tooling/instructions.md) -->'
$script:HardSafetyGeneratedEnd = '<!-- END GENERATED HARD SAFETY RULES -->'

# Adapters whose tools expand `@path` at load time. They keep the import and
# do not receive a generated copy of the hard-safety-rules block.
$script:HardSafetyAtExpandingAdapters = @(
    'CLAUDE.md',
    'GEMINI.md'
)

# Adapters that do not reliably expand `@` at load time. Each present file
# must carry the generated block, kept in sync with the canonical source.
$script:HardSafetyInlineAdapters = @(
    'AGENTS.md',
    '.github/copilot-instructions.md',
    '.cursor/rules/ai-tooling.mdc',
    '.windsurf/rules/ai-tooling.md'
)

function ConvertTo-AiToolingLf {
    param(
        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Text
    )

    if ($null -eq $Text) {
        return ''
    }

    return ($Text -replace "`r`n", "`n" -replace "`r", "`n")
}

function Get-AiToolingRepoPath {
    param(
        [Parameter(Mandatory)]
        [string]$Root,

        [Parameter(Mandatory)]
        [string]$RelativePath
    )

    $path = $Root

    foreach ($part in ($RelativePath -split '/')) {
        $path = Join-Path -Path $path -ChildPath $part
    }

    return $path
}

function Get-AiToolingCanonicalInstructionsRelativePath {
    param(
        [Parameter(Mandatory)]
        [string]$Root
    )

    $sourceRelative = 'ai-tooling/instructions.md'
    $sourcePath = Get-AiToolingRepoPath -Root $Root -RelativePath $sourceRelative

    if (Test-Path -LiteralPath $sourcePath -PathType Leaf) {
        return $sourceRelative
    }

    $coreRelative = 'ai-tooling/core/instructions.md'
    $corePath = Get-AiToolingRepoPath -Root $Root -RelativePath $coreRelative

    if (Test-Path -LiteralPath $corePath -PathType Leaf) {
        return $coreRelative
    }

    throw @"
Canonical instructions were not found.

Looked for:
  $sourceRelative
  $coreRelative

The hard-safety-rules block is defined in the canonical instructions file.
"@
}

function Read-AiToolingTextFile {
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "File not found: $Path"
    }

    $raw = [System.IO.File]::ReadAllText($Path)
    return (ConvertTo-AiToolingLf -Text $raw)
}

function Get-AiToolingMarkerCount {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Content,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Marker
    )

    $count = 0
    $index = 0

    while ($true) {
        $found = $Content.IndexOf($Marker, $index, [System.StringComparison]::Ordinal)

        if ($found -lt 0) {
            return $count
        }

        $count++
        $index = $found + $Marker.Length
    }
}

function Get-AiToolingMarkedBlock {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Content,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$BeginMarker,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$EndMarker,

        [Parameter(Mandatory)]
        [string]$SourceLabel
    )

    $normalized = ConvertTo-AiToolingLf -Text $Content
    $beginCount = Get-AiToolingMarkerCount -Content $normalized -Marker $BeginMarker
    $endCount = Get-AiToolingMarkerCount -Content $normalized -Marker $EndMarker

    if ($beginCount -eq 0 -and $endCount -eq 0) {
        throw "$SourceLabel is missing the hard-safety-rules markers '$BeginMarker' and '$EndMarker'."
    }

    if ($beginCount -eq 0) {
        throw "$SourceLabel is missing the start marker '$BeginMarker'."
    }

    if ($endCount -eq 0) {
        throw "$SourceLabel is missing the end marker '$EndMarker'."
    }

    if ($beginCount -ne 1 -or $endCount -ne 1) {
        throw "$SourceLabel has malformed hard-safety-rules markers: expected exactly one '$BeginMarker' and one '$EndMarker' (found $beginCount start marker(s) and $endCount end marker(s))."
    }

    $beginIndex = $normalized.IndexOf($BeginMarker, [System.StringComparison]::Ordinal)
    $endIndex = $normalized.IndexOf($EndMarker, [System.StringComparison]::Ordinal)
    $innerStart = $beginIndex + $BeginMarker.Length

    if ($endIndex -lt $innerStart) {
        throw "$SourceLabel has malformed hard-safety-rules markers: '$EndMarker' appears before or overlaps with '$BeginMarker'."
    }

    if ($innerStart -lt $normalized.Length -and $normalized[$innerStart] -eq "`n") {
        $innerStart++
    }

    $inner = $normalized.Substring($innerStart, $endIndex - $innerStart).TrimEnd("`n")

    if ([string]::IsNullOrWhiteSpace($inner)) {
        throw "$SourceLabel has an empty hard-safety-rules block between '$BeginMarker' and '$EndMarker'."
    }

    return [pscustomobject]@{
        BeginIndex = $beginIndex
        EndIndex   = $endIndex
        EndLength  = $EndMarker.Length
        Inner      = $inner
        Content    = $normalized
    }
}

function Get-AiToolingCanonicalHardSafetyRules {
    param(
        [Parameter(Mandatory)]
        [string]$Root
    )

    $relative = Get-AiToolingCanonicalInstructionsRelativePath -Root $Root
    $path = Get-AiToolingRepoPath -Root $Root -RelativePath $relative
    $content = Read-AiToolingTextFile -Path $path
    $block = Get-AiToolingMarkedBlock `
        -Content $content `
        -BeginMarker $script:HardSafetyCanonicalBegin `
        -EndMarker $script:HardSafetyCanonicalEnd `
        -SourceLabel $relative

    return [pscustomobject]@{
        RelativePath = $relative
        Inner        = $block.Inner
        Generated    = New-AiToolingGeneratedHardSafetyRulesBlock -Inner $block.Inner
    }
}

function New-AiToolingGeneratedHardSafetyRulesBlock {
    param(
        [Parameter(Mandatory)]
        [string]$Inner
    )

    $normalizedInner = (ConvertTo-AiToolingLf -Text $Inner).TrimEnd("`n")

    return @(
        $script:HardSafetyGeneratedBegin
        $normalizedInner
        $script:HardSafetyGeneratedEnd
    ) -join "`n"
}

function Get-AiToolingGeneratedHardSafetyRulesFromAdapter {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Content,

        [Parameter(Mandatory)]
        [string]$AdapterRelativePath
    )

    return Get-AiToolingMarkedBlock `
        -Content $Content `
        -BeginMarker $script:HardSafetyGeneratedBegin `
        -EndMarker $script:HardSafetyGeneratedEnd `
        -SourceLabel $AdapterRelativePath
}

function Test-AiToolingGeneratedHardSafetyRulesMatch {
    param(
        [Parameter(Mandatory)]
        [string]$AdapterContent,

        [Parameter(Mandatory)]
        [string]$ExpectedInner,

        [Parameter(Mandatory)]
        [string]$AdapterRelativePath
    )

    $extracted = Get-AiToolingGeneratedHardSafetyRulesFromAdapter `
        -Content $AdapterContent `
        -AdapterRelativePath $AdapterRelativePath

    $actualInner = ConvertTo-AiToolingLf -Text $extracted.Inner
    $expected = ConvertTo-AiToolingLf -Text $ExpectedInner

    if ($actualInner -cne $expected) {
        throw "$AdapterRelativePath generated hard-safety-rules block has drifted from the canonical instructions (byte-for-byte LF comparison failed). Rerun setup-ai-tooling.ps1 or update-ai-tooling.ps1 to restore it."
    }

    return $true
}

function Set-AiToolingGeneratedHardSafetyRules {
    param(
        [Parameter(Mandatory)]
        [string]$Root,

        [Parameter(Mandatory)]
        [string]$AdapterRelativePath,

        [Parameter(Mandatory)]
        [string]$GeneratedBlock
    )

    $path = Get-AiToolingRepoPath -Root $Root -RelativePath $AdapterRelativePath

    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        return [pscustomobject]@{
            RelativePath = $AdapterRelativePath
            Action       = 'MISSING'
        }
    }

    $existing = Read-AiToolingTextFile -Path $path
    $beginCount = Get-AiToolingMarkerCount -Content $existing -Marker $script:HardSafetyGeneratedBegin
    $endCount = Get-AiToolingMarkerCount -Content $existing -Marker $script:HardSafetyGeneratedEnd
    $normalizedBlock = ConvertTo-AiToolingLf -Text $GeneratedBlock

    if ($beginCount -eq 0 -and $endCount -eq 0) {
        $prefix = $existing.TrimEnd("`n")
        $updated = if ([string]::IsNullOrEmpty($prefix)) {
            $normalizedBlock + "`n"
        }
        else {
            $prefix + "`n`n" + $normalizedBlock + "`n"
        }

        [System.IO.File]::WriteAllText(
            $path,
            $updated,
            [System.Text.UTF8Encoding]::new($false)
        )

        return [pscustomobject]@{
            RelativePath = $AdapterRelativePath
            Action       = 'INSERT'
        }
    }

    $current = Get-AiToolingGeneratedHardSafetyRulesFromAdapter `
        -Content $existing `
        -AdapterRelativePath $AdapterRelativePath

    $endExclusive = $current.EndIndex + $current.EndLength

    if ($current.EndIndex -lt ($current.BeginIndex + $script:HardSafetyGeneratedBegin.Length) -or $endExclusive -lt $current.BeginIndex) {
        throw "$AdapterRelativePath has malformed hard-safety-rules markers: '$($script:HardSafetyGeneratedEnd)' appears before or overlaps with '$($script:HardSafetyGeneratedBegin)'."
    }

    if ($endExclusive -lt $existing.Length -and $existing[$endExclusive] -eq "`n") {
        $endExclusive++
    }

    $currentRegion = $existing.Substring($current.BeginIndex, $endExclusive - $current.BeginIndex).TrimEnd("`n")

    if ($currentRegion -ceq $normalizedBlock) {
        return [pscustomobject]@{
            RelativePath = $AdapterRelativePath
            Action       = 'EXISTS'
        }
    }

    $updated = $existing.Substring(0, $current.BeginIndex) + $normalizedBlock + "`n" + $existing.Substring($endExclusive)

    [System.IO.File]::WriteAllText(
        $path,
        $updated,
        [System.Text.UTF8Encoding]::new($false)
    )

    return [pscustomobject]@{
        RelativePath = $AdapterRelativePath
        Action       = 'UPDATE'
    }
}

function Sync-AiToolingHardSafetyRules {
    param(
        [Parameter(Mandatory)]
        [string]$Root,

        [switch]$PassThru
    )

    $canonical = Get-AiToolingCanonicalHardSafetyRules -Root $Root
    $results = @()

    foreach ($relative in $script:HardSafetyInlineAdapters) {
        $result = Set-AiToolingGeneratedHardSafetyRules `
            -Root $Root `
            -AdapterRelativePath $relative `
            -GeneratedBlock $canonical.Generated

        $results += $result

        switch ($result.Action) {
            'INSERT' { Write-Host "UPDATE      $relative (inserted generated hard safety rules)" }
            'UPDATE' { Write-Host "UPDATE      $relative (refreshed generated hard safety rules)" }
            'EXISTS' { Write-Host "EXISTS      $relative (generated hard safety rules)" }
            'MISSING' { Write-Host "SKIP        $relative (adapter not present)" }
        }
    }

    if ($PassThru) {
        return $results
    }
}
