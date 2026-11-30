[CmdletBinding()]
param(
    [string]$Distribution = 'Ubuntu',
    [switch]$Stop
)

$ErrorActionPreference = 'Stop'
if (-not (Get-Command wsl.exe -ErrorAction SilentlyContinue)) {
    throw 'Install WSL 2 and Ubuntu, then enable Ubuntu integration in Docker Desktop.'
}
$action = if ($Stop) { 'stop' } else { 'start' }
$uiUrl = $null
. (Join-Path $PSScriptRoot 'ModelSetup.ps1')
$launchArgs = @('--distribution', $Distribution, '--cd', $PSScriptRoot, '--exec', 'bash', './start-wsl.sh', $action)
if (!$Stop) {
    $report = $null
    try { $report = Get-OmWindowsHardware } catch { Write-Warning "Host hardware collection failed." }
    $policy = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'model-policy.json') | ConvertFrom-Json
    if ($report.host.status -eq 'ready' -and $report.host.memoryBytes -gt 0) {
        $reportJson = $report | ConvertTo-Json -Depth 4 -Compress
        $launchArgs += [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($reportJson))
    } else { Write-Warning 'Hardware unavailable. Keeping any previous profile.' }
}
& wsl.exe @launchArgs | ForEach-Object {
    Write-Host $_
    if ($_ -match '^OpenMission \S+ is ready at (http://127\.0\.0\.1:[0-9]+)$') {
        $uiUrl = $Matches[1]
    }
}
if ($LASTEXITCODE -ne 0) {
    throw "OpenMission setup stopped (exit $LASTEXITCODE). See the message above."
}
if (-not $Stop) {
    if (-not $uiUrl) { throw 'The launcher did not report a healthy local UI.' }
    Set-OmFirstRunModels $uiUrl $report.host $policy
    Start-Process $uiUrl
}
