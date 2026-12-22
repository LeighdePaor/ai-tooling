#Requires -Version 7.0

Set-StrictMode -Version Latest

BeforeAll {
    $helper = Join-Path -Path $PSScriptRoot -ChildPath 'deterministic-sort.ps1'
    . $helper
}

Describe 'Sort-AiToolingDeterministic' {
    It 'returns an empty array for empty input' {
        $sorted = @(Sort-AiToolingDeterministic -InputObject @())
        $sorted.Count | Should -Be 0
    }

    It 'sorts strings with invariant ignore-case order' {
        $sorted = @(Sort-AiToolingDeterministic -InputObject @('Zebra', 'apple', 'Apple', '_under', '-dash'))
        ($sorted -join ',') | Should -Be '_under,-dash,apple,Apple,Zebra'
    }

    It 'preserves original order when sort keys are equal' {
        $inputObjects = @(
            [pscustomobject]@{ Name = 'dup'; Id = 1 }
            [pscustomobject]@{ Name = 'DUP'; Id = 2 }
            [pscustomobject]@{ Name = 'dup'; Id = 3 }
        )

        $sorted = @(Sort-AiToolingDeterministic -InputObject $inputObjects -Property Name)
        (@($sorted | ForEach-Object { $_.Id }) -join ',') | Should -Be '1,2,3'
    }

    It 'does not throw under StrictMode when a PSCustomObject is missing a sort property' {
        Set-StrictMode -Version Latest

        $inputObjects = @(
            [pscustomobject]@{ Name = 'beta'; Kind = 'skill' }
            [pscustomobject]@{ Name = 'alpha' }
            [pscustomobject]@{ Kind = 'agent'; Name = 'gamma' }
        )

        $sorted = @(Sort-AiToolingDeterministic -InputObject $inputObjects -Property Kind, Name)
        $sorted.Count | Should -Be 3
        [string]$sorted[0].Name | Should -Be 'alpha'
        [string]$sorted[1].Name | Should -Be 'gamma'
        [string]$sorted[2].Name | Should -Be 'beta'
    }

    It 'does not throw under StrictMode when a hashtable is missing a sort property' {
        Set-StrictMode -Version Latest

        $inputObjects = @(
            @{ Name = 'beta'; Kind = 'skill' }
            @{ Name = 'alpha' }
            @{ Kind = 'agent'; Name = 'gamma' }
        )

        $sorted = @(Sort-AiToolingDeterministic -InputObject $inputObjects -Property Kind, Name)
        $sorted.Count | Should -Be 3
        [string]$sorted[0].Name | Should -Be 'alpha'
        [string]$sorted[1].Name | Should -Be 'gamma'
        [string]$sorted[2].Name | Should -Be 'beta'
    }

    It 'does not throw under StrictMode when a dictionary is missing a sort property' {
        Set-StrictMode -Version Latest

        $first = [ordered]@{ Name = 'beta'; Kind = 'skill' }
        $second = [ordered]@{ Name = 'alpha' }
        $third = [ordered]@{ Kind = 'agent'; Name = 'gamma' }
        $inputObjects = @($first, $second, $third)

        $sorted = @(Sort-AiToolingDeterministic -InputObject $inputObjects -Property Kind, Name)
        $sorted.Count | Should -Be 3
        [string]$sorted[0]['Name'] | Should -Be 'alpha'
        [string]$sorted[1]['Name'] | Should -Be 'gamma'
        [string]$sorted[2]['Name'] | Should -Be 'beta'
    }

    It 'does not use PowerShell 7.3 generic method syntax' {
        $helperPath = Join-Path -Path $PSScriptRoot -ChildPath 'deterministic-sort.ps1'
        $text = [System.IO.File]::ReadAllText($helperPath)
        $text.Contains('OrderBy[') | Should -BeFalse
        $text.Contains('ThenBy[') | Should -BeFalse
    }
}
