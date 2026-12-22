# Gemini Code Assist style guide

This guide is for Gemini Code Assist reviews of `LeighdePaor/ai-tooling`. Apply the shared review rubric in `ai-tooling/docs/review/review-rubric.md`. The rules below settle review cadence and PowerShell 7+ conventions that have produced false positives.

## Review cadence

- Submit one comprehensive review of the current pull request head when `/gemini review` is requested.
- Do not drip-feed findings across later comments on the same head.
- Do not repeat a finding that is already satisfied on the current head.

## PowerShell 7+ (`#Requires -Version 7.0`)

Repository scripts target PowerShell 7 or later and declare `#Requires -Version 7.0`.

### UTF-8 file reads

In .NET, `[System.IO.File]::ReadAllText($Path)` and `[System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)` are equivalent. Both default to UTF-8, and both detect and strip a leading UTF-8 BOM.

- Do not flag 1-argument `ReadAllText($Path)` for missing `[System.Text.Encoding]::UTF8`.
- Flag `[System.Text.Encoding]::UTF8.GetString($bytes)` or manual byte slicing when a UTF-8 BOM can remain in the decoded text.

### ConvertFrom-Json under Set-StrictMode

Under `Set-StrictMode -Version Latest`, both of these are acceptable StrictMode-safe patterns for `ConvertFrom-Json` (`PSCustomObject`) objects:

- `Test-AiTooling*JsonProperty` helpers
- `$obj.PSObject.Properties['name']?.Value`

- Do not ask to delete an existing StrictMode-safe helper just to replace it with `?.`.
- Do not ask for `[System.Collections.IDictionary]` branches on internal helpers that only process `ConvertFrom-Json` output without `-AsHashtable`.

### Findings that should still be reported

- Flag genuinely unguarded `.Value` dereferences on `PSObject.Properties['...']` under `Set-StrictMode -Version Latest`, including in test assertions.
- Flag PowerShell scalar-vs-array comparison bugs, for example `$val -ne 1` instead of `1 -ne $val`. `@(1) -ne 1` returns `@()`, which is falsy.
