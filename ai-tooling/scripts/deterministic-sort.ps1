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
    LINQ OrderBy/ThenBy. That matches the previous Sort-Object culture
    order (culture-aware, case-insensitive, stable) on Windows PowerShell
    5.1, PowerShell 7 on Windows, macOS, and Linux, including punctuation
    and mixed-case keys used by asset-access-matrix.md and MCP tool hashes.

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

    $comparer = [System.StringComparer]::InvariantCultureIgnoreCase
    $rows = [System.Collections.Generic.List[object]]::new()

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
                else {
                    $keys += [string]$item.$name
                }
            }
        }
        elseif ($null -eq $item) {
            $keys = @($null)
        }
        else {
            $keys = @([string]$item)
        }

        [void]$rows.Add([pscustomobject]@{
                Item = $item
                Keys = $keys
            })
    }

    $query = [System.Linq.Enumerable]::OrderBy[object, string](
        $rows,
        [Func[object, string]] {
            param($row)

            if ($null -eq $row.Keys -or 0 -eq @($row.Keys).Count) {
                return $null
            }

            return $row.Keys[0]
        },
        $comparer
    )

    $keyCount = @($rows[0].Keys).Count

    for ($i = 1; $i -lt $keyCount; $i++) {
        $index = $i
        $query = [System.Linq.Enumerable]::ThenBy[object, string](
            $query,
            [Func[object, string]] {
                param($row)
                return $row.Keys[$index]
            }.GetNewClosure(),
            $comparer
        )
    }

    return @($query | ForEach-Object { $_.Item })
}
