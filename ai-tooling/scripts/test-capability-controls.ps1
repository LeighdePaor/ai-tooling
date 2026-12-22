#Requires -Version 7.0

<#
.SYNOPSIS
    Fixture tests for capability-flag parsing and trifecta lint.

.DESCRIPTION
    Proves that a unit declaring private data, untrusted input, and an
    outbound path without hitl: required is reported, and that the same
    combination with hitl: required is allowed. Requires PowerShell 7+.
#>

[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$helper = Join-Path -Path $PSScriptRoot -ChildPath 'capability-controls.ps1'
. $helper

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

$open = Get-AiToolingDeclaredCapabilities -FrontMatter @"
name: sample
capabilities: [private-data, untrusted-input, egress]
hitl: none
"@
Assert-True -Condition (Test-AiToolingCapabilityTrifecta -Capabilities @($open.Capabilities) -Hitl $open.Hitl) -Message 'trifecta without required HITL is detected'

$gated = Get-AiToolingDeclaredCapabilities -FrontMatter @"
name: sample
capabilities: [private-data, untrusted-input, write]
hitl: required
"@
Assert-True -Condition (-not (Test-AiToolingCapabilityTrifecta -Capabilities @($gated.Capabilities) -Hitl $gated.Hitl)) -Message 'trifecta with hitl: required is allowed'

$partial = Get-AiToolingDeclaredCapabilities -FrontMatter @"
name: sample
capabilities: [private-data, untrusted-input]
"@
Assert-True -Condition (-not (Test-AiToolingCapabilityTrifecta -Capabilities @($partial.Capabilities) -Hitl $partial.Hitl)) -Message 'two declared flags are not a trifecta'

function Test-NoStrictModeCrash {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Output
    )

    return ($Output -notmatch 'cannot be found on this object' -and $Output -notmatch 'PropertyNotFoundException')
}

function Invoke-CapabilityUnits {
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$ManifestJson
    )

    $root = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('ai-tooling-capability-test-' + [guid]::NewGuid())
    $aiTooling = Join-Path -Path $root -ChildPath 'ai-tooling'
    $utf8 = [System.Text.UTF8Encoding]::new($false)

    try {
        $null = New-Item -ItemType Directory -Path $aiTooling -Force
        [System.IO.File]::WriteAllText((Join-Path -Path $aiTooling -ChildPath 'mcp-servers.json'), $ManifestJson, $utf8)
        $units = @(Get-AiToolingCapabilityUnits -Root $root)
        return [pscustomobject]@{
            Threw  = $false
            Output = ''
            Units  = $units
        }
    }
    catch {
        return [pscustomobject]@{
            Threw  = $true
            Output = [string]$_
            Units  = @()
        }
    }
    finally {
        if (Test-Path -LiteralPath $root) {
            Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

$nullManifest = Invoke-CapabilityUnits -ManifestJson "null`n"
Assert-True -Condition (-not $nullManifest.Threw -and (Test-NoStrictModeCrash -Output $nullManifest.Output) -and @($nullManifest.Units | Where-Object { $_.Kind -eq 'mcp' }).Count -eq 0) -Message 'null mcp-servers.json does not throw and yields no MCP units'

$missingServers = Invoke-CapabilityUnits -ManifestJson "{ `"schemaVersion`": 1 }`n"
Assert-True -Condition (-not $missingServers.Threw -and (Test-NoStrictModeCrash -Output $missingServers.Output) -and @($missingServers.Units | Where-Object { $_.Kind -eq 'mcp' }).Count -eq 0) -Message 'mcp-servers.json without servers does not throw and yields no MCP units'

$emptyObject = Invoke-CapabilityUnits -ManifestJson "{}`n"
Assert-True -Condition (-not $emptyObject.Threw -and (Test-NoStrictModeCrash -Output $emptyObject.Output) -and @($emptyObject.Units | Where-Object { $_.Kind -eq 'mcp' }).Count -eq 0) -Message 'empty-object mcp-servers.json does not throw and yields no MCP units'

$unnamed = Invoke-CapabilityUnits -ManifestJson @'
{
  "schemaVersion": 1,
  "servers": [
    {
      "capabilities": ["private-data"],
      "hitl": "none"
    }
  ]
}
'@
$unnamedMcp = @($unnamed.Units | Where-Object { $_.Kind -eq 'mcp' })
Assert-True -Condition (-not $unnamed.Threw -and (Test-NoStrictModeCrash -Output $unnamed.Output) -and $unnamedMcp.Count -eq 1 -and [string]$unnamedMcp[0].Name -eq '') -Message 'MCP server without a name is recorded with an empty unit name'

$named = Invoke-CapabilityUnits -ManifestJson @'
{
  "schemaVersion": 1,
  "servers": [
    {
      "name": "docs",
      "capabilities": ["untrusted-input"],
      "hitl": "required"
    }
  ]
}
'@
$namedMcp = @($named.Units | Where-Object { $_.Kind -eq 'mcp' })
Assert-True -Condition (-not $named.Threw -and $namedMcp.Count -eq 1 -and [string]$namedMcp[0].Name -eq 'docs' -and [string]$namedMcp[0].Hitl -eq 'required') -Message 'named MCP server is still loaded into capability units'

$sortedCaps = Get-AiToolingDeclaredCapabilities -FrontMatter @"
name: sample
capabilities: [write, private-data, egress, untrusted-input]
"@
Assert-True -Condition ('egress,private-data,untrusted-input,write' -eq (@($sortedCaps.Capabilities) -join ',')) -Message 'declared capabilities stay in invariant ignore-case order'

$orderRoot = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('ai-tooling-capability-order-' + [guid]::NewGuid())
try {
    $skillsRoot = Join-Path -Path $orderRoot -ChildPath 'ai-tooling'
    $skillsRoot = Join-Path -Path $skillsRoot -ChildPath 'skills'
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $null = New-Item -ItemType Directory -Path (Join-Path -Path $skillsRoot -ChildPath 'Beta') -Force
    $null = New-Item -ItemType Directory -Path (Join-Path -Path $skillsRoot -ChildPath 'alpha') -Force
    [System.IO.File]::WriteAllText((Join-Path -Path (Join-Path -Path $skillsRoot -ChildPath 'Beta') -ChildPath 'SKILL.md'), "---`nname: Beta`n---`n", $utf8)
    [System.IO.File]::WriteAllText((Join-Path -Path (Join-Path -Path $skillsRoot -ChildPath 'alpha') -ChildPath 'SKILL.md'), "---`nname: alpha`n---`n", $utf8)
    $orderedUnits = @(Get-AiToolingCapabilityUnits -Root $orderRoot)
    $orderedNames = @($orderedUnits | ForEach-Object { $_.Name })
    Assert-True -Condition ('alpha,Beta' -eq ($orderedNames -join ',')) -Message 'capability units sort skill directories with invariant ignore-case order'
    $matrix = New-AiToolingAssetAccessMatrix -Root $orderRoot
    Assert-True -Condition ($matrix -like '*| skill | alpha |*' -and $matrix.IndexOf('| skill | alpha |') -lt $matrix.IndexOf('| skill | Beta |')) -Message 'asset-access matrix keeps invariant ignore-case skill order'
}
finally {
    if (Test-Path -LiteralPath $orderRoot) {
        Remove-Item -LiteralPath $orderRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$generatedMatrix = New-AiToolingAssetAccessMatrix -Root $repoRoot
$committedMatrix = ConvertTo-AiToolingCapabilityLf -Text ([System.IO.File]::ReadAllText((Join-Path -Path $repoRoot -ChildPath 'ai-tooling/docs/reference/asset-access-matrix.md')))
Assert-True -Condition ($generatedMatrix -ceq $committedMatrix) -Message 'generated asset-access matrix stays identical to the committed golden file'

if ($failures -gt 0) {
    Write-Host "Capability control tests FAILED with $failures failure(s)."
    exit 1
}

Write-Host 'Capability control tests PASSED.'
exit 0
