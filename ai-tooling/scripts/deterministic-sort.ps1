#Requires -Version 7.0

<#
.SYNOPSIS
    Deterministic invariant-culture sorting for ai-tooling scripts.

.DESCRIPTION
    Sort-Object -Culture binds a culture identifier string through
    CultureInfo.GetCultureInfo. The identifier 'Invariant' is accepted by
    some Linux ICU builds and rejected on Windows .NET, which breaks
    Windows installs. Passing an empty culture name is also unsafe:
    InvariantCulture.Name is empty, and Sort-Object -Culture rejects or
    mishandles empty strings on some hosts.

    This helper sorts with StringComparer.InvariantCultureIgnoreCase and
    Array.Sort plus a Comparison delegate. That matches the previous
    Sort-Object culture order (culture-aware, case-insensitive, stable)
    on Windows PowerShell 5.1, PowerShell 7.0+, macOS, and Linux,
    including punctuation and mixed-case keys used by
    asset-access-matrix.md and MCP tool hashes.

    Dot-source this file. Requires PowerShell 7+.
#>

Set-StrictMode -Version Latest

function Sort-AiToolingDeterministic {
    param(
        [Parameter()]
        [AllowNull()]
        [AllowEmptyCollection()]
        $InputObject,

        [Parameter()]
        [string[]]$Property,

        [Parameter()]
        [scriptblock]$Key
    )

    if ($null -ne $Property -and 0 -lt @($Property).Count -and $null -ne $Key) {
        throw 'Sort-AiToolingDeterministic accepts either -Property or -Key, not both.'
    }

    $items = @($InputObject)

    if (0 -eq $items.Count) {
        return @()
    }

    $rowList = [System.Collections.Generic.List[object]]::new()
    $index = 0

    foreach ($item in $items) {
        $keys = @()

        if ($null -ne $Key) {
            $raw = $item | ForEach-Object -Process $Key
            $keys = @([string]$raw)
        }
        elseif ($null -ne $Property -and 0 -lt @($Property).Count) {
            foreach ($name in $Property) {
                if ($null -eq $item) {
                    $keys += $null
                }
                elseif ($item -is [System.Collections.IDictionary]) {
                    if ($item.Contains($name)) {
                        $keys += $item[$name]
                    }
                    else {
                        $keys += $null
                    }
                }
                else {
                    $prop = $item.PSObject.Properties[$name]

                    if ($null -ne $prop) {
                        $keys += $prop.Value
                    }
                    else {
                        $keys += $null
                    }
                }
            }
        }
        elseif ($null -eq $item) {
            $keys = @($null)
        }
        else {
            $keys = @([string]$item)
        }

        [void]$rowList.Add([pscustomobject]@{
                Item  = $item
                Keys  = @($keys)
                Index = $index
            })
        $index++
    }

    $rows = $rowList.ToArray()
    $comparison = [System.Comparison[object]] {
        param($a, $b)

        $keysA = @($a.Keys)
        $keysB = @($b.Keys)
        $count = [System.Math]::Min($keysA.Count, $keysB.Count)

        for ($i = 0; $i -lt $count; $i++) {
            $left = $keysA[$i]
            $right = $keysB[$i]
            $leftText = if ($null -eq $left) { $null } else { [string]$left }
            $rightText = if ($null -eq $right) { $null } else { [string]$right }
            $diff = [System.StringComparer]::InvariantCultureIgnoreCase.Compare($leftText, $rightText)

            if (0 -ne $diff) {
                return $diff
            }
        }

        $lenDiff = $keysA.Count.CompareTo($keysB.Count)

        if (0 -ne $lenDiff) {
            return $lenDiff
        }

        return $a.Index.CompareTo($b.Index)
    }

    [System.Array]::Sort($rows, $comparison)

    return @(foreach ($row in $rows) { $row.Item })
}
