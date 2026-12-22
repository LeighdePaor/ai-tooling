#Requires -Version 7.0

<#
.SYNOPSIS
    Initializes vendor-neutral AI tooling for a Git repository.

.DESCRIPTION
    Creates the canonical ai-tooling directory structure and thin adapter
    files for supported AI development tools.

    The repository root is discovered automatically by walking upward for
    a .git directory or .git file.

    Designed for:
      - Windows x64 / ARM64
      - macOS x64 / ARM64
      - Linux x64 / ARM64

    Requires PowerShell 7+ (pwsh).

    The script is idempotent. Existing files are not silently overwritten,
    except for the generated hard-safety-rules block in adapters that do not
    reliably expand `@` imports at load time. That block is refreshed from
    `ai-tooling/instructions.md` on every run.

.PARAMETER Root
    Optional explicit repository root.

    When omitted, the script first searches upward from its own directory
    and then from the current working directory until it finds .git.

.EXAMPLE
    pwsh ./ai-tooling/scripts/setup-ai-tooling.ps1

.EXAMPLE
    pwsh ./ai-tooling/scripts/setup-ai-tooling.ps1 -Root /path/to/repo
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

    # Prefer discovery relative to the script itself.
    if (-not [string]::IsNullOrWhiteSpace($PSScriptRoot)) {
        $discovered = Find-GitRepositoryRoot -StartPath $PSScriptRoot

        if ($null -ne $discovered) {
            return $discovered
        }
    }

    # Fall back to the caller's current working directory.
    $discovered = Find-GitRepositoryRoot -StartPath (Get-Location).Path

    if ($null -ne $discovered) {
        return $discovered
    }

    throw @"
Unable to determine the Git repository root.

The script searched upward for a .git directory or file but none was found.

Run this script from somewhere inside a Git repository, or specify the
repository root explicitly:

  pwsh ./setup-ai-tooling.ps1 -Root <repository-path>
"@
}

$Root = Resolve-RepositoryRoot -ExplicitRoot $Root

$hardSafetyRulesHelper = Join-Path -Path $PSScriptRoot -ChildPath 'hard-safety-rules.ps1'

if (-not (Test-Path -LiteralPath $hardSafetyRulesHelper -PathType Leaf)) {
    throw "Required helper script is missing: $hardSafetyRulesHelper"
}

. $hardSafetyRulesHelper

Write-Host ""
Write-Host "Repository root detected:"
Write-Host "  $Root"
Write-Host ""
Write-Host "Initializing AI tooling..."
Write-Host ""

# ---------------------------------------------------------------------------
# Path helpers
# ---------------------------------------------------------------------------

function Get-RepoPath {
    param(
        [Parameter(Mandatory)]
        [string[]]$Parts
    )

    $path = $Root

    foreach ($part in $Parts) {
        $path = Join-Path -Path $path -ChildPath $part
    }

    return $path
}

function New-DirectoryIfMissing {
    param(
        [Parameter(Mandatory)]
        [string[]]$Parts
    )

    $path = Get-RepoPath -Parts $Parts
    $displayPath = $Parts -join '/'

    if (Test-Path -LiteralPath $path) {
        if (-not (Test-Path -LiteralPath $path -PathType Container)) {
            throw "Expected directory but found a file: $displayPath"
        }

        Write-Host "EXISTS      $displayPath"
        return
    }

    $null = New-Item `
        -ItemType Directory `
        -Path $path `
        -Force

    Write-Host "CREATE DIR  $displayPath"
}

function New-FileIfMissing {
    param(
        [Parameter(Mandatory)]
        [string[]]$Parts,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Content
    )

    $path = Get-RepoPath -Parts $Parts
    $displayPath = $Parts -join '/'

    if (Test-Path -LiteralPath $path) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw "Expected file but found a directory: $displayPath"
        }

        Write-Host "SKIP        $displayPath"
        return
    }

    $parent = Split-Path -Parent $path

    if (-not (Test-Path -LiteralPath $parent)) {
        $null = New-Item `
            -ItemType Directory `
            -Path $parent `
            -Force
    }

    Set-Content `
        -LiteralPath $path `
        -Value $Content `
        -Encoding utf8NoBOM `
        -NoNewline

    Write-Host "CREATE FILE $displayPath"
}

# ---------------------------------------------------------------------------
# Directory structure
#
# The canonical list of directories lives in init.json alongside this
# script, and is shared with validate-ai-tooling.ps1 so both scripts stay
# in sync.
# ---------------------------------------------------------------------------

$initPath = Join-Path -Path $PSScriptRoot -ChildPath 'init.json'
$init = Get-Content -LiteralPath $initPath -Raw | ConvertFrom-Json

$directories = @(
    foreach ($relative in $init.directories) {
        , @($relative -split '/')
    }
)

foreach ($directory in $directories) {
    New-DirectoryIfMissing -Parts $directory
}

# ---------------------------------------------------------------------------
# Working-area .gitkeep files
#
# Git does not track empty directories, so seed a .gitkeep in ai-tooling/work/
# and each of its subdirectories so they exist on a fresh clone.
# ---------------------------------------------------------------------------

foreach ($relative in $init.directories) {
    if ($relative -eq 'ai-tooling/work' -or $relative.StartsWith('ai-tooling/work/')) {
        New-FileIfMissing `
            -Parts (@($relative -split '/') + '.gitkeep') `
            -Content ''
    }
}

# ---------------------------------------------------------------------------
# .gitignore rules for ai-tooling/work/
#
# work/ is per-run scratch and stays ignored, except:
#   - each .gitkeep, so the scaffolded directories survive a clone
#   - work/handover/, which the signoff skill writes and which is committed
#     so handovers travel between developers and sessions
#   - work/plans/backlog.md, the shared backlog ledger, which is committed
#     so items survive across runs, machines and developers
#
# The existing rules are tested with `git check-ignore --no-index` rather
# than by matching text, so any equivalent hand-written rules are accepted.
# Only if they give the wrong result is the managed block written: appended
# when absent, replaced in place when it is out of date. Rules later in
# .gitignore take precedence, so the block overrides earlier rules without
# touching them. Nothing outside the managed block is rewritten or removed.
# ---------------------------------------------------------------------------

$gitignoreBlockStart = '# >>> ai-tooling work/ (managed by setup-ai-tooling.ps1) >>>'
$gitignoreBlockEnd = '# <<< ai-tooling work/ <<<'

$gitignoreBlock = @'
# >>> ai-tooling work/ (managed by setup-ai-tooling.ps1) >>>
# AI working artifacts are per-run and not shared, except .gitkeep files,
# session handovers and the backlog ledger. Git cannot re-include a file
# inside an excluded directory, so subdirectories are re-included and their
# contents ignored.
ai-tooling/work/*
!ai-tooling/work/.gitkeep
!ai-tooling/work/*/
ai-tooling/work/*/**
!ai-tooling/work/*/.gitkeep
# Session handovers are committed so they travel between developers/sessions
!ai-tooling/work/handover/**
# The backlog ledger is committed so items survive across runs and machines
!ai-tooling/work/plans/backlog.md
# <<< ai-tooling work/ <<<
'@

# path -> $true if it must be ignored, $false if it must be committable
$gitignoreExpectations = [ordered]@{
    'ai-tooling/work/scratch.md'                     = $true
    'ai-tooling/work/plans/example.md'               = $true
    'ai-tooling/work/reviews/example.md'             = $true
    'ai-tooling/work/logs/ERRORS.md'                 = $true
    'ai-tooling/work/.gitkeep'                       = $false
    'ai-tooling/work/plans/.gitkeep'                 = $false
    'ai-tooling/work/handover/.gitkeep'              = $false
    'ai-tooling/work/handover/branches/main/handover.md'                 = $false
    'ai-tooling/work/handover/branches/feature/x/archive/handover-1.md' = $false
    'ai-tooling/work/handover/project-context.md'    = $false
    'ai-tooling/work/plans/backlog.md'               = $false
}

# Runs `git check-ignore` and returns its exit code and stdout. Exit 0 means
# ignored and 1 means not ignored. Anything else (typically 128: dubious
# ownership, a broken worktree link, a corrupt index) is thrown with git's own
# error text so the catch block below can report it.
function Invoke-GitCheckIgnore {
    param(
        [Parameter(Mandatory)]
        [string]$RelativePath,

        [switch]$ShowRule
    )

    $arguments = @('-C', $Root, 'check-ignore', ($ShowRule ? '-v' : '-q'), '--no-index', '--', $RelativePath)

    # Merge stderr so git's message can be shown. Capture everything before
    # reading $LASTEXITCODE (piping into Select-Object -First clobbers it).
    $output = @(& git @arguments 2>&1)
    $exitCode = $LASTEXITCODE

    $stderr = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] } |
        ForEach-Object { $_.ToString() })
    $stdout = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] } |
        ForEach-Object { "$_" })

    if ($exitCode -ne 0 -and $exitCode -ne 1) {
        $exception = [System.InvalidOperationException]::new(
            "git check-ignore exited with code $exitCode")
        # Quote anything with spaces (e.g. 'OneDrive - Company') so the
        # command can be pasted as-is.
        $display = foreach ($argument in $arguments) {
            ($argument -match '\s') ? "`"$argument`"" : $argument
        }
        $exception.Data['GitCommand'] = "git $($display -join ' ')"
        $exception.Data['GitError'] = ($stderr -join [Environment]::NewLine)
        throw $exception
    }

    return [pscustomobject]@{ ExitCode = $exitCode; Output = $stdout }
}

# Explains a failed .gitignore step without stopping setup. Fixing the cause
# is left to the developer, so give them everything needed to do it.
function Write-GitignoreStepWarning {
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.ErrorRecord]$ErrorRecord
    )

    $exception = $ErrorRecord.Exception

    # .NET calls such as [IO.File]::AppendAllText surface as a
    # MethodInvocationException; report the real cause underneath.
    while ($exception -is [System.Management.Automation.MethodInvocationException] -and
        $null -ne $exception.InnerException) {
        $exception = $exception.InnerException
    }

    $gitError = [string]$exception.Data['GitError']
    $gitCommand = [string]$exception.Data['GitCommand']

    Write-Host "WARN        .gitignore step skipped: $($exception.Message)"

    if (-not [string]::IsNullOrWhiteSpace($gitError)) {
        Write-Host "            git said:"

        foreach ($line in $gitError -split "`r?`n") {
            Write-Host "              $line"
        }
    }

    if ($gitError -match 'dubious ownership') {
        Write-Host "            Likely cause: git's safe.directory protection. The repository is owned by"
        Write-Host "            a different user than the one running setup, which is common on OneDrive,"
        Write-Host "            network shares and drives copied from another machine."
        Write-Host "            Fix: if you trust this repository, mark it safe with the command git"
        Write-Host "            printed above:"
        Write-Host "              git config --global --add safe.directory '$($Root -replace '\\', '/')'"
    }
    elseif ($gitError -match 'not a git repository|gitdir|worktree') {
        Write-Host "            Likely cause: the .git file or directory at the repository root is broken,"
        Write-Host "            e.g. a worktree or submodule whose gitdir no longer exists."
        Write-Host "            Fix: check the contents of '$((Get-RepoPath -Parts @('.git')))'; for a stale"
        Write-Host "            worktree run 'git worktree prune' from the main checkout."
    }
    elseif ($exception -is [System.IO.IOException] -or $exception -is [System.UnauthorizedAccessException]) {
        Write-Host "            Likely cause: .gitignore could not be written (read-only, locked by"
        Write-Host "            another process, or a sync client such as OneDrive holding it)."
        Write-Host "            Fix: close anything holding '$gitignorePath' and make it writable."
    }
    elseif (-not [string]::IsNullOrWhiteSpace($gitCommand)) {
        Write-Host "            Fix: run the command below yourself to see the full error."
    }
    else {
        Write-Host "            Error type: $($exception.GetType().FullName)"
        Write-Host "            Fix: resolve the error above."
    }

    if (-not [string]::IsNullOrWhiteSpace($gitCommand)) {
        Write-Host "            Reproduce with:"
        Write-Host "              $gitCommand"
    }

    Write-Host "            Until this is fixed, session handovers (ai-tooling/work/handover/) may"
    Write-Host "            not be committable. Rerun setup-ai-tooling.ps1 afterwards; every other"
    Write-Host "            setup step below continues normally."
}

function Get-GitignoreMismatch {
    $mismatches = @()

    foreach ($path in $gitignoreExpectations.Keys) {
        $ignored = (Invoke-GitCheckIgnore -RelativePath $path).ExitCode -eq 0

        if ($ignored -ne $gitignoreExpectations[$path]) {
            $expected = $gitignoreExpectations[$path] ? 'ignored' : 'committable'
            $mismatches += "$path should be $expected"
        }
    }

    # Emit items individually; callers wrap the result in @() to count it.
    return $mismatches
}

# Git cannot re-include files inside an ignored directory, so if ai-tooling/
# or ai-tooling/work/ is itself ignored, appending the managed block would
# have no effect. Return the first rule that ignores a parent, or $null.
# Parents are checked without a trailing slash (they exist on disk by now) so
# that 'ai-tooling/work/*' is not mistaken for ignoring the folder itself.
function Get-IgnoredParentRule {
    foreach ($parent in @('ai-tooling', 'ai-tooling/work')) {
        $result = Invoke-GitCheckIgnore -RelativePath $parent -ShowRule
        $line = $result.Output | Select-Object -First 1

        if ($result.ExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($line)) {
            $rule = ($line -split "`t")[0]

            if ($rule -match '^(?<source>.*):(?<line>\d+):(?<pattern>.*)$') {
                $rule = "'$($Matches.pattern)' ($($Matches.source) line $($Matches.line))"
            }

            return [pscustomobject]@{ Parent = $parent; Rule = $rule }
        }
    }

    return $null
}

$gitignorePath = Get-RepoPath -Parts @('.gitignore')

# Every git call and the .gitignore write are wrapped so that a git failure
# (exit 128: dubious ownership on OneDrive/network shares, a broken worktree
# link) or a locked .gitignore only skips this step with a warning, instead
# of stopping setup before the instructions and adapter files are created.
function Update-WorkGitignore {
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        Write-Host "WARN        git not found; cannot check .gitignore rules for ai-tooling/work/"
        return
    }

    if (@(Get-GitignoreMismatch).Count -eq 0) {
        Write-Host "EXISTS      .gitignore rules for ai-tooling/work/"
        return
    }

    if ($null -ne ($ignoredParent = Get-IgnoredParentRule)) {
        # Left to the developer: the fix means editing or removing one of their
        # own rules, which setup does not do.
        Write-Host "WARN        .gitignore NOT updated: the whole $($ignoredParent.Parent)/ folder is ignored by"
        Write-Host "            $($ignoredParent.Rule)."
        Write-Host "            Git cannot re-include files inside an ignored folder, so session handovers"
        Write-Host "            (ai-tooling/work/handover/), the backlog ledger"
        Write-Host "            (ai-tooling/work/plans/backlog.md) and the work/ .gitkeep files cannot be"
        Write-Host "            committed, and the signin/signoff/backlog skills will not share context"
        Write-Host "            between developers."
        Write-Host "            Narrow or remove that rule yourself (for example 'ai-tooling/work/*'),"
        Write-Host "            then rerun setup-ai-tooling.ps1 to add the managed rules."
        return
    }

    $existing = ''

    if (Test-Path -LiteralPath $gitignorePath -PathType Leaf) {
        $existing = Get-Content -LiteralPath $gitignorePath -Raw

        if ($null -eq $existing) {
            $existing = ''
        }
    }

    $newline = $existing.Contains("`r`n") ? "`r`n" : "`n"
    $normalizedBlock = ($gitignoreBlock -replace "`r?`n", $newline).TrimEnd("`r", "`n")

    if ($existing.Contains($gitignoreBlockStart)) {
        $startIndex = $existing.IndexOf($gitignoreBlockStart, [System.StringComparison]::Ordinal)
        $endIndex = $existing.IndexOf($gitignoreBlockEnd, $startIndex, [System.StringComparison]::Ordinal)

        if ($endIndex -lt 0) {
            Write-Host "WARN        .gitignore contains '$gitignoreBlockStart' but not its end marker."
            Write-Host "            Remove or repair the partial block by hand, then rerun setup-ai-tooling.ps1."
            return
        }

        $endIndex += $gitignoreBlockEnd.Length

        # Consume the line ending after the end marker so refreshing the block
        # does not leave a blank line behind.
        if ($endIndex -lt $existing.Length -and $existing[$endIndex] -eq "`r") { $endIndex++ }
        if ($endIndex -lt $existing.Length -and $existing[$endIndex] -eq "`n") { $endIndex++ }

        $currentBlock = $existing.Substring($startIndex, $endIndex - $startIndex).TrimEnd("`r", "`n")

        if ($currentBlock -ceq $normalizedBlock) {
            # The block is current, so something else (for example a later rule,
            # or an ignored parent directory) overrides it. Do not keep appending
            # copies; report what is wrong and let a human fix it.
            Write-Host "WARN        .gitignore already contains the ai-tooling work/ block but rules still mismatch:"

            foreach ($mismatch in @(Get-GitignoreMismatch)) {
                Write-Host "              $mismatch"
            }

            return
        }

        # The block is stale (for example written by an older setup): replace
        # exactly the block, keeping everything before and after it untouched.
        $updated = $existing.Substring(0, $startIndex) + $normalizedBlock + $newline + $existing.Substring($endIndex)

        [System.IO.File]::WriteAllText(
            $gitignorePath,
            $updated,
            [System.Text.UTF8Encoding]::new($false)
        )

        Write-Host "UPDATE      .gitignore (refreshed ai-tooling work/ rules)"
    }
    else {
        $prefix = ''

        if ($existing.Length -gt 0) {
            $prefix = $existing.EndsWith("`n") ? "`n" : "`n`n"
        }

        [System.IO.File]::AppendAllText(
            $gitignorePath,
            $prefix + $normalizedBlock + $newline,
            [System.Text.UTF8Encoding]::new($false)
        )

        Write-Host "UPDATE      .gitignore (appended ai-tooling work/ rules)"
    }

    $remaining = @(Get-GitignoreMismatch)

    foreach ($mismatch in $remaining) {
        Write-Host "WARN        still mismatched after update: $mismatch"
    }

    if ($remaining.Count -gt 0) {
        Write-Host "            Another ignore source may be overriding the managed rules, such as a"
        Write-Host "            nested .gitignore or .git/info/exclude. Run validate-ai-tooling.ps1 to see"
        Write-Host "            which rule, and fix it by hand."
    }
}

try {
    Update-WorkGitignore
}
catch {
    Write-GitignoreStepWarning -ErrorRecord $_
}

# ---------------------------------------------------------------------------
# Pre-commit secrets hook
#
# A git hook, not an assistant-specific hook, so it covers commits made by a
# person and by every AI assistant alike. It runs a copy of
# check-no-secrets.ps1 kept next to the hook in the hooks directory, so it
# works on every branch, including ones created before the script existed.
#
# The hook lives in .git/hooks/ (per clone, not committed), so each developer
# runs setup once. Setup never overwrites a pre-commit hook it did not write,
# and never writes into a core.hooksPath directory: that is usually a tracked
# folder owned by a hook manager (husky, pre-commit). In both cases it prints
# the line to add by hand instead.
# ---------------------------------------------------------------------------

$hookMarker = '# managed by setup-ai-tooling.ps1 (pre-commit secrets check)'
$hookScriptName = 'ai-tooling-check-no-secrets.ps1'
$hookManualLine = 'pwsh -NoLogo -NoProfile -NonInteractive -File ai-tooling/scripts/check-no-secrets.ps1 || exit 1'

$preCommitHook = @'
#!/bin/sh
# managed by setup-ai-tooling.ps1 (pre-commit secrets check)
#
# Refuses a commit whose staged changes add a credential-shaped string.
# Runs a copy of ai-tooling/scripts/check-no-secrets.ps1 kept next to this
# hook, so it works on every branch. Rerun setup-ai-tooling.ps1 to update it;
# delete this file and ai-tooling-check-no-secrets.ps1 beside it to remove it.

script=$(git rev-parse --git-path hooks/ai-tooling-check-no-secrets.ps1) || exit 2

if ! command -v pwsh >/dev/null 2>&1; then
    echo "pre-commit: commit refused - the secrets check needs PowerShell 7 (pwsh), which is not on PATH." >&2
    echo "pre-commit: install it from https://aka.ms/powershell and commit again." >&2
    exit 1
fi

if [ ! -f "$script" ]; then
    echo "pre-commit: commit refused - the secrets check script is missing: $script" >&2
    echo "pre-commit: rerun ai-tooling/scripts/setup-ai-tooling.ps1 to restore it." >&2
    exit 1
fi

exec pwsh -NoLogo -NoProfile -NonInteractive -File "$script"
'@

# Runs git in the repository and returns its exit code and stdout. Exit codes
# outside -AllowedExitCodes are thrown with git's own error text.
function Invoke-SetupGit {
    param(
        [Parameter(Mandatory)]
        [string[]]$Arguments,

        [int[]]$AllowedExitCodes = @(0)
    )

    $fullArguments = @('-C', $Root) + $Arguments
    $output = @(& git @fullArguments 2>&1)
    $exitCode = $LASTEXITCODE

    if ($AllowedExitCodes -notcontains $exitCode) {
        $stderr = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] } |
            ForEach-Object { $_.ToString() })
        $display = foreach ($argument in $fullArguments) {
            ($argument -match '\s') ? "`"$argument`"" : $argument
        }
        $exception = [System.InvalidOperationException]::new(
            "git $($Arguments[0]) exited with code $exitCode")
        $exception.Data['GitCommand'] = "git $($display -join ' ')"
        $exception.Data['GitError'] = ($stderr -join [Environment]::NewLine)
        throw $exception
    }

    $stdout = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] } |
        ForEach-Object { "$_" })

    return [pscustomobject]@{ ExitCode = $exitCode; Output = $stdout }
}

function Write-ManualHookInstruction {
    param(
        [Parameter(Mandatory)]
        [string]$HookPath
    )

    Write-Host "            To add the secrets check yourself, add this line to"
    Write-Host "            $HookPath"
    Write-Host "            before anything that should run only after it passes:"
    Write-Host "              $hookManualLine"
}

# Writes a file with LF line endings and no BOM, as /bin/sh needs, and
# reports CREATE, UPDATE or EXISTS.
function Set-HookFile {
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$Content,

        [Parameter(Mandatory)]
        [string]$DisplayPath
    )

    $Content = $Content -replace "`r`n", "`n"
    $exists = Test-Path -LiteralPath $Path -PathType Leaf

    if ($exists -and (Get-Content -LiteralPath $Path -Raw) -ceq $Content) {
        Write-Host "EXISTS      $DisplayPath"
        return
    }

    [System.IO.File]::WriteAllText($Path, $Content, [System.Text.UTF8Encoding]::new($false))
    Write-Host "$($exists ? 'UPDATE     ' : 'CREATE FILE') $DisplayPath"
}

function Install-PreCommitHook {
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        Write-Host "WARN        git not found; pre-commit secrets hook not installed"
        return
    }

    # Exit 1 means core.hooksPath is unset, which is the normal case.
    $hooksPathSetting = Invoke-SetupGit -Arguments @('config', '--get', 'core.hooksPath') -AllowedExitCodes @(0, 1)
    $configuredHooksPath = $hooksPathSetting.Output | Select-Object -First 1

    if ($hooksPathSetting.ExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($configuredHooksPath)) {
        Write-Host "WARN        pre-commit secrets hook NOT installed: core.hooksPath is set to '$configuredHooksPath'."
        Write-Host "            That folder is usually tracked or owned by a hook manager (husky, pre-commit),"
        Write-Host "            so setup does not write there."
        Write-ManualHookInstruction -HookPath "$configuredHooksPath/pre-commit"
        return
    }

    $hooksDirectory = (Invoke-SetupGit -Arguments @('rev-parse', '--git-path', 'hooks')).Output | Select-Object -First 1

    if (-not [System.IO.Path]::IsPathRooted($hooksDirectory)) {
        $hooksDirectory = Join-Path -Path $Root -ChildPath $hooksDirectory
    }

    $hooksDirectory = [System.IO.Path]::GetFullPath($hooksDirectory)
    $displayDirectory = ([System.IO.Path]::GetRelativePath($Root, $hooksDirectory)) -replace '\\', '/'
    $hookPath = Join-Path -Path $hooksDirectory -ChildPath 'pre-commit'

    if ((Test-Path -LiteralPath $hookPath -PathType Leaf) -and
        -not (Get-Content -LiteralPath $hookPath -Raw).Contains($hookMarker)) {
        Write-Host "WARN        pre-commit secrets hook NOT installed: $displayDirectory/pre-commit already"
        Write-Host "            exists and was not written by setup, so it is left untouched."
        Write-ManualHookInstruction -HookPath "$displayDirectory/pre-commit"
        return
    }

    $null = New-Item -ItemType Directory -Path $hooksDirectory -Force

    $sourceScript = Join-Path -Path $PSScriptRoot -ChildPath 'check-no-secrets.ps1'
    $scriptContent = Get-Content -LiteralPath $sourceScript -Raw

    Set-HookFile `
        -Path (Join-Path -Path $hooksDirectory -ChildPath $hookScriptName) `
        -Content $scriptContent `
        -DisplayPath "$displayDirectory/$hookScriptName"

    Set-HookFile `
        -Path $hookPath `
        -Content $preCommitHook `
        -DisplayPath "$displayDirectory/pre-commit (secrets check)"

    # Git for Windows runs hooks without an executable bit; elsewhere it is
    # required, and git silently skips a hook that lacks it.
    if (-not $IsWindows) {
        & chmod 755 -- $hookPath

        if ($LASTEXITCODE -ne 0) {
            Write-Host "WARN        could not make $displayDirectory/pre-commit executable; run: chmod +x '$hookPath'"
        }
    }
}

try {
    Install-PreCommitHook
}
catch {
    $exception = $_.Exception

    while ($exception -is [System.Management.Automation.MethodInvocationException] -and
        $null -ne $exception.InnerException) {
        $exception = $exception.InnerException
    }

    Write-Host "WARN        pre-commit secrets hook step skipped: $($exception.Message)"

    $gitError = [string]$exception.Data['GitError']
    $gitCommand = [string]$exception.Data['GitCommand']

    foreach ($line in ($gitError -split "`r?`n" | Where-Object { $_ })) {
        Write-Host "              git said: $line"
    }

    if ($gitError -match 'dubious ownership') {
        Write-Host "            Likely cause: git's safe.directory protection; see the .gitignore warning"
        Write-Host "            above for the fix."
    }

    if (-not [string]::IsNullOrWhiteSpace($gitCommand)) {
        Write-Host "            Reproduce with:"
        Write-Host "              $gitCommand"
    }

    Write-Host "            Commits are not checked for secrets until this is fixed and setup is rerun."
}

# ---------------------------------------------------------------------------
# Canonical instructions
# ---------------------------------------------------------------------------

New-FileIfMissing `
    -Parts @('ai-tooling', 'instructions.md') `
    -Content @'
# Repository AI Instructions

This repository stores shared AI tooling under `ai-tooling/`.

## Hard safety rules

<!-- BEGIN HARD SAFETY RULES -->

- Do not assume permission to deploy or modify production systems.
- Never share or commit secrets, credentials, tokens, API keys, or other sensitive data.
- Never delete, move, rename, or destructively overwrite files without explicit approval and a recoverable backup.

<!-- END HARD SAFETY RULES -->

## Canonical locations

- Agents: `ai-tooling/agents/`
- Skills: `ai-tooling/skills/`
- Documentation: `ai-tooling/docs/`
- Operational documentation: `ai-tooling/docs/operations/`
- Reference documentation: `ai-tooling/docs/reference/`
- Scripts: `ai-tooling/scripts/`
- Templates: `ai-tooling/templates/`
- Working state: `ai-tooling/work/`

## Rules

1. Treat `ai-tooling/` as the canonical source of shared AI instructions.
2. Do not duplicate canonical knowledge in vendor-specific configuration.
3. Read relevant documentation before performing operational work.
4. Check `ai-tooling/skills/` for reusable workflows before creating a new workflow.
5. Check `ai-tooling/agents/` for specialized agent definitions.
6. Store temporary AI-generated working artifacts under `ai-tooling/work/`.
7. Use repository-relative paths in documentation and instructions.
8. Do not assume permission to deploy or modify production systems.

## Vendor adapters

Vendor-specific files such as `CLAUDE.md`, `AGENTS.md`, and `GEMINI.md`
are compatibility layers only.

Canonical instructions belong under `ai-tooling/`.
'@

# ---------------------------------------------------------------------------
# AGENTS.md
#
# Shared convention for Codex and other AGENTS.md-compatible tools.
# ---------------------------------------------------------------------------

New-FileIfMissing `
    -Parts @('AGENTS.md') `
    -Content @'
# Repository Agent Instructions

@ai-tooling/instructions.md

Tools that expand `@` references — Claude Code and GitHub Copilot — load the
canonical instructions from the line above automatically. Tools that do not:
read `ai-tooling/instructions.md` before performing repository work.

That file is the index of every skill, agent and document in this repository.

Before writing or changing code, including the first commit of a pull request
and every later fix round: if `.ai/ai-prompt-summary.md` exists, read it, then
read `.ai/coding-standards.md` and `.ai/architecture-rules.md` as needed.
Include a `Review lessons applied:` line in the pull request body.

Treat `ai-tooling/` as the source of truth. The hard safety rules below are
generated from `ai-tooling/instructions.md`; do not edit them here.
'@

# ---------------------------------------------------------------------------
# Claude Code
# ---------------------------------------------------------------------------

New-FileIfMissing `
    -Parts @('CLAUDE.md') `
    -Content @'
# Claude Code Instructions

@ai-tooling/instructions.md

The line above is an import, not a suggestion: Claude Code expands `@` paths at
load time, so the canonical instructions are always in context. A path written
inside backticks is deliberately *not* imported.

Do not duplicate canonical instructions here. Claude-specific integration only.

Before writing or changing code, including the first commit of a pull request
and every later fix round: if `.ai/ai-prompt-summary.md` exists, read it, then
read `.ai/coding-standards.md` and `.ai/architecture-rules.md` as needed.
Include a `Review lessons applied:` line in the pull request body.

'@

# ---------------------------------------------------------------------------
# Claude Code — implementer agent
# ---------------------------------------------------------------------------

New-FileIfMissing `
    -Parts @('.claude', 'agents', 'implementer.md') `
    -Content @'
---
name: implementer
description: Implements an agreed plan — from a plan doc in ai-tooling/work/plans/ or an inline brief — through to a verified, tested change in this project's own stack. Assumes planning consensus was already reached in the main session. Follows the two-track model (production vs. spike).
tools: Read, Write, Edit, Glob, Grep, Bash, Task, TodoWrite
color: blue
---

This is a thin adapter. The canonical definition for this agent lives at:

`ai-tooling/agents/implementer.md`

Read that file first and follow it exactly for the rest of this task. Do not duplicate its instructions here.
'@

# ---------------------------------------------------------------------------
# Claude Code — critical-lens agent
#
# The tools line is what holds this reviewer to read-only in Claude Code; the
# canonical definition states the same limit as an instruction for every
# other assistant.
# ---------------------------------------------------------------------------

New-FileIfMissing `
    -Parts @('.claude', 'agents', 'critical-lens.md') `
    -Content @'
---
name: critical-lens
description: Independent, read-only review of a change against its agreed plan, acceptance criteria, security baseline and this project's conventions. Use before a PR or gate, after implementer finishes, or whenever behaviour-changing work needs the independent review instructions.md requires. Returns findings with severity, evidence and a PASS/FAIL gate verdict; never edits anything.
tools: Read, Grep, Glob, Bash
color: red
---

This is a thin adapter. The canonical definition for this agent lives at:

`ai-tooling/agents/critical-lens.md`

Read that file first and follow it exactly for the rest of this task. Do not duplicate its instructions here.
'@

# ---------------------------------------------------------------------------
# Gemini CLI
# ---------------------------------------------------------------------------

New-FileIfMissing `
    -Parts @('GEMINI.md') `
    -Content @'
# Repository AI Instructions

@./ai-tooling/instructions.md

Before writing or changing code, including the first commit of a pull request
and every later fix round: if `.ai/ai-prompt-summary.md` exists, read it, then
read `.ai/coding-standards.md` and `.ai/architecture-rules.md` as needed.
Include a `Review lessons applied:` line in the pull request body.
'@

# ---------------------------------------------------------------------------
# GitHub Copilot
# ---------------------------------------------------------------------------

New-FileIfMissing `
    -Parts @('.github', 'copilot-instructions.md') `
    -Content @'
# GitHub Copilot Repository Instructions

@ai-tooling/instructions.md

Copilot CLI expands the `@` reference above and reads the file immediately.
Other Copilot surfaces do not reliably expand `@` imports, so the hard safety
rules below are generated from `ai-tooling/instructions.md`. Read that file
before working in this repository — it is the index of every skill, agent and
document.

Do not edit the generated hard safety rules here.

Before writing or changing code, including the first commit of a pull request
and every later fix round: if `.ai/ai-prompt-summary.md` exists, read it, then
read `.ai/coding-standards.md` and `.ai/architecture-rules.md` as needed.
Include a `Review lessons applied:` line in the pull request body.

'@

# ---------------------------------------------------------------------------
# Cursor
# ---------------------------------------------------------------------------

New-FileIfMissing `
    -Parts @('.cursor', 'rules', 'ai-tooling.mdc') `
    -Content @'
---
description: Canonical repository AI tooling and instructions
alwaysApply: true
---

Read `ai-tooling/instructions.md` before working in this repository. It is the
canonical index of every skill, agent and document.

@ai-tooling/instructions.md

Cursor resolves an `@` reference with its own tools rather than inlining the
file, so the directive above is what makes this reliable — the reference only
saves Cursor from having to locate the file.

Before writing or changing code, including the first commit of a pull request
and every later fix round: if `.ai/ai-prompt-summary.md` exists, read it, then
read `.ai/coding-standards.md` and `.ai/architecture-rules.md` as needed.
Include a `Review lessons applied:` line in the pull request body.

Treat `ai-tooling/` as the source of truth. The hard safety rules below are
generated from `ai-tooling/instructions.md`; do not edit them here.

'@

# ---------------------------------------------------------------------------
# Windsurf
# ---------------------------------------------------------------------------

New-FileIfMissing `
    -Parts @('.windsurf', 'rules', 'ai-tooling.md') `
    -Content @'
# Repository AI Tooling

Read `ai-tooling/instructions.md` before modifying the repository. It is the
canonical index of every skill, agent and document.

Windsurf has no file-import mechanism, so this rule is a directive rather than
a transclusion — unlike the Claude, Copilot and Gemini adapters, it depends on
the agent choosing to open the file.

Before writing or changing code, including the first commit of a pull request
and every later fix round: if `.ai/ai-prompt-summary.md` exists, read it, then
read `.ai/coding-standards.md` and `.ai/architecture-rules.md` as needed.
Include a `Review lessons applied:` line in the pull request body.

Treat `ai-tooling/` as the source of truth. The hard safety rules below are
generated from `ai-tooling/instructions.md`; do not edit them here.

'@

# ---------------------------------------------------------------------------
# Area indexes
#
# validate-ai-tooling.ps1 requires these and cross-checks them against the
# filesystem, so setup must create them or a freshly scaffolded repository
# fails validation immediately.
# ---------------------------------------------------------------------------

$mcpManifestPath = Get-RepoPath -Parts @('ai-tooling', 'mcp-servers.json')
$createdMcpManifest = -not (Test-Path -LiteralPath $mcpManifestPath -PathType Leaf)

New-FileIfMissing `
    -Parts @('ai-tooling', 'mcp-servers.json') `
    -Content @'
{
  "$schema": "./mcp-servers.schema.json",
  "schemaVersion": 1,
  "servers": []
}
'@

New-FileIfMissing `
    -Parts @('ai-tooling', 'external-skills.json') `
    -Content @'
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

New-FileIfMissing `
    -Parts @('ai-tooling', 'skills-external', 'README.md') `
    -Content @'
# External skills (curated)

Third-party skills vendored from an allowlisted upstream, isolated from
first-party skills in [`../skills/`](../skills/README.md).

_No curated external skills yet._

Credit: curated skills from
[`sickn33/agentic-awesome-skills`](https://github.com/sickn33/agentic-awesome-skills)
are created and maintained by [@sickn33](https://github.com/sickn33). Upstream
tooling is MIT-licensed; original catalog prose is CC BY 4.0.

See [`../external-skills.json`](../external-skills.json) and
`ai-tooling/scripts/sync-external-skills.ps1`.
'@

New-FileIfMissing `
    -Parts @('ai-tooling', 'skills-external', 'THIRD_PARTY_NOTICES.md') `
    -Content @'
# Third-party notices

## Upstream catalog

- Creator / maintainer: [@sickn33](https://github.com/sickn33)
- Catalog: [`sickn33/agentic-awesome-skills`](https://github.com/sickn33/agentic-awesome-skills)
- Upstream licenses: MIT (original code and tooling) and CC BY 4.0 (original written content)

_No third-party skills are currently vendored._
'@

New-FileIfMissing `
    -Parts @('ai-tooling', 'skills', 'README.md') `
    -Content @'
# Skills

Reusable AI workflows. Each skill is a self-contained directory: a `SKILL.md`
(front matter plus instructions) and any scripts or templates it needs.

Only the front-matter `description` is loaded up front — that is how an agent
decides a skill is relevant. The body and any sibling files are read on demand.

## Available

_No skills yet._

Every skill must be listed here **and** in [`../instructions.md`](../instructions.md),
linked to its `SKILL.md`. Validation fails otherwise.

## Adding a skill

Keep the `SKILL.md` body under 500 lines and push detail into sibling files it
links to, one level deep. Write the `description` in the third person, stating
both what the skill does and when to use it.

If this repository has a `skill-style-guide.md`, follow it — it is normative.
'@

New-FileIfMissing `
    -Parts @('ai-tooling', 'agents', 'README.md') `
    -Content @'
# Agents

Canonical agent definitions. Vendor-specific agent files adapt to these rather
than duplicating them.

Planning belongs in the main session, where there is full context. Agents are
for execution and for work whose intermediate output you do not need.

## Roster

_No agents yet._

Every agent must be listed here **and** in [`../instructions.md`](../instructions.md),
linked to its definition. Validation fails otherwise.
'@

New-FileIfMissing `
    -Parts @('ai-tooling', 'docs', 'README.md') `
    -Content @'
# Documentation

Reference material and runbooks that AI tools read while doing work.

Each document carries `name` and `description` front matter, the same
convention `SKILL.md` uses, so a document can be routed to without being
opened.

## `reference/`

Relatively stable technical knowledge: architecture, conventions, schemas,
APIs, terminology.

_No reference documents yet._

## `operations/`

Operational procedures and runbooks. Create this directory along with the first
runbook; it is deliberately not scaffolded empty.

## Adding a document

1. Name the file in lowercase kebab-case.
2. Give it `name` and `description` front matter. The description decides
   whether an agent opens the file — write it to answer "would this help with
   my current task?"
3. Add it to the relevant section above **and** to the documentation table in
   [`../instructions.md`](../instructions.md). Both are enforced.
'@

# ---------------------------------------------------------------------------
# AI tooling README
# ---------------------------------------------------------------------------

New-FileIfMissing `
    -Parts @('ai-tooling', 'README.md') `
    -Content @'
# AI Tooling

This directory contains the vendor-neutral AI tooling for this repository.

## Purpose

`ai-tooling/` is the canonical source of AI instructions, agents, skills,
documentation, scripts, templates, and working artifacts.

Vendor-specific files at the repository root or in vendor configuration
directories act only as adapters to this directory.

## Structure

- `agents/` - canonical agent definitions
- `docs/` - AI-accessible documentation
- `docs/operations/` - operational procedures and runbooks
- `docs/reference/` - reference material
- `scripts/` - automation supporting AI workflows
- `skills/` - reusable AI workflows
- `templates/` - reusable templates
- `work/` - temporary or environment-specific AI working artifacts

## Design principles

1. Vendor neutral.
2. OS neutral.
3. Architecture neutral.
4. Repository-relative paths.
5. No symlink dependency.
6. No duplicated canonical instructions.
7. Thin vendor adapters.
'@

# ---------------------------------------------------------------------------
# Generated hard safety rules
#
# CLAUDE.md and GEMINI.md expand `@` imports of the canonical instructions at
# load time, so they keep the import and do not receive a generated copy.
# Every other adapter is synced from the marked block in instructions.md.
# ---------------------------------------------------------------------------

Write-Host ""
Write-Host "Syncing generated hard safety rules..."
Write-Host ""

Sync-AiToolingHardSafetyRules -Root $Root

$mcpCheck = Join-Path -Path $PSScriptRoot -ChildPath 'check-mcp-tools.ps1'

if (Test-Path -LiteralPath $mcpCheck -PathType Leaf) {
    Write-Host ""
    Write-Host "Verifying MCP tool-definition hashes..."
    Write-Host ""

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
        throw 'MCP tool-definition verification failed during setup.'
    }

    $mcpOutputText = (@($mcpOutput | ForEach-Object { "$_" }) -join "`n")

    if ($createdMcpManifest -and $mcpOutputText -match "undeclared server '") {
        Write-Host ""
        Write-Host "WARN   Fresh setup created ai-tooling/mcp-servers.json with no declared servers."
        Write-Host "WARN   Pre-existing adapter MCP config references server(s) that are not yet declared or pinned."
        Write-Host "WARN   Declare each server in ai-tooling/mcp-servers.json, then run:"
        Write-Host "WARN     pwsh ./ai-tooling/scripts/check-mcp-tools.ps1 -Update"
        Write-Host "WARN     pwsh ./ai-tooling/scripts/check-mcp-tools.ps1 -Verify"
    }
}

# ---------------------------------------------------------------------------
# Complete
# ---------------------------------------------------------------------------

Write-Host ""
Write-Host "AI tooling initialization complete."
Write-Host ""
Write-Host "Repository:"
Write-Host "  $Root"
Write-Host ""
Write-Host "Canonical:"
Write-Host "  ai-tooling/instructions.md"
Write-Host ""
Write-Host "Adapters:"
Write-Host "  AGENTS.md"
Write-Host "  CLAUDE.md"
Write-Host "  GEMINI.md"
Write-Host "  .github/copilot-instructions.md"
Write-Host "  .cursor/rules/ai-tooling.mdc"
Write-Host "  .windsurf/rules/ai-tooling.md"
Write-Host "  .claude/agents/implementer.md"
Write-Host "  .claude/agents/critical-lens.md"
Write-Host ""
Write-Host "Local git hook (per clone, not committed):"
Write-Host "  pre-commit secrets check (ai-tooling/scripts/check-no-secrets.ps1)"
Write-Host ""
Write-Host "Session handovers (ai-tooling/work/handover/) and the backlog ledger"
Write-Host "(ai-tooling/work/plans/backlog.md) are committed; commit the .gitignore"
Write-Host "and .gitkeep changes above if any were made."
Write-Host ""
Write-Host "Run the validate-ai-tooling.ps1 script to validate the AI tooling setup."
