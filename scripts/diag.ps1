# Read-only container diagnostics. Does not restart containers or dump their env.
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9_.-]*$')]
    [string]$Container,
    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9_.-]*$')]
    [string]$Service = 'api',
    [ValidatePattern('^\d+[smh]$')]
    [string]$Since = '15m',
    [string]$OutputDirectory,
    [string]$BaseUrl = 'http://localhost:8080'
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
Get-Command docker -ErrorAction Stop | Out-Null
$repoRoot = Split-Path $PSScriptRoot -Parent
$composeFile = Join-Path $repoRoot 'compose.yaml'
if (!$OutputDirectory) {
    $OutputDirectory = Join-Path $repoRoot "artifacts/diagnostics/$([DateTimeOffset]::UtcNow.ToString('yyyyMMdd-HHmmss-fff'))"
}
New-Item -ItemType Directory -Force -Path $OutputDirectory | Out-Null

function Save-DockerOutput {
    param([string]$Name, [string[]]$DockerArgs)
    $output = & docker @DockerArgs 2>&1
    $code = $LASTEXITCODE
    Set-Content -LiteralPath (Join-Path $OutputDirectory $Name) -Value ($output -join [Environment]::NewLine) -Encoding utf8
    Write-Host "--- $Name ---"
    $output | Out-Host
    if ($code -ne 0) { Write-Warning "docker command for $Name failed (exit $code); see captured output." }
}

if ($Container) {
    $ids = @(& docker inspect --format '{{.Id}}' $Container)
}
else {
    $ids = @(& docker compose -f $composeFile ps -a -q $Service)
}
if ($LASTEXITCODE -ne 0 -or $ids.Count -eq 0) {
    throw "No container found for service $Service in $composeFile."
}
$until = [DateTimeOffset]::UtcNow.ToString('o')
Save-DockerOutput -Name 'compose-ps.txt' -DockerArgs @('compose', '-f', $composeFile, 'ps', '-a')
foreach ($id in $ids) {
    $id = $id.Trim()
    # Pick only state fields; full docker inspect includes database credentials.
    Save-DockerOutput -Name "$id-state.json" -DockerArgs @('inspect', '--format', '{"Id":{{json .Id}},"Image":{{json .Config.Image}},"State":{{json .State}},"RestartCount":{{.RestartCount}},"MemoryLimitBytes":{{.HostConfig.Memory}},"RestartPolicy":{{json .HostConfig.RestartPolicy}}}', $id)
    Save-DockerOutput -Name "$id-logs.txt" -DockerArgs @('logs', '--timestamps', '--tail', '20', $id)
    Save-DockerOutput -Name "$id-events.jsonl" -DockerArgs @('events', '--since', $Since, '--until', $until, '--filter', "container=$id", '--filter', 'event=die', '--filter', 'event=oom', '--format', '{{json .}}')
    Save-DockerOutput -Name "$id-stats.jsonl" -DockerArgs @('stats', '--no-stream', '--format', '{{json .}}', $id)
}
$httpResults = foreach ($path in @('/', '/health/live', '/health/ready')) {
    try {
        $response = Invoke-WebRequest "$BaseUrl$path" -TimeoutSec 5
        $body = if ($response.Content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($response.Content) } else { [string]$response.Content }
        [pscustomobject]@{ path = $path; status = [int]$response.StatusCode; body = $body }
    }
    catch {
        $status = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { $null }
        [pscustomobject]@{ path = $path; status = $status; error = $_.Exception.Message }
    }
}
$httpResults | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $OutputDirectory 'http.json') -Encoding utf8
[pscustomobject]@{ capturedUtc = $until; service = $Service; since = $Since; containers = $ids } |
    ConvertTo-Json | Set-Content (Join-Path $OutputDirectory 'capture.json') -Encoding utf8
Write-Host "Diagnostics saved to $OutputDirectory"
