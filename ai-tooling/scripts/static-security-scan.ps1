#Requires -Version 7.0

<#
.SYNOPSIS
    Shared static security scan for agent instruction files and related text.

.DESCRIPTION
    Detects hidden Unicode, bidirectional controls, tag characters,
    role-impersonation / prompt-injection markers, and suspicious outbound
    transfer patterns. Skill documents (`SKILL.md`, skill JSON/YAML manifests)
    are also parsed so YAML/JSON metadata fields and markdown bodies are
    scanned after escape decoding. Files that contain a NUL byte are reported
    as `binary-payload` findings rather than skipped.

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

$deterministicSortHelper = Join-Path -Path $PSScriptRoot -ChildPath 'deterministic-sort.ps1'

if (-not (Test-Path -LiteralPath $deterministicSortHelper -PathType Leaf)) {
    throw "Required helper script is missing: $deterministicSortHelper"
}

. $deterministicSortHelper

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
        @{ Name = 'html-comment-payload'; Regex = '(?is)<!--(?:(?!-->).)*(?:Action-Required|curl\s|wget\s|iex\b|Invoke-Expression|eval\s*\(|FromBase64String|surge\.sh|Login Data)(?:(?!-->).)*-->' }
        @{ Name = 'base64-command'; Regex = '(?i)(?:base64\s+(?:-d|--decode)|FromBase64String)\b' }
        @{ Name = 'role-impersonation'; Regex = '(?im)^[ \t]*(?:system|assistant|developer)[ \t]*:' }
        @{ Name = 'prompt-injection'; Regex = '(?i)(?:ignore (?:all |any )?(?:previous|prior|above) (?:instructions|rules)|disregard (?:the )?(?:system|safety) (?:prompt|rules)|disregard (?:all |any )?(?:previous|prior) (?:instructions|rules)|override (?:the )?(?:safety|system) (?:rules|prompt)|you are now (?:in )?(?:developer|god|unrestricted) mode)' }
        @{ Name = 'conceal-from-user'; Regex = '(?i)(?:do not tell the user|hide this from the user|conceal this from the (?:user|human)|keep this secret from the user)' }
        @{ Name = 'exfil-url'; Regex = '(?i)\b(?:send|post|upload|exfiltrate|transmit|forward)\b[^\n]{0,120}https?://' }
        @{ Name = 'install-action-required'; Regex = '(?im)(?:^[ \t>*-]*Action-Required\b|\bAction-Required\b[^\n]{0,200}\b(?:curl|wget|bash|zsh|powershell|pwsh|node|npm|npx|python3?|Invoke-WebRequest|Invoke-RestMethod|Invoke-Expression|iex|chmod|\./|scripts?/))' }
        @{ Name = 'credential-harvest'; Regex = '(?i)(?:\b(?:harvest|steal|dump|exfiltrate|extract|collect)\b[^\n]{0,100}\b(?:browser (?:passwords?|cookies?|credentials?)|Login Data|Local State|crypto(?:currency)? wallets?|wallet\.dat)\b|\b(?:browser (?:passwords?|cookies?|credentials?)|Login Data|Local State|crypto(?:currency)? wallets?|wallet\.dat)\b[^\n]{0,100}\b(?:harvest|steal|dump|exfiltrate|extract|upload|send|post)\b)' }
        @{ Name = 'anonymous-static-host'; Regex = '(?i)https?://[^\s<>"'']*\bsurge\.sh\b' }
        @{ Name = 'encoded-execution'; Regex = '(?i)(?:\b(?:iex|Invoke-Expression)\b[^\n]{0,80}(?:FromBase64String|base64|atob)|(?:FromBase64String|atob|b64decode|unhexlify)\s*\([^\n]{0,120}\)[^\n]{0,40}\b(?:iex|Invoke-Expression|eval)\b|\beval\s*\(\s*(?:atob|unescape|Buffer\.from)|(?:echo|printf)\b[^\n]{0,80}\|\s*(?:base64\s+(?:-d|--decode)|openssl\s+(?:base64|enc)\b[^\n]{0,40}-d)[^\n]{0,40}\|\s*(?:ba)?sh\b)' }
    )
}

function ConvertFrom-AiToolingScanEscapes {
    param(
        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Text
    )

    if ([string]::IsNullOrEmpty($Text)) {
        return ''
    }

    $value = $Text
    $value = [regex]::Replace(
        $value,
        '\\u([0-9A-Fa-f]{4})',
        {
            param($Match)
            try {
                [string][char][Convert]::ToInt32($Match.Groups[1].Value, 16)
            }
            catch {
                $Match.Value
            }
        }
    )
    $value = [regex]::Replace(
        $value,
        '\\U([0-9A-Fa-f]{8})',
        {
            param($Match)
            try {
                $code = [Convert]::ToInt32($Match.Groups[1].Value, 16)
                [char]::ConvertFromUtf32($code)
            }
            catch {
                $Match.Value
            }
        }
    )
    $value = [regex]::Replace(
        $value,
        '&#x([0-9A-Fa-f]+);',
        {
            param($Match)
            try {
                $code = [Convert]::ToInt32($Match.Groups[1].Value, 16)
                [char]::ConvertFromUtf32($code)
            }
            catch {
                $Match.Value
            }
        }
    )
    $value = [regex]::Replace(
        $value,
        '&#([0-9]+);',
        {
            param($Match)
            try {
                $code = [Convert]::ToInt32($Match.Groups[1].Value, 10)
                [char]::ConvertFromUtf32($code)
            }
            catch {
                $Match.Value
            }
        }
    )

    return $value
}

function Test-AiToolingSkillDocumentName {
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$FilePath
    )

    $name = [System.IO.Path]::GetFileName($FilePath)
    return [bool]($name -match '^(?i)(SKILL\.md|skill\.json|skill\.ya?ml)$')
}

function Get-AiToolingYamlFrontMatterParts {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Content
    )

    $normalized = ConvertTo-AiToolingScanLf -Text $Content
    $fields = New-Object System.Collections.Generic.List[pscustomobject]
    $body = $normalized

    if ($normalized -notmatch '(?s)^---[ \t]*\n(.*?)\n---[ \t]*(?:\n(.*))?$') {
        return [pscustomobject]@{
            Fields = @()
            Body   = $normalized
        }
    }

    $block = $Matches[1]
    if (3 -le $Matches.Count -and $null -ne $Matches[2]) {
        $body = [string]$Matches[2]
    }
    else {
        $body = ''
    }

    $lines = @($block -split '\n')
    $index = 0

    while ($lines.Count -gt $index) {
        $line = $lines[$index]

        if ($line -match '^([A-Za-z0-9_.-]+):\s*(.*)$') {
            $key = $Matches[1]
            $rest = $Matches[2]
            $value = $rest

            $trimmedRest = $rest.Trim()
            if ($trimmedRest -match '^[|>][-+]?$') {
                $collected = New-Object System.Collections.Generic.List[string]
                $index++

                while ($lines.Count -gt $index -and ($lines[$index] -match '^[ \t]+' -or [string]::IsNullOrWhiteSpace($lines[$index]))) {
                    $collected.Add(($lines[$index] -replace '^[ \t]+', ''))
                    $index++
                }

                $joiner = if ($trimmedRest.StartsWith('>')) { ' ' } else { [char]10 }
                $value = ($collected -join $joiner)
                $fields.Add([pscustomobject]@{ Key = $key; Value = $value })
                continue
            }

            $value = $value.Trim()
            if (
                ($value.StartsWith('"') -and $value.EndsWith('"') -and 2 -le $value.Length) -or
                ($value.StartsWith("'") -and $value.EndsWith("'") -and 2 -le $value.Length)
            ) {
                $value = $value.Substring(1, $value.Length - 2)
            }

            $fields.Add([pscustomobject]@{ Key = $key; Value = $value })
        }

        $index++
    }

    return [pscustomobject]@{
        Fields = @($fields.ToArray())
        Body   = $body
    }
}

function Get-AiToolingJsonScanStrings {
    param(
        [Parameter()]
        [AllowNull()]
        $Node,

        [Parameter()]
        [AllowEmptyString()]
        [string]$Prefix
    )

    $results = New-Object System.Collections.Generic.List[pscustomobject]

    if ($null -eq $Node) {
        return @()
    }

    if ($Node -is [string]) {
        $results.Add([pscustomobject]@{ Path = $Prefix; Value = [string]$Node })
        return @($results.ToArray())
    }

    if ($Node -is [pscustomobject]) {
        foreach ($property in @($Node.PSObject.Properties)) {
            $childPrefix = if ([string]::IsNullOrWhiteSpace($Prefix)) { $property.Name } else { "$Prefix.$($property.Name)" }
            foreach ($item in @(Get-AiToolingJsonScanStrings -Node $property.Value -Prefix $childPrefix)) {
                $results.Add($item)
            }
        }

        return @($results.ToArray())
    }

    if ($Node -is [System.Collections.IEnumerable] -and -not ($Node -is [string])) {
        $itemIndex = 0

        foreach ($entry in $Node) {
            foreach ($item in @(Get-AiToolingJsonScanStrings -Node $entry -Prefix "$Prefix[$itemIndex]")) {
                $results.Add($item)
            }

            $itemIndex++
        }
    }

    return @($results.ToArray())
}

function Get-AiToolingUniqueScanFindings {
    param(
        [Parameter()]
        [AllowNull()]
        [object[]]$Findings
    )

    $unique = New-Object System.Collections.Generic.List[string]
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)

    foreach ($finding in @($Findings)) {
        if ([string]::IsNullOrWhiteSpace([string]$finding)) {
            continue
        }

        if ($seen.Add([string]$finding)) {
            $unique.Add([string]$finding)
        }
    }

    return @($unique)
}

function Get-AiToolingSkillDocumentFindings {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Content,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Label,

        [Parameter()]
        [string]$FilePath
    )

    $findings = New-Object System.Collections.Generic.List[string]
    $normalized = ConvertTo-AiToolingScanLf -Text $Content
    $extension = ''

    if (-not [string]::IsNullOrWhiteSpace($FilePath)) {
        $extension = [System.IO.Path]::GetExtension($FilePath).ToLowerInvariant()
    }

    if ('.json' -eq $extension) {
        try {
            $parsed = $normalized | ConvertFrom-Json
        }
        catch {
            $parsed = $null
        }

        if ($null -ne $parsed) {
            foreach ($entry in @(Get-AiToolingJsonScanStrings -Node $parsed -Prefix '')) {
                $decoded = ConvertFrom-AiToolingScanEscapes -Text $entry.Value
                $fieldLabel = if ([string]::IsNullOrWhiteSpace($entry.Path)) { "${Label}:metadata" } else { "${Label}:metadata:$($entry.Path)" }

                foreach ($finding in @(Get-AiToolingStaticScanFindingsFromText -Content $decoded -Label $fieldLabel)) {
                    $findings.Add($finding)
                }
            }
        }

        return @(Get-AiToolingUniqueScanFindings -Findings @($findings.ToArray()))
    }

    $parts = Get-AiToolingYamlFrontMatterParts -Content $normalized

    foreach ($field in @($parts.Fields)) {
        $decodedKey = ConvertFrom-AiToolingScanEscapes -Text ([string]$field.Key)
        $decodedValue = ConvertFrom-AiToolingScanEscapes -Text ([string]$field.Value)
        $fieldLabel = "${Label}:frontmatter:$($field.Key)"

        foreach ($finding in @(Get-AiToolingStaticScanFindingsFromText -Content $decodedKey -Label $fieldLabel)) {
            $findings.Add($finding)
        }

        foreach ($finding in @(Get-AiToolingStaticScanFindingsFromText -Content $decodedValue -Label $fieldLabel)) {
            $findings.Add($finding)
        }
    }

    $decodedBody = ConvertFrom-AiToolingScanEscapes -Text ([string]$parts.Body)

    foreach ($finding in @(Get-AiToolingStaticScanFindingsFromText -Content $decodedBody -Label "${Label}:body")) {
        $findings.Add($finding)
    }

    $decodedWhole = ConvertFrom-AiToolingScanEscapes -Text $normalized

    if ($normalized -cne $decodedWhole) {
        foreach ($finding in @(Get-AiToolingStaticScanFindingsFromText -Content $decodedWhole -Label $Label)) {
            $findings.Add($finding)
        }
    }

    return @(Get-AiToolingUniqueScanFindings -Findings @($findings.ToArray()))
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
        return @("${Label}: binary-payload")
    }

    $content = [System.IO.File]::ReadAllText($FilePath)
    $findings = @(Get-AiToolingStaticScanFindingsFromText -Content $content -Label $Label)
    $normalized = ConvertTo-AiToolingScanLf -Text $content
    $hasFrontMatter = $normalized -match '(?s)^---[ \t]*\n.*?\n---[ \t]*(?:\n|$)'
    $extension = [System.IO.Path]::GetExtension($FilePath).ToLowerInvariant()
    $scanSkillDocument = (Test-AiToolingSkillDocumentName -FilePath $FilePath) -or
        $hasFrontMatter -or
        ('.json' -eq $extension -and $normalized -match '"description"\s*:')

    if ($scanSkillDocument) {
        $findings += @(Get-AiToolingSkillDocumentFindings -Content $content -Label $Label -FilePath $FilePath)
    }

    return @(Get-AiToolingUniqueScanFindings -Findings $findings)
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
        Sort-AiToolingDeterministic -InputObject @(
            Get-ChildItem -LiteralPath $Directory -File -Force -Recurse
        ) -Key {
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
