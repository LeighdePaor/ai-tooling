#Requires -Version 7.0

<#
.SYNOPSIS
    Capability-flag parsing, trifecta lint, and asset-access matrix helpers.

.DESCRIPTION
    Reads optional capabilities / hitl metadata from skill and agent
    frontmatter and from ai-tooling/mcp-servers.json. A unit that declares
    private-data, untrusted-input, and an outbound path (egress or write)
    without hitl: required fails the lint.

    The asset-access matrix is generated deterministically (invariant
    ignore-case sort, LF line endings) so validate-ai-tooling.ps1 can
    compare it byte-for-byte.

    Dot-source this file. Requires PowerShell 7+.
#>

Set-StrictMode -Version Latest

$deterministicSortHelper = Join-Path -Path $PSScriptRoot -ChildPath 'deterministic-sort.ps1'

if (-not (Test-Path -LiteralPath $deterministicSortHelper -PathType Leaf)) {
    throw "Required helper script is missing: $deterministicSortHelper"
}

. $deterministicSortHelper

function Test-AiToolingCapabilityJsonProperty {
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

function ConvertTo-AiToolingCapabilityLf {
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

function Get-AiToolingFrontMatterBlock {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Content
    )

    $normalized = ConvertTo-AiToolingCapabilityLf -Text $Content

    if ($normalized -notmatch '(?s)^---\n(.*?)\n---') {
        return ''
    }

    return $Matches[1]
}

function Get-AiToolingDeclaredCapabilities {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$FrontMatter
    )

    $capabilities = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    $hitl = 'none'

    if ($FrontMatter -match '(?m)^hitl:\s*(\S+)\s*$') {
        $hitl = $Matches[1].Trim().Trim('"').Trim("'").ToLowerInvariant()
    }

    if ($FrontMatter -match '(?m)^capabilities:\s*\[(.*?)\]\s*$') {
        foreach ($part in ($Matches[1] -split ',')) {
            $value = $part.Trim().Trim('"').Trim("'").ToLowerInvariant()

            if (-not [string]::IsNullOrWhiteSpace($value)) {
                [void]$capabilities.Add($value)
            }
        }
    }
    elseif ($FrontMatter -match '(?m)^capabilities:\s*$') {
        $inList = $false

        foreach ($line in ($FrontMatter -split '\n')) {
            if ($line -match '^capabilities:\s*$') {
                $inList = $true
                continue
            }

            if ($inList) {
                if ($line -match '^\s*-\s*(\S+)\s*$') {
                    [void]$capabilities.Add($Matches[1].Trim().Trim('"').Trim("'").ToLowerInvariant())
                }
                elseif ($line -match '^\S') {
                    break
                }
            }
        }
    }

    return [pscustomobject]@{
        Capabilities = @(Sort-AiToolingDeterministic -InputObject @($capabilities))
        Hitl         = $hitl
    }
}

function Test-AiToolingCapabilityTrifecta {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [string[]]$Capabilities,

        [Parameter(Mandatory)]
        [string]$Hitl
    )

    $set = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)

    foreach ($capability in $Capabilities) {
        [void]$set.Add($capability)
    }

    $hasPrivate = $set.Contains('private-data')
    $hasUntrusted = $set.Contains('untrusted-input')
    $hasOutbound = $set.Contains('egress') -or $set.Contains('write')

    if ($hasPrivate -and $hasUntrusted -and $hasOutbound -and $Hitl -ne 'required') {
        return $true
    }

    return $false
}

function Get-AiToolingCapabilityUnits {
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Root
    )

    $units = @()

    $skillRoot = Join-Path -Path $Root -ChildPath 'ai-tooling'
    $skillRoot = Join-Path -Path $skillRoot -ChildPath 'skills'

    if (Test-Path -LiteralPath $skillRoot -PathType Container) {
        foreach ($skill in @(Sort-AiToolingDeterministic -InputObject @(Get-ChildItem -LiteralPath $skillRoot -Directory) -Property Name)) {
            $skillFile = Join-Path -Path $skill.FullName -ChildPath 'SKILL.md'

            if (-not (Test-Path -LiteralPath $skillFile -PathType Leaf)) {
                continue
            }

            $content = [System.IO.File]::ReadAllText($skillFile)
            $declared = Get-AiToolingDeclaredCapabilities -FrontMatter (Get-AiToolingFrontMatterBlock -Content $content)
            $units += [pscustomobject]@{
                Name         = $skill.Name
                Kind         = 'skill'
                Path         = "ai-tooling/skills/$($skill.Name)/SKILL.md"
                Capabilities = @($declared.Capabilities)
                Hitl         = $declared.Hitl
            }
        }
    }

    $agentRoot = Join-Path -Path $Root -ChildPath 'ai-tooling'
    $agentRoot = Join-Path -Path $agentRoot -ChildPath 'agents'

    if (Test-Path -LiteralPath $agentRoot -PathType Container) {
        foreach ($agent in @(Sort-AiToolingDeterministic -InputObject @(Get-ChildItem -LiteralPath $agentRoot -File -Filter '*.md' | Where-Object { 'README.md' -ne $_.Name }) -Property Name)) {
            $content = [System.IO.File]::ReadAllText($agent.FullName)
            $declared = Get-AiToolingDeclaredCapabilities -FrontMatter (Get-AiToolingFrontMatterBlock -Content $content)
            $units += [pscustomobject]@{
                Name         = $agent.BaseName
                Kind         = 'agent'
                Path         = "ai-tooling/agents/$($agent.Name)"
                Capabilities = @($declared.Capabilities)
                Hitl         = $declared.Hitl
            }
        }
    }

    $mcpPath = Join-Path -Path $Root -ChildPath 'ai-tooling'
    $mcpPath = Join-Path -Path $mcpPath -ChildPath 'mcp-servers.json'

    if (Test-Path -LiteralPath $mcpPath -PathType Leaf) {
        $manifest = Get-Content -LiteralPath $mcpPath -Raw | ConvertFrom-Json
        $servers = @()

        if ($null -ne $manifest -and (Test-AiToolingCapabilityJsonProperty -Object $manifest -Name 'servers') -and $null -ne $manifest.servers) {
            $servers = @($manifest.servers)
        }

        foreach ($server in $servers) {
            if ($null -eq $server) {
                continue
            }

            $caps = @()

            if (Test-AiToolingCapabilityJsonProperty -Object $server -Name 'capabilities') {
                $caps = @(Sort-AiToolingDeterministic -InputObject @($server.capabilities | ForEach-Object { ([string]$_).ToLowerInvariant() }))
            }

            $hitl = 'none'

            if ((Test-AiToolingCapabilityJsonProperty -Object $server -Name 'hitl') -and -not [string]::IsNullOrWhiteSpace([string]$server.hitl)) {
                $hitl = ([string]$server.hitl).ToLowerInvariant()
            }

            $units += [pscustomobject]@{
                Name         = if (Test-AiToolingCapabilityJsonProperty -Object $server -Name 'name') { [string]$server.name } else { '' }
                Kind         = 'mcp'
                Path         = 'ai-tooling/mcp-servers.json'
                Capabilities = $caps
                Hitl         = $hitl
            }
        }
    }

    return @(Sort-AiToolingDeterministic -InputObject @($units) -Property Kind, Name)
}

function New-AiToolingAssetAccessMatrix {
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Root
    )

    $units = @(Get-AiToolingCapabilityUnits -Root $Root)
    $rows = foreach ($unit in $units) {
        $caps = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)

        foreach ($capability in @($unit.Capabilities)) {
            [void]$caps.Add($capability)
        }

        $private = if ($caps.Contains('private-data')) { 'yes' } else { 'no' }
        $untrusted = if ($caps.Contains('untrusted-input')) { 'yes' } else { 'no' }
        $egress = if ($caps.Contains('egress')) { 'yes' } else { 'no' }
        $write = if ($caps.Contains('write')) { 'yes' } else { 'no' }
        $trifecta = if (Test-AiToolingCapabilityTrifecta -Capabilities @($unit.Capabilities) -Hitl $unit.Hitl) { 'yes' } else { 'no' }

        "| $($unit.Kind) | $($unit.Name) | $private | $untrusted | $egress | $write | $($unit.Hitl) | $trifecta |"
    }

    $body = if (@($rows).Count -eq 0) {
        '| — | — | — | — | — | — | — | — |'
    }
    else {
        $rows -join "`n"
    }

    $content = @"
---
name: asset-access-matrix
description: "Generated inventory of declared capability flags for skills, agents, and MCP servers, including whether a unit combines private data, untrusted input, and an outbound path without required human approval."
---

# Asset access control matrix

This file is generated from skill and agent frontmatter plus
[``mcp-servers.json``](../../mcp-servers.json). Do not edit it by hand.
``validate-ai-tooling.ps1`` regenerates the table and fails if the committed
copy has drifted.

Capability flags are optional. A blank ``no`` means the unit did not declare
that flag. ``trifecta`` is ``yes`` only when one unit declares private data,
untrusted input, and an outbound path (``egress`` or ``write``) without
``hitl: required``.

| Kind | Unit | private-data | untrusted-input | egress | write | hitl | trifecta |
| --- | --- | --- | --- | --- | --- | --- | --- |
$body
"@

    return ((ConvertTo-AiToolingCapabilityLf -Text $content).TrimEnd("`n") + "`n")
}

function Get-AiToolingCapabilityLintFindings {
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Root
    )

    $findings = @()
    $allowed = @('private-data', 'untrusted-input', 'egress', 'write')

    foreach ($unit in @(Get-AiToolingCapabilityUnits -Root $Root)) {
        foreach ($capability in @($unit.Capabilities)) {
            if ($allowed -notcontains $capability) {
                $findings += "$($unit.Path): unknown capability '$capability'"
            }
        }

        if (@('required', 'optional', 'none') -notcontains $unit.Hitl) {
            $findings += "$($unit.Path): hitl must be required, optional, or none"
        }

        if (Test-AiToolingCapabilityTrifecta -Capabilities @($unit.Capabilities) -Hitl $unit.Hitl) {
            $findings += "$($unit.Path): declares private-data, untrusted-input, and an outbound path without hitl: required"
        }
    }

    return @($findings)
}
