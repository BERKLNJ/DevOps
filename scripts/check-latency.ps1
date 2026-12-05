# Deployment smoke check: detect a slow task-list endpoint even when health is OK.
[CmdletBinding()]
param(
    [string]$BaseUrl = 'http://localhost:8080',
    [ValidateRange(100, 5000)]
    [int]$MaxMilliseconds = 1000,
    [ValidateRange(1, 9)]
    [int]$Samples = 3
)

$ErrorActionPreference = 'Stop'
$url = $BaseUrl.TrimEnd('/') + '/api/tasks'
$durations = @(
    for ($i = 0; $i -lt $Samples; $i++) {
        $timer = [Diagnostics.Stopwatch]::StartNew()
        try {
            $response = Invoke-WebRequest -Uri $url -TimeoutSec 10
            if ([int]$response.StatusCode -ne 200) { throw "Unexpected HTTP status: $($response.StatusCode)" }
        }
        finally { $timer.Stop() }
        [Math]::Round($timer.Elapsed.TotalMilliseconds, 2)
    }
)
$ordered = @($durations | Sort-Object)
$median = $ordered[[int][Math]::Floor($ordered.Count / 2)]
$result = [pscustomobject]@{
    url = $url
    sampleMilliseconds = $durations
    medianMilliseconds = $median
    limitMilliseconds = $MaxMilliseconds
}
if ($median -gt $MaxMilliseconds) {
    $result | ConvertTo-Json | Write-Host
    throw "Task-list latency $median ms exceeds $MaxMilliseconds ms."
}
$result
