#Requires -Version 7.0

<#
.SYNOPSIS
    Refuses a commit whose staged changes add a credential-shaped string.

.DESCRIPTION
    Run by the git pre-commit hook that setup-ai-tooling.ps1 installs, so it
    covers every commit: those made by a person and those made by any AI
    assistant.

    Only lines the commit adds are checked, so removing a credential is never
    blocked. Binary files are skipped. A match is reported as file:line and a
    pattern name; the matched value is never printed.

    A line containing the marker  pragma: allowlist secret  is skipped. Use it
    only for a deliberate fake, such as a dummy key in a test fixture.

    This is a pattern match, not a guarantee: it catches common credential
    shapes, not every secret.

    Exit codes:
      0  nothing found
      1  credential-shaped content found; the commit is refused
      2  git could not be run; the commit is refused (fails closed)

.EXAMPLE
    pwsh ./ai-tooling/scripts/check-no-secrets.ps1
#>

[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Each regex is written so that this file does not match itself.
#
# The credential-assignment pattern skips values that start with $, <, { or %
# (variable references and placeholders such as "<your-key>") and values that
# contain whitespace (prose), to keep false positives low.
$patterns = @(
    [pscustomobject]@{ Name = 'a private key block'; Regex = '-----BEGIN [A-Z ]*PRIVATE KEY-----' }
    [pscustomobject]@{ Name = 'an AWS access key'; Regex = '\bA(?:KIA|SIA)[0-9A-Z]{16}\b' }
    [pscustomobject]@{ Name = 'a GitHub token'; Regex = '\bgh[pousr]_[A-Za-z0-9]{36,}' }
    [pscustomobject]@{ Name = 'an Azure storage account key'; Regex = '(?i)AccountKey=[A-Za-z0-9+/]{40,}={0,2}' }
    [pscustomobject]@{
        Name  = 'a credential-shaped assignment'
        Regex = '(?i)(?:password|passwd|secret|api[_-]?key|token)[''"]?\s*[:=]\s*[''"](?![$<{%])[^''"\s]{6,}[''"]'
    }
)

$allowMarker = 'pragma: allowlist secret'

function Write-Err {
    param([string]$Message)
    [Console]::Error.WriteLine($Message)
}

# ---------------------------------------------------------------------------
# Read the staged diff
#
# -U0: changed lines only, no context. --no-ext-diff/--no-textconv: raw
# content, whatever the user's diff configuration. core.quotePath=false keeps
# non-ASCII file names readable.
# ---------------------------------------------------------------------------

[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)

$gitArguments = @(
    '-c', 'core.quotePath=false',
    'diff', '--cached', '--no-color', '--no-ext-diff', '--no-textconv',
    '-U0', '--diff-filter=ACMR'
)

try {
    $output = @(& git @gitArguments 2>&1)
    $exitCode = $LASTEXITCODE
}
catch {
    Write-Err "check-no-secrets: commit refused - git could not be run: $($_.Exception.Message)"
    exit 2
}

if ($exitCode -ne 0) {
    Write-Err "check-no-secrets: commit refused - 'git diff --cached' exited with code $exitCode."

    foreach ($record in $output) {
        Write-Err "  git said: $record"
    }

    exit 2
}

# ---------------------------------------------------------------------------
# Scan added lines
#
# Track whether we are in a file header or a hunk: inside a hunk an added line
# whose content starts with "++" looks like a "+++ b/path" header line.
# ---------------------------------------------------------------------------

$findings = [System.Collections.Generic.List[string]]::new()
$file = $null
$lineNumber = 0
$inHunk = $false

foreach ($entry in $output) {
    $line = [string]$entry

    if ($line.StartsWith('diff --git ')) {
        $file = $null
        $inHunk = $false
        continue
    }

    if (-not $inHunk) {
        if ($line.StartsWith('+++ ')) {
            $path = $line.Substring(4).Trim('"')
            $file = ($path -eq '/dev/null') ? $null : ($path -replace '^b/', '')
        }
        elseif ($line -match '^@@ -\d+(?:,\d+)? \+(\d+)(?:,\d+)? @@') {
            $lineNumber = [int]$Matches[1]
            $inHunk = $true
        }

        continue
    }

    if ($line -match '^@@ -\d+(?:,\d+)? \+(\d+)(?:,\d+)? @@') {
        $lineNumber = [int]$Matches[1]
        continue
    }

    if (-not $line.StartsWith('+')) {
        # Removed lines and "\ No newline at end of file" do not advance the
        # new-file line number.
        continue
    }

    $content = $line.Substring(1)

    if ($null -ne $file -and -not $content.Contains($allowMarker)) {
        foreach ($pattern in $patterns) {
            if ($content -match $pattern.Regex) {
                $findings.Add("  ${file}:$lineNumber  $($pattern.Name)")
                break
            }
        }
    }

    $lineNumber++
}

if ($findings.Count -eq 0) {
    exit 0
}

Write-Err "check-no-secrets: commit refused - the staged changes add $($findings.Count) line(s) that look like credentials:"

foreach ($finding in $findings) {
    Write-Err $finding
}

Write-Err ""
Write-Err "Remove the value, unstage it (git restore --staged <file>), and load it from an"
Write-Err "environment variable or a secret store instead. If a credential was real, rotate it."
Write-Err "If a match is a deliberate fake (for example a test fixture), add the marker"
Write-Err "'$allowMarker' to that line and stage it again."

exit 1
