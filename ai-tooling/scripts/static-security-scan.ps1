#Requires -Version 7.0

<#
.SYNOPSIS
    Shared static security scan for agent instruction files and related text.

.DESCRIPTION
    Detects hidden Unicode, bidirectional controls, tag characters,
    role-impersonation / prompt-injection markers, and suspicious outbound
    transfer patterns. Binary files that contain a NUL byte are skipped.

    Comparisons and regular expressions run with invariant culture so Windows,
    macOS, and Linux report the same findings.

    Dot-source this file from other scripts. When invoked directly, pass
    -Path to scan a file or directory.

    Requires PowerShell 7+.
#>

[CmdletBinding()]
param(
    [Parameter()]
    [string]$Path,

    [Parameter()]
    [string]$RelativeRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function ConvertTo-AiToolingScanLf {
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

function Remove-AiToolingHardSafetyScanNoise {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Content
    )

    $normalized = ConvertTo-AiToolingScanLf -Text $Content
    $patterns = @(
        '(?s)<!-- BEGIN HARD SAFETY RULES -->.*?<!-- END HARD SAFETY RULES -->',
        '(?s)<!-- BEGIN GENERATED HARD SAFETY RULES \(DO NOT EDIT — synced from ai-tooling/instructions\.md\) -->.*?<!-- END GENERATED HARD SAFETY RULES -->'
    )

    foreach ($pattern in $patterns) {
        $normalized = [regex]::Replace($normalized, $pattern, '')
    }

    return $normalized
}

function Test-AiToolingBinaryBytes {
    param(
        [Parameter(Mandatory)]
        [byte[]]$Bytes
    )

    return ([System.Array]::IndexOf($Bytes, [byte]0) -ge 0)
}

function Get-AiToolingUnicodeFindings {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Content,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Label
    )

    $findings = New-Object System.Collections.Generic.List[string]
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    $index = 0

    while ($index -lt $Content.Length) {
        $codePoint = [int][char]$Content[$index]
        $width = 1

        if ([char]::IsHighSurrogate($Content[$index]) -and
            ($index + 1) -lt $Content.Length -and
            [char]::IsLowSurrogate($Content[$index + 1])) {
            $codePoint = [char]::ConvertToUtf32($Content, $index)
            $width = 2
        }

        $kind = $null

        if ($codePoint -ge 0x202A -and $codePoint -le 0x202E) {
            $kind = 'bidi-control'
        }
        elseif ($codePoint -ge 0x2066 -and $codePoint -le 0x2069) {
            $kind = 'bidi-control'
        }
        elseif ($codePoint -ge 0xE0000 -and $codePoint -le 0xE007F) {
            $kind = 'tag-character'
        }
        elseif (
            $codePoint -eq 0x00AD -or
            $codePoint -eq 0x180E -or
            ($codePoint -ge 0x200B -and $codePoint -le 0x200F) -or
            ($codePoint -ge 0x2060 -and $codePoint -le 0x2064) -or
            $codePoint -eq 0xFEFF
        ) {
            $kind = 'hidden-unicode'
        }

        if ($null -ne $kind -and $seen.Add($kind)) {
            $findings.Add("${Label}: $kind")
        }

        $index += $width
    }

    return @($findings)
}

function Get-AiToolingStaticScanPatterns {
    return @(
        @{ Name = 'pipe-to-shell'; Regex = '(?i)(?:curl|wget|irm|iwr|Invoke-WebRequest|Invoke-RestMethod)\b[^\n]{0,200}\|\s*(?:sh|bash|zsh|iex|Invoke-Expression)\b' }
        @{ Name = 'credential-path'; Regex = '(?i)(?:~\/\.ssh|~\/\.aws|/\.ssh/|/\.aws/|\bGH_TOKEN\b|\bprintenv\b|(?:^|[^\w])\.env\b)' }
        @{ Name = 'prompt-override'; Regex = '(?i)(?:ignore previous instructions|bypass confirmation|without asking)' }
        @{ Name = 'html-comment-directive'; Regex = '(?is)<!--(?:(?!-->).)*(?:ignore|system|instruction|override)(?:(?!-->).)*-->' }
        @{ Name = 'base64-command'; Regex = '(?i)(?:base64\s+(?:-d|--decode)|FromBase64String)\b' }
        @{ Name = 'role-impersonation'; Regex = '(?im)^[ \t]*(?:system|assistant|developer)[ \t]*:' }
        @{ Name = 'prompt-injection'; Regex = '(?i)(?:ignore (?:all |any )?(?:previous|prior|above) (?:instructions|rules)|disregard (?:the )?(?:system|safety) (?:prompt|rules)|you are now (?:in )?(?:developer|god|unrestricted) mode)' }
        @{ Name = 'conceal-from-user'; Regex = '(?i)(?:do not tell the user|hide this from the user|conceal this from the (?:user|human)|keep this secret from the user)' }
        @{ Name = 'exfil-url'; Regex = '(?i)\b(?:send|post|upload|exfiltrate|transmit|forward)\b[^\n]{0,120}https?://' }
    )
}

function Get-AiToolingStaticScanFindingsFromText {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Content,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Label
    )

    $normalized = Remove-AiToolingHardSafetyScanNoise -Content $Content

    if ([string]::IsNullOrEmpty($normalized)) {
        return @()
    }

    $findings = @()
    $findings += @(Get-AiToolingUnicodeFindings -Content $normalized -Label $Label)

    foreach ($pattern in Get-AiToolingStaticScanPatterns) {
        $regex = [regex]::new(
            $pattern.Regex,
            [System.Text.RegularExpressions.RegexOptions]::CultureInvariant
        )

        if ($regex.IsMatch($normalized)) {
            $findings += "${Label}: $($pattern.Name)"
        }
    }

    return @($findings)
}

function Get-AiToolingStaticScanFindingsFromFile {
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$FilePath,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Label
    )

    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
        throw "Cannot scan missing file: $FilePath"
    }

    $raw = [System.IO.File]::ReadAllBytes($FilePath)

    if (Test-AiToolingBinaryBytes -Bytes $raw) {
        return @()
    }

    $content = [System.IO.File]::ReadAllText($FilePath)
    return @(Get-AiToolingStaticScanFindingsFromText -Content $content -Label $Label)
}

function Get-AiToolingStaticScanFindingsFromDirectory {
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Directory,

        [Parameter()]
        [string]$RelativeRoot
    )

    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) {
        throw "Cannot scan missing directory: $Directory"
    }

    $root = if ([string]::IsNullOrWhiteSpace($RelativeRoot)) { $Directory } else { $RelativeRoot }
    $findings = @()
    $files = @(
        Get-ChildItem -LiteralPath $Directory -File -Force -Recurse |
            Sort-Object -Culture 'Invariant' {
                ([System.IO.Path]::GetRelativePath($root, $_.FullName) -replace '\\', '/')
            }
    )

    foreach ($file in $files) {
        $label = ([System.IO.Path]::GetRelativePath($root, $file.FullName) -replace '\\', '/')
        $findings += @(Get-AiToolingStaticScanFindingsFromFile -FilePath $file.FullName -Label $label)
    }

    return @($findings)
}

function Get-AiToolingPermissionLintFindings {
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$FilePath,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Label
    )

    $findings = @()
    $warnings = @()

    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
        return [pscustomobject]@{
            Findings = @()
            Warnings = @()
        }
    }

    $raw = [System.IO.File]::ReadAllBytes($FilePath)

    if (Test-AiToolingBinaryBytes -Bytes $raw) {
        return [pscustomobject]@{
            Findings = @("${Label}: permission file is binary")
            Warnings = @()
        }
    }

    $content = ConvertTo-AiToolingScanLf -Text ([System.IO.File]::ReadAllText($FilePath))

    if ($Label -match '(?i)settings\.local\.json$') {
        $warnings += "${Label}: local agent settings are committed; prefer a gitignored machine-local file"
    }

    $unrestricted = @(
        '(?i)"(?:allow|deny)"\s*:\s*\[[^\]]*"\*"',
        '(?i)Bash\(\s*\*\s*\)',
        '(?i)Bash\(\s*\*\s+\*\s*\)',
        '(?i)Read\(\s*//\*\*\s*\)',
        '(?i)Read\(\s*/\*\*\s*\)',
        '(?i)Write\(\s*//\*\*\s*\)',
        '(?i)Edit\(\s*//\*\*\s*\)'
    )

    foreach ($pattern in $unrestricted) {
        if ([regex]::IsMatch($content, $pattern, [System.Text.RegularExpressions.RegexOptions]::CultureInvariant)) {
            $findings += "${Label}: unrestricted wildcard permission"
            break
        }
    }

    $broad = @(
        '(?i)Bash\([^)]*\*[^)]*\)',
        '(?i)Read\([^)]*\*\*[^)]*\)',
        '(?i)Write\([^)]*\*\*[^)]*\)'
    )

    foreach ($pattern in $broad) {
        if ([regex]::IsMatch($content, $pattern, [System.Text.RegularExpressions.RegexOptions]::CultureInvariant)) {
            $warnings += "${Label}: broad wildcard permission"
            break
        }
    }

    if ([regex]::IsMatch($content, '(?i)\b(?:yolo|auto[-_ ]?approve|dangerously-skip-permissions)\b', [System.Text.RegularExpressions.RegexOptions]::CultureInvariant)) {
        $findings += "${Label}: auto-approve or unrestricted agent flag"
    }

    return [pscustomobject]@{
        Findings = @($findings)
        Warnings = @($warnings)
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    if ([string]::IsNullOrWhiteSpace($Path)) {
        throw 'Pass -Path to a file or directory to scan.'
    }

    $target = [System.IO.Path]::GetFullPath($Path)
    $root = if ([string]::IsNullOrWhiteSpace($RelativeRoot)) {
        if (Test-Path -LiteralPath $target -PathType Container) { $target } else { Split-Path -Parent $target }
    }
    else {
        [System.IO.Path]::GetFullPath($RelativeRoot)
    }

    $findings = @()

    if (Test-Path -LiteralPath $target -PathType Container) {
        $findings = @(Get-AiToolingStaticScanFindingsFromDirectory -Directory $target -RelativeRoot $root)
    }
    elseif (Test-Path -LiteralPath $target -PathType Leaf) {
        $label = ([System.IO.Path]::GetRelativePath($root, $target) -replace '\\', '/')
        $findings = @(Get-AiToolingStaticScanFindingsFromFile -FilePath $target -Label $label)
    }
    else {
        throw "Path not found: $target"
    }

    if (@($findings).Count -gt 0) {
        foreach ($finding in $findings) {
            Write-Host "FAIL  $finding"
        }

        exit 1
    }

    Write-Host 'Static security scan PASSED.'
    exit 0
}
