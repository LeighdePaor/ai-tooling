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

    function Test-NoStrictModeCrash {
        param(
            [Parameter(Mandatory)]
            [string]$Output
        )

        return ($Output -notmatch 'cannot be found on this object' -and $Output -notmatch 'PropertyNotFoundException')
    }

    [System.IO.File]::WriteAllText($manifestPath, $pinned, $utf8)
    $restore = Invoke-McpCheck -RepoRoot $tempRoot -Mode Update
    Assert-True -Condition ($restore.ExitCode -eq 0) -Message '-Update restores a valid pin before StrictMode edge cases'

    $adapterPath = Join-Path -Path $tempRoot -ChildPath '.mcp.json'
    [System.IO.File]::WriteAllText($adapterPath, "null`n", $utf8)
    $nullAdapter = Invoke-McpCheck -RepoRoot $tempRoot -Mode Verify
    Assert-True -Condition ($nullAdapter.ExitCode -eq 0 -and (Test-NoStrictModeCrash -Output $nullAdapter.Output)) -Message '-Verify skips a JSON-null adapter config without a StrictMode crash'

    [System.IO.File]::WriteAllText($adapterPath, "[]`n", $utf8)
    $arrayAdapter = Invoke-McpCheck -RepoRoot $tempRoot -Mode Verify
    Assert-True -Condition ($arrayAdapter.ExitCode -eq 0 -and (Test-NoStrictModeCrash -Output $arrayAdapter.Output)) -Message '-Verify skips an empty-array adapter config without a StrictMode crash'

    [System.IO.File]::WriteAllText($adapterPath, "{}`n", $utf8)
    $emptyObjectAdapter = Invoke-McpCheck -RepoRoot $tempRoot -Mode Verify
    Assert-True -Condition ($emptyObjectAdapter.ExitCode -eq 0 -and (Test-NoStrictModeCrash -Output $emptyObjectAdapter.Output)) -Message '-Verify skips an empty-object adapter config without a StrictMode crash'
    Remove-Item -LiteralPath $adapterPath -Force

    [System.IO.File]::WriteAllText($manifestPath, "{}`n", $utf8)
    $missingSchema = Invoke-McpCheck -RepoRoot $tempRoot -Mode Verify
    Assert-True -Condition ($missingSchema.ExitCode -ne 0 -and $missingSchema.Output -match 'schemaVersion' -and (Test-NoStrictModeCrash -Output $missingSchema.Output)) -Message '-Verify fails cleanly when schemaVersion is missing'

    [System.IO.File]::WriteAllText($manifestPath, "{ `"schemaVersion`": 1 }`n", $utf8)
    $missingServers = Invoke-McpCheck -RepoRoot $tempRoot -Mode Verify
    Assert-True -Condition ($missingServers.ExitCode -ne 0 -and $missingServers.Output -match "missing 'servers'" -and (Test-NoStrictModeCrash -Output $missingServers.Output)) -Message '-Verify fails cleanly when servers is missing'

    $unnamedServer = @'
{
  "schemaVersion": 1,
  "servers": [
    {
      "source": "pkg:example/docs",
      "version": "1.2.3",
      "transport": "stdio",
      "owner": "platform",
      "approvedDate": "2026-12-20",
      "tools": [],
      "toolsHash": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    }
  ]
}
'@
    [System.IO.File]::WriteAllText($manifestPath, $unnamedServer, $utf8)
    $missingServerName = Invoke-McpCheck -RepoRoot $tempRoot -Mode Verify
    Assert-True -Condition ($missingServerName.ExitCode -ne 0 -and $missingServerName.Output -match 'missing a name' -and (Test-NoStrictModeCrash -Output $missingServerName.Output)) -Message '-Verify fails cleanly when a server entry has no name'

    $unnamedTool = @'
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
          "description": "Return a document title.",
          "inputSchema": { "type": "object" }
        }
      ],
      "toolsHash": ""
    }
  ]
}
'@
    [System.IO.File]::WriteAllText($manifestPath, $unnamedTool, $utf8)
    $unnamedToolUpdate = Invoke-McpCheck -RepoRoot $tempRoot -Mode Update
    $missingToolName = Invoke-McpCheck -RepoRoot $tempRoot -Mode Verify
    Assert-True -Condition ($unnamedToolUpdate.ExitCode -eq 0 -and $missingToolName.ExitCode -ne 0 -and $missingToolName.Output -match 'tool with no name' -and (Test-NoStrictModeCrash -Output $missingToolName.Output)) -Message '-Verify fails cleanly when a tool entry has no name'

    $hashtableProbe = & pwsh -NoLogo -NoProfile -NonInteractive -Command @"
Set-StrictMode -Version Latest
. '$scriptPath'
`$block = @{ docs = @{ command = 'npx' }; extra = @{ command = 'uvx' } }
`$names = @(Get-AiToolingAdapterServerNamesFromBlock -Block `$block)
Write-Output (`$names -join ',')
"@
    $hashtableJoined = (@($hashtableProbe | ForEach-Object { "$_" }) -join ',').Trim()
    $hashtableNames = @($hashtableJoined -split ',' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    Assert-True -Condition (
        ($hashtableNames -contains 'docs') -and
        ($hashtableNames -contains 'extra') -and
        ($hashtableNames -notcontains 'Keys') -and
        ($hashtableNames -notcontains 'Values') -and
        ($hashtableNames -notcontains 'Count') -and
        ($hashtableNames.Count -eq 2)
    ) -Message "hashtable IDictionary block yields dictionary keys, not type properties ($hashtableJoined)"

    $objectProbe = & pwsh -NoLogo -NoProfile -NonInteractive -Command @"
Set-StrictMode -Version Latest
. '$scriptPath'
`$block = [pscustomobject]@{ docs = @{ command = 'npx' } }
`$names = @(Get-AiToolingAdapterServerNamesFromBlock -Block `$block)
Write-Output (`$names -join ',')
"@
    $objectJoined = (@($objectProbe | ForEach-Object { "$_" }) -join ',').Trim()
    Assert-True -Condition ($objectJoined -eq 'docs') -Message 'PSCustomObject adapter block still yields property names'

    [System.IO.File]::WriteAllText($manifestPath, $pinned, $utf8)
    $restoreAfterEdges = Invoke-McpCheck -RepoRoot $tempRoot -Mode Update
    Assert-True -Condition ($restoreAfterEdges.ExitCode -eq 0) -Message '-Update restores a valid pin before adapter hashtable coverage'

    $adapterPath = Join-Path -Path $tempRoot -ChildPath '.mcp.json'
    [System.IO.File]::WriteAllText($adapterPath, "{ `"mcpServers`": { `"docs`": { `"command`": `"npx`" } } }`n", $utf8)
    $declaredAdapter = Invoke-McpCheck -RepoRoot $tempRoot -Mode Verify
    Assert-True -Condition ($declaredAdapter.ExitCode -eq 0 -and $declaredAdapter.Output -match "adapter MCP server 'docs' is declared") -Message '-Verify accepts an adapter mcpServers entry that is declared in the manifest'

    [System.IO.File]::WriteAllText($adapterPath, "{ `"mcpServers`": { `"shadow`": { `"command`": `"npx`" } } }`n", $utf8)
    $undeclaredAdapter = Invoke-McpCheck -RepoRoot $tempRoot -Mode Verify
    Assert-True -Condition ($undeclaredAdapter.ExitCode -ne 0 -and $undeclaredAdapter.Output -match "undeclared server 'shadow'") -Message '-Verify fails when an adapter mcpServers entry is not in the manifest'
    Assert-True -Condition ($undeclaredAdapter.Output -match '\.mcp\.json' -and $undeclaredAdapter.Output -match "adapter MCP config \.mcp\.json references undeclared server 'shadow'") -Message '-Verify FAIL names the adapter config path for an undeclared server'

    $cursorAdapterDir = Join-Path -Path $tempRoot -ChildPath '.cursor'
    $null = New-Item -ItemType Directory -Path $cursorAdapterDir -Force
    $cursorAdapterPath = Join-Path -Path $cursorAdapterDir -ChildPath 'mcp.json'
    [System.IO.File]::WriteAllText($cursorAdapterPath, "{ `"mcpServers`": { `"shadow`": { `"command`": `"npx`" } } }`n", $utf8)
    $undeclaredMulti = Invoke-McpCheck -RepoRoot $tempRoot -Mode Verify
    Assert-True -Condition (
        0 -ne $undeclaredMulti.ExitCode -and
        $undeclaredMulti.Output -match "undeclared server 'shadow'" -and
        $undeclaredMulti.Output -match '\.mcp\.json' -and
        $undeclaredMulti.Output -match '\.cursor/mcp\.json'
    ) -Message '-Verify FAIL lists every adapter config path that names an undeclared server'

    $allowUndeclared = & pwsh -NoLogo -NoProfile -NonInteractive -File $scriptPath -Root $tempRoot -Verify -AllowUndeclaredAdapterServers 2>&1
    $allowUndeclaredOutput = @($allowUndeclared | ForEach-Object { "$_" }) -join "`n"
    Assert-True -Condition (
        0 -eq $LASTEXITCODE -and
        $allowUndeclaredOutput -match "WARN  adapter MCP config" -and
        $allowUndeclaredOutput -match "undeclared server 'shadow'" -and
        $allowUndeclaredOutput -match 'PASSED with'
    ) -Message '-AllowUndeclaredAdapterServers warns and exits 0 for undeclared adapter servers'

    [System.IO.File]::WriteAllText($adapterPath, "{ not-json`n", $utf8)
    $malformedAllow = & pwsh -NoLogo -NoProfile -NonInteractive -File $scriptPath -Root $tempRoot -Verify -AllowUndeclaredAdapterServers 2>&1
    $malformedAllowOutput = @($malformedAllow | ForEach-Object { "$_" }) -join "`n"
    Assert-True -Condition (
        0 -ne $LASTEXITCODE -and
        $malformedAllowOutput -match 'not valid JSON'
    ) -Message '-AllowUndeclaredAdapterServers still fails on malformed adapter JSON'
    Remove-Item -LiteralPath $adapterPath -Force
    Remove-Item -LiteralPath $cursorAdapterPath -Force

    $updateScript = Join-Path -Path $PSScriptRoot -ChildPath 'update-ai-tooling.ps1'

    function Invoke-LegacyMcpMigration {
        param(
            [Parameter(Mandatory)]
            [string]$ManifestPath
        )

        $output = & pwsh -NoLogo -NoProfile -NonInteractive -Command @"
Set-StrictMode -Version Latest
. '$updateScript' -Source 'example/ai-tooling'
`$migrated = Update-AiToolingLegacyMcpServersManifest -ManifestPath '$ManifestPath'
Write-Output ('MIGRATED=' + `$migrated)
"@ 2>&1
        return [pscustomobject]@{
            ExitCode = $LASTEXITCODE
            Output   = @($output | ForEach-Object { "$_" }) -join "`n"
        }
    }

    function Test-Utf8NoBomLf {
        param(
            [Parameter(Mandatory)]
            [string]$Path
        )

        $bytes = [System.IO.File]::ReadAllBytes($Path)
        $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        $text = [System.Text.Encoding]::UTF8.GetString($bytes)
        return (-not $hasBom) -and ($text -notmatch "`r") -and $text.EndsWith("`n")
    }

    $legacyEmpty = "{ `"servers`": [] }`n"
    [System.IO.File]::WriteAllText($manifestPath, $legacyEmpty, $utf8)
    $legacyEmptyMigration = Invoke-LegacyMcpMigration -ManifestPath $manifestPath
    $legacyEmptyManifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    $legacyEmptyServers = @($legacyEmptyManifest.PSObject.Properties['servers'].Value)
    Assert-True -Condition (
        $legacyEmptyMigration.ExitCode -eq 0 -and
        $legacyEmptyMigration.Output -match 'MIGRATED=True' -and
        (Test-NoStrictModeCrash -Output $legacyEmptyMigration.Output) -and
        ($null -ne $legacyEmptyManifest.PSObject.Properties['schemaVersion']) -and
        ($legacyEmptyManifest.PSObject.Properties['schemaVersion'].Value -eq 1) -and
        ($legacyEmptyManifest.PSObject.Properties['$schema']?.Value -eq './mcp-servers.schema.json') -and
        ($legacyEmptyServers.Count -eq 0) -and
        (Test-Utf8NoBomLf -Path $manifestPath)
    ) -Message 'legacy {"servers": []} migrates to schemaVersion 1 with UTF-8 LF and no BOM'

    $legacyEmptyVerify = Invoke-McpCheck -RepoRoot $tempRoot -Mode Verify
    Assert-True -Condition ($legacyEmptyVerify.ExitCode -eq 0) -Message '-Verify passes after migrating a legacy empty servers manifest'

    $legacyWithServers = @'
{
  "note": "keep-me",
  "servers": [
    {
      "name": "docs",
      "source": "pkg:example/docs",
      "version": "1.2.3",
      "transport": "stdio",
      "owner": "platform",
      "approvedDate": "2026-12-20",
      "tools": [],
      "toolsHash": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    }
  ]
}
'@
    [System.IO.File]::WriteAllText($manifestPath, $legacyWithServers, $utf8)
    $legacyServersMigration = Invoke-LegacyMcpMigration -ManifestPath $manifestPath
    $legacyServersManifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    $legacyServer = @($legacyServersManifest.PSObject.Properties['servers'].Value)[0]
    Assert-True -Condition (
        $legacyServersMigration.ExitCode -eq 0 -and
        $legacyServersMigration.Output -match 'MIGRATED=True' -and
        ($legacyServersManifest.PSObject.Properties['schemaVersion']?.Value -eq 1) -and
        ($legacyServersManifest.PSObject.Properties['note']?.Value -eq 'keep-me') -and
        ($legacyServer.PSObject.Properties['name']?.Value -eq 'docs') -and
        ($legacyServer.PSObject.Properties['version']?.Value -eq '1.2.3') -and
        (Test-Utf8NoBomLf -Path $manifestPath)
    ) -Message 'legacy manifest with existing server entries migrates and preserves servers and extra fields'

    $legacyServersVerify = Invoke-McpCheck -RepoRoot $tempRoot -Mode Verify
    Assert-True -Condition ($legacyServersVerify.ExitCode -eq 0) -Message '-Verify passes after migrating a legacy manifest that already lists servers'

    $v1Manifest = @'
{
  "$schema": "./mcp-servers.schema.json",
  "schemaVersion": 1,
  "servers": []
}
'@
    [System.IO.File]::WriteAllText($manifestPath, $v1Manifest, $utf8)
    $v1Before = [System.IO.File]::ReadAllBytes($manifestPath)
    $v1Migration = Invoke-LegacyMcpMigration -ManifestPath $manifestPath
    $v1After = [System.IO.File]::ReadAllBytes($manifestPath)
    Assert-True -Condition (
        $v1Migration.ExitCode -eq 0 -and
        $v1Migration.Output -match 'MIGRATED=False' -and
        ([Convert]::ToBase64String($v1Before) -eq [Convert]::ToBase64String($v1After))
    ) -Message 'already-v1 mcp-servers.json is preserved untouched'

    $unsupportedManifest = @'
{
  "$schema": "./mcp-servers.schema.json",
  "schemaVersion": 2,
  "servers": []
}
'@
    [System.IO.File]::WriteAllText($manifestPath, $unsupportedManifest, $utf8)
    $unsupportedBefore = [System.IO.File]::ReadAllBytes($manifestPath)
    $unsupportedMigration = Invoke-LegacyMcpMigration -ManifestPath $manifestPath
    $unsupportedAfter = [System.IO.File]::ReadAllBytes($manifestPath)
    $unsupportedVerify = Invoke-McpCheck -RepoRoot $tempRoot -Mode Verify
    Assert-True -Condition (
        $unsupportedMigration.ExitCode -eq 0 -and
        $unsupportedMigration.Output -match 'MIGRATED=False' -and
        ([Convert]::ToBase64String($unsupportedBefore) -eq [Convert]::ToBase64String($unsupportedAfter))
    ) -Message 'unsupported schemaVersion 2 is not rewritten'
    Assert-True -Condition (
        $unsupportedVerify.ExitCode -ne 0 -and
        $unsupportedVerify.Output -match 'Unsupported or missing mcp-servers schemaVersion\.' -and
        (Test-NoStrictModeCrash -Output $unsupportedVerify.Output)
    ) -Message '-Verify still rejects unsupported schemaVersion 2'

    $arraySchemaVersion = @'
{
  "$schema": "./mcp-servers.schema.json",
  "schemaVersion": [1],
  "servers": []
}
'@
    [System.IO.File]::WriteAllText($manifestPath, $arraySchemaVersion, $utf8)
    $arraySchemaVerify = Invoke-McpCheck -RepoRoot $tempRoot -Mode Verify
    Assert-True -Condition (
        $arraySchemaVerify.ExitCode -ne 0 -and
        $arraySchemaVerify.Output -match 'Unsupported or missing mcp-servers schemaVersion\.' -and
        (Test-NoStrictModeCrash -Output $arraySchemaVerify.Output)
    ) -Message '-Verify rejects malformed schemaVersion [1] array input'

    $hashProbe = & pwsh -NoLogo -NoProfile -NonInteractive -Command @"
Set-StrictMode -Version Latest
. '$scriptPath'
`$schema = [pscustomobject]@{ type = 'object'; properties = [pscustomobject]@{ Id = [pscustomobject]@{ type = 'string' }; name = [pscustomobject]@{ type = 'number' } } }
`$tools = @(
  [pscustomobject]@{ name = 'Lookup'; description = 'B'; inputSchema = `$schema },
  [pscustomobject]@{ name = 'alpha'; description = 'A'; inputSchema = [pscustomobject]@{ type = 'object' } }
)
Write-Output ('HASH=' + (Get-AiToolingMcpToolsHash -Tools `$tools))
Write-Output ('CANONICAL=' + (ConvertTo-AiToolingCanonicalJsonValue -Value `$schema))
`$names = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
[void]`$names.Add('Docs')
[void]`$names.Add('alpha')
Write-Output ('NAMES=' + ((@(Sort-AiToolingDeterministic -InputObject @(`$names))) -join ','))
"@
    $hashProbeText = @($hashProbe | ForEach-Object { "$_" }) -join "`n"
    Assert-True -Condition ($hashProbeText -match 'HASH=cb0cd1f3129d70d98562c158179aa307399889dba6503928352efdc5ab45ce13') -Message 'MCP toolsHash stays identical for mixed-case tool names and schema keys'
    Assert-True -Condition ($hashProbeText -match 'CANONICAL=\{"properties":\{"Id":\{"type":"string"\},"name":\{"type":"number"\}\},"type":"object"\}') -Message 'canonical JSON keeps invariant ignore-case property order'
    Assert-True -Condition ($hashProbeText -match 'NAMES=alpha,Docs') -Message 'adapter MCP server names sort with invariant ignore-case order'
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
