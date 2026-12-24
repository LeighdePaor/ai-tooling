#Requires -Version 7.0

<#
.SYNOPSIS
    Installs or updates a pinned release of open-ai-tooling's shared
    ai-tooling/ content into this repository, under ai-tooling/core/.

.DESCRIPTION
    Vendors a specific GitHub release of the open-ai-tooling repository into
    ai-tooling/core/ (agents, docs, skills, templates, instructions.md,
    README.md, skill-style-guide.md). ai-tooling/local/ is repo-owned and is
    never touched by this script. ai-tooling/version.json records exactly
    which release and commit is installed, so every update is a deliberate,
    reviewable change rather than a silently-floating reference to "latest".

    This script also installs itself, check-ai-tooling-update.ps1,
    sync-external-skills.ps1 and hard-safety-rules.ps1 into
    ai-tooling/scripts/ in this repository, so future updates don't require
    re-fetching a bootstrap script from the web.
    After vendoring, it refreshes the generated hard-safety-rules block in
    adapters that do not reliably expand `@` imports at load time.

    Requires the GitHub CLI (`gh`), authenticated against the source
    repository.

    Designed for:
      - Windows x64 / ARM64
      - macOS x64 / ARM64
      - Linux x64 / ARM64

    Requires PowerShell 7+ (pwsh).

    Nothing is committed automatically. Review `git status` / `git diff`
    after running, and commit the result yourself.

.PARAMETER Root
    Optional explicit repository root.

    When omitted, the script first searches upward from its own directory
    and then from the current working directory until it finds .git.

.PARAMETER Version
    The open-ai-tooling release tag to install (e.g. v1.2.0). Defaults to
    the latest release.

.PARAMETER Source
    The GitHub "owner/repo" to install from.

.EXAMPLE
    pwsh ./ai-tooling/scripts/update-ai-tooling.ps1 -Source LeighdePaor/ai-tooling

.EXAMPLE
    pwsh ./ai-tooling/scripts/update-ai-tooling.ps1 -Version v1.2.0 -Source LeighdePaor/ai-tooling
#>

[CmdletBinding()]
param(
    [Parameter()]
    [string]$Root,

    [Parameter()]
    [string]$Version,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$Source
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# Repository root discovery (same convention as setup-ai-tooling.ps1)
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

        # .git can be:
        #   - a directory for a normal Git repository
        #   - a file for a Git worktree/submodule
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

  pwsh ./update-ai-tooling.ps1 -Root <repository-path>
"@
}

function Test-AiToolingUpdateJsonProperty {
    param(
        [Parameter()]
        [AllowNull()]
        $Object,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Name
    )

    if ($null -eq $Object) {
        return $false
    }

    $properties = $Object.PSObject.Properties

    if ($null -eq $properties) {
        return $false
    }

    # Indexer lookup stays safe under StrictMode when the property is absent.
    return ($null -ne $properties[$Name])
}

function ConvertTo-AiToolingUpdateLf {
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

function Update-AiToolingLegacyMcpServersManifest {
    <#
    .SYNOPSIS
        Adds schemaVersion 1 to a legacy MCP manifest that predates that field.

    .DESCRIPTION
        Migrates only valid JSON objects that declare servers and omit
        schemaVersion. Manifests that already carry schemaVersion, including
        unsupported versions, are left unchanged so later verification can
        accept or reject them normally.

        Returns $true when the file was rewritten.
    #>
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$ManifestPath
    )

    if (-not (Test-Path -LiteralPath $ManifestPath -PathType Leaf)) {
        return $false
    }

    $raw = [System.IO.File]::ReadAllText($ManifestPath)
    $manifest = $null

    try {
        $manifest = $raw | ConvertFrom-Json
    }
    catch {
        return $false
    }

    if ($null -eq $manifest) {
        return $false
    }

    if ($manifest -is [System.Array] -or $manifest -is [string] -or $manifest -is [System.ValueType]) {
        return $false
    }

    if (-not (Test-AiToolingUpdateJsonProperty -Object $manifest -Name 'servers')) {
        return $false
    }

    if (Test-AiToolingUpdateJsonProperty -Object $manifest -Name 'schemaVersion') {
        return $false
    }

    $ordered = [ordered]@{}

    if (Test-AiToolingUpdateJsonProperty -Object $manifest -Name '$schema') {
        $ordered['$schema'] = $manifest.PSObject.Properties['$schema'].Value
    }
    else {
        $ordered['$schema'] = './mcp-servers.schema.json'
    }

    $ordered['schemaVersion'] = 1

    foreach ($property in @($manifest.PSObject.Properties)) {
        if ($property.Name -eq '$schema' -or $property.Name -eq 'schemaVersion') {
            continue
        }

        $ordered[$property.Name] = $property.Value
    }

    $json = $ordered | ConvertTo-Json -Depth 30
    $normalized = (ConvertTo-AiToolingUpdateLf -Text $json).TrimEnd("`n") + "`n"
    [System.IO.File]::WriteAllText($ManifestPath, $normalized, [System.Text.UTF8Encoding]::new($false))
    return $true
}

# Tests may dot-source this file to exercise helpers. When dotted, stop
# before repository discovery, GitHub access, or any file updates.
if ($MyInvocation.InvocationName -eq '.') {
    return
}

$Root = Resolve-RepositoryRoot -ExplicitRoot $Root

# ---------------------------------------------------------------------------
# Preconditions
# ---------------------------------------------------------------------------

if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
    throw @"
The GitHub CLI (gh) is required and was not found on PATH.

Install it from https://cli.github.com/ and run 'gh auth login' before
retrying.
"@
}

gh auth status *> $null

if ($LASTEXITCODE -ne 0) {
    throw "The GitHub CLI is not authenticated. Run 'gh auth login' and retry."
}

# ---------------------------------------------------------------------------
# Resolve the target release
# ---------------------------------------------------------------------------

if ([string]::IsNullOrWhiteSpace($Version)) {
    $releaseTag = gh release view --repo $Source --json tagName -q '.tagName'
    $releaseExit = $LASTEXITCODE

    if ($releaseExit -eq 0 -and -not [string]::IsNullOrWhiteSpace($releaseTag)) {
        $Version = ([string]$releaseTag).Trim()
    }
    else {
        # gh release view can fail for a missing latest release or for a
        # transient API error. Look up the releases list separately so a
        # 502/network/auth failure never silently installs the default branch.
        $releasesOutput = @(gh api "repos/$Source/releases?per_page=1")
        $releasesExit = $LASTEXITCODE

        if ($releasesExit -ne 0) {
            throw "Unable to look up GitHub releases of $Source."
        }

        $releasesJson = ($releasesOutput | ForEach-Object { "$_" }) -join "`n"
        $releases = @()

        if (-not [string]::IsNullOrWhiteSpace($releasesJson)) {
            try {
                $parsedReleases = $releasesJson | ConvertFrom-Json
                if ($null -ne $parsedReleases) {
                    $releases = @($parsedReleases | Where-Object { $null -ne $_ })
                }
            }
            catch {
                throw "Unable to look up GitHub releases of $Source."
            }
        }

        if ($releases.Count -gt 0) {
            throw "Unable to read the latest release of $Source."
        }

        $defaultBranch = gh api "repos/$Source" --jq '.default_branch'

        if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($defaultBranch)) {
            throw "Unable to determine the latest release or default branch of $Source."
        }

        $Version = ([string]$defaultBranch).Trim()
        Write-Host "No GitHub Release found. Installing default branch $Version."
    }
}

Write-Host ""
Write-Host "Source:"
Write-Host "  $Source"
Write-Host "Target version:"
Write-Host "  $Version"
Write-Host ""

# ---------------------------------------------------------------------------
# Fetch the release into a temporary clone
# ---------------------------------------------------------------------------

$tempDir = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ([System.Guid]::NewGuid())
$commit = $null

try {
    Write-Host "Fetching $Version..."

    gh repo clone $Source $tempDir -- --depth 1 --branch $Version --quiet

    if ($LASTEXITCODE -ne 0) {
        throw "Unable to clone $Source at $Version. Check the tag exists and gh is authenticated against this repository."
    }

    $commit = git -C $tempDir rev-parse HEAD

    if ($LASTEXITCODE -ne 0) {
        throw "Unable to resolve the commit for $Version."
    }

    $sourceAiTooling = Join-Path -Path $tempDir -ChildPath 'ai-tooling'

    if (-not (Test-Path -LiteralPath $sourceAiTooling -PathType Container)) {
        throw "Expected an ai-tooling/ directory in $Source at $Version but found none."
    }

    # Fail closed before vendoring: scan incoming skills and agents, including
    # SKILL.md frontmatter and markdown, with the release scanner when present.
    $scanHelper = Join-Path -Path $sourceAiTooling -ChildPath 'scripts/static-security-scan.ps1'

    if (-not (Test-Path -LiteralPath $scanHelper -PathType Leaf)) {
        $scanHelper = Join-Path -Path $PSScriptRoot -ChildPath 'static-security-scan.ps1'
    }

    if (-not (Test-Path -LiteralPath $scanHelper -PathType Leaf)) {
        throw "Required static security scanner is missing: $scanHelper"
    }

    . $scanHelper

    foreach ($relative in @('skills', 'agents')) {
        $scanDirectory = Join-Path -Path $sourceAiTooling -ChildPath $relative

        if (-not (Test-Path -LiteralPath $scanDirectory -PathType Container)) {
            continue
        }

        $scanFindings = @(Get-AiToolingStaticScanFindingsFromDirectory -Directory $scanDirectory -RelativeRoot $sourceAiTooling)

        if (0 -lt @($scanFindings).Count) {
            throw ("Incoming ai-tooling/$relative failed the static security scan:`n  " + ($scanFindings -join "`n  "))
        }
    }

    Write-Host "SCAN   incoming skills and agents passed the static security scan"

    # -------------------------------------------------------------------
    # Vendor the shareable content into ai-tooling/core/
    #
    # Deliberately excludes scripts/ and work/: scripts/ manages
    # open-ai-tooling's own repo, not consumers (this script,
    # check-ai-tooling-update.ps1, sync-external-skills.ps1 and
    # hard-safety-rules.ps1 are installed separately, below);
    # work/ is always repo-local, never vendored content. Repo-local
    # external-skills.json and skills-external/ customizations are
    # preserved and never overwritten.
    # -------------------------------------------------------------------

    $vendoredItems = @(
        'agents',
        'docs',
        'skills',
        'templates',
        'instructions.md',
        'README.md',
        'skill-style-guide.md'
    )

    $corePath = Join-Path -Path $Root -ChildPath 'ai-tooling/core'

    if (Test-Path -LiteralPath $corePath) {
        Remove-Item -LiteralPath $corePath -Recurse -Force
    }

    $null = New-Item -ItemType Directory -Path $corePath -Force

    foreach ($item in $vendoredItems) {
        $sourceItem = Join-Path -Path $sourceAiTooling -ChildPath $item

        if (-not (Test-Path -LiteralPath $sourceItem)) {
            continue
        }

        Copy-Item -LiteralPath $sourceItem -Destination $corePath -Recurse -Force
    }

    Write-Host "CREATE  ai-tooling/core/ (vendored from $Version)"

    # -------------------------------------------------------------------
    # Install the management scripts alongside core/, not inside it —
    # these manage the vendoring, they are not vendored content themselves.
    # -------------------------------------------------------------------

    $scriptsPath = Join-Path -Path $Root -ChildPath 'ai-tooling/scripts'
    $null = New-Item -ItemType Directory -Path $scriptsPath -Force

    foreach ($scriptName in @('update-ai-tooling.ps1', 'check-ai-tooling-update.ps1', 'sync-external-skills.ps1', 'hard-safety-rules.ps1', 'deterministic-sort.ps1', 'static-security-scan.ps1', 'check-mcp-tools.ps1', 'capability-controls.ps1', 'check-repo-contracts.ps1')) {
        $sourceScript = Join-Path -Path $sourceAiTooling -ChildPath "scripts/$scriptName"

        if (Test-Path -LiteralPath $sourceScript) {
            $destScript = Join-Path -Path $scriptsPath -ChildPath $scriptName
            Copy-Item -LiteralPath $sourceScript -Destination $destScript -Force

            # Defense in depth: if this repo is synced through something that
            # tags files as downloaded from the internet (e.g. certain cloud
            # sync clients), Windows' RemoteSigned policy would otherwise
            # refuse to run these as unsigned scripts. Copies made via git
            # clone are not marked this way, so this is normally a no-op.
            if ($IsWindows) {
                Unblock-File -LiteralPath $destScript -ErrorAction SilentlyContinue
            }

            Write-Host "CREATE  ai-tooling/scripts/$scriptName"
        }
    }

    # Schema is tooling, not a repo-local customization. Refresh it on update.
    $sourceSchema = Join-Path -Path $sourceAiTooling -ChildPath 'external-skills.schema.json'
    $destSchema = Join-Path -Path $Root -ChildPath 'ai-tooling/external-skills.schema.json'

    if (Test-Path -LiteralPath $sourceSchema -PathType Leaf) {
        Copy-Item -LiteralPath $sourceSchema -Destination $destSchema -Force
        Write-Host "CREATE  ai-tooling/external-skills.schema.json"
    }

    $sourceMcpSchema = Join-Path -Path $sourceAiTooling -ChildPath 'mcp-servers.schema.json'
    $destMcpSchema = Join-Path -Path $Root -ChildPath 'ai-tooling/mcp-servers.schema.json'

    if (Test-Path -LiteralPath $sourceMcpSchema -PathType Leaf) {
        Copy-Item -LiteralPath $sourceMcpSchema -Destination $destMcpSchema -Force
        Write-Host "CREATE  ai-tooling/mcp-servers.schema.json"
    }
}
finally {
    if (Test-Path -LiteralPath $tempDir) {
        Remove-Item -LiteralPath $tempDir -Recurse -Force
    }
}

# ---------------------------------------------------------------------------
# Preserve repo-local external skill customizations
#
# external-skills.json and skills-external/ belong to the consuming
# repository. An update installs the sync script and schema, but never
# overwrites a local allowlist or vendored third-party skills.
# ---------------------------------------------------------------------------

$externalManifestPath = Join-Path -Path $Root -ChildPath 'ai-tooling/external-skills.json'
$externalSkillsPath = Join-Path -Path $Root -ChildPath 'ai-tooling/skills-external'
$null = New-Item -ItemType Directory -Path $externalSkillsPath -Force

if (-not (Test-Path -LiteralPath $externalManifestPath)) {
    Set-Content -LiteralPath $externalManifestPath -Encoding utf8NoBOM -Value @'
{
  "$schema": "./external-skills.schema.json",
  "schemaVersion": 1,
  "policy": {
    "maxCuratedSkills": 25,
    "allowedRisks": ["none", "safe"],
    "allowedLicenses": ["MIT", "Apache-2.0", "ISC", "BSD-2-Clause", "BSD-3-Clause", "CC-BY-4.0"],
    "disallowSymlinks": true,
    "disallowExecutableScriptsByDefault": true
  },
  "sources": []
}
'@
    Write-Host "CREATE  ai-tooling/external-skills.json"
}
else {
    Write-Host "EXISTS  ai-tooling/external-skills.json (preserved)"
}

$mcpManifestPath = Join-Path -Path $Root -ChildPath 'ai-tooling/mcp-servers.json'
$createdMcpManifest = $false

if (-not (Test-Path -LiteralPath $mcpManifestPath)) {
    Set-Content -LiteralPath $mcpManifestPath -Encoding utf8NoBOM -Value @'
{
  "$schema": "./mcp-servers.schema.json",
  "schemaVersion": 1,
  "servers": []
}
'@
    $createdMcpManifest = $true
    Write-Host "CREATE  ai-tooling/mcp-servers.json"
}
else {
    $migratedMcpManifest = Update-AiToolingLegacyMcpServersManifest -ManifestPath $mcpManifestPath

    if ($migratedMcpManifest) {
        Write-Host "UPDATE  ai-tooling/mcp-servers.json (migrated legacy manifest to schemaVersion 1)"
    }
    else {
        Write-Host "EXISTS  ai-tooling/mcp-servers.json (preserved)"
    }
}

# ---------------------------------------------------------------------------
# Scaffold ai-tooling/local/ — repo-owned, never overwritten
# ---------------------------------------------------------------------------

$localPath = Join-Path -Path $Root -ChildPath 'ai-tooling/local'
$null = New-Item -ItemType Directory -Path $localPath -Force

$localInstructions = Join-Path -Path $localPath -ChildPath 'instructions.md'

if (-not (Test-Path -LiteralPath $localInstructions)) {
    Set-Content -LiteralPath $localInstructions -Encoding utf8NoBOM -NoNewline -Value @'
# Local AI Instructions

Repository-specific AI instructions that supplement the shared instructions
vendored from open-ai-tooling under `ai-tooling/core/instructions.md`.

Every adapter (CLAUDE.md, AGENTS.md, etc.) reads `ai-tooling/core/instructions.md`
first, then this file. Local instructions supplement the core instructions —
they do not replace them.

Do not edit anything under `ai-tooling/core/`; it is overwritten on every
update. Put repository-specific rules, conventions, and exceptions here
instead.

Before writing or changing code, including the first commit of a pull request
and every later fix round, read `.ai/ai-prompt-summary.md` when it exists,
then `.ai/coding-standards.md` and `.ai/architecture-rules.md` as needed.
Do not treat `ai-tooling/core/docs/review/` as this repository's harvested
standards. Include a `Review lessons applied:` line in the pull request body.

Harvested lessons for this repository belong under `.ai/`, not under
`ai-tooling/core/docs/review/`.
'@
    Write-Host "CREATE  ai-tooling/local/instructions.md"
}
else {
    Write-Host "EXISTS  ai-tooling/local/instructions.md"

    $existingLocal = Get-Content -LiteralPath $localInstructions -Raw

    if ($existingLocal -notmatch [regex]::Escape('.ai/ai-prompt-summary.md')) {
        Add-Content -LiteralPath $localInstructions -Encoding utf8NoBOM -Value @'

Before writing or changing code, including the first commit of a pull request
and every later fix round, read `.ai/ai-prompt-summary.md` when it exists,
then `.ai/coding-standards.md` and `.ai/architecture-rules.md` as needed.
Do not treat `ai-tooling/core/docs/review/` as this repository's harvested
standards. Include a `Review lessons applied:` line in the pull request body.
'@
        Write-Host "UPDATE  ai-tooling/local/instructions.md (added review-contract pointer)"
    }
}

# ---------------------------------------------------------------------------
# Adapter files — point at both core/ and local/ instructions
# ---------------------------------------------------------------------------

function New-AdapterFileIfMissing {
    param(
        [Parameter(Mandatory)]
        [string]$RelativePath,

        [Parameter(Mandatory)]
        [string]$Content
    )

    $path = Join-Path -Path $Root -ChildPath $RelativePath

    if (Test-Path -LiteralPath $path) {
        Write-Host "EXISTS  $RelativePath"
        return
    }

    $parent = Split-Path -Parent $path

    if (-not (Test-Path -LiteralPath $parent)) {
        $null = New-Item -ItemType Directory -Path $parent -Force
    }

    Set-Content -LiteralPath $path -Encoding utf8NoBOM -NoNewline -Value $Content
    Write-Host "CREATE  $RelativePath"
}

New-AdapterFileIfMissing -RelativePath 'AGENTS.md' -Content @'
# Repository Agent Instructions

@ai-tooling/core/instructions.md
@ai-tooling/local/instructions.md

Core instructions are vendored from open-ai-tooling; local instructions are
specific to this repository and supplement — never replace — the core ones.

Tools that expand `@` references — Claude Code and GitHub Copilot — load both
files automatically. Tools that do not: read `ai-tooling/core/instructions.md`
first, then `ai-tooling/local/instructions.md`.

The hard safety rules below are generated from
`ai-tooling/core/instructions.md`; do not edit them here.

Before writing or changing code, including the first commit of a pull request
and every later fix round: if `.ai/ai-prompt-summary.md` exists, read it, then
read `.ai/coding-standards.md` and `.ai/architecture-rules.md` as needed.
Include a `Review lessons applied:` line in the pull request body.
'@

New-AdapterFileIfMissing -RelativePath 'CLAUDE.md' -Content @'
# Claude Code Instructions

@ai-tooling/core/instructions.md
@ai-tooling/local/instructions.md

Core instructions are vendored from open-ai-tooling; local instructions are
specific to this repository and supplement — never replace — the core ones.

Both lines are imports, not suggestions: Claude Code expands `@` paths at load
time. A path written inside backticks is deliberately *not* imported.

Do not duplicate shared instructions in this file.

Before writing or changing code, including the first commit of a pull request
and every later fix round: if `.ai/ai-prompt-summary.md` exists, read it, then
read `.ai/coding-standards.md` and `.ai/architecture-rules.md` as needed.
Include a `Review lessons applied:` line in the pull request body.
'@

New-AdapterFileIfMissing -RelativePath 'GEMINI.md' -Content @'
# Repository AI Instructions

@./ai-tooling/core/instructions.md
@./ai-tooling/local/instructions.md

Before writing or changing code, including the first commit of a pull request
and every later fix round: if `.ai/ai-prompt-summary.md` exists, read it, then
read `.ai/coding-standards.md` and `.ai/architecture-rules.md` as needed.
Include a `Review lessons applied:` line in the pull request body.
'@

New-AdapterFileIfMissing -RelativePath '.github/copilot-instructions.md' -Content @'
# GitHub Copilot Repository Instructions

@ai-tooling/core/instructions.md
@ai-tooling/local/instructions.md

Core instructions are vendored from open-ai-tooling; local instructions are
specific to this repository and supplement — never replace — the core ones.

Copilot CLI expands `@` references and reads the files immediately. Other
Copilot surfaces do not reliably expand `@` imports, so the hard safety rules
below are generated from `ai-tooling/core/instructions.md`. If a Copilot
surface does not expand the imports, read `ai-tooling/core/instructions.md`
first, then `ai-tooling/local/instructions.md`.

Before writing or changing code, including the first commit of a pull request
and every later fix round: if `.ai/ai-prompt-summary.md` exists, read it, then
read `.ai/coding-standards.md` and `.ai/architecture-rules.md` as needed.
Include a `Review lessons applied:` line in the pull request body.
'@

New-AdapterFileIfMissing -RelativePath '.cursor/rules/ai-tooling.mdc' -Content @'
---
description: Canonical repository AI tooling and instructions
alwaysApply: true
---

Read `ai-tooling/core/instructions.md` first, then
`ai-tooling/local/instructions.md`. Local instructions supplement the core
ones; they never replace them.

@ai-tooling/core/instructions.md
@ai-tooling/local/instructions.md

Cursor resolves an `@` reference with its own tools rather than inlining the
file, so the directive above is what makes this reliable.

The hard safety rules below are generated from
`ai-tooling/core/instructions.md`; do not edit them here.

Before writing or changing code, including the first commit of a pull request
and every later fix round: if `.ai/ai-prompt-summary.md` exists, read it, then
read `.ai/coding-standards.md` and `.ai/architecture-rules.md` as needed.
Include a `Review lessons applied:` line in the pull request body.
'@

New-AdapterFileIfMissing -RelativePath '.windsurf/rules/ai-tooling.md' -Content @'
# Repository AI Tooling

Read `ai-tooling/core/instructions.md` first, then
`ai-tooling/local/instructions.md`. Local instructions supplement the core
ones; they never replace them.

Windsurf has no file-import mechanism, so this rule is a directive rather than
a transclusion — unlike the Claude, Copilot and Gemini adapters, it depends on
the agent choosing to open the files.

The hard safety rules below are generated from
`ai-tooling/core/instructions.md`; do not edit them here.

Before writing or changing code, including the first commit of a pull request
and every later fix round: if `.ai/ai-prompt-summary.md` exists, read it, then
read `.ai/coding-standards.md` and `.ai/architecture-rules.md` as needed.
Include a `Review lessons applied:` line in the pull request body.
'@

# Existing adapters are not rewritten wholesale. Append the Mode B pointer
# when an older adapter is missing it, so a vendored update still wires
# coding agents to the consuming repository's prompt summary.
$modeBPointer = @'

Before writing or changing code, including the first commit of a pull request
and every later fix round: if `.ai/ai-prompt-summary.md` exists, read it, then
read `.ai/coding-standards.md` and `.ai/architecture-rules.md` as needed.
Include a `Review lessons applied:` line in the pull request body.
'@

foreach ($relative in @(
        'AGENTS.md',
        'CLAUDE.md',
        'GEMINI.md',
        '.github/copilot-instructions.md',
        '.cursor/rules/ai-tooling.mdc',
        '.windsurf/rules/ai-tooling.md'
    )) {
    $adapterPath = Join-Path -Path $Root -ChildPath $relative

    if (-not (Test-Path -LiteralPath $adapterPath -PathType Leaf)) {
        continue
    }

    $adapterContent = Get-Content -LiteralPath $adapterPath -Raw

    if ($adapterContent -notmatch [regex]::Escape('.ai/ai-prompt-summary.md')) {
        Add-Content -LiteralPath $adapterPath -Encoding utf8NoBOM -Value $modeBPointer
        Write-Host "UPDATE  $relative (added review-contract pointer)"
    }
}

# ---------------------------------------------------------------------------
# Generated hard safety rules
#
# Copied from the vendored core instructions into every adapter that does not
# reliably expand `@` at load time. Existing adapters are updated in place;
# CLAUDE.md and GEMINI.md keep their load-time imports and are left alone.
# ---------------------------------------------------------------------------

$hardSafetyRulesHelper = Join-Path -Path $Root -ChildPath 'ai-tooling/scripts/hard-safety-rules.ps1'

if (-not (Test-Path -LiteralPath $hardSafetyRulesHelper -PathType Leaf)) {
    throw "Required helper script is missing after update: $hardSafetyRulesHelper"
}

. $hardSafetyRulesHelper

Write-Host ""
Write-Host "Syncing generated hard safety rules..."
Sync-AiToolingHardSafetyRules -Root $Root

# ---------------------------------------------------------------------------
# Version manifest
# ---------------------------------------------------------------------------

$versionPath = Join-Path -Path $Root -ChildPath 'ai-tooling/version.json'
$previousVersion = $null

if (Test-Path -LiteralPath $versionPath) {
    $previousVersion = (Get-Content -LiteralPath $versionPath -Raw | ConvertFrom-Json).version
}

$manifest = [ordered]@{
    source    = $Source
    version   = $Version
    commit    = $commit
    updatedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
}

($manifest | ConvertTo-Json) | Set-Content -LiteralPath $versionPath -Encoding utf8NoBOM

Write-Host ""

if ($null -ne $previousVersion -and $previousVersion -ne $Version) {
    Write-Host "Updated ai-tooling: $previousVersion -> $Version"
}
elseif ($null -ne $previousVersion) {
    Write-Host "ai-tooling already at $Version (re-synced core/)."
}
else {
    Write-Host "Installed ai-tooling $Version."
}

Write-Host "Commit: $commit"
Write-Host ""

# Verify MCP pins after scaffolding so a first-time install always writes
# ai-tooling/local/, adapters, and version.json. A freshly created empty
# mcp-servers.json must not abort the install when the repo already has
# adapter MCP configs; later updates keep the strict gate.
$mcpCheck = Join-Path -Path $Root -ChildPath 'ai-tooling/scripts/check-mcp-tools.ps1'

if (Test-Path -LiteralPath $mcpCheck -PathType Leaf) {
    $mcpCheckArgs = @(
        '-NoLogo',
        '-NoProfile',
        '-NonInteractive',
        '-File', $mcpCheck,
        '-Root', $Root,
        '-Verify'
    )

    if ($createdMcpManifest) {
        $mcpCheckArgs += '-AllowUndeclaredAdapterServers'
    }

    $mcpOutput = & pwsh @mcpCheckArgs 2>&1
    $mcpExitCode = $LASTEXITCODE

    foreach ($line in @($mcpOutput)) {
        Write-Host "$line"
    }

    if (0 -ne $mcpExitCode) {
        throw 'MCP tool-definition verification failed after update.'
    }

    $mcpOutputText = (@($mcpOutput | ForEach-Object { "$_" }) -join "`n")

    if ($createdMcpManifest -and $mcpOutputText -match "undeclared server '") {
        Write-Host ""
        Write-Host "WARN   Fresh install created ai-tooling/mcp-servers.json with no declared servers."
        Write-Host "WARN   Pre-existing adapter MCP config references server(s) that are not yet declared or pinned."
        Write-Host "WARN   Declare each server in ai-tooling/mcp-servers.json, then run:"
        Write-Host "WARN     pwsh ./ai-tooling/scripts/check-mcp-tools.ps1 -Update"
        Write-Host "WARN     pwsh ./ai-tooling/scripts/check-mcp-tools.ps1 -Verify"
    }
}

Write-Host "Nothing has been committed. Review 'git status' and 'git diff' before committing."
