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

if ($failures -gt 0) {
    Write-Host "Capability control tests FAILED with $failures failure(s)."
    exit 1
}

Write-Host 'Capability control tests PASSED.'
exit 0
