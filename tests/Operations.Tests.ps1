# Offline regression checks for deployment failure paths. No Docker daemon needed.
# Run: pwsh -NoProfile -File tests/Operations.Tests.ps1
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path $PSScriptRoot -Parent
$testRoot = Join-Path ([IO.Path]::GetTempPath()) "demo-operations-$([Guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $testRoot | Out-Null
$oldImage = $env:API_IMAGE
$oldTag = $env:API_TAG
$oldSummary = $env:GITHUB_STEP_SUMMARY
$env:API_IMAGE = 'original-image'
$env:API_TAG = 'original-tag'
$env:GITHUB_STEP_SUMMARY = Join-Path $testRoot 'summary.md'
$global:OperationsFixture = @{}

function Assert-True($Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
}

function docker {
    $command = $args -join ' '
    $global:OperationsFixture.commands.Add($command)
    $global:LASTEXITCODE = 0
    if ($command -match ' pull api$' -and $global:OperationsFixture.mode -eq 'pull-failure') {
        $global:LASTEXITCODE = 17
    }
    elseif ($command -match ' ps -a -q api$') { 'abc123' }
    elseif ($command -match '^inspect ') { '{"State":{"ExitCode":137,"OOMKilled":true},"RestartCount":2}' }
    elseif ($command -match '^events ') {
        if ($global:OperationsFixture.mode -ne 'empty-events') { '{"Action":"die","Actor":{"Attributes":{"exitCode":"137"}}}' }
    }
    else { 'fixture docker output' }
}

function Invoke-RestMethod {
    param([string]$Uri, [int]$TimeoutSec)
    if ($Uri -like '*/health/ready') {
        $global:OperationsFixture.healthChecks++
        if ($global:OperationsFixture.mode -eq 'retry' -and $global:OperationsFixture.healthChecks -eq 1) {
            throw 'fixture: database not ready'
        }
        return 'Healthy'
    }
    if ($global:OperationsFixture.mode -eq 'wrong-version') { return @{ version = 'sha-0000000' } }
    return @{ version = 'sha-123abcd' }
}

function Invoke-WebRequest {
    param([string]$Uri, [int]$TimeoutSec)
    return @{ StatusCode = 200; Content = 'Healthy' }
}

function Start-Sleep {
    param([int]$Seconds)
    [Threading.Thread]::Sleep(50)
}

try {
    foreach ($mode in @('success', 'pull-failure', 'wrong-version', 'retry')) {
        $global:OperationsFixture = @{
            mode = $mode
            healthChecks = 0
            commands = [Collections.Generic.List[string]]::new()
        }
        $outputDir = Join-Path $testRoot $mode
        $caught = $null
        try {
            $result = & "$repoRoot/scripts/deploy.ps1" -Tag 'sha-123abcd' -TimeoutSeconds 1 -OutputDirectory $outputDir
        }
        catch { $caught = $_ }
        $report = Get-Content (Get-ChildItem $outputDir -Filter '*.json' | Select-Object -First 1).FullName -Raw | ConvertFrom-Json
        if ($mode -in @('pull-failure', 'wrong-version')) {
            Assert-True ($null -ne $caught) "$mode must throw"
            Assert-True ($report.status -eq 'failed') "$mode must record failure"
        }
        else {
            Assert-True ($null -eq $caught) "$mode unexpectedly failed: $caught"
            Assert-True ($result.observedVersion -eq 'sha-123abcd') "$mode must verify version"
            Assert-True ($report.status -eq 'success') "$mode must record success"
        }
        if ($mode -eq 'pull-failure') {
            Assert-True ($global:OperationsFixture.commands.Count -eq 1) 'A failed pull must prevent compose up'
            Assert-True ($caught.ToString() -match 'exit 17') 'Native exit code must be preserved'
        }
        if ($mode -eq 'retry') {
            Assert-True ($global:OperationsFixture.healthChecks -ge 2) 'Readiness must be retried'
        }
        Assert-True ($env:API_IMAGE -eq 'original-image' -and $env:API_TAG -eq 'original-tag') 'Environment must be restored on success and failure'
        Write-Host "PASS: $mode"
    }

    $caught = $null
    $global:OperationsFixture.commands.Clear()
    try { & "$repoRoot/scripts/deploy.ps1" -Tag 'latest' -OutputDirectory $testRoot } catch { $caught = $_ }
    Assert-True ($null -ne $caught -and $global:OperationsFixture.commands.Count -eq 0) 'Mutable tags must be rejected before Docker runs'
    Write-Host 'PASS: reject mutable tag'

    $diagDir = Join-Path $testRoot 'diagnostics'
    & "$repoRoot/scripts/diag.ps1" -OutputDirectory $diagDir
    $state = Get-Content (Join-Path $diagDir 'abc123-state.json') -Raw | ConvertFrom-Json
    Assert-True ($state.State.OOMKilled -and $state.State.ExitCode -eq 137) 'Diagnostics must retain OOM evidence'
    Assert-True (($global:OperationsFixture.commands | Where-Object { $_ -match '^events .*--until ' }).Count -eq 1) 'Event capture must have an end time'
    Assert-True (!(($global:OperationsFixture.commands -join "`n") -match '\b(restart|stop|kill|up|down)\b')) 'Diagnostics must not mutate containers'
    Assert-True (Test-Path (Join-Path $diagDir 'http.json')) 'Diagnostics must capture HTTP results'
    Write-Host 'PASS: read-only diagnostics'
    $global:OperationsFixture.mode = 'empty-events'
    $emptyDir = Join-Path $testRoot 'diagnostics-no-events'
    & "$repoRoot/scripts/diag.ps1" -OutputDirectory $emptyDir
    Assert-True (Test-Path (Join-Path $emptyDir 'abc123-events.jsonl')) 'An empty event history must still create its evidence file'
    Assert-True ([string]::IsNullOrWhiteSpace((Get-Content (Join-Path $emptyDir 'abc123-events.jsonl') -Raw))) 'No events must produce an empty history'
    Write-Host 'PASS: empty event history'
    Write-Host "All operations checks passed. Synthetic artifacts: $testRoot"
}
finally {
    $env:API_IMAGE = $oldImage
    $env:API_TAG = $oldTag
    $env:GITHUB_STEP_SUMMARY = $oldSummary
    Remove-Variable OperationsFixture -Scope Global -ErrorAction SilentlyContinue
}
