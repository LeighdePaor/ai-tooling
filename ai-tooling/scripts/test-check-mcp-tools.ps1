#Requires -Version 7.0

<#
.SYNOPSIS
    Fixture tests for MCP tool-definition hash pinning.

.DESCRIPTION
    Builds a temporary Git repository, records tool hashes, and proves that
    -Verify passes on a matching pin and fails on drift or an unpinned
    version. Requires PowerShell 7+.
#>

[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$scriptPath = Join-Path -Path $PSScriptRoot -ChildPath 'check-mcp-tools.ps1'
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

function Invoke-McpCheck {
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$RepoRoot,

        [Parameter(Mandatory)]
        [ValidateSet('Verify', 'Update')]
        [string]$Mode
    )

    $output = & pwsh -NoLogo -NoProfile -NonInteractive -File $scriptPath -Root $RepoRoot "-$Mode" 2>&1
    return [pscustomobject]@{
        ExitCode = $LASTEXITCODE
        Output   = @($output | ForEach-Object { "$_" }) -join "`n"
    }
}

$tempRoot = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('ai-tooling-mcp-test-' + [guid]::NewGuid())

try {
    $null = New-Item -ItemType Directory -Path $tempRoot -Force
    $null = New-Item -ItemType Directory -Path (Join-Path -Path $tempRoot -ChildPath '.git') -Force
    $aiTooling = Join-Path -Path $tempRoot -ChildPath 'ai-tooling'
    $null = New-Item -ItemType Directory -Path $aiTooling -Force

    $manifestPath = Join-Path -Path $aiTooling -ChildPath 'mcp-servers.json'
    $utf8 = [System.Text.UTF8Encoding]::new($false)

    $pinned = @'
{
  "schemaVersion": 1,
  "servers": [
    {
      "name": "docs",
      "source": "pkg:example/docs",
      "version": "1.2.3",
      "transport": "stdio",
      "owner": "platform",
      "approvedDate": "2026-12-20",
      "tools": [
        {
          "name": "lookup",
          "description": "Return a document title.",
          "inputSchema": { "type": "object", "properties": { "id": { "type": "string" } } }
        }
      ],
      "toolsHash": ""
    }
  ]
}
'@

    [System.IO.File]::WriteAllText($manifestPath, $pinned, $utf8)

    $update = Invoke-McpCheck -RepoRoot $tempRoot -Mode Update
    Assert-True -Condition ($update.ExitCode -eq 0) -Message '-Update writes a toolsHash for a recorded server'

    $verify = Invoke-McpCheck -RepoRoot $tempRoot -Mode Verify
    Assert-True -Condition ($verify.ExitCode -eq 0) -Message '-Verify passes when the recorded hash matches'

    $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    $manifest.servers[0].tools[0].description = 'Return a document title and body.'
    $drifted = ($manifest | ConvertTo-Json -Depth 20) + "`n"
    [System.IO.File]::WriteAllText($manifestPath, $drifted, $utf8)

    $drift = Invoke-McpCheck -RepoRoot $tempRoot -Mode Verify
    Assert-True -Condition ($drift.ExitCode -ne 0) -Message '-Verify fails when a tool description changes without a new hash'

    $unpinned = @'
{
  "schemaVersion": 1,
  "servers": [
    {
      "name": "floating",
      "source": "npx -y example-mcp",
      "version": "latest",
      "transport": "stdio",
      "owner": "platform",
      "approvedDate": "2026-12-20",
      "tools": [],
      "toolsHash": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    }
  ]
}
'@
    [System.IO.File]::WriteAllText($manifestPath, $unpinned, $utf8)
    $emptyHashUpdate = Invoke-McpCheck -RepoRoot $tempRoot -Mode Update
    $unpinnedVerify = Invoke-McpCheck -RepoRoot $tempRoot -Mode Verify
    Assert-True -Condition ($unpinnedVerify.ExitCode -ne 0) -Message '-Verify fails on latest / unversioned npx servers'
    $null = $emptyHashUpdate
}
finally {
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

if ($failures -gt 0) {
    Write-Host "MCP tool tests FAILED with $failures failure(s)."
    exit 1
}

Write-Host 'MCP tool tests PASSED.'
exit 0
