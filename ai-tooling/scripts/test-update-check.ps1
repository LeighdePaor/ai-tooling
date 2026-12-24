#Requires -Version 7.0

<#
.SYNOPSIS
    Offline tests for check-ai-tooling-update.ps1.

.DESCRIPTION
    Starts a local HTTP mock of the GitHub API and runs the update check
    against temporary repositories. No network access is required.

    Exit codes:
      0 - all tests passed
      1 - one or more tests failed
#>

[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:Failures = 0
$script:Passes = 0

function Assert-True {
    param(
        [Parameter(Mandatory)]
        [bool]$Condition,

        [Parameter(Mandatory)]
        [string]$Message
    )

    if ($Condition) {
        Write-Host "PASS  $Message"
        $script:Passes++
    }
    else {
        Write-Host "FAIL  $Message"
        $script:Failures++
    }
}

function Get-FreeTcpPort {
    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $port = ([System.Net.IPEndPoint]$listener.LocalEndpoint).Port
    $listener.Stop()
    return $port
}

function New-TempDirectory {
    $path = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ("ai-tooling-update-check-test-" + [guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $path -Force
    return $path
}

function Write-Utf8NoBom {
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$Content
    )

    $parent = Split-Path -Parent $Path

    if (-not (Test-Path -LiteralPath $parent)) {
        $null = New-Item -ItemType Directory -Path $parent -Force
    }

    [System.IO.File]::WriteAllText($Path, $Content, [System.Text.UTF8Encoding]::new($false))
}

function New-FakeRepository {
    param(
        [Parameter(Mandatory)]
        [string]$Root,

        [Parameter()]
        [string]$VersionJson,

        [Parameter()]
        [switch]$Utf8Bom
    )

    $null = New-Item -ItemType Directory -Path (Join-Path $Root '.git') -Force
    $null = New-Item -ItemType Directory -Path (Join-Path $Root 'ai-tooling') -Force

    if (-not [string]::IsNullOrWhiteSpace($VersionJson)) {
        $versionPath = Join-Path $Root 'ai-tooling/version.json'
        $encoding = if ($Utf8Bom) {
            [System.Text.UTF8Encoding]::new($true)
        }
        else {
            [System.Text.UTF8Encoding]::new($false)
        }
        [System.IO.File]::WriteAllText($versionPath, $VersionJson, $encoding)
    }
}

function New-MockState {
    $requestedPaths = [System.Collections.ArrayList]::Synchronized(
        [System.Collections.ArrayList]::new()
    )
    $requestedAuthorizations = [System.Collections.ArrayList]::Synchronized(
        [System.Collections.ArrayList]::new()
    )

    return [hashtable]::Synchronized(@{
            ready                      = $false
            stop                       = $false
            delay_ms                   = 0
            request_count              = 0
            routes                     = @{}
            requested_paths            = $requestedPaths
            requested_authorizations   = $requestedAuthorizations
        })
}

function Start-MockGitHubApi {
    param(
        [Parameter(Mandatory)]
        [int]$Port
    )

    $state = New-MockState
    $runspace = [runspacefactory]::CreateRunspace()
    $runspace.Open()
    $powershell = [powershell]::Create()
    $powershell.Runspace = $runspace

    [void]$powershell.AddScript({
            param($Port, $State)

            $listener = [System.Net.HttpListener]::new()
            try {
                $listener.Prefixes.Add("http://127.0.0.1:$Port/")
                $listener.Start()

                $State.ready = $true

                while ($listener.IsListening) {
                    $pending = $listener.BeginGetContext($null, $null)

                    while (-not $pending.IsCompleted) {
                        if ($State.stop) {
                            $listener.Stop()
                            return
                        }
                        Start-Sleep -Milliseconds 20
                    }

                    $context = $listener.EndGetContext($pending)
                    $request = $context.Request
                    $response = $context.Response
                    $path = $request.Url.AbsolutePath

                    $State.request_count = [int]$State.request_count + 1
                    [void]$State.requested_paths.Add($path)
                    $authorization = [string]$request.Headers['Authorization']
                    [void]$State.requested_authorizations.Add($authorization)

                    $delayMs = [int]$State.delay_ms
                    if ($delayMs -gt 0) {
                        Start-Sleep -Milliseconds $delayMs
                    }

                    $status = 404
                    $body = '{"message":"Not Found"}'
                    $routes = $State.routes

                    if ($null -ne $routes -and $routes.ContainsKey($path)) {
                        $route = $routes[$path]
                        $status = [int]$route.status
                        $body = [string]$route.body
                    }

                    $bytes = [System.Text.Encoding]::UTF8.GetBytes($body)
                    $response.StatusCode = $status
                    $response.ContentType = 'application/json; charset=utf-8'
                    $response.ContentLength64 = $bytes.Length
                    $response.OutputStream.Write($bytes, 0, $bytes.Length)
                    $response.OutputStream.Close()
                }
            }
            finally {
                $listener.Close()
            }
        }).AddArgument($Port).AddArgument($state)

    $handle = $powershell.BeginInvoke()

    $deadline = [datetime]::UtcNow.AddSeconds(5)
    while ([datetime]::UtcNow -lt $deadline) {
        if ($state.ready) {
            break
        }
        Start-Sleep -Milliseconds 20
    }

    return [pscustomobject]@{
        PowerShell = $powershell
        Runspace   = $runspace
        Handle     = $handle
        State      = $state
        Port       = $Port
    }
}

function Stop-MockGitHubApi {
    param(
        [Parameter(Mandatory)]
        [object]$Mock
    )

    try {
        $Mock.State.stop = $true
    }
    catch {
        # Best-effort shutdown.
    }

    try {
        $null = Invoke-WebRequest -Uri "http://127.0.0.1:$($Mock.Port)/shutdown" -TimeoutSec 1 -SkipHttpErrorCheck
    }
    catch {
        # The listener may already be gone.
    }

    try {
        $Mock.PowerShell.Stop()
    }
    catch {
        # Ignore stop failures.
    }

    $Mock.Runspace.Close()
    $Mock.PowerShell.Dispose()
}

function Set-MockRoutes {
    param(
        [Parameter(Mandatory)]
        [object]$Mock,

        [Parameter(Mandatory)]
        [hashtable]$Routes,

        [Parameter()]
        [int]$DelayMs = 0
    )

    $routeTable = @{}
    foreach ($key in $Routes.Keys) {
        $routeTable[$key] = $Routes[$key]
    }

    $Mock.State.requested_paths.Clear()
    $Mock.State.requested_authorizations.Clear()
    $Mock.State.routes = $routeTable
    $Mock.State.delay_ms = $DelayMs
    $Mock.State.request_count = 0
    $Mock.State.stop = $false
    $Mock.State.ready = $true
}

function Get-MockRequestCount {
    param(
        [Parameter(Mandatory)]
        [object]$Mock
    )

    return [int]$Mock.State.request_count
}

function Get-MockRequestedPaths {
    param(
        [Parameter(Mandatory)]
        [object]$Mock
    )

    return @($Mock.State.requested_paths)
}

function Get-MockRequestedAuthorizations {
    param(
        [Parameter(Mandatory)]
        [object]$Mock
    )

    return @($Mock.State.requested_authorizations)
}

function Test-HeaderHasAuthorization {
    param(
        [Parameter()]
        [AllowNull()]
        [object]$Headers
    )

    if ($null -eq $Headers) {
        return $false
    }

    if ($Headers -is [System.Collections.IDictionary]) {
        return $Headers.Contains('Authorization')
    }

    return $false
}

function Invoke-UpdateCheck {
    param(
        [Parameter(Mandatory)]
        [string]$Root,

        [Parameter(Mandatory)]
        [string]$ApiBaseUrl,

        [Parameter(Mandatory)]
        [string]$CacheDirectory,

        [Parameter()]
        [string[]]$ExtraArgs = @(),

        [Parameter()]
        [hashtable]$Environment = @{}
    )

    $scriptPath = Join-Path -Path $PSScriptRoot -ChildPath 'check-ai-tooling-update.ps1'
    $arguments = @(
        '-NoLogo',
        '-NoProfile',
        '-File', $scriptPath,
        '-Root', $Root,
        '-ApiBaseUrl', $ApiBaseUrl,
        '-CacheDirectory', $CacheDirectory
    ) + $ExtraArgs

    $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
    $startInfo.FileName = 'pwsh'
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.UseShellExecute = $false

    foreach ($argument in $arguments) {
        [void]$startInfo.ArgumentList.Add($argument)
    }

    foreach ($key in $Environment.Keys) {
        $startInfo.Environment[$key] = [string]$Environment[$key]
    }

    $process = [System.Diagnostics.Process]::Start($startInfo)
    try {
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        $process.WaitForExit()
        $stdout = $stdoutTask.GetAwaiter().GetResult()
        $stderr = $stderrTask.GetAwaiter().GetResult()
        $exitCode = $process.ExitCode
    }
    finally {
        $process.Dispose()
    }

    return [pscustomobject]@{
        ExitCode = $exitCode
        StdOut   = $stdout
        StdErr   = $stderr
        Combined = ($stdout + $stderr)
    }
}

$checkScript = Join-Path -Path $PSScriptRoot -ChildPath 'check-ai-tooling-update.ps1'
Assert-True -Condition (Test-Path -LiteralPath $checkScript -PathType Leaf) -Message 'check-ai-tooling-update.ps1 exists'

. $checkScript

$hashtable = @{ tag_name = 'v1.2.0'; html_url = 'https://example.test/release' }
$psobject = [pscustomobject]@{ tag_name = 'v1.2.0'; html_url = 'https://example.test/release' }
Assert-True -Condition ((Get-JsonValue -Object $hashtable -Name 'tag_name') -eq 'v1.2.0') -Message 'Get-JsonValue reads IDictionary'
Assert-True -Condition ((Get-JsonValue -Object $psobject -Name 'tag_name') -eq 'v1.2.0') -Message 'Get-JsonValue reads PSCustomObject'
Assert-True -Condition ($null -eq (Get-JsonValue -Object $psobject -Name 'missing')) -Message 'Get-JsonValue returns null for a missing PSCustomObject property'

$savedGhToken = $env:GH_TOKEN
$savedGithubToken = $env:GITHUB_TOKEN
$savedTrustedHost = $env:AI_TOOLING_UPDATE_CHECK_TRUSTED_API_HOST
$savedGhHost = $env:GH_HOST

try {
    $env:GH_TOKEN = 'unit-test-token' # pragma: allowlist secret
    $env:GITHUB_TOKEN = ''
    Remove-Item Env:AI_TOOLING_UPDATE_CHECK_TRUSTED_API_HOST -ErrorAction SilentlyContinue
    Remove-Item Env:GH_HOST -ErrorAction SilentlyContinue

    $largePrerelease = Compare-VersionRef -Installed 'v1.5.4-202612200001' -Latest 'v1.5.4-202612210001'
    Assert-True -Condition ($largePrerelease -eq -1) -Message 'bigint numeric prerelease 202612200001 is older than 202612210001'
    $smallPrerelease = Compare-VersionRef -Installed 'v1.5.4-2' -Latest 'v1.5.4-10'
    Assert-True -Condition ($smallPrerelease -eq -1) -Message 'numeric prerelease identifiers compare numerically, not as strings'
    $mixedCase = Compare-VersionRef -Installed 'v1.5.4-Beta' -Latest 'v1.5.4-alpha'
    Assert-True -Condition ($mixedCase -eq -1) -Message 'prerelease text identifiers compare by ASCII order (uppercase before lowercase)'
    $releaseBeatsPrerelease = Compare-VersionRef -Installed 'v1.5.4-rc.1' -Latest 'v1.5.4'
    Assert-True -Condition ($releaseBeatsPrerelease -eq -1) -Message 'a release is newer than a prerelease of the same version'

    Assert-True -Condition (Test-HttpsUri -Uri 'https://api.github.com/repos/example/repo') -Message 'Test-HttpsUri accepts a valid HTTPS URI'
    Assert-True -Condition (-not (Test-HttpsUri -Uri 'http://api.github.com/repos/example/repo')) -Message 'Test-HttpsUri rejects HTTP URIs'
    Assert-True -Condition (-not (Test-HttpsUri -Uri 'https://user:pass@api.github.com/repos/example/repo')) -Message 'Test-HttpsUri rejects userinfo URIs'
    Assert-True -Condition (-not (Test-HttpsUri -Uri 'not a uri')) -Message 'Test-HttpsUri rejects malformed URIs'

    $httpsHeaders = Get-GitHubHeaders -Uri 'https://api.github.com/repos/example/repo'
    Assert-True -Condition ($httpsHeaders['Authorization'] -eq 'Bearer unit-test-token') -Message 'token is sent to trusted HTTPS api.github.com'
    $httpsDefaultPort = Get-GitHubHeaders -Uri 'https://api.github.com:443/repos/example/repo'
    Assert-True -Condition ($httpsDefaultPort['Authorization'] -eq 'Bearer unit-test-token') -Message 'token is sent to api.github.com on default HTTPS port 443'
    $httpHeaders = Get-GitHubHeaders -Uri 'http://127.0.0.1/repos/example/repo'
    Assert-True -Condition (-not (Test-HeaderHasAuthorization -Headers $httpHeaders)) -Message 'token is not sent over plain HTTP'
    $httpApiHeaders = Get-GitHubHeaders -Uri 'http://api.github.com/repos/example/repo'
    Assert-True -Condition (-not (Test-HeaderHasAuthorization -Headers $httpApiHeaders)) -Message 'token is not sent to api.github.com over HTTP'
    $webHostHeaders = Get-GitHubHeaders -Uri 'https://github.com/repos/example/repo'
    Assert-True -Condition (-not (Test-HeaderHasAuthorization -Headers $webHostHeaders)) -Message 'token is not sent to the github.com web host'
    $webHostPortHeaders = Get-GitHubHeaders -Uri 'https://github.com:443/repos/example/repo'
    Assert-True -Condition (-not (Test-HeaderHasAuthorization -Headers $webHostPortHeaders)) -Message 'token is not sent to github.com:443'
    $trailingDotWeb = Get-GitHubHeaders -Uri 'https://github.com./repos/example/repo'
    Assert-True -Condition (-not (Test-HeaderHasAuthorization -Headers $trailingDotWeb)) -Message 'token is not sent to trailing-dot github.com.'
    $userinfoHeaders = Get-GitHubHeaders -Uri 'https://user@api.github.com/repos/example/repo'
    Assert-True -Condition (-not (Test-HeaderHasAuthorization -Headers $userinfoHeaders)) -Message 'token is not sent to a userinfo host'
    $untrustedHttps = Get-GitHubHeaders -Uri 'https://evil.example/repos/example/repo'
    Assert-True -Condition (-not (Test-HeaderHasAuthorization -Headers $untrustedHttps)) -Message 'token is not sent to an untrusted HTTPS host'
    $nonDefaultPort = Get-GitHubHeaders -Uri 'https://api.github.com:8443/repos/example/repo'
    Assert-True -Condition (-not (Test-HeaderHasAuthorization -Headers $nonDefaultPort)) -Message 'token is not sent to api.github.com on a non-default HTTPS port'

    $env:AI_TOOLING_UPDATE_CHECK_TRUSTED_API_HOST = 'github.example.com'
    $gheHeaders = Get-GitHubHeaders -Uri 'https://github.example.com/api/v3/repos/example/repo'
    Assert-True -Condition ($gheHeaders['Authorization'] -eq 'Bearer unit-test-token') -Message 'token is sent to a trusted Enterprise /api/v3 host'
    $gheApiHeaders = Get-GitHubHeaders -Uri 'https://api.github.example.com/repos/example/repo'
    Assert-True -Condition ($gheApiHeaders['Authorization'] -eq 'Bearer unit-test-token') -Message 'token is sent to a trusted Enterprise API host'
    $env:AI_TOOLING_UPDATE_CHECK_TRUSTED_API_HOST = 'github.com:443'
    $trustedWebPort = Get-GitHubHeaders -Uri 'https://github.com/repos/example/repo'
    Assert-True -Condition (-not (Test-HeaderHasAuthorization -Headers $trustedWebPort)) -Message 'github.com:443 as a trusted host still does not authorize the web host'
    $publicAfterWebPort = Get-GitHubHeaders -Uri 'https://api.github.com/repos/example/repo'
    Assert-True -Condition ($publicAfterWebPort['Authorization'] -eq 'Bearer unit-test-token') -Message 'rejecting github.com:443 still authorizes api.github.com'
    $env:AI_TOOLING_UPDATE_CHECK_TRUSTED_API_HOST = 'user@github.example.com'
    $ambiguousUserinfo = Get-GitHubHeaders -Uri 'https://github.example.com/api/v3/repos/example/repo'
    Assert-True -Condition (-not (Test-HeaderHasAuthorization -Headers $ambiguousUserinfo)) -Message 'userinfo trusted-host input does not authorize a custom API host'
    $env:AI_TOOLING_UPDATE_CHECK_TRUSTED_API_HOST = 'github.example.com.'
    $dottedEnterprise = Get-GitHubHeaders -Uri 'https://github.example.com./api/v3/repos/example/repo'
    Assert-True -Condition ($dottedEnterprise['Authorization'] -eq 'Bearer unit-test-token') -Message 'trailing-dot Enterprise request host matches the trusted host'
    $publicApiDot = Get-GitHubHeaders -Uri 'https://api.github.com./repos/example/repo'
    Assert-True -Condition ($publicApiDot['Authorization'] -eq 'Bearer unit-test-token') -Message 'trailing-dot api.github.com. still receives the token'
}
finally {
    if ($null -eq $savedGhToken) { Remove-Item Env:GH_TOKEN -ErrorAction SilentlyContinue } else { $env:GH_TOKEN = $savedGhToken }
    if ($null -eq $savedGithubToken) { Remove-Item Env:GITHUB_TOKEN -ErrorAction SilentlyContinue } else { $env:GITHUB_TOKEN = $savedGithubToken }
    if ($null -eq $savedTrustedHost) { Remove-Item Env:AI_TOOLING_UPDATE_CHECK_TRUSTED_API_HOST -ErrorAction SilentlyContinue } else { $env:AI_TOOLING_UPDATE_CHECK_TRUSTED_API_HOST = $savedTrustedHost }
    if ($null -eq $savedGhHost) { Remove-Item Env:GH_HOST -ErrorAction SilentlyContinue } else { $env:GH_HOST = $savedGhHost }
}

$workRoot = New-TempDirectory
$cacheRoot = New-TempDirectory
$port = Get-FreeTcpPort
$apiBase = "http://127.0.0.1:$port"
$source = 'LeighdePaor/ai-tooling'

$releaseBody = (@{
        tag_name         = 'v1.5.2'
        html_url         = "https://github.com/$source/releases/tag/v1.5.2"
        body             = 'Release notes for v1.5.2'
        target_commitish = 'main'
    } | ConvertTo-Json)

$tagRefBody = (@{
        ref    = 'refs/tags/v1.5.2'
        object = @{
            type = 'commit'
            sha  = '6df4d0ae910d52e6d585e36991c468859c1ff3be'
        }
    } | ConvertTo-Json -Depth 5)

$tagsBody = ConvertTo-Json -InputObject @(
    @{
        name   = 'v1.5.2'
        commit = @{ sha = '6df4d0ae910d52e6d585e36991c468859c1ff3be' }
    },
    @{
        name   = 'v1.4.0'
        commit = @{ sha = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' }
    }
) -Depth 5

$repoBody = (@{ default_branch = 'main' } | ConvertTo-Json)
$commitBody = (@{
        sha      = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
        html_url = "https://github.com/$source/commit/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    } | ConvertTo-Json)

$mock = Start-MockGitHubApi -Port $port

try {
    # -------------------------------------------------------------------
    # Up to date against a GitHub Release
    # -------------------------------------------------------------------
    $upToDateRoot = Join-Path $workRoot 'uptodate'
    New-FakeRepository -Root $upToDateRoot -VersionJson (@{
            source    = $source
            version   = 'v1.5.2'
            commit    = '6df4d0ae910d52e6d585e36991c468859c1ff3be'
            updatedAt = '2026-12-20T18:10:42Z'
        } | ConvertTo-Json)

    Set-MockRoutes -Mock $mock -Routes @{
        "/repos/$source/releases/latest"     = @{ status = 200; body = $releaseBody }
        "/repos/$source/git/ref/tags/v1.5.2" = @{ status = 200; body = $tagRefBody }
    }

    $upToDateCache = Join-Path $cacheRoot 'uptodate'
    $result = Invoke-UpdateCheck -Root $upToDateRoot -ApiBaseUrl $apiBase -CacheDirectory $upToDateCache -ExtraArgs @('-Force')
    Assert-True -Condition ($result.ExitCode -eq 0) -Message 'up-to-date check exits 0'
    Assert-True -Condition ($result.Combined -match 'UPDATE_CHECK: UP_TO_DATE') -Message 'up-to-date check reports UP_TO_DATE'
    Assert-True -Condition ($result.Combined -notmatch 'UPDATE_AVAILABLE') -Message 'up-to-date check does not report an update'

    $tokenLeakCache = Join-Path $cacheRoot 'http-token'
    $tokenLeak = Invoke-UpdateCheck -Root $upToDateRoot -ApiBaseUrl $apiBase -CacheDirectory $tokenLeakCache -ExtraArgs @('-Force') -Environment @{
        GH_TOKEN     = 'test-token-must-not-travel' # pragma: allowlist secret
        GITHUB_TOKEN = ''
    }
    $seenAuthorizations = @(Get-MockRequestedAuthorizations -Mock $mock)
    Assert-True -Condition ($tokenLeak.ExitCode -eq 0) -Message 'HTTP mock update check with a token exits 0'
    Assert-True -Condition ($seenAuthorizations.Count -gt 0) -Message 'HTTP mock update check issued at least one request'
    Assert-True -Condition (-not ($seenAuthorizations | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) -Message 'HTTP mock update check does not send the GitHub token'

    # -------------------------------------------------------------------
    # Update available from a GitHub Release
    # -------------------------------------------------------------------
    $updateRoot = Join-Path $workRoot 'update'
    New-FakeRepository -Root $updateRoot -VersionJson (@{
            source    = $source
            version   = 'v1.5.1'
            commit    = 'f034a967f97be8d922396c520941b9315fd647de'
            updatedAt = '2026-12-20T16:38:58Z'
        } | ConvertTo-Json)

    $updateCache = Join-Path $cacheRoot 'update'
    $result = Invoke-UpdateCheck -Root $updateRoot -ApiBaseUrl $apiBase -CacheDirectory $updateCache -ExtraArgs @('-Force')
    Assert-True -Condition ($result.ExitCode -eq 0) -Message 'update-available check exits 0 by default'
    Assert-True -Condition ($result.Combined -match 'UPDATE_CHECK: UPDATE_AVAILABLE') -Message 'update-available check reports UPDATE_AVAILABLE'
    Assert-True -Condition ($result.Combined -match 'CURRENT: v1.5.1') -Message 'update-available check prints the current version'
    Assert-True -Condition ($result.Combined -match 'LATEST:\s+v1.5.2') -Message 'update-available check prints the latest version'
    Assert-True -Condition ($result.Combined -match 'NOTES: https://github.com/.+/releases/tag/v1.5.2') -Message 'update-available check prints the release notes URL'
    Assert-True -Condition ($result.Combined -match 'COMPARE: https://github.com/.+/compare/v1.5.1\.\.\.v1.5.2') -Message 'update-available check prints the compare URL'
    Assert-True -Condition ($result.Combined -match 'ASK: .*update-ai-tooling\.ps1\? \(Y/N\)') -Message 'update-available check asks before pulling'
    Assert-True -Condition ($result.Combined -match 'Never pull or run the updater without that explicit confirmation') -Message 'update-available check states that confirmation is required'

    $failResult = Invoke-UpdateCheck -Root $updateRoot -ApiBaseUrl $apiBase -CacheDirectory $updateCache -ExtraArgs @('-Force', '-FailIfUpdateAvailable')
    Assert-True -Condition ($failResult.ExitCode -eq 1) -Message '-FailIfUpdateAvailable exits 1 when an update is available'

    # UTF-8 BOM version.json still reads
    $bomRoot = Join-Path $workRoot 'bom'
    New-FakeRepository -Root $bomRoot -Utf8Bom -VersionJson (@{
            source    = $source
            version   = 'v1.5.1'
            commit    = 'f034a967f97be8d922396c520941b9315fd647de'
            updatedAt = '2026-12-20T16:38:58Z'
        } | ConvertTo-Json)
    $bomResult = Invoke-UpdateCheck -Root $bomRoot -ApiBaseUrl $apiBase -CacheDirectory (Join-Path $cacheRoot 'bom') -ExtraArgs @('-Force')
    Assert-True -Condition ($bomResult.Combined -match 'UPDATE_CHECK: UPDATE_AVAILABLE') -Message 'UTF-8 BOM version.json is read correctly'

    $bomOnlyReadPath = Join-Path $workRoot 'bom-only-read.json'
    [System.IO.File]::WriteAllBytes($bomOnlyReadPath, [byte[]](0xEF, 0xBB, 0xBF))
    $bomOnlyThrew = $false
    $bomOnlyText = $null
    try {
        $bomOnlyText = Read-Utf8FileText -Path $bomOnlyReadPath
    }
    catch {
        $bomOnlyThrew = $true
    }
    Assert-True -Condition (-not $bomOnlyThrew) -Message '3-byte BOM-only file does not throw IndexOutOfRangeException'
    Assert-True -Condition ([string]::IsNullOrEmpty($bomOnlyText)) -Message '3-byte BOM-only file reads as empty text'

    $bomOnlyRoot = Join-Path $workRoot 'bom-only'
    New-FakeRepository -Root $bomOnlyRoot
    [System.IO.File]::WriteAllBytes((Join-Path $bomOnlyRoot 'ai-tooling/version.json'), [byte[]](0xEF, 0xBB, 0xBF))
    $bomOnlyResult = Invoke-UpdateCheck -Root $bomOnlyRoot -ApiBaseUrl $apiBase -CacheDirectory (Join-Path $cacheRoot 'bom-only') -ExtraArgs @('-Force')
    Assert-True -Condition ($bomOnlyResult.ExitCode -eq 0) -Message '3-byte BOM-only version.json exits 0'
    Assert-True -Condition ($bomOnlyResult.Combined -notmatch 'IndexOutOfRangeException') -Message '3-byte BOM-only version.json does not throw IndexOutOfRangeException'
    Assert-True -Condition ($bomOnlyResult.Combined -match 'UPDATE_CHECK:') -Message '3-byte BOM-only version.json degrades cleanly'

    # -------------------------------------------------------------------
    # Fallback to tags when no GitHub Release exists
    # -------------------------------------------------------------------
    Set-MockRoutes -Mock $mock -Routes @{
        "/repos/$source/releases/latest" = @{ status = 404; body = '{"message":"Not Found"}' }
        "/repos/$source/tags"            = @{ status = 200; body = $tagsBody }
    }

    $tagCache = Join-Path $cacheRoot 'tag-fallback'
    $tagResult = Invoke-UpdateCheck -Root $updateRoot -ApiBaseUrl $apiBase -CacheDirectory $tagCache -ExtraArgs @('-Force')
    Assert-True -Condition ($tagResult.ExitCode -eq 0) -Message 'tag fallback exits 0'
    Assert-True -Condition ($tagResult.Combined -match 'UPDATE_CHECK: UPDATE_AVAILABLE') -Message 'tag fallback reports UPDATE_AVAILABLE'
    Assert-True -Condition ($tagResult.Combined -match 'LATEST:\s+v1.5.2') -Message 'tag fallback uses the newest semver tag'

    # -------------------------------------------------------------------
    # Fallback to default-branch commit when no release or tag exists
    # -------------------------------------------------------------------
    Set-MockRoutes -Mock $mock -Routes @{
        "/repos/$source/releases/latest" = @{ status = 404; body = '{"message":"Not Found"}' }
        "/repos/$source/tags"            = @{ status = 200; body = '[]' }
        "/repos/$source"                 = @{ status = 200; body = $repoBody }
        "/repos/$source/commits/main"    = @{ status = 200; body = $commitBody }
    }

    $commitCache = Join-Path $cacheRoot 'commit-fallback'
    $commitResult = Invoke-UpdateCheck -Root $updateRoot -ApiBaseUrl $apiBase -CacheDirectory $commitCache -ExtraArgs @('-Force')
    Assert-True -Condition ($commitResult.ExitCode -eq 0) -Message 'commit fallback exits 0'
    Assert-True -Condition ($commitResult.Combined -match 'UPDATE_CHECK: UPDATE_AVAILABLE') -Message 'commit fallback reports UPDATE_AVAILABLE'
    Assert-True -Condition ($commitResult.Combined -match 'LATEST:\s+main') -Message 'commit fallback reports the default branch'

    # -------------------------------------------------------------------
    # Offline / timeout graceful degradation
    # -------------------------------------------------------------------
    $offlineResult = Invoke-UpdateCheck -Root $updateRoot -ApiBaseUrl 'http://127.0.0.1:1' -CacheDirectory (Join-Path $cacheRoot 'offline') -ExtraArgs @('-Force', '-TimeoutSec', '2')
    Assert-True -Condition ($offlineResult.ExitCode -eq 0) -Message 'offline check exits 0'
    Assert-True -Condition ($offlineResult.Combined -match 'UPDATE_CHECK: UNAVAILABLE') -Message 'offline check reports UNAVAILABLE'

    Set-MockRoutes -Mock $mock -Routes @{
        "/repos/$source/releases/latest" = @{ status = 200; body = $releaseBody }
    } -DelayMs 4000

    $timeoutStarted = [datetime]::UtcNow
    $timeoutResult = Invoke-UpdateCheck -Root $updateRoot -ApiBaseUrl $apiBase -CacheDirectory (Join-Path $cacheRoot 'timeout') -ExtraArgs @('-Force', '-TimeoutSec', '1')
    $timeoutElapsed = ([datetime]::UtcNow - $timeoutStarted).TotalSeconds
    Assert-True -Condition ($timeoutResult.ExitCode -eq 0) -Message 'timeout check exits 0'
    Assert-True -Condition ($timeoutResult.Combined -match 'UPDATE_CHECK: UNAVAILABLE') -Message 'timeout check reports UNAVAILABLE'
    Assert-True -Condition ($timeoutElapsed -lt 8) -Message 'timeout check returns without blocking session start'

    Set-MockRoutes -Mock $mock -Routes @{
        "/repos/$source/releases/latest" = @{ status = 403; body = '{"message":"API rate limit exceeded"}' }
    }
    $rateResult = Invoke-UpdateCheck -Root $updateRoot -ApiBaseUrl $apiBase -CacheDirectory (Join-Path $cacheRoot 'rate') -ExtraArgs @('-Force')
    Assert-True -Condition ($rateResult.ExitCode -eq 0) -Message 'rate-limited check exits 0'
    Assert-True -Condition ($rateResult.Combined -match 'UPDATE_CHECK: UNAVAILABLE') -Message 'rate-limited check reports UNAVAILABLE'

    # -------------------------------------------------------------------
    # Fail fast on non-404 HTTP errors
    # -------------------------------------------------------------------
    Set-MockRoutes -Mock $mock -Routes @{
        "/repos/$source/releases/latest" = @{ status = 500; body = '{"message":"Internal Server Error"}' }
        "/repos/$source/tags"            = @{ status = 200; body = $tagsBody }
        "/repos/$source"                 = @{ status = 200; body = $repoBody }
        "/repos/$source/commits/main"    = @{ status = 200; body = $commitBody }
    }
    $releaseErrorResult = Invoke-UpdateCheck -Root $updateRoot -ApiBaseUrl $apiBase -CacheDirectory (Join-Path $cacheRoot 'release-500') -ExtraArgs @('-Force')
    $releaseErrorPaths = @(Get-MockRequestedPaths -Mock $mock)
    Assert-True -Condition ($releaseErrorResult.ExitCode -eq 0) -Message 'releases HTTP 500 exits 0'
    Assert-True -Condition ($releaseErrorResult.Combined -match 'UPDATE_CHECK: UNAVAILABLE') -Message 'releases HTTP 500 reports UNAVAILABLE'
    Assert-True -Condition ($releaseErrorResult.Combined -match 'HTTP 500') -Message 'releases HTTP 500 reports the status code'
    Assert-True -Condition ((Get-MockRequestCount -Mock $mock) -eq 1) -Message 'releases HTTP 500 does not fall through to later APIs'
    Assert-True -Condition ($releaseErrorPaths -contains "/repos/$source/releases/latest") -Message 'releases HTTP 500 queries /releases/latest'
    Assert-True -Condition ($releaseErrorPaths -notcontains "/repos/$source/tags") -Message 'releases HTTP 500 does not query /tags'
    Assert-True -Condition ($releaseErrorPaths -notcontains "/repos/$source") -Message 'releases HTTP 500 does not query the repository API'
    Assert-True -Condition (-not ($releaseErrorPaths | Where-Object { $_ -like "/repos/$source/commits/*" })) -Message 'releases HTTP 500 does not query the commits API'

    Set-MockRoutes -Mock $mock -Routes @{
        "/repos/$source/releases/latest" = @{ status = 404; body = '{"message":"Not Found"}' }
        "/repos/$source/tags"            = @{ status = 500; body = '{"message":"Internal Server Error"}' }
        "/repos/$source"                 = @{ status = 200; body = $repoBody }
        "/repos/$source/commits/main"    = @{ status = 200; body = $commitBody }
    }
    $tagsErrorResult = Invoke-UpdateCheck -Root $updateRoot -ApiBaseUrl $apiBase -CacheDirectory (Join-Path $cacheRoot 'tags-500') -ExtraArgs @('-Force')
    $tagsErrorPaths = @(Get-MockRequestedPaths -Mock $mock)
    Assert-True -Condition ($tagsErrorResult.ExitCode -eq 0) -Message 'tags HTTP 500 exits 0'
    Assert-True -Condition ($tagsErrorResult.Combined -match 'UPDATE_CHECK: UNAVAILABLE') -Message 'tags HTTP 500 reports UNAVAILABLE'
    Assert-True -Condition ($tagsErrorResult.Combined -match 'HTTP 500') -Message 'tags HTTP 500 reports the status code'
    Assert-True -Condition ((Get-MockRequestCount -Mock $mock) -eq 2) -Message 'tags HTTP 500 does not fall through to later APIs'
    Assert-True -Condition ($tagsErrorPaths -contains "/repos/$source/releases/latest") -Message 'tags HTTP 500 queries /releases/latest first'
    Assert-True -Condition ($tagsErrorPaths -contains "/repos/$source/tags") -Message 'tags HTTP 500 queries /tags after a releases 404'
    Assert-True -Condition ($tagsErrorPaths -notcontains "/repos/$source") -Message 'tags HTTP 500 does not query the repository API'
    Assert-True -Condition (-not ($tagsErrorPaths | Where-Object { $_ -like "/repos/$source/commits/*" })) -Message 'tags HTTP 500 does not query the commits API'

    # -------------------------------------------------------------------
    # Cache TTL hit, expiry, and -Force bypass
    # -------------------------------------------------------------------
    Set-MockRoutes -Mock $mock -Routes @{
        "/repos/$source/releases/latest"     = @{ status = 200; body = $releaseBody }
        "/repos/$source/git/ref/tags/v1.5.2" = @{ status = 200; body = $tagRefBody }
    }

    $ttlCache = Join-Path $cacheRoot 'ttl'
    $first = Invoke-UpdateCheck -Root $updateRoot -ApiBaseUrl $apiBase -CacheDirectory $ttlCache -ExtraArgs @('-Force')
    $countAfterFirst = Get-MockRequestCount -Mock $mock
    Assert-True -Condition ($first.Combined -match 'UPDATE_CHECK: UPDATE_AVAILABLE') -Message 'cache seed run reports UPDATE_AVAILABLE'
    Assert-True -Condition ($countAfterFirst -ge 1) -Message 'cache seed run queries upstream'

    $second = Invoke-UpdateCheck -Root $updateRoot -ApiBaseUrl $apiBase -CacheDirectory $ttlCache
    $countAfterSecond = Get-MockRequestCount -Mock $mock
    Assert-True -Condition ($second.Combined -match 'UPDATE_CHECK: UPDATE_AVAILABLE') -Message 'fresh cache still reports UPDATE_AVAILABLE'
    Assert-True -Condition ($second.Combined -match 'CACHE: hit') -Message 'fresh cache reports a cache hit'
    Assert-True -Condition ($countAfterSecond -eq $countAfterFirst) -Message 'fresh cache does not query upstream'

    $cacheFiles = @(Get-ChildItem -LiteralPath $ttlCache -File -Filter '*.json')
    Assert-True -Condition ($cacheFiles.Count -eq 1) -Message 'cache writes a single JSON file outside the repository'
    $cached = Get-Content -LiteralPath $cacheFiles[0].FullName -Raw | ConvertFrom-Json
    $cached.checked_at = [datetime]::UtcNow.AddHours(-25).ToString('o')
    ($cached | ConvertTo-Json) | Set-Content -LiteralPath $cacheFiles[0].FullName -Encoding utf8NoBOM

    $expired = Invoke-UpdateCheck -Root $updateRoot -ApiBaseUrl $apiBase -CacheDirectory $ttlCache
    $countAfterExpired = Get-MockRequestCount -Mock $mock
    Assert-True -Condition ($expired.Combined -match 'UPDATE_CHECK: UPDATE_AVAILABLE') -Message 'expired cache still reports UPDATE_AVAILABLE'
    Assert-True -Condition ($expired.Combined -notmatch 'CACHE: hit') -Message 'expired cache is not treated as a hit'
    Assert-True -Condition ($countAfterExpired -gt $countAfterSecond) -Message 'expired cache queries upstream again'

    $forced = Invoke-UpdateCheck -Root $updateRoot -ApiBaseUrl $apiBase -CacheDirectory $ttlCache -ExtraArgs @('-Force')
    $countAfterForce = Get-MockRequestCount -Mock $mock
    Assert-True -Condition ($forced.Combined -notmatch 'CACHE: hit') -Message '-Force bypasses a fresh cache'
    Assert-True -Condition ($countAfterForce -gt $countAfterExpired) -Message '-Force queries upstream'

    # -------------------------------------------------------------------
    # Opt-out env var and -Skip
    # -------------------------------------------------------------------
    $optOutCache = Join-Path $cacheRoot 'optout'
    $beforeOptOut = Get-MockRequestCount -Mock $mock
    $envResult = Invoke-UpdateCheck -Root $updateRoot -ApiBaseUrl $apiBase -CacheDirectory $optOutCache -Environment @{
        AI_TOOLING_SKIP_UPDATE_CHECK = '1'
    }
    Assert-True -Condition ($envResult.ExitCode -eq 0) -Message 'opt-out env var exits 0'
    Assert-True -Condition ($envResult.Combined -match 'UPDATE_CHECK: SKIPPED') -Message 'opt-out env var reports SKIPPED'
    Assert-True -Condition ((Get-MockRequestCount -Mock $mock) -eq $beforeOptOut) -Message 'opt-out env var does not query upstream'

    $trueResult = Invoke-UpdateCheck -Root $updateRoot -ApiBaseUrl $apiBase -CacheDirectory $optOutCache -Environment @{
        AI_TOOLING_SKIP_UPDATE_CHECK = 'true'
    }
    Assert-True -Condition ($trueResult.Combined -match 'UPDATE_CHECK: SKIPPED') -Message 'opt-out env var accepts true'

    $skipResult = Invoke-UpdateCheck -Root $updateRoot -ApiBaseUrl $apiBase -CacheDirectory $optOutCache -ExtraArgs @('-Skip')
    Assert-True -Condition ($skipResult.ExitCode -eq 0) -Message '-Skip exits 0'
    Assert-True -Condition ($skipResult.Combined -match 'UPDATE_CHECK: SKIPPED') -Message '-Skip reports SKIPPED'
    Assert-True -Condition ((Get-MockRequestCount -Mock $mock) -eq $beforeOptOut) -Message '-Skip does not query upstream'

    # -------------------------------------------------------------------
    # Source repository without version.json is a clean skip
    # -------------------------------------------------------------------
    $sourceRepo = Join-Path $workRoot 'source-repo'
    New-FakeRepository -Root $sourceRepo
    $skipInstall = Invoke-UpdateCheck -Root $sourceRepo -ApiBaseUrl $apiBase -CacheDirectory (Join-Path $cacheRoot 'source') -ExtraArgs @('-Force')
    Assert-True -Condition ($skipInstall.ExitCode -eq 0) -Message 'missing version.json exits 0'
    Assert-True -Condition ($skipInstall.Combined -match 'UPDATE_CHECK: SKIPPED') -Message 'missing version.json reports SKIPPED'

    # -------------------------------------------------------------------
    # Check never writes into the fake repository
    # -------------------------------------------------------------------
    $versionAfter = Get-Content -LiteralPath (Join-Path $updateRoot 'ai-tooling/version.json') -Raw
    Assert-True -Condition ($versionAfter -match 'v1.5.1') -Message 'update check does not rewrite version.json'
}
finally {
    Stop-MockGitHubApi -Mock $mock
    Remove-Item -LiteralPath $workRoot -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $cacheRoot -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ""
Write-Host "Update-check tests: $($script:Passes) passed, $($script:Failures) failed"

if ($script:Failures -gt 0) {
    exit 1
}

exit 0
