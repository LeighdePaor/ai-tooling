#Requires -Version 7.0

<#
.SYNOPSIS
    Validates the vendor-neutral AI tooling structure for a Git repository.

.DESCRIPTION
    Discovers the repository root by walking upward for .git and validates
    the canonical ai-tooling structure and vendor-specific adapter files.

    The architecture uses normal Markdown/configuration adapter files to
    reference canonical content under ai-tooling/. It does not require
    symlinks.

    Designed for:
      - Windows x64 / ARM64
      - macOS x64 / ARM64
      - Linux x64 / ARM64

    Requires PowerShell 7+ (pwsh).

    Exit codes:
      0 - validation passed
      1 - validation errors were found

.PARAMETER Root
    Optional explicit repository root.

    When omitted, the script first searches upward from its own directory
    and then from the current working directory until it finds .git.

.EXAMPLE
    pwsh ./ai-tooling/scripts/validate-ai-tooling.ps1

.EXAMPLE
    pwsh ./ai-tooling/scripts/validate-ai-tooling.ps1 -Root /path/to/repo
#>

[CmdletBinding()]
param(
    [Parameter()]
    [string]$Root
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# Repository root discovery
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

        # .git can be either:
        #
        #   - a directory for a normal Git repository
        #   - a file for a Git worktree/submodule
        #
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

    # Explicit -Root takes precedence.
    if (-not [string]::IsNullOrWhiteSpace($ExplicitRoot)) {
        $candidate = [System.IO.Path]::GetFullPath($ExplicitRoot)

        if (-not (Test-Path -LiteralPath $candidate -PathType Container)) {
            throw "Specified repository root does not exist: $candidate"
        }

        $gitPath = Join-Path -Path $candidate -ChildPath '.git'

        if (-not (Test-Path -LiteralPath $gitPath)) {
            throw @"
The specified path does not appear to be a Git repository root:

  $candidate

Expected to find:

  $gitPath

Specify the actual repository root with -Root.
"@
        }

        return $candidate
    }

    # Prefer discovery relative to the validator itself.
    #
    # This allows the script to live at:
    #
    #   ai-tooling/scripts/validate-ai-tooling.ps1
    #
    # without requiring the caller to be in the repository root.
    if (-not [string]::IsNullOrWhiteSpace($PSScriptRoot)) {
        $discovered = Find-GitRepositoryRoot -StartPath $PSScriptRoot

        if ($null -ne $discovered) {
            return $discovered
        }
    }

    # Fall back to the current working directory.
    $discovered = Find-GitRepositoryRoot -StartPath (Get-Location).Path

    if ($null -ne $discovered) {
        return $discovered
    }

    throw @"
Unable to determine the Git repository root.

The script searched upward for a .git directory or file but none was found.

Run this script from somewhere inside a Git repository, or specify the
repository root explicitly:

  pwsh ./validate-ai-tooling.ps1 -Root <repository-path>
"@
}

$Root = Resolve-RepositoryRoot -ExplicitRoot $Root

$hardSafetyRulesHelper = Join-Path -Path $PSScriptRoot -ChildPath 'hard-safety-rules.ps1'

if (-not (Test-Path -LiteralPath $hardSafetyRulesHelper -PathType Leaf)) {
    throw "Required helper script is missing: $hardSafetyRulesHelper"
}

. $hardSafetyRulesHelper

$deterministicSortHelper = Join-Path -Path $PSScriptRoot -ChildPath 'deterministic-sort.ps1'

if (-not (Test-Path -LiteralPath $deterministicSortHelper -PathType Leaf)) {
    throw "Required helper script is missing: $deterministicSortHelper"
}

. $deterministicSortHelper

$staticScanHelper = Join-Path -Path $PSScriptRoot -ChildPath 'static-security-scan.ps1'
$capabilityHelper = Join-Path -Path $PSScriptRoot -ChildPath 'capability-controls.ps1'

if (-not (Test-Path -LiteralPath $staticScanHelper -PathType Leaf)) {
    throw "Required helper script is missing: $staticScanHelper"
}

if (-not (Test-Path -LiteralPath $capabilityHelper -PathType Leaf)) {
    throw "Required helper script is missing: $capabilityHelper"
}

. $staticScanHelper
. $capabilityHelper

# ---------------------------------------------------------------------------
# Validation state
# ---------------------------------------------------------------------------

$script:Errors = 0
$script:Warnings = 0

function Pass {
    param(
        [Parameter(Mandatory)]
        [string]$Message
    )

    Write-Host "PASS  $Message"
}

function Fail {
    param(
        [Parameter(Mandatory)]
        [string]$Message
    )

    Write-Host "FAIL  $Message"
    $script:Errors++
}

function Warn {
    param(
        [Parameter(Mandatory)]
        [string]$Message
    )

    Write-Host "WARN  $Message"
    $script:Warnings++
}

# ---------------------------------------------------------------------------
# Path helper
# ---------------------------------------------------------------------------

function Get-RepoPath {
    param(
        [Parameter(Mandatory)]
        [string]$RelativePath
    )

    # Repository paths in the validation configuration use forward slashes
    # for portability/readability. Build native paths one component at a time.
    $parts = $RelativePath -split '/'
    $path = $Root

    foreach ($part in $parts) {
        $path = Join-Path -Path $path -ChildPath $part
    }

    return $path
}

Write-Host ""
Write-Host "Repository root detected:"
Write-Host "  $Root"
Write-Host ""
Write-Host "Validating AI tooling..."
Write-Host ""

# ---------------------------------------------------------------------------
# Required directories
#
# The canonical list of directories lives in init.json alongside this
# script, and is shared with setup-ai-tooling.ps1 so both scripts stay
# in sync.
# ---------------------------------------------------------------------------

$initPath = Join-Path -Path $PSScriptRoot -ChildPath 'init.json'
$init = Get-Content -LiteralPath $initPath -Raw | ConvertFrom-Json

$requiredDirectories = @($init.directories)

# ---------------------------------------------------------------------------
# Required files
# ---------------------------------------------------------------------------

$requiredFiles = @(
    # Canonical
    'ai-tooling/instructions.md',
    'ai-tooling/README.md',

    # Indexes — these make the tooling navigable without a filesystem sweep
    'ai-tooling/agents/README.md',
    'ai-tooling/docs/README.md',
    'ai-tooling/skills/README.md',
    'ai-tooling/skills-external/README.md',
    'ai-tooling/skills-external/THIRD_PARTY_NOTICES.md',
    'ai-tooling/external-skills.json',
    'ai-tooling/external-skills.schema.json',
    'ai-tooling/mcp-servers.json',
    'ai-tooling/mcp-servers.schema.json',
    'ai-tooling/docs/reference/asset-access-matrix.md',
    'THIRD_PARTY_NOTICES.md',

    # Common / vendor entry points
    'AGENTS.md',
    'CLAUDE.md',
    'GEMINI.md',

    # Vendor-specific adapters
    '.github/copilot-instructions.md',
    '.cursor/rules/ai-tooling.mdc',
    '.windsurf/rules/ai-tooling.md',

    # Agent adapters
    '.claude/agents/implementer.md',
    '.claude/agents/critical-lens.md',

    # Pre-commit secrets check (installed as a git hook by setup)
    'ai-tooling/scripts/check-no-secrets.ps1',
    'ai-tooling/scripts/sync-external-skills.ps1',
    'ai-tooling/scripts/check-mcp-tools.ps1',
    'ai-tooling/scripts/static-security-scan.ps1',
    'ai-tooling/scripts/capability-controls.ps1',
    'ai-tooling/scripts/check-repo-contracts.ps1',
    'ai-tooling/scripts/test-check-repo-contracts.ps1',

    # Shared extract/sync helpers for generated hard safety rules
    'ai-tooling/scripts/hard-safety-rules.ps1',
    'ai-tooling/scripts/deterministic-sort.ps1'
)

# ---------------------------------------------------------------------------
# Validate required directories
# ---------------------------------------------------------------------------

foreach ($relative in $requiredDirectories) {
    $path = Get-RepoPath -RelativePath $relative

    if (Test-Path -LiteralPath $path -PathType Container) {
        Pass "directory $relative"
    }
    else {
        Fail "missing directory $relative"
    }
}

# ---------------------------------------------------------------------------
# Validate required files
# ---------------------------------------------------------------------------

foreach ($relative in $requiredFiles) {
    $path = Get-RepoPath -RelativePath $relative

    if (Test-Path -LiteralPath $path -PathType Leaf) {
        Pass "file $relative"
    }
    else {
        Fail "missing file $relative"
    }
}

# ---------------------------------------------------------------------------
# Validate vendor adapters
#
# The important architectural contract is that vendor-specific entry points
# reference the canonical instructions under ai-tooling/.
#
# We deliberately use ordinary text/Markdown/configuration files rather than
# requiring filesystem symlinks.
# ---------------------------------------------------------------------------

$adapterChecks = @{
    'AGENTS.md'                       = 'ai-tooling/instructions.md'
    'CLAUDE.md'                       = 'ai-tooling/instructions.md'
    'GEMINI.md'                       = '@./ai-tooling/instructions.md'
    '.github/copilot-instructions.md' = 'ai-tooling/instructions.md'
    '.cursor/rules/ai-tooling.mdc'    = 'ai-tooling/instructions.md'
    '.windsurf/rules/ai-tooling.md'   = 'ai-tooling/instructions.md'
}

foreach ($relative in $adapterChecks.Keys) {
    $path = Get-RepoPath -RelativePath $relative

    # Missing files have already been reported by the required-files check.
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        continue
    }

    $content = Get-Content -LiteralPath $path -Raw
    $expected = $adapterChecks[$relative]

    if ($content.Contains($expected)) {
        Pass "$relative references canonical instructions"
    }
    else {
        Fail "$relative does not reference $expected"
    }
}

# ---------------------------------------------------------------------------
# Validate agent adapters
#
# Unlike CLAUDE.md/AGENTS.md/etc., which point at the shared instructions,
# these point at a specific canonical agent definition under ai-tooling/agents/.
# ---------------------------------------------------------------------------

$agentAdapterChecks = @{
    '.claude/agents/implementer.md'   = 'ai-tooling/agents/implementer.md'
    '.claude/agents/critical-lens.md' = 'ai-tooling/agents/critical-lens.md'
}

foreach ($relative in $agentAdapterChecks.Keys) {
    $path = Get-RepoPath -RelativePath $relative

    # Missing files have already been reported by the required-files check.
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        continue
    }

    $content = Get-Content -LiteralPath $path -Raw
    $expected = $agentAdapterChecks[$relative]

    if ($content.Contains($expected)) {
        Pass "$relative references canonical agent definition"
    }
    else {
        Fail "$relative does not reference $expected"
    }
}

# ---------------------------------------------------------------------------
# Validate Gemini import
#
# Gemini supports importing the canonical instructions directly. Validate
# the specific import syntax rather than merely checking for the filename.
# ---------------------------------------------------------------------------

$geminiPath = Get-RepoPath -RelativePath 'GEMINI.md'

if (Test-Path -LiteralPath $geminiPath -PathType Leaf) {
    $geminiContent = Get-Content -LiteralPath $geminiPath -Raw

    if (
        $geminiContent -match
        '(?m)^\s*@\./ai-tooling/instructions\.md\s*$'
    ) {
        Pass 'GEMINI.md imports canonical instructions'
    }
    else {
        Fail 'GEMINI.md does not import @./ai-tooling/instructions.md'
    }
}

# ---------------------------------------------------------------------------
# Adapter import contract
#
# A vendor file that only *mentions* the canonical instructions in prose is a
# suggestion: the agent reads the target only if it decides to. A file that
# imports it is a guarantee. Claude Code's documentation is explicit that a
# path written inside backticks is deliberately not imported, so a substring
# check is not enough — the import must be a real one, on its own line.
#
# Windsurf is absent from this list on purpose: it has no documented import
# mechanism, so its adapter can only be a directive.
# ---------------------------------------------------------------------------

$importAdapters = @(
    'AGENTS.md',
    'CLAUDE.md',
    '.github/copilot-instructions.md',
    '.cursor/rules/ai-tooling.mdc'
)

foreach ($relative in $importAdapters) {
    $path = Get-RepoPath -RelativePath $relative

    # Missing files have already been reported by the required-files check.
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        continue
    }

    $content = Get-Content -LiteralPath $path -Raw

    # An import occupies a whole line. Allow the optional './' prefix that
    # Gemini's documented form uses, so either style passes.
    if ($content -match '(?m)^\s*@\.?/?ai-tooling/instructions\.md\s*$') {
        Pass "$relative imports canonical instructions"
    }
    else {
        Fail "$relative mentions the canonical instructions but does not import them (expected a line reading @ai-tooling/instructions.md)"
    }
}

# ---------------------------------------------------------------------------
# Validate Cursor adapter
# ---------------------------------------------------------------------------

$cursorPath = Get-RepoPath -RelativePath '.cursor/rules/ai-tooling.mdc'

if (Test-Path -LiteralPath $cursorPath -PathType Leaf) {
    $cursorContent = Get-Content -LiteralPath $cursorPath -Raw

    if ($cursorContent -match '(?m)^alwaysApply:\s*true\s*$') {
        Pass 'Cursor adapter declares alwaysApply: true'
    }
    else {
        Warn 'Cursor adapter does not declare alwaysApply: true'
    }
}

# ---------------------------------------------------------------------------
# Hard safety rules
#
# The canonical block lives only in the instructions file. CLAUDE.md and
# GEMINI.md expand `@` imports at load time, so they must keep those imports
# and must not be treated as generated-block carriers. Every other adapter
# that is present must carry a generated copy that matches the canonical
# block byte-for-byte after LF normalization.
# ---------------------------------------------------------------------------

$canonicalHardSafety = $null

try {
    $canonicalHardSafety = Get-AiToolingCanonicalHardSafetyRules -Root $Root
    Pass "$($canonicalHardSafety.RelativePath) has a valid hard-safety-rules block"
}
catch {
    Fail $_.Exception.Message
}

foreach ($relative in $script:HardSafetyAtExpandingAdapters) {
    $path = Get-RepoPath -RelativePath $relative

    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        continue
    }

    $content = Get-Content -LiteralPath $path -Raw

    if ($null -eq $content) {
        $content = ''
    }

    $expectedImport = if ($relative -eq 'GEMINI.md') {
        '(?m)^\s*@\./ai-tooling/instructions\.md\s*$'
    }
    else {
        '(?m)^\s*@ai-tooling/instructions\.md\s*$'
    }

    if ($content -match $expectedImport) {
        Pass "$relative preserves its @ load-time import"
    }
    else {
        Fail "$relative no longer preserves its @ load-time import of the canonical instructions"
    }
}

if ($null -ne $canonicalHardSafety) {
    foreach ($relative in $script:HardSafetyInlineAdapters) {
        $path = Get-RepoPath -RelativePath $relative

        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            continue
        }

        $content = Get-Content -LiteralPath $path -Raw

        if ($null -eq $content) {
            $content = ''
        }

        try {
            $null = Test-AiToolingGeneratedHardSafetyRulesMatch `
                -AdapterContent $content `
                -ExpectedInner $canonicalHardSafety.Inner `
                -AdapterRelativePath $relative
            Pass "$relative generated hard safety rules match $($canonicalHardSafety.RelativePath)"
        }
        catch {
            Fail $_.Exception.Message
        }
    }
}

# ---------------------------------------------------------------------------
# AI tooling locations to inspect
#
# These are used for portability checks below.
#
# Symlinks are intentionally NOT prohibited. The architecture does not
# depend on symlinks, but a repository is free to contain them for other
# purposes.
# ---------------------------------------------------------------------------

$scanRoots = @(
    'ai-tooling',
    '.claude',
    '.cursor',
    '.gemini',
    '.github',
    '.windsurf'
)

# ---------------------------------------------------------------------------
# Detect obvious OS-specific absolute paths
#
# AI tooling should use repository-relative paths wherever practical.
#
# These checks produce warnings rather than failures because an absolute path
# may occasionally be legitimate documentation or an example.
# ---------------------------------------------------------------------------

$textExtensions = @(
    '.md',
    '.mdc',
    '.ps1',
    '.json',
    '.yaml',
    '.yml',
    '.txt'
)

$managedFiles = @()

foreach ($relativeRoot in $scanRoots) {
    $scanPath = Get-RepoPath -RelativePath $relativeRoot

    if (-not (Test-Path -LiteralPath $scanPath -PathType Container)) {
        continue
    }

    $managedFiles +=
        Get-ChildItem `
            -LiteralPath $scanPath `
            -File `
            -Force `
            -Recurse `
            -ErrorAction SilentlyContinue |
        Where-Object {
            $textExtensions -contains $_.Extension.ToLowerInvariant()
        }
}

# Root-level adapter files live outside the scan directories.
foreach ($rootFile in @(
    'AGENTS.md',
    'CLAUDE.md',
    'GEMINI.md'
)) {
    $path = Get-RepoPath -RelativePath $rootFile

    if (Test-Path -LiteralPath $path -PathType Leaf) {
        $managedFiles += Get-Item -LiteralPath $path
    }
}

$managedFiles = @(
    $managedFiles |
        Sort-Object FullName -Unique
)

foreach ($file in $managedFiles) {
    $content = Get-Content `
        -LiteralPath $file.FullName `
        -Raw `
        -ErrorAction SilentlyContinue

    if ($null -eq $content) {
        continue
    }

    $relative = [System.IO.Path]::GetRelativePath(
        $Root,
        $file.FullName
    )

    # ---------------------------------------------------------------
    # Windows absolute paths
    #
    # Examples:
    #
    #   C:\repo
    #   D:/work/project
    #
    # Warning only: these may legitimately appear in documentation.
    # ---------------------------------------------------------------

    if (
        $content -match
        '(?i)(^|[\s`"''])\b[A-Z]:[\\/][^\s`"'']+'
    ) {
        Warn "possible Windows absolute path in $relative"
    }

    # ---------------------------------------------------------------
    # Common Unix/macOS host-specific absolute paths
    #
    # Examples:
    #
    #   /Users/name/project
    #   /home/name/project
    #   /tmp/example
    #   /var/example
    #
    # This intentionally does not flag repository documentation paths
    # such as /ai-tooling.
    # ---------------------------------------------------------------

    if (
        $content -match
        '(?m)(^|[\s`"''])(/(?:Users|home|var|tmp|opt|etc)/[^\s`"'']+)'
    ) {
        Warn "possible Unix/macOS absolute path in $relative"
    }
}

# ---------------------------------------------------------------------------
# Validate skills
#
# The bootstrap creates the requested skill directories before the individual
# skills necessarily exist.
#
# Therefore:
#
#   skill directory exists + SKILL.md exists
#       -> PASS
#
#   skill directory exists + SKILL.md missing
#       -> WARN
#
# A missing required skill directory has already been reported as FAIL above.
# ---------------------------------------------------------------------------

$skillRoot = Get-RepoPath -RelativePath 'ai-tooling/skills'

if (Test-Path -LiteralPath $skillRoot -PathType Container) {
    foreach (
        $skill in Get-ChildItem `
            -LiteralPath $skillRoot `
            -Directory |
        Sort-Object Name
    ) {
        $skillFile = Join-Path `
            -Path $skill.FullName `
            -ChildPath 'SKILL.md'

        if (Test-Path -LiteralPath $skillFile -PathType Leaf) {
            Pass "skill $($skill.Name) has SKILL.md"
        }
        else {
            Warn "skill $($skill.Name) has no SKILL.md yet"
        }
    }
}

# ---------------------------------------------------------------------------
# Index drift
#
# The tooling is only navigable if every skill, agent and document is named in
# an index. These checks enforce that contract in both directions:
#
#   on disk   -> must be linked from instructions.md and from its area index
#   in index  -> every relative link must resolve on disk
#
# Indexes must *link* their entries rather than merely naming them. That is
# what makes both directions checkable without parsing prose.
# ---------------------------------------------------------------------------

function Get-RelativeLinkPath {
    param(
        [Parameter(Mandatory)]
        [string]$FromFile,

        [Parameter(Mandatory)]
        [string]$ToFile
    )

    $fromDir = Split-Path -Parent $FromFile
    $relative = [System.IO.Path]::GetRelativePath($fromDir, $ToFile)

    # Markdown links always use forward slashes, whatever the platform.
    return ($relative -replace '\\', '/')
}

function Test-IndexedIn {
    param(
        [Parameter(Mandatory)]
        [string]$IndexRelativePath,

        [Parameter(Mandatory)]
        [string]$ArtifactRelativePath,

        [Parameter(Mandatory)]
        [string]$Label
    )

    $indexPath = Get-RepoPath -RelativePath $IndexRelativePath

    # A missing index has already been reported by the required-files check.
    if (-not (Test-Path -LiteralPath $indexPath -PathType Leaf)) {
        return
    }

    $artifactPath = Get-RepoPath -RelativePath $ArtifactRelativePath

    $expectedLink = Get-RelativeLinkPath `
        -FromFile $indexPath `
        -ToFile $artifactPath

    $content = Get-Content -LiteralPath $indexPath -Raw

    # An empty file reads as $null; treat it as indexing nothing rather than
    # throwing on a null method call under Set-StrictMode.
    if ($null -eq $content) {
        $content = ''
    }

    if ($content.Contains("($expectedLink)")) {
        Pass "$Label indexed in $IndexRelativePath"
    }
    else {
        Fail "$Label is not linked from $IndexRelativePath (expected a Markdown link to $expectedLink)"
    }
}

function Get-MarkdownLinkTarget {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Content
    )

    $targets = @()

    foreach ($match in [regex]::Matches($Content, '\]\(([^)\s]+)\)')) {
        $target = $match.Groups[1].Value

        # Skip absolute URLs, protocol-relative URLs and in-page anchors.
        if ($target -match '^(?:[a-z][a-z0-9+.-]*:|//|#)') {
            continue
        }

        # Drop any anchor fragment before resolving the path.
        $target = ($target -split '#')[0]

        if ([string]::IsNullOrWhiteSpace($target)) {
            continue
        }

        $targets += $target
    }

    return @($targets | Sort-Object -Unique)
}

function Test-LinksResolve {
    param(
        [Parameter(Mandatory)]
        [string]$RelativePath,

        [Parameter(Mandatory)]
        [ValidateSet('Fail', 'Warn')]
        [string]$Severity
    )

    $path = Get-RepoPath -RelativePath $RelativePath

    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        return
    }

    $content = Get-Content -LiteralPath $path -Raw -ErrorAction SilentlyContinue

    if ($null -eq $content) {
        return
    }

    $directory = Split-Path -Parent $path
    $broken = @()

    foreach ($target in Get-MarkdownLinkTarget -Content $content) {
        # .NET accepts forward slashes on every supported platform, so the
        # link target can be joined as-is.
        $candidate = [System.IO.Path]::GetFullPath(
            (Join-Path -Path $directory -ChildPath $target)
        )

        if (-not (Test-Path -LiteralPath $candidate)) {
            $broken += $target
        }
    }

    if ($broken.Count -eq 0) {
        if ($Severity -eq 'Fail') {
            Pass "all links resolve in $RelativePath"
        }

        return
    }

    foreach ($target in $broken) {
        $message = "broken link in ${RelativePath}: $target"

        if ($Severity -eq 'Fail') {
            Fail $message
        }
        else {
            Warn $message
        }
    }
}

# ---------------------------------------------------------------------------
# Index files
#
# Links in these must resolve. Everything else under ai-tooling/ only warns,
# so that out-of-scope content cannot block validation.
# ---------------------------------------------------------------------------

$indexFiles = @(
    'README.md',
    'ai-tooling/README.md',
    'ai-tooling/instructions.md',
    'ai-tooling/agents/README.md',
    'ai-tooling/docs/README.md',
    'ai-tooling/skills/README.md',
    'ai-tooling/skills-external/README.md'
)

# ---------------------------------------------------------------------------
# Every skill is indexed
#
# $skillRoot is established by the skill validation above.
# ---------------------------------------------------------------------------

if (Test-Path -LiteralPath $skillRoot -PathType Container) {
    $indexedSkills = @(
        Get-ChildItem -LiteralPath $skillRoot -Directory |
            Where-Object {
                Test-Path `
                    -LiteralPath (Join-Path -Path $_.FullName -ChildPath 'SKILL.md') `
                    -PathType Leaf
            } |
            Sort-Object Name
    )

    foreach ($skill in $indexedSkills) {
        $artifact = "ai-tooling/skills/$($skill.Name)/SKILL.md"

        Test-IndexedIn `
            -IndexRelativePath 'ai-tooling/instructions.md' `
            -ArtifactRelativePath $artifact `
            -Label "skill $($skill.Name)"

        Test-IndexedIn `
            -IndexRelativePath 'ai-tooling/skills/README.md' `
            -ArtifactRelativePath $artifact `
            -Label "skill $($skill.Name)"
    }
}

# ---------------------------------------------------------------------------
# Every agent is indexed
# ---------------------------------------------------------------------------

$agentRoot = Get-RepoPath -RelativePath 'ai-tooling/agents'

if (Test-Path -LiteralPath $agentRoot -PathType Container) {
    $agentFiles = @(
        Get-ChildItem -LiteralPath $agentRoot -File -Filter '*.md' |
            Where-Object { $_.Name -ne 'README.md' } |
            Sort-Object Name
    )

    foreach ($agent in $agentFiles) {
        $artifact = "ai-tooling/agents/$($agent.Name)"

        Test-IndexedIn `
            -IndexRelativePath 'ai-tooling/instructions.md' `
            -ArtifactRelativePath $artifact `
            -Label "agent $($agent.BaseName)"

        Test-IndexedIn `
            -IndexRelativePath 'ai-tooling/agents/README.md' `
            -ArtifactRelativePath $artifact `
            -Label "agent $($agent.BaseName)"
    }
}

# ---------------------------------------------------------------------------
# Every document is indexed and carries routing frontmatter
#
# The frontmatter description is what lets an agent decide whether to open a
# document without reading it, so it is required rather than advisory.
# ---------------------------------------------------------------------------

$docsRoot = Get-RepoPath -RelativePath 'ai-tooling/docs'

if (Test-Path -LiteralPath $docsRoot -PathType Container) {
    $docFiles = @(
        Get-ChildItem -LiteralPath $docsRoot -File -Filter '*.md' -Recurse |
            Where-Object { $_.Name -ne 'README.md' } |
            Sort-Object FullName
    )

    foreach ($doc in $docFiles) {
        $artifact = (
            [System.IO.Path]::GetRelativePath($Root, $doc.FullName)
        ) -replace '\\', '/'

        Test-IndexedIn `
            -IndexRelativePath 'ai-tooling/instructions.md' `
            -ArtifactRelativePath $artifact `
            -Label "doc $($doc.BaseName)"

        Test-IndexedIn `
            -IndexRelativePath 'ai-tooling/docs/README.md' `
            -ArtifactRelativePath $artifact `
            -Label "doc $($doc.BaseName)"

        $docContent = Get-Content -LiteralPath $doc.FullName -Raw

        if ($docContent -match '(?s)^---\r?\n(.*?)\r?\n---') {
            $frontMatter = $Matches[1]

            $hasName = $frontMatter -match '(?m)^name:\s*\S'
            $hasDescription = $frontMatter -match '(?m)^description:\s*\S'

            if ($hasName -and $hasDescription) {
                Pass "doc $($doc.BaseName) declares name and description"
            }
            else {
                Fail "doc $($doc.BaseName) frontmatter must set both name and description"
            }
        }
        else {
            Fail "doc $($doc.BaseName) has no YAML frontmatter"
        }
    }
}

# ---------------------------------------------------------------------------
# Links in the index files must resolve
# ---------------------------------------------------------------------------

foreach ($relative in $indexFiles) {
    Test-LinksResolve -RelativePath $relative -Severity 'Fail'
}

# ---------------------------------------------------------------------------
# Links everywhere else under ai-tooling/ are reported but do not fail
#
# $managedFiles is established by the portability checks above. work/ is
# per-run scratch (gitignored apart from work/handover/) and is not checked.
# ---------------------------------------------------------------------------

foreach ($file in $managedFiles) {
    if ($file.Extension.ToLowerInvariant() -ne '.md') {
        continue
    }

    $relative = (
        [System.IO.Path]::GetRelativePath($Root, $file.FullName)
    ) -replace '\\', '/'

    if ($indexFiles -contains $relative) {
        continue
    }

    if ($relative.StartsWith('ai-tooling/work/')) {
        continue
    }

    Test-LinksResolve -RelativePath $relative -Severity 'Warn'
}

# ---------------------------------------------------------------------------
# Committed work/ paths
#
# ai-tooling/work/ is gitignored scratch, except work/handover/ (written by
# signoff so the next developer or session can resume via signin) and the
# shared backlog ledger work/plans/backlog.md (maintained by the backlog
# skill). Warn (not fail) if this repository's ignore rules would swallow
# either one.
# ---------------------------------------------------------------------------

function Get-IgnoringRule {
    param(
        [Parameter(Mandatory)]
        [string]$RelativePath
    )

    # --no-index evaluates the ignore rules even for already-tracked files.
    # -v prints "<source>:<line>:<pattern><TAB><path>"; keep the rule part.
    $line = git -C $Root check-ignore -v --no-index -- $RelativePath 2>$null |
        Select-Object -First 1

    if ([string]::IsNullOrWhiteSpace($line)) {
        return 'an ignore rule'
    }

    $rule = ($line -split "`t")[0]

    if ($rule -match '^(?<source>.*):(?<line>\d+):(?<pattern>.*)$') {
        return "'$($Matches.pattern)' ($($Matches.source) line $($Matches.line))"
    }

    return "'$rule'"
}

function Test-CommittedWorkPath {
    param(
        [Parameter(Mandatory)]
        [string]$RelativePath,

        [Parameter(Mandatory)]
        [string]$Label
    )

    $probeOutput = @(git -C $Root check-ignore -q --no-index -- $RelativePath 2>&1)
    $probeExit = $LASTEXITCODE

    if ($probeExit -ne 0 -and $probeExit -ne 1) {
        # e.g. 128: dubious ownership (OneDrive, network shares) or a broken
        # .git link. Report git's own message rather than skipping silently.
        $gitError = ($probeOutput | ForEach-Object { "$_" }) -join ' '
        Warn ("could not check whether $Label is gitignored: git check-ignore exited with code $probeExit. " +
            "git said: $gitError")
        return
    }

    if ($probeExit -ne 0) {
        Pass "not gitignored: $Label"
        return
    }

    # Git cannot re-include a file inside an excluded directory, so if a parent
    # folder itself is ignored, the rules setup-ai-tooling.ps1 writes cannot
    # take effect. Check parents as directories (no trailing slash) so
    # 'ai-tooling/work/*' is not mistaken for one.
    $parents = @(
        'ai-tooling',
        'ai-tooling/work',
        $RelativePath.Substring(0, $RelativePath.LastIndexOf('/'))
    ) | Select-Object -Unique

    foreach ($parent in $parents) {
        $null = git -C $Root check-ignore -q --no-index -- $parent 2>$null

        if ($LASTEXITCODE -ne 0) {
            continue
        }

        $rule = Get-IgnoringRule -RelativePath $parent
        $fix = switch ($parent) {
            'ai-tooling' { 'Remove that line by hand, or narrow it so ai-tooling/ itself is not ignored' }
            'ai-tooling/work' { "Change that line to 'ai-tooling/work/*' by hand" }
            default { "Narrow that line by hand so $parent/ is not ignored" }
        }

        Warn ("$Label cannot be committed: the whole $parent/ folder is ignored by $rule. " +
            "Git cannot re-include files inside an ignored folder, so rerunning setup-ai-tooling.ps1 will not fix this. " +
            "$fix, then rerun setup-ai-tooling.ps1.")
        return
    }

    $rule = Get-IgnoringRule -RelativePath $RelativePath
    Warn ("$Label cannot be committed: ignored by $rule. " +
        "Rerun setup-ai-tooling.ps1 to write the managed ai-tooling work/ rules to .gitignore, then commit .gitignore.")
}

if (Get-Command git -ErrorAction SilentlyContinue) {
    Test-CommittedWorkPath `
        -RelativePath 'ai-tooling/work/handover/branches/main/handover.md' `
        -Label 'session handovers in ai-tooling/work/handover/'

    Test-CommittedWorkPath `
        -RelativePath 'ai-tooling/work/plans/backlog.md' `
        -Label 'the backlog ledger ai-tooling/work/plans/backlog.md'
}

# ---------------------------------------------------------------------------
# Pre-commit secrets hook
#
# setup-ai-tooling.ps1 installs it into the clone's hooks directory. That is
# per-clone local state, not repository content, so a missing or stale hook
# is a warning: a fresh clone must not fail validation.
# ---------------------------------------------------------------------------

$hookMarker = '# managed by setup-ai-tooling.ps1 (pre-commit secrets check)'
$rerunSetup = 'Rerun ai-tooling/scripts/setup-ai-tooling.ps1 to install it.'

if (Get-Command git -ErrorAction SilentlyContinue) {
    $hooksPathOutput = @(git -C $Root config --get core.hooksPath 2>$null)
    $configuredHooksPath = ($LASTEXITCODE -eq 0) ? ($hooksPathOutput | Select-Object -First 1) : $null

    $hooksOutput = @(git -C $Root rev-parse --git-path hooks 2>&1)
    $hooksExit = $LASTEXITCODE

    if ($hooksExit -ne 0) {
        $gitError = ($hooksOutput | ForEach-Object { "$_" }) -join ' '
        Warn "could not locate the git hooks directory to check the pre-commit secrets hook: git rev-parse exited with code $hooksExit. git said: $gitError"
    }
    else {
        $hooksDirectory = [string]($hooksOutput | Select-Object -First 1)

        if (-not [System.IO.Path]::IsPathRooted($hooksDirectory)) {
            $hooksDirectory = Join-Path -Path $Root -ChildPath $hooksDirectory
        }

        $hookPath = Join-Path -Path $hooksDirectory -ChildPath 'pre-commit'
        $hookCopy = Join-Path -Path $hooksDirectory -ChildPath 'ai-tooling-check-no-secrets.ps1'
        $hookContent = (Test-Path -LiteralPath $hookPath -PathType Leaf) ?
            [string](Get-Content -LiteralPath $hookPath -Raw) : $null

        if ($null -eq $hookContent) {
            $where = [string]::IsNullOrWhiteSpace($configuredHooksPath) ? '' : " (core.hooksPath is '$configuredHooksPath'; setup does not write there, add the check to that hook by hand)"
            Warn "commits are not checked for secrets: no pre-commit hook is installed$where. $rerunSetup"
        }
        elseif ($hookContent.Contains($hookMarker)) {
            $source = Get-RepoPath -RelativePath 'ai-tooling/scripts/check-no-secrets.ps1'

            if (-not (Test-Path -LiteralPath $hookCopy -PathType Leaf)) {
                Warn "the pre-commit secrets hook is installed but its script copy is missing, so every commit is refused. $rerunSetup"
            }
            elseif ((Test-Path -LiteralPath $source -PathType Leaf) -and
                ((Get-Content -LiteralPath $source -Raw) -replace "`r`n", "`n") -cne
                ((Get-Content -LiteralPath $hookCopy -Raw) -replace "`r`n", "`n")) {
                Warn 'the pre-commit secrets hook runs an older copy of check-no-secrets.ps1. Rerun ai-tooling/scripts/setup-ai-tooling.ps1 to update it.'
            }
            else {
                Pass 'pre-commit secrets hook is installed and current'
            }
        }
        elseif ($hookContent.Contains('check-no-secrets.ps1')) {
            Pass 'pre-commit hook (not managed by setup) calls check-no-secrets.ps1'
        }
        else {
            Warn ("commits are not checked for secrets: a pre-commit hook exists but does not call check-no-secrets.ps1, and setup will not overwrite it. " +
                'Add this line to it: pwsh -NoLogo -NoProfile -NonInteractive -File ai-tooling/scripts/check-no-secrets.ps1 || exit 1')
        }
    }
}

# ---------------------------------------------------------------------------
# External skills (curated, SHA-pinned, namespace-isolated)
#
# First-party skills stay under ai-tooling/skills/. Vendored third-party
# skills live under ai-tooling/skills-external/<alias>/<localName>/ and are
# declared in ai-tooling/external-skills.json. An empty allowlist is valid.
# ---------------------------------------------------------------------------

function Get-ExternalNormalizedLicense {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$License
    )

    if ([string]::IsNullOrWhiteSpace($License)) {
        return $null
    }

    $compact = (($License.Trim().Trim('"').Trim("'")) -replace '\s+', ' ').ToUpperInvariant()

    switch -Regex ($compact) {
        '^(MIT|MIT LICENSE)$' { return 'MIT' }
        '^(APACHE-2\.0|APACHE 2\.0|APACHE 2|APACHE LICENSE,? VERSION 2\.0|APACHE-2)$' { return 'Apache-2.0' }
        '^(ISC|ISC LICENSE)$' { return 'ISC' }
        '^(BSD-2-CLAUSE|BSD 2-CLAUSE|BSD-2)$' { return 'BSD-2-Clause' }
        '^(BSD-3-CLAUSE|BSD 3-CLAUSE|BSD-3)$' { return 'BSD-3-Clause' }
        '^(CC-BY-4\.0|CC BY 4\.0|CC-BY-4|CREATIVE COMMONS ATTRIBUTION 4\.0)$' { return 'CC-BY-4.0' }
        '^(CC-BY-SA.*|CC BY-SA.*)$' { return 'CC-BY-SA' }
        default { return $License.Trim().Trim('"').Trim("'") }
    }
}

function Get-ExternalTreeSha256 {
    param(
        [Parameter(Mandatory)]
        [string]$Directory
    )

    $files = @(
        Sort-AiToolingDeterministic -InputObject @(
            Get-ChildItem -LiteralPath $Directory -File -Force -Recurse |
                Where-Object { $_.Name -notin @('.DS_Store', 'Thumbs.db') }
        ) -Key {
            ([System.IO.Path]::GetRelativePath($Directory, $_.FullName) -replace '\\', '/')
        }
    )

    $hasher = [System.Security.Cryptography.IncrementalHash]::CreateHash(
        [System.Security.Cryptography.HashAlgorithmName]::SHA256
    )

    try {
        foreach ($file in $files) {
            if ($file.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                throw "symlink or reparse point: $($file.FullName)"
            }

            $relative = [System.IO.Path]::GetRelativePath($Directory, $file.FullName) -replace '\\', '/'
            $hasher.AppendData([System.Text.Encoding]::UTF8.GetBytes($relative))
            $hasher.AppendData([byte[]](0))

            $raw = [System.IO.File]::ReadAllBytes($file.FullName)
            $normalized = $raw

            if ([System.Array]::IndexOf($raw, [byte]0) -lt 0) {
                $text = [System.Text.Encoding]::UTF8.GetString($raw)
                $text = $text -replace "`r`n", "`n" -replace "`r", "`n"
                $normalized = [System.Text.Encoding]::UTF8.GetBytes($text)
            }

            $hasher.AppendData($normalized)
            $hasher.AppendData([byte[]](0))
        }

        return (([System.BitConverter]::ToString($hasher.GetHashAndReset()) -replace '-', '').ToLowerInvariant())
    }
    finally {
        $hasher.Dispose()
    }
}

function Get-ExternalStaticScanFindings {
    param(
        [Parameter(Mandatory)]
        [string]$SkillDirectory
    )

    return @(Get-AiToolingStaticScanFindingsFromDirectory -Directory $SkillDirectory -RelativeRoot $SkillDirectory)
}

$externalManifestPath = Get-RepoPath -RelativePath 'ai-tooling/external-skills.json'
$externalRoot = Get-RepoPath -RelativePath 'ai-tooling/skills-external'
$declaredExternal = @{}

if (Test-Path -LiteralPath $externalManifestPath -PathType Leaf) {
    try {
        $externalManifest = Get-Content -LiteralPath $externalManifestPath -Raw | ConvertFrom-Json
        Pass 'external-skills.json parses as JSON'
    }
    catch {
        Fail "external-skills.json is not valid JSON: $($_.Exception.Message)"
        $externalManifest = $null
    }

    if ($null -ne $externalManifest) {
        if ($externalManifest.schemaVersion -eq 1) {
            Pass 'external-skills.json schemaVersion is 1'
        }
        else {
            Fail "external-skills.json schemaVersion must be 1"
        }

        $policy = $externalManifest.policy
        $allowedLicenses = @($policy.allowedLicenses)
        $allowedRisks = @($policy.allowedRisks)
        $maxCurated = [int]$policy.maxCuratedSkills
        $declaredCount = 0

        $supportedLicenses = @('MIT', 'Apache-2.0', 'ISC', 'BSD-2-Clause', 'BSD-3-Clause', 'CC-BY-4.0')

        if ($allowedLicenses.Count -eq 0) {
            Fail 'external-skills.json policy.allowedLicenses must list at least one supported license'
        }
        else {
            $unknownLicenses = @($allowedLicenses | Where-Object { $supportedLicenses -notcontains $_ })

            if ($unknownLicenses.Count -gt 0) {
                Fail ("external-skills.json policy.allowedLicenses contains unsupported license(s): " + ($unknownLicenses -join ', '))
            }
            else {
                Pass 'external-skills.json policy.allowedLicenses is a subset of the supported licenses'
            }
        }

        if ($allowedLicenses -contains 'CC-BY-SA' -or $allowedLicenses -contains 'CC-BY-SA-4.0') {
            Fail 'external-skills.json must not allow CC-BY-SA licenses'
        }
        else {
            Pass 'external-skills.json blocks CC-BY-SA by omission'
        }

        if ($allowedRisks -contains 'offensive') {
            Fail 'external-skills.json must not allow risk: offensive'
        }
        else {
            Pass 'external-skills.json blocks risk: offensive by omission'
        }

        if ($policy.disallowSymlinks -eq $true) {
            Pass 'external-skills.json requires symlink rejection'
        }
        else {
            Fail 'external-skills.json policy.disallowSymlinks must be true'
        }

        foreach ($source in @($externalManifest.sources)) {
            if ($source.commit -match '^[0-9a-f]{40}$') {
                Pass "external source $($source.alias) is pinned to a 40-character commit SHA"
            }
            else {
                Fail "external source $($source.alias) commit must be a 40-character lowercase SHA"
            }

            if ($source.ref -match '^(main|master|HEAD|develop|dev)$') {
                Fail "external source $($source.alias) ref '$($source.ref)' is a branch name; pin a release tag"
            }
            else {
                Pass "external source $($source.alias) ref is not a floating branch"
            }

            foreach ($skill in @($source.skills)) {
                $declaredCount++
                $localName = if ($skill.PSObject.Properties.Name -contains 'localName' -and -not [string]::IsNullOrWhiteSpace($skill.localName)) {
                    [string]$skill.localName
                }
                else {
                    [string]$skill.id
                }

                $key = "$($source.alias)/$localName"
                $declaredExternal[$key] = $true
                $skillDir = Join-Path -Path $externalRoot -ChildPath $source.alias
                $skillDir = Join-Path -Path $skillDir -ChildPath $localName
                $skillFile = Join-Path -Path $skillDir -ChildPath 'SKILL.md'
                $artifact = "ai-tooling/skills-external/$($source.alias)/$localName/SKILL.md"

                if (-not (Test-Path -LiteralPath $skillFile -PathType Leaf)) {
                    Fail "external skill $key is declared in the manifest but missing on disk"
                    continue
                }

                Pass "external skill $key has SKILL.md"

                $reparse = @(
                    Get-ChildItem -LiteralPath $skillDir -Force -Recurse |
                        Where-Object { $_.Attributes -band [System.IO.FileAttributes]::ReparsePoint }
                )

                if ($reparse.Count -gt 0) {
                    Fail "external skill $key contains a symlink or reparse point"
                }
                else {
                    Pass "external skill $key contains no symlinks"
                }

                $declaredLicense = if ($skill.PSObject.Properties.Name -contains 'license') { $skill.license } else { $null }
                $license = Get-ExternalNormalizedLicense -License ([string]$declaredLicense)

                if ([string]::IsNullOrWhiteSpace($license) -or $license -eq 'CC-BY-SA' -or $allowedLicenses -notcontains $license) {
                    Fail "external skill $key license '$declaredLicense' is missing or not allowed"
                }
                else {
                    Pass "external skill $key license $license is allowed"
                }

                $declaredRisk = if ($skill.PSObject.Properties.Name -contains 'risk') { $skill.risk } else { $null }
                $risk = [string]$declaredRisk

                if ($risk -eq 'offensive' -or $allowedRisks -notcontains $risk) {
                    Fail "external skill $key risk '$risk' is not allowed"
                }
                else {
                    Pass "external skill $key risk $risk is allowed"
                }

                $allowScripts = $false

                if ($skill.PSObject.Properties.Name -contains 'allowScripts') {
                    $allowScripts = [bool]$skill.allowScripts
                }

                if ($policy.disallowExecutableScriptsByDefault -and -not $allowScripts) {
                    $blocked = @('.sh', '.ps1', '.py', '.js', '.bat', '.cmd', '.exe')
                    $executables = @(
                        Get-ChildItem -LiteralPath $skillDir -File -Force -Recurse |
                            Where-Object { $blocked -contains $_.Extension.ToLowerInvariant() }
                    )

                    if ($executables.Count -gt 0) {
                        Fail "external skill $key contains unreviewed executable scripts"
                    }
                    else {
                        Pass "external skill $key has no unreviewed executable scripts"
                    }
                }

                try {
                    $digest = Get-ExternalTreeSha256 -Directory $skillDir
                    $expected = if ($skill.PSObject.Properties.Name -contains 'treeSha256') { [string]$skill.treeSha256 } else { $null }

                    if ([string]::IsNullOrWhiteSpace($expected)) {
                        Fail "external skill $key is missing treeSha256"
                    }
                    elseif ($digest -ne $expected) {
                        Fail "external skill $key SHA-256 digest mismatch"
                    }
                    else {
                        Pass "external skill $key SHA-256 digest matches the manifest"
                    }
                }
                catch {
                    Fail "external skill $key digest check failed: $($_.Exception.Message)"
                }

                $findings = @(Get-ExternalStaticScanFindings -SkillDirectory $skillDir)

                if ($findings.Count -gt 0) {
                    Fail ("external skill $key failed the static security scan: " + ($findings -join '; '))
                }
                else {
                    Pass "external skill $key passed the static security scan"
                }

                Test-IndexedIn `
                    -IndexRelativePath 'ai-tooling/instructions.md' `
                    -ArtifactRelativePath $artifact `
                    -Label "external skill $key"

                Test-IndexedIn `
                    -IndexRelativePath 'ai-tooling/skills-external/README.md' `
                    -ArtifactRelativePath $artifact `
                    -Label "external skill $key"
            }
        }

        if ($declaredCount -le $maxCurated -and $maxCurated -le 25) {
            Pass "external skills count $declaredCount is within the curated cap of $maxCurated"
        }
        else {
            Fail "external skills count $declaredCount exceeds the curated cap (maxCuratedSkills=$maxCurated, hard cap 25)"
        }
    }
}

if (Test-Path -LiteralPath $externalRoot -PathType Container) {
    foreach ($aliasDir in @(Get-ChildItem -LiteralPath $externalRoot -Directory | Sort-Object Name)) {
        foreach ($skillDir in @(Get-ChildItem -LiteralPath $aliasDir.FullName -Directory | Sort-Object Name)) {
            $key = "$($aliasDir.Name)/$($skillDir.Name)"

            if (-not $declaredExternal.ContainsKey($key)) {
                Fail "vendored directory ai-tooling/skills-external/$key is not declared in external-skills.json"
            }
        }
    }

    $unexpectedFiles = @(
        Get-ChildItem -LiteralPath $externalRoot -File |
            Where-Object { $_.Name -notin @('README.md', 'THIRD_PARTY_NOTICES.md') }
    )

    foreach ($file in $unexpectedFiles) {
        Fail "unexpected file in ai-tooling/skills-external/: $($file.Name)"
    }

    if ($declaredExternal.Count -eq 0) {
        Pass 'no undeclared external skills are present'
    }
}

Test-IndexedIn `
    -IndexRelativePath 'ai-tooling/instructions.md' `
    -ArtifactRelativePath 'ai-tooling/skills-external/README.md' `
    -Label 'external skills index'

# ---------------------------------------------------------------------------
# Shared static scan, MCP pins, capability lint, permission files, kill switch
# ---------------------------------------------------------------------------

$scanTargets = @(
    @{ Kind = 'directory'; Path = 'ai-tooling/skills' }
    @{ Kind = 'directory'; Path = 'ai-tooling/agents' }
    @{ Kind = 'directory'; Path = 'ai-tooling/skills-external' }
    @{ Kind = 'file'; Path = 'ai-tooling/external-skills.json' }
    @{ Kind = 'file'; Path = 'AGENTS.md' }
    @{ Kind = 'file'; Path = 'CLAUDE.md' }
    @{ Kind = 'file'; Path = 'GEMINI.md' }
    @{ Kind = 'file'; Path = '.github/copilot-instructions.md' }
    @{ Kind = 'file'; Path = '.cursor/rules/ai-tooling.mdc' }
    @{ Kind = 'file'; Path = '.windsurf/rules/ai-tooling.md' }
    @{ Kind = 'directory'; Path = '.claude/agents' }
)

foreach ($target in $scanTargets) {
    $path = Get-RepoPath -RelativePath $target.Path

    if ($target.Kind -eq 'directory') {
        if (-not (Test-Path -LiteralPath $path -PathType Container)) {
            continue
        }

        $findings = @(Get-AiToolingStaticScanFindingsFromDirectory -Directory $path -RelativeRoot $Root)
    }
    else {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            continue
        }

        $findings = @(Get-AiToolingStaticScanFindingsFromFile -FilePath $path -Label $target.Path)
    }

    if ($findings.Count -gt 0) {
        Fail ("static scan failed for $($target.Path): " + ($findings -join '; '))
    }
    else {
        Pass "static scan clean for $($target.Path)"
    }
}

$permissionFiles = @(
    '.claude/settings.json',
    '.claude/settings.local.json',
    '.cursor/cli.json'
)

foreach ($relative in $permissionFiles) {
    $path = Get-RepoPath -RelativePath $relative

    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        continue
    }

    $lint = Get-AiToolingPermissionLintFindings -FilePath $path -Label $relative

    foreach ($finding in @($lint.Findings)) {
        Fail $finding
    }

    foreach ($warning in @($lint.Warnings)) {
        Warn $warning
    }

    if (@($lint.Findings).Count -eq 0) {
        Pass "permission lint found no blocking issues in $relative"
    }
}

$mcpCheck = Join-Path -Path $PSScriptRoot -ChildPath 'check-mcp-tools.ps1'

if (Test-Path -LiteralPath $mcpCheck -PathType Leaf) {
    & pwsh -NoLogo -NoProfile -NonInteractive -File $mcpCheck -Root $Root -Verify | Out-Host

    if ($LASTEXITCODE -eq 0) {
        Pass 'MCP tool-definition hashes match the manifest'
    }
    else {
        Fail 'MCP tool-definition verification failed'
    }
}

$capabilityFindings = @(Get-AiToolingCapabilityLintFindings -Root $Root)

if ($capabilityFindings.Count -gt 0) {
    foreach ($finding in $capabilityFindings) {
        Fail $finding
    }
}
else {
    Pass 'capability flags have no ungated trifecta combination'
}

$matrixPath = Get-RepoPath -RelativePath 'ai-tooling/docs/reference/asset-access-matrix.md'
$expectedMatrix = New-AiToolingAssetAccessMatrix -Root $Root

if (Test-Path -LiteralPath $matrixPath -PathType Leaf) {
    $actualMatrix = ConvertTo-AiToolingCapabilityLf -Text ([System.IO.File]::ReadAllText($matrixPath))

    if ($actualMatrix -ceq $expectedMatrix) {
        Pass 'asset-access matrix matches generated capability inventory'
    }
    else {
        Fail 'asset-access matrix has drifted from skill, agent, and MCP capability flags'
    }
}

$reviewWorkflows = @(
    '.github/workflows/pr-router.yml',
    '.github/workflows/review-pipeline.yml',
    '.github/workflows/reviewer.yml',
    '.github/workflows/greptile-review.yml',
    '.github/workflows/coderabbit-review.yml',
    '.github/workflows/gemini-review.yml',
    '.github/workflows/copilot-review.yml',
    '.github/workflows/review-feedback-loop.yml',
    '.github/workflows/override-audit.yml'
)

foreach ($relative in $reviewWorkflows) {
    $path = Get-RepoPath -RelativePath $relative

    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        continue
    }

    $content = Get-Content -LiteralPath $path -Raw

    if ($content -match 'vars\.AI_REVIEW_ENABLED\s*!=\s*([''"])false\1') {
        Pass "$relative checks the AI_REVIEW_ENABLED kill switch"
    }
    else {
        Fail "$relative does not check vars.AI_REVIEW_ENABLED != 'false' or `"false`""
    }
}

# ---------------------------------------------------------------------------
# Repository contract checks
# ---------------------------------------------------------------------------

$contractCheck = Join-Path -Path $PSScriptRoot -ChildPath 'check-repo-contracts.ps1'

if (Test-Path -LiteralPath $contractCheck -PathType Leaf) {
    & pwsh -NoLogo -NoProfile -NonInteractive -File $contractCheck -Root $Root | Out-Host

    if ($LASTEXITCODE -eq 0) {
        Pass 'repository contract checks'
    }
    else {
        Fail 'repository contract checks failed'
    }
}

# ---------------------------------------------------------------------------
# Validation summary
# ---------------------------------------------------------------------------

Write-Host ""
Write-Host "Validation summary:"
Write-Host "  Errors:   $script:Errors"
Write-Host "  Warnings: $script:Warnings"
Write-Host ""

if ($script:Errors -gt 0) {
    Write-Host "AI tooling validation FAILED."
    exit 1
}

Write-Host "AI tooling validation PASSED."

if ($script:Warnings -gt 0) {
    Write-Host "Review the warnings above; they do not currently fail validation."
}

exit 0