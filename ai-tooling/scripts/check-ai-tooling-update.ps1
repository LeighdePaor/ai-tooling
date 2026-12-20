#Requires -Version 7.0

<#
.SYNOPSIS
    Reports whether a newer upstream release of ai-tooling is available.

.DESCRIPTION
    Read-only check. Never modifies the repository and never runs
    update-ai-tooling.ps1. Compares the installed pin in
    ai-tooling/version.json (written by update-ai-tooling.ps1) against the
    latest GitHub Release of the source repository. If no GitHub Release
    exists, falls back to the newest tag, then to the default branch commit.

    Designed for session open: a short network timeout, a local cache with a
    24-hour TTL, and graceful exit when offline, DNS-blocked, or rate-limited.
    Session start is never blocked.

    When an update is available the script prints the current and latest
    version/ref, the release notes or compare URL, and asks whether to pull
    the latest release. Pulling happens only after an explicit user yes, and
    only by running update-ai-tooling.ps1 separately.

    Uses the GitHub HTTPS API through PowerShell, so it does not require the
    GitHub CLI. An optional GH_TOKEN or GITHUB_TOKEN is sent when present.

    Designed for:
      - Windows x64 / ARM64
      - macOS x64 / ARM64
      - Linux x64 / ARM64

    Requires PowerShell 7+ (pwsh).

    Exit codes:
      0 - check completed, skipped, or degraded cleanly
      1 - update available and -FailIfUpdateAvailable was set

.PARAMETER Root
    Optional explicit repository root.

    When omitted, the script first searches upward from its own directory
    and then from the current working directory until it finds .git.

.PARAMETER Source
    The GitHub "owner/repo" to check against. When omitted, the value is
    read from ai-tooling/version.json, then defaults to
    LeighdePaor/ai-tooling.

.PARAMETER Force
    Bypass the local cache and query upstream even if a fresh cache entry
    exists.

.PARAMETER Skip
    Skip the check. Equivalent to setting AI_TOOLING_SKIP_UPDATE_CHECK=1.

.PARAMETER CacheTtlHours
    Cache lifetime in hours. Defaults to 24.

.PARAMETER TimeoutSec
    Network timeout in seconds. Defaults to 5.

.PARAMETER CacheDirectory
    Optional cache directory. Defaults to a per-user cache path outside the
    repository.

.PARAMETER ApiBaseUrl
    Optional GitHub API base URL. Defaults to https://api.github.com.
    Used by tests to point at a local mock.

.PARAMETER FailIfUpdateAvailable
    Exit with a non-zero code when an update is available, for use in CI.

.PARAMETER Json
    Write a single JSON object to stdout instead of the human-readable
    report.

.EXAMPLE
    pwsh ./ai-tooling/scripts/check-ai-tooling-update.ps1

.EXAMPLE
    pwsh ./ai-tooling/scripts/check-ai-tooling-update.ps1 -Source LeighdePaor/ai-tooling

.EXAMPLE
    pwsh ./ai-tooling/scripts/check-ai-tooling-update.ps1 -Force
#>

[CmdletBinding()]
param(
    [Parameter()]
    [string]$Root,

    [Parameter()]
    [string]$Source,

    [Parameter()]
    [switch]$Force,

    [Parameter()]
    [switch]$Skip,

    [Parameter()]
    [ValidateRange(0, 8760)]
    [double]$CacheTtlHours = 24,

    [Parameter()]
    [ValidateRange(1, 60)]
    [int]$TimeoutSec = 5,

    [Parameter()]
    [string]$CacheDirectory,

    [Parameter()]
    [string]$ApiBaseUrl,

    [Parameter()]
    [switch]$FailIfUpdateAvailable,

    [Parameter()]
    [switch]$Json
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# JSON helpers — ConvertFrom-Json yields PSCustomObject by default and
# IDictionary when -AsHashtable is used. Handle both.
# ---------------------------------------------------------------------------

function Get-JsonValue {
    param(
        [Parameter()]
        [AllowNull()]
        [object]$Object,

        [Parameter(Mandatory)]
        [string]$Name
    )

    if ($null -eq $Object) {
        return $null
    }

    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) {
            return $Object[$Name]
        }

        foreach ($key in @($Object.Keys)) {
            if ([string]$key -ceq $Name) {
                return $Object[$key]
            }
        }

        return $null
    }

    $property = $Object.PSObject.Properties[$Name]

    if ($null -eq $property) {
        return $null
    }

    return $property.Value
}

function ConvertFrom-JsonText {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Text
    )

    if ([string]::IsNullOrWhiteSpace($Text)) {
        return $null
    }

    $trimmed = $Text.Trim()

    if ($trimmed.Length -gt 0 -and [int][char]$trimmed[0] -eq 0xFEFF) {
        $trimmed = $trimmed.Substring(1)
    }

    return ($trimmed | ConvertFrom-Json)
}

function Read-Utf8FileText {
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    $bytes = [System.IO.File]::ReadAllBytes($Path)

    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        $bytes = $bytes[3..($bytes.Length - 1)]
    }

    return [System.Text.Encoding]::UTF8.GetString($bytes)
}

function Write-Utf8FileText {
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Content
    )

    $parent = Split-Path -Parent $Path

    if (-not [string]::IsNullOrWhiteSpace($parent) -and -not (Test-Path -LiteralPath $parent)) {
        $null = New-Item -ItemType Directory -Path $parent -Force
    }

    [System.IO.File]::WriteAllText($Path, $Content, [System.Text.UTF8Encoding]::new($false))
}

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

function Test-TruthyEnvValue {
    param(
        [Parameter()]
        [AllowNull()]
        [string]$Value
    )

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return $false
    }

    switch -Regex ($Value.Trim()) {
        '^(1|true|yes|on)$' { return $true }
        default { return $false }
    }
}

function Get-DefaultCacheDirectory {
    if (-not [string]::IsNullOrWhiteSpace($env:AI_TOOLING_UPDATE_CHECK_CACHE)) {
        return [System.IO.Path]::GetFullPath($env:AI_TOOLING_UPDATE_CHECK_CACHE)
    }

    if (-not [string]::IsNullOrWhiteSpace($env:XDG_CACHE_HOME)) {
        return (Join-Path -Path $env:XDG_CACHE_HOME -ChildPath 'ai-tooling' |
            Join-Path -ChildPath 'update-check')
    }

    if ($IsWindows -and -not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        return (Join-Path -Path $env:LOCALAPPDATA -ChildPath 'ai-tooling' |
            Join-Path -ChildPath 'update-check')
    }

    if ($IsMacOS -and -not [string]::IsNullOrWhiteSpace($env:HOME)) {
        return (Join-Path -Path $env:HOME -ChildPath 'Library' |
            Join-Path -ChildPath 'Caches' |
            Join-Path -ChildPath 'ai-tooling' |
            Join-Path -ChildPath 'update-check')
    }

    if (-not [string]::IsNullOrWhiteSpace($env:HOME)) {
        return (Join-Path -Path $env:HOME -ChildPath '.cache' |
            Join-Path -ChildPath 'ai-tooling' |
            Join-Path -ChildPath 'update-check')
    }

    return (Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath 'ai-tooling-update-check')
}

function Get-CacheFilePath {
    param(
        [Parameter(Mandatory)]
        [string]$Directory,

        [Parameter(Mandatory)]
        [string]$CacheKey
    )

    $sha = [System.Security.Cryptography.SHA256]::Create()

    try {
        $hashBytes = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($CacheKey))
    }
    finally {
        $sha.Dispose()
    }

    $hash = ([System.BitConverter]::ToString($hashBytes) -replace '-', '').ToLowerInvariant()
    return (Join-Path -Path $Directory -ChildPath "$hash.json")
}

function ConvertTo-NormalizedRef {
    param(
        [Parameter()]
        [AllowNull()]
        [string]$Value
    )

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return ''
    }

    return $Value.Trim()
}

function Test-SameRef {
    param(
        [Parameter()]
        [AllowNull()]
        [string]$Left,

        [Parameter()]
        [AllowNull()]
        [string]$Right
    )

    $a = ConvertTo-NormalizedRef -Value $Left
    $b = ConvertTo-NormalizedRef -Value $Right

    if ([string]::IsNullOrWhiteSpace($a) -or [string]::IsNullOrWhiteSpace($b)) {
        return $false
    }

    if ($a -ieq $b) {
        return $true
    }

    $aBare = $a -replace '^[vV]', ''
    $bBare = $b -replace '^[vV]', ''

    return ($aBare -ieq $bBare)
}

function Test-SameCommit {
    param(
        [Parameter()]
        [AllowNull()]
        [string]$Left,

        [Parameter()]
        [AllowNull()]
        [string]$Right
    )

    $a = ConvertTo-NormalizedRef -Value $Left
    $b = ConvertTo-NormalizedRef -Value $Right

    if ($a.Length -lt 7 -or $b.Length -lt 7) {
        return $false
    }

    $shorter = [Math]::Min($a.Length, $b.Length)
    return ($a.Substring(0, $shorter) -ieq $b.Substring(0, $shorter))
}

function ConvertTo-VersionParts {
    param(
        [Parameter()]
        [AllowNull()]
        [string]$Value
    )

    $normalized = ConvertTo-NormalizedRef -Value $Value
    $normalized = $normalized -replace '^[vV]', ''

    if ($normalized -notmatch '^(\d+)\.(\d+)\.(\d+)') {
        return $null
    }

    return @(
        [int]$Matches[1],
        [int]$Matches[2],
        [int]$Matches[3]
    )
}

function Compare-VersionRef {
    param(
        [Parameter()]
        [AllowNull()]
        [string]$Installed,

        [Parameter()]
        [AllowNull()]
        [string]$Latest
    )

    $left = ConvertTo-VersionParts -Value $Installed
    $right = ConvertTo-VersionParts -Value $Latest

    if ($null -eq $left -or $null -eq $right) {
        return $null
    }

    for ($i = 0; $i -lt 3; $i++) {
        if ($left[$i] -lt $right[$i]) {
            return -1
        }

        if ($left[$i] -gt $right[$i]) {
            return 1
        }
    }

    return 0
}

function Get-GitHubHeaders {
    $headers = @{
        Accept                 = 'application/vnd.github+json'
        'User-Agent'           = 'ai-tooling-update-check'
        'X-GitHub-Api-Version' = '2022-11-28'
    }

    $token = $env:GH_TOKEN

    if ([string]::IsNullOrWhiteSpace($token)) {
        $token = $env:GITHUB_TOKEN
    }

    if (-not [string]::IsNullOrWhiteSpace($token)) {
        $headers['Authorization'] = "Bearer $token"
    }

    return $headers
}

function Invoke-GitHubApi {
    param(
        [Parameter(Mandatory)]
        [string]$Uri,

        [Parameter(Mandatory)]
        [int]$TimeoutSec
    )

    try {
        $response = Invoke-WebRequest `
            -Uri $Uri `
            -Headers (Get-GitHubHeaders) `
            -TimeoutSec $TimeoutSec `
            -MaximumRedirection 3 `
            -SkipHttpErrorCheck

        $status = [int]$response.StatusCode
        $body = [string]$response.Content

        return [pscustomobject]@{
            Ok         = ($status -ge 200 -and $status -lt 300)
            StatusCode = $status
            Body       = $body
            Error      = $null
        }
    }
    catch {
        return [pscustomobject]@{
            Ok         = $false
            StatusCode = 0
            Body       = ''
            Error      = $_.Exception.Message
        }
    }
}

function Get-LatestSemVerTag {
    param(
        [Parameter()]
        [AllowNull()]
        [object]$Tags
    )

    $bestName = $null
    $bestCommit = $null
    $bestParts = $null

    foreach ($tag in @($Tags)) {
        $name = [string](Get-JsonValue -Object $tag -Name 'name')
        $parts = ConvertTo-VersionParts -Value $name

        if ($null -eq $parts) {
            continue
        }

        $isBetter = $false

        if ($null -eq $bestParts) {
            $isBetter = $true
        }
        else {
            for ($i = 0; $i -lt 3; $i++) {
                if ($parts[$i] -gt $bestParts[$i]) {
                    $isBetter = $true
                    break
                }

                if ($parts[$i] -lt $bestParts[$i]) {
                    break
                }
            }
        }

        if ($isBetter) {
            $bestName = $name
            $bestParts = $parts
            $commitObject = Get-JsonValue -Object $tag -Name 'commit'
            $bestCommit = [string](Get-JsonValue -Object $commitObject -Name 'sha')
        }
    }

    if ([string]::IsNullOrWhiteSpace($bestName)) {
        return $null
    }

    return [pscustomobject]@{
        Name   = $bestName
        Commit = $bestCommit
    }
}

function Resolve-LatestUpstream {
    param(
        [Parameter(Mandatory)]
        [string]$ApiBaseUrl,

        [Parameter(Mandatory)]
        [string]$Source,

        [Parameter(Mandatory)]
        [int]$TimeoutSec
    )

    $base = $ApiBaseUrl.TrimEnd('/')
    $releaseUri = "$base/repos/$Source/releases/latest"
    $releaseResponse = Invoke-GitHubApi -Uri $releaseUri -TimeoutSec $TimeoutSec

    if ($releaseResponse.Ok) {
        $release = ConvertFrom-JsonText -Text $releaseResponse.Body
        $tagName = [string](Get-JsonValue -Object $release -Name 'tag_name')
        $htmlUrl = [string](Get-JsonValue -Object $release -Name 'html_url')
        $notes = [string](Get-JsonValue -Object $release -Name 'body')
        $target = [string](Get-JsonValue -Object $release -Name 'target_commitish')

        if (-not [string]::IsNullOrWhiteSpace($tagName)) {
            $commit = $null
            $tagUri = "$base/repos/$Source/git/ref/tags/$tagName"
            $tagResponse = Invoke-GitHubApi -Uri $tagUri -TimeoutSec $TimeoutSec

            if ($tagResponse.Ok) {
                $tagRef = ConvertFrom-JsonText -Text $tagResponse.Body
                $tagObject = Get-JsonValue -Object $tagRef -Name 'object'
                $objectType = [string](Get-JsonValue -Object $tagObject -Name 'type')
                $objectSha = [string](Get-JsonValue -Object $tagObject -Name 'sha')

                if ($objectType -eq 'tag' -and -not [string]::IsNullOrWhiteSpace($objectSha)) {
                    $annotatedUri = "$base/repos/$Source/git/tags/$objectSha"
                    $annotatedResponse = Invoke-GitHubApi -Uri $annotatedUri -TimeoutSec $TimeoutSec

                    if ($annotatedResponse.Ok) {
                        $annotated = ConvertFrom-JsonText -Text $annotatedResponse.Body
                        $annotatedObject = Get-JsonValue -Object $annotated -Name 'object'
                        $commit = [string](Get-JsonValue -Object $annotatedObject -Name 'sha')
                    }
                }
                elseif (-not [string]::IsNullOrWhiteSpace($objectSha)) {
                    $commit = $objectSha
                }
            }

            if ([string]::IsNullOrWhiteSpace($htmlUrl)) {
                $htmlUrl = "https://github.com/$Source/releases/tag/$tagName"
            }

            return [pscustomobject]@{
                Ok         = $true
                Kind       = 'release'
                Ref        = $tagName
                Commit     = $commit
                NotesUrl   = $htmlUrl
                Notes      = $notes
                Target     = $target
                StatusCode = $releaseResponse.StatusCode
                Error      = $null
            }
        }
    }
    elseif ($releaseResponse.StatusCode -ne 404 -and $releaseResponse.StatusCode -ne 0) {
        if ($releaseResponse.StatusCode -eq 403 -or $releaseResponse.StatusCode -eq 429) {
            return [pscustomobject]@{
                Ok         = $false
                Kind       = $null
                Ref        = $null
                Commit     = $null
                NotesUrl   = $null
                Notes      = $null
                Target     = $null
                StatusCode = $releaseResponse.StatusCode
                Error      = "GitHub API returned HTTP $($releaseResponse.StatusCode)"
            }
        }
    }
    elseif ($releaseResponse.StatusCode -eq 0) {
        return [pscustomobject]@{
            Ok         = $false
            Kind       = $null
            Ref        = $null
            Commit     = $null
            NotesUrl   = $null
            Notes      = $null
            Target     = $null
            StatusCode = 0
            Error      = $releaseResponse.Error
        }
    }

    $tagsUri = "$base/repos/$Source/tags?per_page=100"
    $tagsResponse = Invoke-GitHubApi -Uri $tagsUri -TimeoutSec $TimeoutSec

    if ($tagsResponse.Ok) {
        $tags = ConvertFrom-JsonText -Text $tagsResponse.Body
        $latestTag = Get-LatestSemVerTag -Tags $tags

        if ($null -ne $latestTag) {
            return [pscustomobject]@{
                Ok         = $true
                Kind       = 'tag'
                Ref        = $latestTag.Name
                Commit     = $latestTag.Commit
                NotesUrl   = "https://github.com/$Source/releases/tag/$($latestTag.Name)"
                Notes      = $null
                Target     = $latestTag.Name
                StatusCode = $tagsResponse.StatusCode
                Error      = $null
            }
        }
    }
    elseif ($tagsResponse.StatusCode -eq 0) {
        return [pscustomobject]@{
            Ok         = $false
            Kind       = $null
            Ref        = $null
            Commit     = $null
            NotesUrl   = $null
            Notes      = $null
            Target     = $null
            StatusCode = 0
            Error      = $tagsResponse.Error
        }
    }
    elseif ($tagsResponse.StatusCode -eq 403 -or $tagsResponse.StatusCode -eq 429) {
        return [pscustomobject]@{
            Ok         = $false
            Kind       = $null
            Ref        = $null
            Commit     = $null
            NotesUrl   = $null
            Notes      = $null
            Target     = $null
            StatusCode = $tagsResponse.StatusCode
            Error      = "GitHub API returned HTTP $($tagsResponse.StatusCode)"
        }
    }

    $repoUri = "$base/repos/$Source"
    $repoResponse = Invoke-GitHubApi -Uri $repoUri -TimeoutSec $TimeoutSec

    if (-not $repoResponse.Ok) {
        $reason = if ($repoResponse.StatusCode -eq 0) {
            $repoResponse.Error
        }
        else {
            "GitHub API returned HTTP $($repoResponse.StatusCode)"
        }

        return [pscustomobject]@{
            Ok         = $false
            Kind       = $null
            Ref        = $null
            Commit     = $null
            NotesUrl   = $null
            Notes      = $null
            Target     = $null
            StatusCode = $repoResponse.StatusCode
            Error      = $reason
        }
    }

    $repo = ConvertFrom-JsonText -Text $repoResponse.Body
    $defaultBranch = [string](Get-JsonValue -Object $repo -Name 'default_branch')

    if ([string]::IsNullOrWhiteSpace($defaultBranch)) {
        $defaultBranch = 'main'
    }

    $commitUri = "$base/repos/$Source/commits/$defaultBranch"
    $commitResponse = Invoke-GitHubApi -Uri $commitUri -TimeoutSec $TimeoutSec

    if (-not $commitResponse.Ok) {
        $reason = if ($commitResponse.StatusCode -eq 0) {
            $commitResponse.Error
        }
        else {
            "GitHub API returned HTTP $($commitResponse.StatusCode)"
        }

        return [pscustomobject]@{
            Ok         = $false
            Kind       = $null
            Ref        = $null
            Commit     = $null
            NotesUrl   = $null
            Notes      = $null
            Target     = $null
            StatusCode = $commitResponse.StatusCode
            Error      = $reason
        }
    }

    $commitObject = ConvertFrom-JsonText -Text $commitResponse.Body
    $sha = [string](Get-JsonValue -Object $commitObject -Name 'sha')
    $htmlUrl = [string](Get-JsonValue -Object $commitObject -Name 'html_url')

    if ([string]::IsNullOrWhiteSpace($htmlUrl) -and -not [string]::IsNullOrWhiteSpace($sha)) {
        $htmlUrl = "https://github.com/$Source/commit/$sha"
    }

    return [pscustomobject]@{
        Ok         = $true
        Kind       = 'commit'
        Ref        = $defaultBranch
        Commit     = $sha
        NotesUrl   = $htmlUrl
        Notes      = $null
        Target     = $defaultBranch
        StatusCode = $commitResponse.StatusCode
        Error      = $null
    }
}

function Test-UpdateAvailable {
    param(
        [Parameter()]
        [AllowNull()]
        [string]$InstalledVersion,

        [Parameter()]
        [AllowNull()]
        [string]$InstalledCommit,

        [Parameter(Mandatory)]
        [object]$Latest
    )

    if ($Latest.Kind -eq 'commit') {
        if (Test-SameCommit -Left $InstalledCommit -Right $Latest.Commit) {
            return $false
        }

        return $true
    }

    $versionOrder = Compare-VersionRef -Installed $InstalledVersion -Latest $Latest.Ref

    if ($null -ne $versionOrder) {
        return ($versionOrder -lt 0)
    }

    if (Test-SameRef -Left $InstalledVersion -Right $Latest.Ref) {
        return $false
    }

    if (Test-SameCommit -Left $InstalledCommit -Right $Latest.Commit) {
        return $false
    }

    return $true
}

function New-CheckResult {
    param(
        [Parameter(Mandatory)]
        [string]$Status,

        [Parameter()]
        [string]$Reason,

        [Parameter()]
        [string]$Source,

        [Parameter()]
        [string]$InstalledVersion,

        [Parameter()]
        [string]$InstalledCommit,

        [Parameter()]
        [string]$LatestRef,

        [Parameter()]
        [string]$LatestCommit,

        [Parameter()]
        [string]$LatestKind,

        [Parameter()]
        [string]$NotesUrl,

        [Parameter()]
        [string]$CompareUrl,

        [Parameter()]
        [string]$Ask,

        [Parameter()]
        [bool]$FromCache = $false
    )

    return [pscustomobject]@{
        status            = $Status
        reason            = $Reason
        source            = $Source
        installed_version = $InstalledVersion
        installed_commit  = $InstalledCommit
        latest_ref        = $LatestRef
        latest_commit     = $LatestCommit
        latest_kind       = $LatestKind
        notes_url         = $NotesUrl
        compare_url       = $CompareUrl
        ask               = $Ask
        from_cache        = $FromCache
        update_command    = $null
    }
}

function Write-CheckResult {
    param(
        [Parameter(Mandatory)]
        [object]$Result,

        [Parameter()]
        [switch]$AsJson
    )

    if ($AsJson) {
        $Result | ConvertTo-Json -Compress
        return
    }

    Write-Host ""
    Write-Host "UPDATE_CHECK: $($Result.status)"

    if (-not [string]::IsNullOrWhiteSpace($Result.reason)) {
        Write-Host "REASON: $($Result.reason)"
    }

    if (-not [string]::IsNullOrWhiteSpace($Result.installed_version) -or
        -not [string]::IsNullOrWhiteSpace($Result.installed_commit)) {
        Write-Host "CURRENT: $($Result.installed_version)  ($($Result.installed_commit))"
    }

    if (-not [string]::IsNullOrWhiteSpace($Result.latest_ref) -or
        -not [string]::IsNullOrWhiteSpace($Result.latest_commit)) {
        Write-Host "LATEST:  $($Result.latest_ref)  ($($Result.latest_commit))"
    }

    if (-not [string]::IsNullOrWhiteSpace($Result.notes_url)) {
        Write-Host "NOTES: $($Result.notes_url)"
    }

    if (-not [string]::IsNullOrWhiteSpace($Result.compare_url)) {
        Write-Host "COMPARE: $($Result.compare_url)"
    }

    if ($Result.from_cache) {
        Write-Host "CACHE: hit"
    }

    if ($Result.status -eq 'UPDATE_AVAILABLE') {
        Write-Host ""
        Write-Host "A newer ai-tooling release is available."
        Write-Host "This check is read-only and has not modified the repository."
        Write-Host ""
        Write-Host "ASK: $($Result.ask)"
        Write-Host ""
        Write-Host "If the user answers yes, run:"
        Write-Host "  $($Result.update_command)"
        Write-Host ""
        Write-Host "Never pull or run the updater without that explicit confirmation."
    }
    elseif ($Result.status -eq 'UP_TO_DATE') {
        Write-Host ""
        Write-Host "AI tooling is up to date."
    }

    Write-Host ""
}

function Read-CacheEntry {
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [double]$CacheTtlHours
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return $null
    }

    try {
        $cached = ConvertFrom-JsonText -Text (Read-Utf8FileText -Path $Path)
        $checkedAtText = [string](Get-JsonValue -Object $cached -Name 'checked_at')

        if ([string]::IsNullOrWhiteSpace($checkedAtText)) {
            return $null
        }

        $checkedAt = [datetime]::Parse(
            $checkedAtText,
            [System.Globalization.CultureInfo]::InvariantCulture,
            [System.Globalization.DateTimeStyles]::RoundtripKind
        ).ToUniversalTime()

        $ageHours = ([datetime]::UtcNow - $checkedAt).TotalHours

        if ($ageHours -gt $CacheTtlHours) {
            return $null
        }

        return $cached
    }
    catch {
        return $null
    }
}

# Tests may dot-source this file to exercise helpers. When dotted, stop
# before the session-open check runs.
if ($MyInvocation.InvocationName -eq '.') {
    return
}

# ---------------------------------------------------------------------------
# Opt-out
# ---------------------------------------------------------------------------

if ($Skip -or (Test-TruthyEnvValue -Value $env:AI_TOOLING_SKIP_UPDATE_CHECK)) {
    $skipped = New-CheckResult -Status 'SKIPPED' -Reason 'opt-out'
    Write-CheckResult -Result $skipped -AsJson:$Json
    exit 0
}

# ---------------------------------------------------------------------------
# Resolve root and installed pin
# ---------------------------------------------------------------------------

try {
    $Root = Resolve-RepositoryRoot -ExplicitRoot $Root
}
catch {
    $failed = New-CheckResult -Status 'UNAVAILABLE' -Reason $_.Exception.Message
    Write-CheckResult -Result $failed -AsJson:$Json
    exit 0
}

$versionPath = Join-Path -Path $Root -ChildPath 'ai-tooling/version.json'

if (-not (Test-Path -LiteralPath $versionPath -PathType Leaf)) {
    $skipped = New-CheckResult `
        -Status 'SKIPPED' `
        -Reason 'no ai-tooling/version.json (not a vendored install)'
    Write-CheckResult -Result $skipped -AsJson:$Json
    exit 0
}

try {
    $installed = ConvertFrom-JsonText -Text (Read-Utf8FileText -Path $versionPath)
}
catch {
    $failed = New-CheckResult -Status 'UNAVAILABLE' -Reason 'ai-tooling/version.json could not be read'
    Write-CheckResult -Result $failed -AsJson:$Json
    exit 0
}

$installedVersion = [string](Get-JsonValue -Object $installed -Name 'version')
$installedCommit = [string](Get-JsonValue -Object $installed -Name 'commit')
$manifestSource = [string](Get-JsonValue -Object $installed -Name 'source')

if ([string]::IsNullOrWhiteSpace($Source)) {
    if (-not [string]::IsNullOrWhiteSpace($manifestSource)) {
        $Source = $manifestSource
    }
    else {
        $Source = 'LeighdePaor/ai-tooling'
    }
}

if ([string]::IsNullOrWhiteSpace($ApiBaseUrl)) {
    if (-not [string]::IsNullOrWhiteSpace($env:AI_TOOLING_UPDATE_CHECK_API_BASE)) {
        $ApiBaseUrl = $env:AI_TOOLING_UPDATE_CHECK_API_BASE
    }
    else {
        $ApiBaseUrl = 'https://api.github.com'
    }
}

if ([string]::IsNullOrWhiteSpace($CacheDirectory)) {
    $CacheDirectory = Get-DefaultCacheDirectory
}

$cacheKey = "$Source|$installedVersion|$installedCommit|$ApiBaseUrl"
$cachePath = Get-CacheFilePath -Directory $CacheDirectory -CacheKey $cacheKey
$fromCache = $false
$latest = $null

if (-not $Force) {
    $cached = Read-CacheEntry -Path $cachePath -CacheTtlHours $CacheTtlHours

    if ($null -ne $cached) {
        $fromCache = $true
        $latest = [pscustomobject]@{
            Ok         = $true
            Kind       = [string](Get-JsonValue -Object $cached -Name 'latest_kind')
            Ref        = [string](Get-JsonValue -Object $cached -Name 'latest_ref')
            Commit     = [string](Get-JsonValue -Object $cached -Name 'latest_commit')
            NotesUrl   = [string](Get-JsonValue -Object $cached -Name 'notes_url')
            Notes      = [string](Get-JsonValue -Object $cached -Name 'notes')
            Target     = [string](Get-JsonValue -Object $cached -Name 'latest_ref')
            StatusCode = 200
            Error      = $null
        }
    }
}

if ($null -eq $latest) {
    $latest = Resolve-LatestUpstream -ApiBaseUrl $ApiBaseUrl -Source $Source -TimeoutSec $TimeoutSec

    if (-not $latest.Ok) {
        $reason = $latest.Error

        if ([string]::IsNullOrWhiteSpace($reason)) {
            $reason = 'upstream could not be reached'
        }

        $failed = New-CheckResult `
            -Status 'UNAVAILABLE' `
            -Reason $reason `
            -Source $Source `
            -InstalledVersion $installedVersion `
            -InstalledCommit $installedCommit
        Write-CheckResult -Result $failed -AsJson:$Json
        exit 0
    }

    $cachePayload = [ordered]@{
        checked_at        = [datetime]::UtcNow.ToString('o')
        source            = $Source
        installed_version = $installedVersion
        installed_commit  = $installedCommit
        latest_kind       = $latest.Kind
        latest_ref        = $latest.Ref
        latest_commit     = $latest.Commit
        notes_url         = $latest.NotesUrl
        notes             = $latest.Notes
    }

    try {
        Write-Utf8FileText -Path $cachePath -Content (($cachePayload | ConvertTo-Json) + [Environment]::NewLine)
    }
    catch {
        # Cache is an optimisation. A write failure must not fail the check.
    }
}

$compareUrl = $null

if (-not [string]::IsNullOrWhiteSpace($installedVersion) -and
    -not [string]::IsNullOrWhiteSpace($latest.Ref) -and
    $latest.Kind -ne 'commit') {
    $compareUrl = "https://github.com/$Source/compare/$installedVersion...$($latest.Ref)"
}
elseif (-not [string]::IsNullOrWhiteSpace($installedCommit) -and
    -not [string]::IsNullOrWhiteSpace($latest.Commit)) {
    $compareUrl = "https://github.com/$Source/compare/$installedCommit...$($latest.Commit)"
}

$updateAvailable = Test-UpdateAvailable `
    -InstalledVersion $installedVersion `
    -InstalledCommit $installedCommit `
    -Latest $latest

$ask = 'A newer ai-tooling release is available. Pull the latest release with update-ai-tooling.ps1? (Y/N)'
$updateCommand = "pwsh ./ai-tooling/scripts/update-ai-tooling.ps1 -Version $($latest.Ref) -Source $Source"

if ($latest.Kind -eq 'commit') {
    $updateCommand = "pwsh ./ai-tooling/scripts/update-ai-tooling.ps1 -Source $Source"
}

if ($updateAvailable) {
    $result = New-CheckResult `
        -Status 'UPDATE_AVAILABLE' `
        -Source $Source `
        -InstalledVersion $installedVersion `
        -InstalledCommit $installedCommit `
        -LatestRef $latest.Ref `
        -LatestCommit $latest.Commit `
        -LatestKind $latest.Kind `
        -NotesUrl $latest.NotesUrl `
        -CompareUrl $compareUrl `
        -Ask $ask `
        -FromCache $fromCache
    $result.update_command = $updateCommand
    Write-CheckResult -Result $result -AsJson:$Json

    if ($FailIfUpdateAvailable) {
        exit 1
    }

    exit 0
}

$result = New-CheckResult `
    -Status 'UP_TO_DATE' `
    -Source $Source `
    -InstalledVersion $installedVersion `
    -InstalledCommit $installedCommit `
    -LatestRef $latest.Ref `
    -LatestCommit $latest.Commit `
    -LatestKind $latest.Kind `
    -NotesUrl $latest.NotesUrl `
    -CompareUrl $compareUrl `
    -FromCache $fromCache
Write-CheckResult -Result $result -AsJson:$Json
exit 0
