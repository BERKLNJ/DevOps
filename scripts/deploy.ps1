# Deploy an existing immutable image; run from PowerShell 7 on the Docker host.
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^sha-[0-9a-f]{7,40}$')]
    [string]$Tag,
    [ValidatePattern('^ghcr\.io/[a-z0-9][a-z0-9._/-]*$')]
    [string]$Image = 'ghcr.io/berklnj/devops',
    [string]$BaseUrl = 'http://localhost:8080',
    [string]$OutputDirectory,
    [ValidateRange(1, 600)]
    [int]$TimeoutSeconds = 90
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$repoRoot = Split-Path $PSScriptRoot -Parent
$composeFile = Join-Path $repoRoot 'compose.yaml'
$timer = [Diagnostics.Stopwatch]::StartNew()
$started = [DateTimeOffset]::UtcNow.ToString('o')
$previousImage = $env:API_IMAGE
$previousTag = $env:API_TAG
$status = 'failed'
$before = 'unavailable'
$observed = 'unavailable'
$versionReady = $false
$latencyResult = $null

function Invoke-DockerChecked {
    param([string[]]$DockerArgs)
    & docker @DockerArgs | Out-Host
    if ($LASTEXITCODE -ne 0) {
        throw "docker $($DockerArgs -join ' ') failed (exit $LASTEXITCODE)."
    }
}

try {
    Get-Command docker -ErrorAction Stop | Out-Null
    try { $before = (Invoke-RestMethod "$BaseUrl/" -TimeoutSec 5).version } catch { }
    $env:API_IMAGE = $Image
    $env:API_TAG = $Tag
    Invoke-DockerChecked -DockerArgs @('compose', '-f', $composeFile, 'pull', 'api')
    Invoke-DockerChecked -DockerArgs @('compose', '-f', $composeFile, 'up', '-d', '--no-build', '--wait', '--wait-timeout', "$TimeoutSeconds")

    $deadline = [DateTimeOffset]::UtcNow.AddSeconds($TimeoutSeconds)
    do {
        try {
            Invoke-RestMethod "$BaseUrl/health/ready" -TimeoutSec 5 | Out-Null
            $observed = (Invoke-RestMethod "$BaseUrl/" -TimeoutSec 5).version
            if ($observed -eq $Tag) {
                $versionReady = $true
                break
            }
        }
        catch { Write-Verbose $_.Exception.Message }
        if ([DateTimeOffset]::UtcNow -ge $deadline) { break }
        Start-Sleep -Seconds 2
    } while ($true)
    if (!$versionReady) {
        throw "Readiness/version check failed. Expected $Tag; observed $observed."
    }
    $latencyResult = & (Join-Path $PSScriptRoot 'check-latency.ps1') -BaseUrl $BaseUrl
    $status = 'success'
}
finally {
    $timer.Stop()
    $env:API_IMAGE = $previousImage
    $env:API_TAG = $previousTag
    $result = [ordered]@{
        status = $status
        startedUtc = $started
        elapsedSeconds = [Math]::Round($timer.Elapsed.TotalSeconds, 2)
        image = "${Image}:$Tag"
        previousVersion = $before
        expectedVersion = $Tag
        observedVersion = $observed
        latencyMedianMs = $latencyResult.medianMilliseconds
    }
    $artifactDir = $OutputDirectory
    if (!$artifactDir) { $artifactDir = Join-Path $repoRoot 'artifacts/deployments' }
    New-Item -ItemType Directory -Force -Path $artifactDir | Out-Null
    $result | ConvertTo-Json | Set-Content (Join-Path $artifactDir "deploy-$([DateTimeOffset]::UtcNow.ToString('yyyyMMdd-HHmmss-fff')).json") -Encoding utf8
    if ($env:GITHUB_STEP_SUMMARY) {
        @"
## Deployment: $status

| Field | Value |
| --- | --- |
| Started (UTC) | $started |
| Image | ${Image}:$Tag |
| Previous version | $before |
| Observed version | $observed |
| Task-list median latency (ms) | $($latencyResult.medianMilliseconds) |
| Elapsed seconds | $($result.elapsedSeconds) |
"@ | Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8
    }
}

[pscustomobject]$result
