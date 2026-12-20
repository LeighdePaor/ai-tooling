#Requires -Version 7.0

<#
.SYNOPSIS
    Fetches, verifies, and vendors the curated external-skills allowlist.

.DESCRIPTION
    Reads ai-tooling/external-skills.json and, for each allowlisted skill,
    fetches the exact 40-character commit SHA from the declared upstream
    repository. Only PowerShell 7+ and git are required.

    The script:
      - refuses branch names and unpinned refs as the fetch target
      - sparse-checkouts only allowlisted skill folders
      - checks out with core.symlinks=false and rejects git mode 120000
        entries and filesystem reparse points
      - enforces license, risk, and executable-script gates
      - records a deterministic SHA-256 tree digest per skill
      - stages the result in a temporary directory and swaps it into
        ai-tooling/skills-external/ only after every gate passes
      - regenerates skills-external/README.md and THIRD_PARTY_NOTICES.md
      - never commits

    -CheckUpdates is read-only: it reports newer upstream tags and whether
    any allowlisted skill path changed, without modifying the repository.

    -Verify recomputes local digests and re-runs the gates against the
    already-vendored files, without fetching.

    -UpdatePin <tag> resolves that tag to a 40-character SHA, writes the
    new pin into the manifest, then syncs.

    Designed for Windows, macOS, and Linux on x64 and ARM64.

.PARAMETER Root
    Optional explicit repository root.

.PARAMETER CheckUpdates
    Dry-run check for newer upstream tags/commits. Does not modify files.

.PARAMETER Verify
    Verify the currently vendored tree against the manifest. Does not fetch.

.PARAMETER UpdatePin
    Release tag to pin to before syncing (for example v22.9.0).

.EXAMPLE
    pwsh ./ai-tooling/scripts/sync-external-skills.ps1

.EXAMPLE
    pwsh ./ai-tooling/scripts/sync-external-skills.ps1 -CheckUpdates

.EXAMPLE
    pwsh ./ai-tooling/scripts/sync-external-skills.ps1 -Verify

.EXAMPLE
    pwsh ./ai-tooling/scripts/sync-external-skills.ps1 -UpdatePin v22.9.0
#>

[CmdletBinding()]
param(
    [Parameter()]
    [string]$Root,

    [Parameter()]
    [switch]$CheckUpdates,

    [Parameter()]
    [switch]$Verify,

    [Parameter()]
    [string]$UpdatePin
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($CheckUpdates -and $Verify) {
    throw 'Specify only one of -CheckUpdates or -Verify.'
}

if ($CheckUpdates -and -not [string]::IsNullOrWhiteSpace($UpdatePin)) {
    throw '-CheckUpdates cannot be combined with -UpdatePin.'
}

if ($Verify -and -not [string]::IsNullOrWhiteSpace($UpdatePin)) {
    throw '-Verify cannot be combined with -UpdatePin.'
}

# ---------------------------------------------------------------------------
# Repository root discovery (same convention as the other ai-tooling scripts)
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

        $gitPath = Join-Path -Path $candidate -ChildPath '.git'

        if (-not (Test-Path -LiteralPath $gitPath)) {
            throw "The specified path does not appear to be a Git repository root: $candidate"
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

    throw 'Unable to determine the Git repository root. Run this script from inside a Git repository, or pass -Root.'
}

function Get-RepoPath {
    param(
        [Parameter(Mandatory)]
        [string]$RelativePath
    )

    $path = $script:RepoRoot

    foreach ($part in ($RelativePath -split '/')) {
        $path = Join-Path -Path $path -ChildPath $part
    }

    return $path
}

function Get-RelativePosixPath {
    param(
        [Parameter(Mandatory)]
        [string]$FromDirectory,

        [Parameter(Mandatory)]
        [string]$ToPath
    )

    $relative = [System.IO.Path]::GetRelativePath($FromDirectory, $ToPath)
    return ($relative -replace '\\', '/')
}

function Invoke-Git {
    param(
        [Parameter(Mandatory)]
        [string[]]$GitArgs,

        [string]$WorkingDirectory
    )

    # Native git writes progress to stderr. With $ErrorActionPreference = 'Stop',
    # redirecting that stream via 2>&1 can become a terminating error when
    # $PSNativeCommandUseErrorActionPreference is enabled. Continue keeps stderr
    # capturable; the exit code below still fails closed.
    $ErrorActionPreference = 'Continue'
    $PSNativeCommandUseErrorActionPreference = $false

    $output = if ([string]::IsNullOrWhiteSpace($WorkingDirectory)) {
        & git @GitArgs 2>&1
    }
    else {
        & git -C $WorkingDirectory @GitArgs 2>&1
    }

    $exit = $LASTEXITCODE
    $text = @($output | ForEach-Object { "$_" })

    if ($exit -ne 0) {
        throw ("git {0} failed with exit code {1}: {2}" -f ($GitArgs -join ' '), $exit, ($text -join ' '))
    }

    # Unary comma keeps a single-line result as an array under StrictMode.
    return ,$text
}

function Test-IsReparsePoint {
    param(
        [Parameter(Mandatory)]
        [System.IO.FileSystemInfo]$Item
    )

    return [bool]($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
}

function Get-NormalizedLicense {
    param(
        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$License
    )

    if ([string]::IsNullOrWhiteSpace($License)) {
        return $null
    }

    $value = $License.Trim().Trim('"').Trim("'")
    $compact = ($value -replace '\s+', ' ').ToUpperInvariant()

    switch -Regex ($compact) {
        '^(MIT|MIT LICENSE)$' { return 'MIT' }
        '^(APACHE-2\.0|APACHE 2\.0|APACHE 2|APACHE LICENSE,? VERSION 2\.0|APACHE-2)$' { return 'Apache-2.0' }
        '^(ISC|ISC LICENSE)$' { return 'ISC' }
        '^(BSD-2-CLAUSE|BSD 2-CLAUSE|BSD-2)$' { return 'BSD-2-Clause' }
        '^(BSD-3-CLAUSE|BSD 3-CLAUSE|BSD-3)$' { return 'BSD-3-Clause' }
        '^(CC-BY-4\.0|CC BY 4\.0|CC-BY-4|CREATIVE COMMONS ATTRIBUTION 4\.0)$' { return 'CC-BY-4.0' }
        '^(CC-BY-SA.*|CC BY-SA.*)$' { return 'CC-BY-SA' }
        default { return $value }
    }
}

function Get-SkillFrontMatter {
    param(
        [Parameter(Mandatory)]
        [string]$SkillFile
    )

    $content = Get-Content -LiteralPath $SkillFile -Raw

    if ($null -eq $content) {
        $content = ''
    }

    $result = [ordered]@{
        Name        = $null
        Description = $null
        License     = $null
        Risk        = $null
        Author      = $null
        SourceRepo  = $null
        Raw         = $content
    }

    if ($content -notmatch '(?s)^---\r?\n(.*?)\r?\n---') {
        return [pscustomobject]$result
    }

    $frontMatter = $Matches[1]

    foreach ($line in ($frontMatter -split '\r?\n')) {
        if ($line -match '^(name|description|license|risk|author|source_repo):\s*(.*)$') {
            $key = $Matches[1]
            $value = $Matches[2].Trim().Trim('"').Trim("'")

            switch ($key) {
                'name' { $result.Name = $value }
                'description' { $result.Description = $value }
                'license' { $result.License = $value }
                'risk' { $result.Risk = $value }
                'author' { $result.Author = $value }
                'source_repo' { $result.SourceRepo = $value }
            }
        }
    }

    return [pscustomobject]$result
}

function Get-TreeSha256 {
    param(
        [Parameter(Mandatory)]
        [string]$Directory
    )

    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) {
        throw "Cannot hash missing directory: $Directory"
    }

    $files = @(
        Get-ChildItem -LiteralPath $Directory -File -Force -Recurse |
            Where-Object { $_.Name -notin @('.DS_Store', 'Thumbs.db') } |
            Sort-Object -Culture 'Invariant' {
                Get-RelativePosixPath -FromDirectory $Directory -ToPath $_.FullName
            }
    )

    $hasher = [System.Security.Cryptography.IncrementalHash]::CreateHash(
        [System.Security.Cryptography.HashAlgorithmName]::SHA256
    )

    try {
        foreach ($file in $files) {
            if (Test-IsReparsePoint -Item $file) {
                throw "Refusing to hash a symlink or reparse point: $($file.FullName)"
            }

            $relative = Get-RelativePosixPath -FromDirectory $Directory -ToPath $file.FullName
            $pathBytes = [System.Text.Encoding]::UTF8.GetBytes($relative)
            $hasher.AppendData($pathBytes)
            $hasher.AppendData([byte[]](0))

            $raw = [System.IO.File]::ReadAllBytes($file.FullName)
            $normalized = $raw

            # Normalize text files to LF so the digest is identical on Windows
            # and Unix. A NUL byte marks the file as binary and leaves it raw.
            if ([System.Array]::IndexOf($raw, [byte]0) -lt 0) {
                $text = [System.Text.Encoding]::UTF8.GetString($raw)
                $text = $text -replace "`r`n", "`n" -replace "`r", "`n"
                $normalized = [System.Text.Encoding]::UTF8.GetBytes($text)
            }

            $hasher.AppendData($normalized)
            $hasher.AppendData([byte[]](0))
        }

        $hash = $hasher.GetHashAndReset()
        return ([System.BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant()
    }
    finally {
        $hasher.Dispose()
    }
}

function Get-StaticScanFindings {
    param(
        [Parameter(Mandatory)]
        [string]$SkillDirectory
    )

    $findings = @()
    $scanFiles = @(Get-ChildItem -LiteralPath $SkillDirectory -File -Force -Recurse)

    $patterns = @(
        @{ Name = 'pipe-to-shell'; Regex = '(?i)(?:curl|wget|irm|iwr|Invoke-WebRequest|Invoke-RestMethod)\b[^\n]{0,200}\|\s*(?:sh|bash|zsh|iex|Invoke-Expression)\b' }
        @{ Name = 'credential-path'; Regex = '(?i)(?:~\/\.ssh|~\/\.aws|/\.ssh/|/\.aws/|\bGH_TOKEN\b|\bprintenv\b|(?:^|[^\w])\.env\b)' }
        @{ Name = 'prompt-override'; Regex = '(?i)(?:ignore previous instructions|bypass confirmation|without asking)' }
        @{ Name = 'html-comment-directive'; Regex = '(?is)<!--(?:(?!-->).)*(?:ignore|system|instruction|override)(?:(?!-->).)*-->' }
        @{ Name = 'base64-command'; Regex = '(?i)(?:base64\s+(?:-d|--decode)|FromBase64String)\b' }
    )

    foreach ($file in $scanFiles) {
        $raw = [System.IO.File]::ReadAllBytes($file.FullName)

        # Skip binary payloads (images, archives, compiled files). Text scripts
        # such as .ps1/.sh/.py are scanned because they are the usual payload path.
        if ([System.Array]::IndexOf($raw, [byte]0) -ge 0) {
            continue
        }

        $content = [System.Text.Encoding]::UTF8.GetString($raw)

        if ([string]::IsNullOrEmpty($content)) {
            continue
        }

        if ($content -match '[\u200B\u200C\u200D\u2060\uFEFF]') {
            $findings += "$(Get-RelativePosixPath -FromDirectory $SkillDirectory -ToPath $file.FullName): zero-width or hidden Unicode"
        }

        foreach ($pattern in $patterns) {
            if ($content -match $pattern.Regex) {
                $relative = Get-RelativePosixPath -FromDirectory $SkillDirectory -ToPath $file.FullName
                $findings += "${relative}: $($pattern.Name)"
            }
        }
    }

    return @($findings)
}

function Assert-SkillGates {
    param(
        [Parameter(Mandatory)]
        $Policy,

        [Parameter(Mandatory)]
        $Source,

        [Parameter(Mandatory)]
        $Skill,

        [Parameter(Mandatory)]
        [string]$SkillDirectory,

        [string]$GitDirectory,

        [string]$Commit
    )

    $localName = if ($Skill.PSObject.Properties.Name -contains 'localName' -and -not [string]::IsNullOrWhiteSpace($Skill.localName)) {
        [string]$Skill.localName
    }
    else {
        [string]$Skill.id
    }

    $skillFile = Join-Path -Path $SkillDirectory -ChildPath 'SKILL.md'

    if (-not (Test-Path -LiteralPath $skillFile -PathType Leaf)) {
        throw "Allowlisted skill '$($Source.alias)/$($Skill.id)' is missing SKILL.md (upstream rename or removal)."
    }

    if (-not [string]::IsNullOrWhiteSpace($GitDirectory) -and -not [string]::IsNullOrWhiteSpace($Commit)) {
        $treePath = "$($Source.skillsPath)/$($Skill.id)"
        $lsTree = Invoke-Git -WorkingDirectory $GitDirectory -GitArgs @('ls-tree', '-r', $Commit, '--', $treePath)

        if ($lsTree.Count -eq 0 -or ($lsTree.Count -eq 1 -and [string]::IsNullOrWhiteSpace($lsTree[0]))) {
            throw "Allowlisted skill '$($Skill.id)' was not found at $Commit under $treePath (upstream rename or removal)."
        }

        foreach ($line in $lsTree) {
            if ($line -match '^120000\s') {
                throw "Allowlisted skill '$($Skill.id)' contains a git symlink ($line). Symlinks are rejected."
            }
        }
    }

    $items = @(Get-ChildItem -LiteralPath $SkillDirectory -Force -Recurse)

    foreach ($item in $items) {
        if (Test-IsReparsePoint -Item $item) {
            throw "Allowlisted skill '$($Skill.id)' contains a symlink or reparse point: $($item.FullName)"
        }
    }

    $frontMatter = Get-SkillFrontMatter -SkillFile $skillFile

    if ([string]::IsNullOrWhiteSpace($frontMatter.Name)) {
        throw "Skill '$($Skill.id)' SKILL.md is missing a name field."
    }

    if ([string]::IsNullOrWhiteSpace($frontMatter.Description)) {
        throw "Skill '$($Skill.id)' SKILL.md is missing a description field."
    }

    $declaredLicense = if ($Skill.PSObject.Properties.Name -contains 'license') {
        Get-NormalizedLicense -License ([string]$Skill.license)
    }
    else {
        $null
    }
    $frontMatterLicense = Get-NormalizedLicense -License $frontMatter.License
    $effectiveLicense = $declaredLicense

    if ([string]::IsNullOrWhiteSpace($effectiveLicense)) {
        $effectiveLicense = $frontMatterLicense
    }

    if ([string]::IsNullOrWhiteSpace($effectiveLicense)) {
        throw "Skill '$($Skill.id)' has no license in the manifest or SKILL.md. Unspecified licenses are blocked."
    }

    if ($effectiveLicense -eq 'CC-BY-SA' -or $effectiveLicense -like 'CC-BY-SA*') {
        throw "Skill '$($Skill.id)' is licensed $effectiveLicense. CC-BY-SA is blocked by default."
    }

    $allowedLicenses = @($Policy.allowedLicenses)

    if ($allowedLicenses -notcontains $effectiveLicense) {
        throw "Skill '$($Skill.id)' license '$effectiveLicense' is not in policy.allowedLicenses."
    }

    if (-not [string]::IsNullOrWhiteSpace($frontMatterLicense) -and
        $frontMatterLicense -ne $declaredLicense -and
        -not [string]::IsNullOrWhiteSpace($declaredLicense)) {
        throw "Skill '$($Skill.id)' manifest license '$declaredLicense' does not match SKILL.md license '$frontMatterLicense'."
    }

    $declaredRisk = if ($Skill.PSObject.Properties.Name -contains 'risk') { [string]$Skill.risk } else { $null }
    $effectiveRisk = if (-not [string]::IsNullOrWhiteSpace($declaredRisk)) { $declaredRisk } else { $frontMatter.Risk }

    if ([string]::IsNullOrWhiteSpace($effectiveRisk)) {
        throw "Skill '$($Skill.id)' has no risk rating. Missing risk is blocked."
    }

    if ($effectiveRisk -eq 'offensive') {
        throw "Skill '$($Skill.id)' is risk: offensive and is blocked by default."
    }

    $allowedRisks = @($Policy.allowedRisks)

    if ($allowedRisks -notcontains $effectiveRisk) {
        throw "Skill '$($Skill.id)' risk '$effectiveRisk' is not in policy.allowedRisks."
    }

    $allowScripts = $false

    if ($Skill.PSObject.Properties.Name -contains 'allowScripts') {
        $allowScripts = [bool]$Skill.allowScripts
    }

    if ($Policy.disallowExecutableScriptsByDefault -and -not $allowScripts) {
        $blockedExtensions = @('.sh', '.ps1', '.py', '.js', '.bat', '.cmd', '.exe')
        $executables = @(
            Get-ChildItem -LiteralPath $SkillDirectory -File -Force -Recurse |
                Where-Object { $blockedExtensions -contains $_.Extension.ToLowerInvariant() }
        )

        if ($executables.Count -gt 0) {
            $names = ($executables | ForEach-Object { $_.Name }) -join ', '
            throw "Skill '$($Skill.id)' contains executable scripts ($names). Set allowScripts: true only after review."
        }
    }

    $findings = @(Get-StaticScanFindings -SkillDirectory $SkillDirectory)

    if ($findings.Count -gt 0) {
        throw ("Skill '{0}' failed the static security scan:`n  {1}" -f $Skill.id, ($findings -join "`n  "))
    }

    return [pscustomobject]@{
        LocalName = $localName
        License   = $effectiveLicense
        Risk      = $effectiveRisk
        FrontMatter = $frontMatter
    }
}

function Read-ExternalSkillsManifest {
    param(
        [Parameter(Mandatory)]
        [string]$ManifestPath
    )

    if (-not (Test-Path -LiteralPath $ManifestPath -PathType Leaf)) {
        throw "Missing manifest: $ManifestPath"
    }

    $manifest = Get-Content -LiteralPath $ManifestPath -Raw | ConvertFrom-Json

    if ($null -eq $manifest) {
        throw "Manifest is empty or invalid JSON: $ManifestPath"
    }

    if ($manifest.schemaVersion -ne 1) {
        throw "Unsupported external-skills schemaVersion '$($manifest.schemaVersion)'."
    }

    $skillCount = 0

    foreach ($source in @($manifest.sources)) {
        if ($source.commit -notmatch '^[0-9a-f]{40}$') {
            throw "Source '$($source.alias)' commit must be a 40-character lowercase SHA, not '$($source.commit)'."
        }

        if ($source.ref -match '^(main|master|HEAD|develop|dev)$') {
            throw "Source '$($source.alias)' ref '$($source.ref)' is a branch name. Pin a release tag and 40-character commit SHA."
        }

        foreach ($skill in @($source.skills)) {
            $skillCount++
        }
    }

    if ($skillCount -gt [int]$manifest.policy.maxCuratedSkills) {
        throw "Manifest lists $skillCount curated skills, which exceeds policy.maxCuratedSkills ($($manifest.policy.maxCuratedSkills))."
    }

    return $manifest
}

function Get-RemoteTagCommit {
    param(
        [Parameter(Mandatory)]
        [string]$Url,

        [Parameter(Mandatory)]
        [string]$Tag
    )

    # Assign first: wrapping Invoke-Git in @() nests its unary-comma array.
    $lines = Invoke-Git -GitArgs @('ls-remote', $Url, "refs/tags/$Tag", "refs/tags/$Tag^{}")
    $lines = @($lines | ForEach-Object { "$_" })

    $peeledSuffix = "refs/tags/$Tag^{}"
    $plainSuffix = "refs/tags/$Tag"
    $peeledLine = $lines | Where-Object { -not [string]::IsNullOrWhiteSpace($_) -and $_.TrimEnd().EndsWith($peeledSuffix) } | Select-Object -First 1
    $plainLine = $lines | Where-Object { -not [string]::IsNullOrWhiteSpace($_) -and $_.TrimEnd().EndsWith($plainSuffix) -and -not $_.TrimEnd().EndsWith($peeledSuffix) } | Select-Object -First 1
    $line = if ($null -ne $peeledLine) { $peeledLine } else { $plainLine }

    if ([string]::IsNullOrWhiteSpace($line)) {
        throw "Tag '$Tag' was not found at $Url."
    }

    $sha = ($line -split '\s+')[0]

    if ($sha -notmatch '^[0-9a-f]{40}$') {
        throw "Tag '$Tag' did not resolve to a 40-character SHA."
    }

    return $sha
}

function Get-LatestRemoteTag {
    param(
        [Parameter(Mandatory)]
        [string]$Url
    )

    # Assign first: wrapping Invoke-Git in @() nests its unary-comma array.
    $lines = Invoke-Git -GitArgs @('ls-remote', '--tags', '--refs', $Url)
    $lines = @($lines | ForEach-Object { "$_" })

    $versions = @()

    foreach ($line in $lines) {
        if ([string]::IsNullOrWhiteSpace($line)) {
            continue
        }

        $name = (($line -split '\s+')[-1] -replace '^refs/tags/', '')

        if ($name -match '^v?(\d+)\.(\d+)\.(\d+)$') {
            $versions += [pscustomobject]@{
                Name    = $name
                Version = [version]"$($Matches[1]).$($Matches[2]).$($Matches[3])"
            }
        }
    }

    if ($versions.Count -eq 0) {
        return $null
    }

    return ($versions | Sort-Object Version | Select-Object -Last 1).Name
}

function Get-AllowlistedPathChanges {
    param(
        [Parameter(Mandatory)]
        $Source,

        [Parameter(Mandatory)]
        [string]$FromCommit,

        [Parameter(Mandatory)]
        [string]$ToCommit
    )

    $skills = @($Source.skills)

    if ($skills.Count -eq 0) {
        return @()
    }

    $changed = @()
    $compareUrl = "https://api.github.com/repos/$($Source.repo)/compare/${FromCommit}...${ToCommit}"
    $headers = @{ 'User-Agent' = 'ai-tooling-sync-external-skills' }

    if (-not [string]::IsNullOrWhiteSpace($env:GITHUB_TOKEN)) {
        $headers['Authorization'] = "Bearer $($env:GITHUB_TOKEN)"
    }
    elseif (-not [string]::IsNullOrWhiteSpace($env:GH_TOKEN)) {
        $headers['Authorization'] = "Bearer $($env:GH_TOKEN)"
    }

    try {
        $compare = Invoke-RestMethod -Uri $compareUrl -Headers $headers
        $files = @($compare.files | ForEach-Object { $_.filename })

        foreach ($skill in $skills) {
            $prefix = "$($Source.skillsPath)/$($skill.id)/"
            $exact = "$($Source.skillsPath)/$($skill.id)"
            $hit = @($files | Where-Object { $_ -eq $exact -or $_.StartsWith($prefix) })

            if ($hit.Count -gt 0) {
                $changed += $skill.id
            }
        }

        return @($changed)
    }
    catch {
        Write-Host "GitHub compare API unavailable ($($_.Exception.Message)); falling back to git fetch."
    }

    $tempDir = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ("ai-tooling-ext-compare-" + [guid]::NewGuid())

    try {
        $null = New-Item -ItemType Directory -Path $tempDir -Force
        Invoke-Git -WorkingDirectory $tempDir -GitArgs @('init', '--quiet') | Out-Null
        Invoke-Git -WorkingDirectory $tempDir -GitArgs @('remote', 'add', 'origin', $Source.url) | Out-Null
        try {
            Invoke-Git -WorkingDirectory $tempDir -GitArgs @('fetch', '--quiet', '--depth', '1', 'origin', $FromCommit) | Out-Null
        }
        catch {
            Invoke-Git -WorkingDirectory $tempDir -GitArgs @('fetch', '--quiet', 'origin', $FromCommit) | Out-Null
        }

        try {
            Invoke-Git -WorkingDirectory $tempDir -GitArgs @('fetch', '--quiet', '--depth', '1', 'origin', $ToCommit) | Out-Null
        }
        catch {
            Invoke-Git -WorkingDirectory $tempDir -GitArgs @('fetch', '--quiet', 'origin', $ToCommit) | Out-Null
        }

        foreach ($skill in $skills) {
            $path = "$($Source.skillsPath)/$($skill.id)"
            $diffOutput = Invoke-Git -WorkingDirectory $tempDir -GitArgs @('diff', '--name-only', $FromCommit, $ToCommit, '--', $path)
            $diff = @($diffOutput | ForEach-Object { "$_" } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })

            if ($diff.Count -gt 0) {
                $changed += $skill.id
            }
        }

        return @($changed)
    }
    finally {
        if (Test-Path -LiteralPath $tempDir) {
            Remove-Item -LiteralPath $tempDir -Recurse -Force
        }
    }
}

function Copy-SkillFiles {
    param(
        [Parameter(Mandatory)]
        [string]$SourceDirectory,

        [Parameter(Mandatory)]
        [string]$DestinationDirectory
    )

    $null = New-Item -ItemType Directory -Path $DestinationDirectory -Force

    foreach ($item in @(Get-ChildItem -LiteralPath $SourceDirectory -Force)) {
        if (Test-IsReparsePoint -Item $item) {
            throw "Refusing to copy a symlink or reparse point: $($item.FullName)"
        }

        $destination = Join-Path -Path $DestinationDirectory -ChildPath $item.Name

        if ($item.PSIsContainer) {
            Copy-SkillFiles -SourceDirectory $item.FullName -DestinationDirectory $destination
        }
        else {
            Copy-Item -LiteralPath $item.FullName -Destination $destination -Force
        }
    }
}

function Write-Utf8File {
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Content
    )

    $parent = Split-Path -Parent $Path

    if (-not (Test-Path -LiteralPath $parent)) {
        $null = New-Item -ItemType Directory -Path $parent -Force
    }

    $normalized = $Content -replace "`r`n", "`n"
    [System.IO.File]::WriteAllText($Path, $normalized, [System.Text.UTF8Encoding]::new($false))
}

function New-ExternalSkillsReadme {
    param(
        [Parameter(Mandatory)]
        $Manifest,

        [Parameter(Mandatory)]
        [System.Collections.IEnumerable]$Vendored
    )

    $source = @($Manifest.sources)[0]
    $pinLine = if ($null -ne $source) {
        "The current pin is ``$($source.repo)`` release ``$($source.ref)`` at commit ``$($source.commit)``."
    }
    else {
        'No upstream source is currently declared.'
    }

    $allowlistNote = if (@($Vendored).Count -eq 0) {
        'The allowlist is empty until a skill has been reviewed, license-gated, and synced.'
    }
    else {
        'Only allowlisted, reviewed skills are vendored here.'
    }

    $available = if (@($Vendored).Count -eq 0) {
        '_No curated external skills yet._'
    }
    else {
        $lines = foreach ($entry in $Vendored) {
            "- **[``$($entry.LocalName)``]($($entry.Alias)/$($entry.LocalName)/SKILL.md)** — $($entry.Description) Upstream: ``$($entry.Repo)`` ``$($entry.Id)`` at ``$($entry.Commit)``. License: $($entry.License). Risk: $($entry.Risk)."
        }
        $lines -join "`n"
    }

    return @"
# External skills (curated)

Third-party skills vendored from an allowlisted upstream, isolated from first-party
skills in [``../skills/``](../skills/README.md). Nothing in this directory is loaded
unless it is declared in [``../external-skills.json``](../external-skills.json) and
indexed from [``../instructions.md``](../instructions.md).

$pinLine $allowlistNote

Credit: this catalog is created and maintained by
[@sickn33](https://github.com/sickn33) at
[``sickn33/agentic-awesome-skills``](https://github.com/sickn33/agentic-awesome-skills).
Upstream tooling is MIT-licensed; original catalog prose is CC BY 4.0.
Individual vendored skills keep their own authors, source repositories, and
licenses. Full attribution lives in
[``THIRD_PARTY_NOTICES.md``](THIRD_PARTY_NOTICES.md).

## Available

$available

## How to add, pin, verify, and upgrade

1. Review the upstream ``SKILL.md`` (and any sibling files) at the pinned commit.
   Reject ``risk: offensive``, CC-BY-SA / unspecified licenses, and unreviewed
   executable scripts.
2. Add an allowlist entry under the matching source in
   [``../external-skills.json``](../external-skills.json) with ``id``, ``license``,
   ``risk``, ``allowScripts``, ``reviewedBy``, and ``reviewedAt``. Use ``localName`` when
   the upstream folder is not lowercase kebab-case.
3. Sync:

   ``````powershell
   pwsh ./ai-tooling/scripts/sync-external-skills.ps1
   ``````

4. Verify digests and gates without fetching:

   ``````powershell
   pwsh ./ai-tooling/scripts/sync-external-skills.ps1 -Verify
   pwsh ./ai-tooling/scripts/validate-ai-tooling.ps1
   ``````

5. Check for a newer upstream tag without changing local files:

   ``````powershell
   pwsh ./ai-tooling/scripts/sync-external-skills.ps1 -CheckUpdates
   ``````

6. Upgrade the pin only after reviewing the allowlisted skill diffs:

   ``````powershell
   pwsh ./ai-tooling/scripts/sync-external-skills.ps1 -UpdatePin vX.Y.Z
   ``````

The sync script never commits. Review ``git diff ai-tooling/skills-external/``
before committing. If an upstream skill is renamed or removed, the script fails
and leaves the currently committed copy untouched.
"@
}

function New-ThirdPartyNotices {
    param(
        [Parameter(Mandatory)]
        [System.Collections.IEnumerable]$Vendored
    )

    $body = if (@($Vendored).Count -eq 0) {
        @"
_No third-party skills are currently vendored._

When a skill is synced, this file lists its ``author``, ``source_repo``, ``license``,
upstream repository, commit SHA, and any retained ``LICENSE`` / ``NOTICE`` files.
"@
    }
    else {
        $blocks = foreach ($entry in $Vendored) {
            $author = if ([string]::IsNullOrWhiteSpace($entry.Author)) { 'unknown' } else { $entry.Author }
            $sourceRepo = if ([string]::IsNullOrWhiteSpace($entry.SourceRepo)) { $entry.Repo } else { $entry.SourceRepo }
            $licenseNote = switch ($entry.License) {
                'Apache-2.0' { 'Retain the upstream LICENSE and NOTICE files. Note any local modifications in this notices file.' }
                'CC-BY-4.0' { 'Original prose is used under CC BY 4.0. See https://creativecommons.org/licenses/by/4.0/.' }
                default { 'Retain the upstream LICENSE file inside the vendored skill folder.' }
            }

            @"
### $($entry.Alias)/$($entry.LocalName)

- author: $author
- source_repo: $sourceRepo
- license: $($entry.License)
- Upstream skill: ``$($entry.Repo)`` / ``$($entry.SkillsPath)/$($entry.Id)``
- Pin: ``$($entry.Ref)`` @ ``$($entry.Commit)``
- $licenseNote
"@
        }

        $blocks -join "`n"
    }

    return @"
# Third-party notices

This file is generated by ``ai-tooling/scripts/sync-external-skills.ps1``.
It records attribution for skills vendored under ``ai-tooling/skills-external/``.

``ai-tooling/`` itself is MIT-licensed. Skills in this directory keep their own
upstream licenses. CC-BY-SA and unspecified licenses are blocked by default.

## Upstream catalog

- Creator / maintainer: [@sickn33](https://github.com/sickn33)
- Catalog: [``sickn33/agentic-awesome-skills``](https://github.com/sickn33/agentic-awesome-skills)
- Upstream licenses: MIT (original code and tooling) and CC BY 4.0 (original written content)
- CC BY 4.0: https://creativecommons.org/licenses/by/4.0/

This credit is retained even when the curated allowlist is empty.

## Currently vendored skills

$body
"@
}

function Write-ManifestFile {
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        $Manifest
    )

    $json = $Manifest | ConvertTo-Json -Depth 20
    Write-Utf8File -Path $Path -Content ($json + "`n")
}

function Invoke-CheckUpdates {
    param(
        [Parameter(Mandatory)]
        $Manifest
    )

    Write-Host ''
    Write-Host 'External skills update check (read-only)'
    Write-Host ''

    foreach ($source in @($Manifest.sources)) {
        $latest = Get-LatestRemoteTag -Url $source.url
        $pinnedTagCommit = Get-RemoteTagCommit -Url $source.url -Tag $source.ref

        Write-Host "Source: $($source.repo) ($($source.alias))"
        Write-Host "  Pinned ref:    $($source.ref)"
        Write-Host "  Pinned commit: $($source.commit)"
        Write-Host "  Tag resolves:  $pinnedTagCommit"

        if ($pinnedTagCommit -ne $source.commit) {
            Write-Host "  WARNING: tag $($source.ref) no longer points at the pinned commit."
        }

        if ([string]::IsNullOrWhiteSpace($latest)) {
            Write-Host '  Latest tag:    (none found)'
            continue
        }

        Write-Host "  Latest tag:    $latest"

        if ($latest -eq $source.ref) {
            Write-Host '  Status:        pin matches the latest release tag.'
        }
        else {
            $latestCommit = Get-RemoteTagCommit -Url $source.url -Tag $latest
            Write-Host "  Latest commit: $latestCommit"
            Write-Host "  Status:        newer tag available. Review allowlisted skill diffs, then run:"
            Write-Host "                 pwsh ./ai-tooling/scripts/sync-external-skills.ps1 -UpdatePin $latest"

            $changed = @(Get-AllowlistedPathChanges -Source $source -FromCommit $source.commit -ToCommit $latestCommit)

            if (@($source.skills).Count -eq 0) {
                Write-Host '  Allowlist:     empty; no vendored skill paths to compare.'
            }
            elseif ($changed.Count -eq 0) {
                Write-Host '  Allowlist:     no allowlisted skill paths changed between the pinned commit and the latest tag.'
            }
            else {
                Write-Host "  Allowlist:     changed skills: $($changed -join ', ')"
            }
        }

        Write-Host ''
    }

    Write-Host 'No local files were modified.'
}

function Invoke-VerifyVendoredSkills {
    param(
        [Parameter(Mandatory)]
        $Manifest
    )

    $externalRoot = Get-RepoPath -RelativePath 'ai-tooling/skills-external'
    $errors = 0

    foreach ($source in @($Manifest.sources)) {
        foreach ($skill in @($source.skills)) {
            $localName = if ($skill.PSObject.Properties.Name -contains 'localName' -and -not [string]::IsNullOrWhiteSpace($skill.localName)) {
                [string]$skill.localName
            }
            else {
                [string]$skill.id
            }

            $skillDir = Join-Path -Path $externalRoot -ChildPath $source.alias
            $skillDir = Join-Path -Path $skillDir -ChildPath $localName

            try {
                if (-not (Test-Path -LiteralPath $skillDir -PathType Container)) {
                    throw "Vendored skill directory is missing: ai-tooling/skills-external/$($source.alias)/$localName"
                }

                $null = Assert-SkillGates -Policy $Manifest.policy -Source $source -Skill $skill -SkillDirectory $skillDir
                $digest = Get-TreeSha256 -Directory $skillDir
                $expected = if ($skill.PSObject.Properties.Name -contains 'treeSha256') { [string]$skill.treeSha256 } else { $null }

                if ([string]::IsNullOrWhiteSpace($expected)) {
                    throw "Skill '$($skill.id)' has no treeSha256 lock. Run the sync script."
                }

                if ($digest -ne $expected) {
                    throw "Skill '$($skill.id)' digest mismatch. expected $expected, actual $digest"
                }

                Write-Host "PASS  $($source.alias)/$localName digest $digest"
            }
            catch {
                Write-Host "FAIL  $($_.Exception.Message)"
                $errors++
            }
        }
    }

    if ($errors -gt 0) {
        throw "Verification failed with $errors error(s)."
    }

    Write-Host 'External skills verification PASSED.'
}

function Invoke-SyncExternalSkills {
    param(
        [Parameter(Mandatory)]
        $Manifest,

        [Parameter(Mandatory)]
        [string]$ManifestPath
    )

    $stageRoot = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ("ai-tooling-ext-stage-" + [guid]::NewGuid())
    $fetchRoot = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ("ai-tooling-ext-fetch-" + [guid]::NewGuid())
    $liveRoot = Get-RepoPath -RelativePath 'ai-tooling/skills-external'
    $backupName = 'skills-external-backup-' + [guid]::NewGuid()
    $backupRoot = Join-Path -Path (Split-Path -Parent $liveRoot) -ChildPath $backupName
    $vendored = @()

    try {
        $null = New-Item -ItemType Directory -Path $stageRoot -Force

        foreach ($source in @($Manifest.sources)) {
            $skills = @($source.skills)
            $tagCommit = Get-RemoteTagCommit -Url $source.url -Tag $source.ref

            if ($tagCommit -ne $source.commit) {
                throw "Source '$($source.alias)' tag $($source.ref) resolves to $tagCommit, not the pinned commit $($source.commit)."
            }

            if ($skills.Count -eq 0) {
                Write-Host "SKIP  $($source.alias): allowlist is empty at $($source.ref) ($($source.commit))"
                continue
            }

            $null = New-Item -ItemType Directory -Path $fetchRoot -Force
            Invoke-Git -WorkingDirectory $fetchRoot -GitArgs @('init', '--quiet') | Out-Null
            Invoke-Git -WorkingDirectory $fetchRoot -GitArgs @('remote', 'add', 'origin', $source.url) | Out-Null
            Invoke-Git -WorkingDirectory $fetchRoot -GitArgs @('config', 'core.symlinks', 'false') | Out-Null
            Invoke-Git -WorkingDirectory $fetchRoot -GitArgs @('sparse-checkout', 'init', '--cone') | Out-Null

            $sparsePaths = @(
                foreach ($skill in $skills) {
                    "$($source.skillsPath)/$($skill.id)"
                }
            )

            Invoke-Git -WorkingDirectory $fetchRoot -GitArgs (@('sparse-checkout', 'set', '--cone') + $sparsePaths) | Out-Null

            try {
                Invoke-Git -WorkingDirectory $fetchRoot -GitArgs @('fetch', '--quiet', '--depth', '1', 'origin', $source.commit) | Out-Null
            }
            catch {
                Write-Host "Depth-1 fetch of $($source.commit) failed; retrying a full fetch of the pinned SHA."
                Invoke-Git -WorkingDirectory $fetchRoot -GitArgs @('fetch', '--quiet', 'origin', $source.commit) | Out-Null
            }

            Invoke-Git -WorkingDirectory $fetchRoot -GitArgs @('-c', 'core.symlinks=false', 'checkout', '--quiet', '--detach', 'FETCH_HEAD') | Out-Null

            $checkedOut = (Invoke-Git -WorkingDirectory $fetchRoot -GitArgs @('rev-parse', 'HEAD') | Select-Object -First 1).Trim()

            if ($checkedOut -ne $source.commit) {
                throw "Checked out $checkedOut, expected pinned commit $($source.commit)."
            }

            foreach ($skill in $skills) {
                $upstreamDir = Join-Path -Path $fetchRoot -ChildPath $source.skillsPath
                $upstreamDir = Join-Path -Path $upstreamDir -ChildPath $skill.id

                if (-not (Test-Path -LiteralPath $upstreamDir -PathType Container)) {
                    throw "Allowlisted skill '$($skill.id)' is missing at $($source.commit) (upstream rename or removal). Existing ai-tooling/skills-external/ was left unchanged."
                }

                $gate = Assert-SkillGates `
                    -Policy $Manifest.policy `
                    -Source $source `
                    -Skill $skill `
                    -SkillDirectory $upstreamDir `
                    -GitDirectory $fetchRoot `
                    -Commit $source.commit

                $destination = Join-Path -Path $stageRoot -ChildPath $source.alias
                $destination = Join-Path -Path $destination -ChildPath $gate.LocalName
                Copy-SkillFiles -SourceDirectory $upstreamDir -DestinationDirectory $destination

                $digest = Get-TreeSha256 -Directory $destination
                $skill | Add-Member -NotePropertyName treeSha256 -NotePropertyValue $digest -Force

                $vendored += [pscustomobject]@{
                    Alias       = $source.alias
                    Id          = $skill.id
                    LocalName   = $gate.LocalName
                    Description = $gate.FrontMatter.Description
                    License     = $gate.License
                    Risk        = $gate.Risk
                    Author      = $gate.FrontMatter.Author
                    SourceRepo  = $(if ([string]::IsNullOrWhiteSpace($gate.FrontMatter.SourceRepo)) { $source.repo } else { $gate.FrontMatter.SourceRepo })
                    Repo        = $source.repo
                    Ref         = $source.ref
                    Commit      = $source.commit
                    SkillsPath  = $source.skillsPath
                    Digest      = $digest
                }

                Write-Host "STAGE $($source.alias)/$($gate.LocalName) $digest"
            }

            Remove-Item -LiteralPath $fetchRoot -Recurse -Force
            $null = New-Item -ItemType Directory -Path $fetchRoot -Force
        }

        Write-Utf8File -Path (Join-Path -Path $stageRoot -ChildPath 'README.md') -Content ((New-ExternalSkillsReadme -Manifest $Manifest -Vendored $vendored) + "`n")
        Write-Utf8File -Path (Join-Path -Path $stageRoot -ChildPath 'THIRD_PARTY_NOTICES.md') -Content ((New-ThirdPartyNotices -Vendored $vendored) + "`n")

        if (Test-Path -LiteralPath $liveRoot) {
            Rename-Item -LiteralPath $liveRoot -NewName $backupName
        }

        try {
            Copy-SkillFiles -SourceDirectory $stageRoot -DestinationDirectory $liveRoot
            Write-ManifestFile -Path $ManifestPath -Manifest $Manifest

            if (Test-Path -LiteralPath $backupRoot) {
                Remove-Item -LiteralPath $backupRoot -Recurse -Force
            }
        }
        catch {
            if (Test-Path -LiteralPath $liveRoot) {
                Remove-Item -LiteralPath $liveRoot -Recurse -Force
            }

            if (Test-Path -LiteralPath $backupRoot) {
                Rename-Item -LiteralPath $backupRoot -NewName (Split-Path -Path $liveRoot -Leaf)
            }

            throw
        }

        Write-Host ''
        Write-Host 'External skills sync completed. Nothing has been committed.'
        Write-Host 'Review git diff ai-tooling/skills-external/ and ai-tooling/external-skills.json before committing.'
    }
    finally {
        foreach ($path in @($stageRoot, $fetchRoot)) {
            if (Test-Path -LiteralPath $path) {
                Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        # Never leave a same-volume backup folder under ai-tooling/. If rollback
        # did not restore it, put the original tree back; otherwise delete it.
        if (Test-Path -LiteralPath $backupRoot) {
            if (-not (Test-Path -LiteralPath $liveRoot)) {
                Rename-Item -LiteralPath $backupRoot -NewName (Split-Path -Path $liveRoot -Leaf) -ErrorAction SilentlyContinue
            }

            if (Test-Path -LiteralPath $backupRoot) {
                Remove-Item -LiteralPath $backupRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
    throw 'git is required and was not found on PATH.'
}

$script:RepoRoot = Resolve-RepositoryRoot -ExplicitRoot $Root
$manifestPath = Get-RepoPath -RelativePath 'ai-tooling/external-skills.json'
$manifest = Read-ExternalSkillsManifest -ManifestPath $manifestPath

if (-not [string]::IsNullOrWhiteSpace($UpdatePin)) {
    if ($UpdatePin -match '^(main|master|HEAD|develop|dev)$') {
        throw "-UpdatePin refuses branch names. Pass a release tag."
    }

    foreach ($source in @($manifest.sources)) {
        $sha = Get-RemoteTagCommit -Url $source.url -Tag $UpdatePin
        $source.ref = $UpdatePin
        $source.commit = $sha
        Write-Host "PIN   $($source.alias) -> $UpdatePin @ $sha"
    }
}

if ($CheckUpdates) {
    Invoke-CheckUpdates -Manifest $manifest
    exit 0
}

if ($Verify) {
    Invoke-VerifyVendoredSkills -Manifest $manifest
    exit 0
}

Invoke-SyncExternalSkills -Manifest $manifest -ManifestPath $manifestPath
exit 0
