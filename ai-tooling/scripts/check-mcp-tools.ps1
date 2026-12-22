#Requires -Version 7.0

<#
.SYNOPSIS
    Pins and verifies MCP server tool-definition hashes.

.DESCRIPTION
    Reads ai-tooling/mcp-servers.json. Each server records a toolsHash, the
    SHA-256 of canonicalized tool names, descriptions, and input schemas
    (sorted, LF-normalized, invariant culture).

    -Verify fails when a hash is missing or drifted, a tool definition changed
    without a matching hash, a server is unpinned (latest / floating / npx
    without a version), or an adapter MCP config names a server that is not
    in the manifest. Undeclared-server FAIL lines include the relative path of
    each adapter config that names the server.

    -AllowUndeclaredAdapterServers is for a freshly created empty
    mcp-servers.json during first-time install. Undeclared adapter servers
    then print WARN and do not fail verification. Malformed adapter JSON,
    an invalid manifest, hash drift, and unpinned servers still fail.

    -Update recomputes toolsHash from the tool records already stored in the
    manifest. It does not contact MCP servers.

    Designed for Windows, macOS, and Linux. Requires PowerShell 7+.

.PARAMETER Root
    Optional explicit repository root.

.PARAMETER Verify
    Fail on drift, missing hashes, unpinned servers, or undeclared adapter
    references. This is the default when neither switch is supplied.

.PARAMETER Update
    Recompute and write toolsHash values from the recorded tool definitions.

.PARAMETER AllowUndeclaredAdapterServers
    Treat adapter MCP servers that are missing from the manifest as warnings
    instead of failures. Intended only for a first-time install that just
    created an empty mcp-servers.json. Other verification failures still fail.

.EXAMPLE
    pwsh ./ai-tooling/scripts/check-mcp-tools.ps1 -Verify

.EXAMPLE
    pwsh ./ai-tooling/scripts/check-mcp-tools.ps1 -Update
#>

[CmdletBinding()]
param(
    [Parameter()]
    [string]$Root,

    [Parameter()]
    [switch]$Verify,

    [Parameter()]
    [switch]$Update,

    [Parameter()]
    [switch]$AllowUndeclaredAdapterServers
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$deterministicSortHelper = Join-Path -Path $PSScriptRoot -ChildPath 'deterministic-sort.ps1'

if (-not (Test-Path -LiteralPath $deterministicSortHelper -PathType Leaf)) {
    throw "Required helper script is missing: $deterministicSortHelper"
}

. $deterministicSortHelper

if ($Verify -and $Update) {
    throw 'Specify only one of -Verify or -Update.'
}

if ($Update -and $AllowUndeclaredAdapterServers) {
    throw 'Specify -AllowUndeclaredAdapterServers only with -Verify.'
}

if (-not $Verify -and -not $Update) {
    $Verify = $true
}

function Find-GitRepositoryRoot {
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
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
        [ValidateNotNullOrEmpty()]
        [string]$RelativePath
    )

    $path = $script:RepoRoot

    foreach ($part in ($RelativePath -split '/')) {
        $path = Join-Path -Path $path -ChildPath $part
    }

    return $path
}

function Test-AiToolingJsonProperty {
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

    # Indexer lookup stays safe under StrictMode when the object has no properties.
    # PSObject.Properties.Name throws in that case.
    return ($null -ne $properties[$Name])
}

function ConvertTo-AiToolingLf {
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

function ConvertTo-AiToolingCanonicalJsonValue {
    param(
        [Parameter()]
        [AllowNull()]
        $Value
    )

    if ($null -eq $Value) {
        return 'null'
    }

    if ($Value -is [bool]) {
        return ($(if ($Value) { 'true' } else { 'false' }))
    }

    if ($Value -is [byte] -or $Value -is [int16] -or $Value -is [int] -or $Value -is [long] -or
        $Value -is [decimal] -or $Value -is [double] -or $Value -is [single]) {
        return ([System.Convert]::ToString($Value, [System.Globalization.CultureInfo]::InvariantCulture))
    }

    if ($Value -is [string]) {
        $escaped = $Value.Replace('\', '\\').Replace('"', '\"').Replace("`n", '\n').Replace("`r", '\r').Replace("`t", '\t')
        return '"' + $escaped + '"'
    }

    if ($Value -is [System.Collections.IDictionary]) {
        $keys = @(Sort-AiToolingDeterministic -InputObject @($Value.Keys | ForEach-Object { [string]$_ }))
        $parts = foreach ($key in $keys) {
            (ConvertTo-AiToolingCanonicalJsonValue -Value $key) + ':' + (ConvertTo-AiToolingCanonicalJsonValue -Value $Value[$key])
        }
        return '{' + ($parts -join ',') + '}'
    }

    if ($Value -is [System.Collections.IEnumerable] -and -not ($Value -is [string])) {
        $parts = foreach ($item in $Value) {
            ConvertTo-AiToolingCanonicalJsonValue -Value $item
        }
        return '[' + (@($parts) -join ',') + ']'
    }

    $properties = @(Sort-AiToolingDeterministic -InputObject @($Value.PSObject.Properties) -Property Name)
    $objectParts = foreach ($property in $properties) {
        (ConvertTo-AiToolingCanonicalJsonValue -Value $property.Name) + ':' + (ConvertTo-AiToolingCanonicalJsonValue -Value $property.Value)
    }

    return '{' + ($objectParts -join ',') + '}'
}

function Get-AiToolingMcpToolsHash {
    param(
        [Parameter()]
        [AllowNull()]
        $Tools
    )

    $records = @()

    foreach ($tool in @($Tools)) {
        if ($null -eq $tool) {
            continue
        }

        $name = if (Test-AiToolingJsonProperty -Object $tool -Name 'name') { [string]$tool.name } else { '' }
        $description = if (Test-AiToolingJsonProperty -Object $tool -Name 'description') { [string]$tool.description } else { '' }
        $schema = if (Test-AiToolingJsonProperty -Object $tool -Name 'inputSchema') { $tool.inputSchema } else { $null }

        $records += [pscustomobject]@{
            Name        = $name
            Description = (ConvertTo-AiToolingLf -Text $description)
            Schema      = (ConvertTo-AiToolingCanonicalJsonValue -Value $schema)
        }
    }

    $ordered = @(Sort-AiToolingDeterministic -InputObject @($records) -Property Name, Description, Schema)
    $builder = [System.Text.StringBuilder]::new()

    foreach ($record in $ordered) {
        [void]$builder.Append($record.Name)
        [void]$builder.Append("`n")
        [void]$builder.Append($record.Description)
        [void]$builder.Append("`n")
        [void]$builder.Append($record.Schema)
        [void]$builder.Append("`n")
    }

    $bytes = [System.Text.Encoding]::UTF8.GetBytes($builder.ToString())
    $hash = [System.Security.Cryptography.SHA256]::HashData($bytes)
    return ([System.BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant()
}

function Test-AiToolingMcpServerPinned {
    param(
        [Parameter(Mandatory)]
        $Server
    )

    $name = if (Test-AiToolingJsonProperty -Object $Server -Name 'name') { [string]$Server.name } else { '' }
    $version = if (Test-AiToolingJsonProperty -Object $Server -Name 'version') { [string]$Server.version } else { '' }
    $source = if (Test-AiToolingJsonProperty -Object $Server -Name 'source') { [string]$Server.source } else { '' }
    $problems = @()

    if ([string]::IsNullOrWhiteSpace($version) -or $version -match '^(latest|\*|HEAD|main|master|dev|develop)$') {
        $problems += "server '$name' version '$version' is unpinned"
    }

    if ($source -match '(?i)\bnpx\b' -and $source -notmatch '@\d') {
        $problems += "server '$name' source uses npx without a package version"
    }

    if ($source -match '(?i)(?:^|[\\/])latest(?:$|[\\/?#])') {
        $problems += "server '$name' source refers to latest"
    }

    $hasDigest = (Test-AiToolingJsonProperty -Object $Server -Name 'digest') -and -not [string]::IsNullOrWhiteSpace([string]$Server.digest)
    $hasCommit = (Test-AiToolingJsonProperty -Object $Server -Name 'commit') -and ([string]$Server.commit -match '^[0-9a-f]{40}$')

    if ($source -match '(?i)^https?://' -and -not $hasDigest -and -not $hasCommit) {
        $problems += "server '$name' remote source is missing a digest or 40-character commit"
    }

    return @($problems)
}

function Get-AiToolingAdapterServerNamesFromBlock {
    param(
        [Parameter()]
        [AllowNull()]
        $Block
    )

    $names = New-Object 'System.Collections.Generic.List[string]'

    if ($null -eq $Block) {
        return @()
    }

    if ($Block -is [System.Collections.IDictionary]) {
        foreach ($key in @($Block.Keys)) {
            $name = [string]$key

            if (-not [string]::IsNullOrWhiteSpace($name)) {
                $names.Add($name)
            }
        }

        return @($names)
    }

    if ($null -ne $Block.PSObject.Properties) {
        foreach ($property in @($Block.PSObject.Properties)) {
            if (-not [string]::IsNullOrWhiteSpace($property.Name)) {
                $names.Add($property.Name)
            }
        }
    }

    return @($names)
}

function Get-AiToolingAdapterMcpConfigCandidates {
    return @(
        '.mcp.json',
        '.cursor/mcp.json',
        '.vscode/mcp.json',
        '.claude/settings.json',
        '.claude/settings.local.json'
    )
}

function Get-AiToolingAdapterMcpServerReferences {
    $pathsByName = @{}
    $canonicalName = @{}

    foreach ($relative in @(Get-AiToolingAdapterMcpConfigCandidates)) {
        $path = Get-RepoPath -RelativePath $relative

        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            continue
        }

        try {
            $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        }
        catch {
            throw "Adapter MCP config $relative is not valid JSON: $($_.Exception.Message)"
        }

        if ($null -eq $json) {
            continue
        }

        foreach ($propertyName in @('mcpServers', 'servers')) {
            if (-not (Test-AiToolingJsonProperty -Object $json -Name $propertyName)) {
                continue
            }

            $block = $json.$propertyName

            if ($null -eq $block) {
                continue
            }

            foreach ($serverName in @(Get-AiToolingAdapterServerNamesFromBlock -Block $block)) {
                if (-not $pathsByName.ContainsKey($serverName)) {
                    $pathsByName[$serverName] = New-Object 'System.Collections.Generic.List[string]'
                    $canonicalName[$serverName] = $serverName
                }

                if (-not $pathsByName[$serverName].Contains($relative)) {
                    $pathsByName[$serverName].Add($relative)
                }
            }
        }
    }

    $references = @(
        foreach ($key in @($pathsByName.Keys)) {
            [pscustomobject]@{
                Name  = [string]$canonicalName[$key]
                Paths = @($pathsByName[$key])
            }
        }
    )

    return @(Sort-AiToolingDeterministic -InputObject $references -Property Name)
}

function Get-AiToolingAdapterMcpServerNames {
    $names = @(
        foreach ($reference in @(Get-AiToolingAdapterMcpServerReferences)) {
            [string]$reference.Name
        }
    )

    return @(Sort-AiToolingDeterministic -InputObject $names)
}

function Format-AiToolingAdapterMcpConfigPaths {
    param(
        [Parameter()]
        [AllowNull()]
        $Paths
    )

    $unique = New-Object 'System.Collections.Generic.List[string]'

    foreach ($path in @($Paths)) {
        $text = [string]$path

        if ([string]::IsNullOrWhiteSpace($text)) {
            continue
        }

        if (-not $unique.Contains($text)) {
            $unique.Add($text)
        }
    }

    if ($unique.Count -eq 0) {
        return 'adapter MCP config'
    }

    return ($unique -join ', ')
}

function Read-AiToolingMcpManifest {
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$ManifestPath
    )

    if (-not (Test-Path -LiteralPath $ManifestPath -PathType Leaf)) {
        throw "Missing MCP manifest: $ManifestPath"
    }

    $manifest = Get-Content -LiteralPath $ManifestPath -Raw | ConvertFrom-Json

    if ($null -eq $manifest) {
        throw "MCP manifest is empty or invalid JSON: $ManifestPath"
    }

    $schemaVersionProperty = $manifest.PSObject.Properties['schemaVersion']
    $schemaVersionValue = $null
    if ($null -ne $schemaVersionProperty) {
        # Direct assignment keeps a one-element JSON array as an array. An if-expression
        # would unwrap [1] to 1, and 1 -ne would then accept the malformed value.
        $schemaVersionValue = $schemaVersionProperty.Value
    }

    if ($null -eq $schemaVersionProperty -or 1 -ne $schemaVersionValue) {
        throw "Unsupported or missing mcp-servers schemaVersion. Expected schemaVersion: 1 in '$ManifestPath'."
    }

    if (-not (Test-AiToolingJsonProperty -Object $manifest -Name 'servers') -or $null -eq $manifest.servers) {
        throw "MCP manifest is missing 'servers'."
    }

    return $manifest
}

function Write-AiToolingMcpManifest {
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$ManifestPath,

        [Parameter(Mandatory)]
        $Manifest
    )

    $json = $Manifest | ConvertTo-Json -Depth 30
    $normalized = (ConvertTo-AiToolingLf -Text $json).TrimEnd("`n") + "`n"
    [System.IO.File]::WriteAllText($ManifestPath, $normalized, [System.Text.UTF8Encoding]::new($false))
}

if ($MyInvocation.InvocationName -eq '.') {
    return
}

$script:RepoRoot = Resolve-RepositoryRoot -ExplicitRoot $Root
$manifestPath = Get-RepoPath -RelativePath 'ai-tooling/mcp-servers.json'
$manifest = Read-AiToolingMcpManifest -ManifestPath $manifestPath
$errors = 0

if ($Update) {
    foreach ($server in @($manifest.servers)) {
        if ($null -eq $server) {
            throw 'MCP server entry is missing a name'
        }

        $tools = if (Test-AiToolingJsonProperty -Object $server -Name 'tools') { $server.tools } else { @() }
        $hash = Get-AiToolingMcpToolsHash -Tools $tools
        $server | Add-Member -NotePropertyName toolsHash -NotePropertyValue $hash -Force
        $serverName = if (Test-AiToolingJsonProperty -Object $server -Name 'name') { [string]$server.name } else { '' }
        Write-Host "UPDATE  $serverName toolsHash $hash"
    }

    Write-AiToolingMcpManifest -ManifestPath $manifestPath -Manifest $manifest
    Write-Host 'MCP tool hashes updated. Nothing has been committed.'
    exit 0
}

$declared = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
$warnings = 0

foreach ($server in @($manifest.servers)) {
    if ($null -eq $server -or -not (Test-AiToolingJsonProperty -Object $server -Name 'name') -or [string]::IsNullOrWhiteSpace([string]$server.name)) {
        Write-Host 'FAIL  MCP server entry is missing a name'
        $errors++
        continue
    }

    [void]$declared.Add([string]$server.name)

    foreach ($problem in @(Test-AiToolingMcpServerPinned -Server $server)) {
        Write-Host "FAIL  $problem"
        $errors++
    }

    $tools = if (Test-AiToolingJsonProperty -Object $server -Name 'tools') { @($server.tools) } else { @() }
    $expected = if (Test-AiToolingJsonProperty -Object $server -Name 'toolsHash') { [string]$server.toolsHash } else { '' }
    $actual = Get-AiToolingMcpToolsHash -Tools $tools

    if ([string]::IsNullOrWhiteSpace($expected)) {
        Write-Host "FAIL  server '$($server.name)' has no toolsHash. Run check-mcp-tools.ps1 -Update after recording tool definitions."
        $errors++
    }
    elseif ($expected -cne $actual) {
        Write-Host "FAIL  server '$($server.name)' toolsHash drift. expected $expected, actual $actual"
        $errors++
    }
    else {
        Write-Host "PASS  server '$($server.name)' toolsHash $actual"
    }

    foreach ($tool in $tools) {
        if ($null -eq $tool -or -not (Test-AiToolingJsonProperty -Object $tool -Name 'name') -or [string]::IsNullOrWhiteSpace([string]$tool.name)) {
            Write-Host "FAIL  server '$($server.name)' has a tool with no name"
            $errors++
        }
    }
}

foreach ($reference in @(Get-AiToolingAdapterMcpServerReferences)) {
    $adapterName = [string]$reference.Name
    $configPaths = Format-AiToolingAdapterMcpConfigPaths -Paths $reference.Paths

    if (-not $declared.Contains($adapterName)) {
        if ($AllowUndeclaredAdapterServers) {
            Write-Host "WARN  adapter MCP config $configPaths references undeclared server '$adapterName'"
            $warnings++
        }
        else {
            Write-Host "FAIL  adapter MCP config $configPaths references undeclared server '$adapterName'"
            $errors++
        }
    }
    else {
        Write-Host "PASS  adapter MCP server '$adapterName' is declared in the manifest"
    }
}

if (@($manifest.servers).Count -eq 0) {
    Write-Host 'PASS  mcp-servers.json declares no servers'
}

if ($errors -gt 0) {
    Write-Host "MCP tool verification FAILED with $errors error(s)."
    exit 1
}

if ($warnings -gt 0) {
    Write-Host "MCP tool verification PASSED with $warnings warning(s)."
    exit 0
}

Write-Host 'MCP tool verification PASSED.'
exit 0
