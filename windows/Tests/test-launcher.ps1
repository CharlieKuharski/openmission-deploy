# Run the shipped launcher against a local fixture for WSL, hardware and model APIs.
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) ("om-installer-" + [guid]::NewGuid())
$state = @{ read=@(); seen=@(); saved=$null; pulls=0; windows=@(); exit=0; complete=$false; installed=@(); sentReport=$null }
function Get-CimInstance($ClassName) {
    if ($state.failProbe) { throw 'Probe unavailable' }
    @{TotalPhysicalMemory=[long]64GB}
}
function Start-Process($FilePath, $ArgumentList, [switch]$PassThru, $WindowStyle) {
    if ($FilePath -eq 'dxdiag.exe') {
        $file = [regex]::Match($ArgumentList,'/x "(.+)"').Groups[1].Value
        [IO.File]::WriteAllText($file,'<DxDiag><DisplayDevices><DisplayDevice><CardName>Fixture</CardName><DedicatedMemory>12288 MB</DedicatedMemory><SharedMemory>32768 MB</SharedMemory></DisplayDevice></DisplayDevices></DxDiag>')
        return New-Module -AsCustomObject -ScriptBlock { function WaitForExit($Timeout) { return $true }; Export-ModuleMember -Function WaitForExit }
    }
    $state.windows += $FilePath
}
function wsl.exe {
    $state.seen = @($args)
    $global:LASTEXITCODE = $state.exit
    if ($args[7] -eq 'start') {
        $state.sentReport = $null
        if ($args.Count -gt 8) {
            $state.sentReport = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($args[8])) | ConvertFrom-Json
        }
        'OpenMission test is ready at http://127.0.0.1:15173'
    }
}
function Read-Host($Prompt) {
    $state.read += $Prompt
    if ($Prompt -match 'y/N') { return $state.confirm }
    return ''
}
function Invoke-RestMethod($Uri, $Method, $Body, $ContentType, $TimeoutSec) {
    if ($Uri -like '*/pull') {
        if ($Method -eq 'Post') { $state.pulls++; return @{id='1'; status='succeeded'} }
        return @{status='idle'}
    }
    if ($Method -eq 'Put') { $state.saved = $Body | ConvertFrom-Json; $state.complete=$true }
    return @{status='ready'; setupCompleted=$state.complete; defaults=$state.saved; models=$state.installed}
}
try {
    Expand-Archive (Join-Path $PSScriptRoot '../build/OpenMission-Windows-x64.zip') $root
    $launcher = Join-Path $root 'Start-OpenMission.ps1'
    $policy = Get-Content -Raw (Join-Path $root 'model-policy.json') | ConvertFrom-Json
    . (Join-Path $root 'ModelSetup.ps1')
    if (Get-OmModelPair $policy @{status='ready'; memoryBytes=128GB; gpuMemoryBytes=0}) { throw 'Unknown VRAM produced a recommendation.' }
    $sharedOnly = [xml]'<DxDiag><DisplayDevices><DisplayDevice><CardName>GPU</CardName><SharedMemory>32768 MB</SharedMemory></DisplayDevice></DisplayDevices></DxDiag>'
    if (Get-OmDedicatedGpu $sharedOnly) { throw 'Used shared system RAM as VRAM.' }
    $renderOnly = [xml]'<DxDiag><RenderOnlyDevices><RenderDevice><CardName>Discrete GPU</CardName><DedicatedMemory>12288 MB</DedicatedMemory></RenderDevice></RenderOnlyDevices></DxDiag>'
    if ((Get-OmDedicatedGpu $renderOnly).bytes -ne 12GB) { throw 'Missed a render-only discrete GPU.' }
    foreach ($tier in $policy.dedicated) {
        $pair = Get-OmModelPair $policy @{status='ready'; memoryBytes=128GB; gpuMemoryBytes=([long]$tier.minGiB * 1GB)}
        if ([string]$pair.thinking -ne $tier.thinking -or [string]$pair.coding -ne $tier.coding) { throw "Incorrect GPU tier at $($tier.minGiB) GiB." }
    }
    $state.confirm = 'n'
    & $launcher -Distribution 'Ubuntu-24.04'
    if ($state.saved -or $state.pulls -ne 0 -or $state.seen[1] -ne 'Ubuntu-24.04' -or $state.sentReport.host.gpuMemoryBytes -ne 12GB) { throw 'Decline, hardware report or distro failed.' }
    $state.confirm = 'y'
    & $launcher
    if ($state.saved.thinkingModel -ne 'qwen3.5:9b' -or $state.saved.codingModel -ne 'qwen3.5:9b' -or $state.pulls -ne 1) { throw '12 GiB single-download pair failed.' }
    $state.complete=$false
    $state.installed=@(@{name='qwen3.5:9b'})
    & $launcher
    if ($state.pulls -ne 1) { throw 'Re-downloaded an installed model.' }
    $state.saved = @{thinkingModel='custom:latest'; codingModel='other:latest'}
    $state.read=@()
    & $launcher
    if ($state.read.Count -or $state.saved.codingModel -ne 'other:latest') { throw 'Changed saved settings on restart.' }
    $state.failProbe = $true
    & $launcher
    if ($state.sentReport -or $state.windows[-1] -ne 'http://127.0.0.1:15173' -or $state.saved.codingModel -ne 'other:latest') {
        throw 'A failed Windows probe replaced the profile, changed settings, or blocked launch.'
    }
    $count = $state.windows.Count
    & $launcher -Stop
    if ($state.seen[-1] -ne 'stop' -or $state.windows.Count -ne $count) { throw 'Stop opened the browser.' }
    $state.exit=7
    $failed=$false
    try { & $launcher } catch { $failed = $_.Exception.Message -match 'exit 7' }
    if (!$failed -or $state.windows.Count -ne $count) { throw 'WSL failure was lost.' }
    'Windows launcher, VRAM detection, consent, shared download, installed models and restart checks passed.'
} finally {
    if (Test-Path $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
