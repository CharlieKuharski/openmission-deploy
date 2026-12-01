function Get-OmDedicatedGpu([xml]$Diagnostic) {
    # dxdiag reports dedicated and shared memory separately. Duplicate display
    # outputs for one adapter have the same device key.
    $adapters = @{}
    $cards = $Diagnostic.SelectNodes('/DxDiag/DisplayDevices/DisplayDevice | /DxDiag/RenderDevices/RenderDevice | /DxDiag/RenderOnlyDevices/RenderDevice | /DxDiag/RenderOnlyDevices/DisplayDevice')
    foreach ($card in $cards) {
        if (!$card -or $card.DedicatedMemory -notmatch '^\s*(\d+)\s*MB\s*$') { continue }
        $bytes = [int64]$Matches[1] * 1MB
        if ($bytes -le 0 -or $card.CardName -match 'Microsoft Basic (Display|Render)' -or $card.HybridGraphicsGPU -eq 'Integrated') { continue }
        $key = [string]$card.DeviceKey
        if (!$key) { $key = [string]$card.CardName }
        if ($key) { $adapters[$key] = @{name=[string]$card.CardName; bytes=$bytes} }
    }
    # Never combine VRAM across cards. Avoid guessing which of multiple
    # dedicated adapters Ollama will use.
    if ($adapters.Count -eq 1) { return @($adapters.Values)[0] }
}

function Get-OmWindowsHardware {
    $now = [DateTime]::UtcNow.ToString("o")
    $hostInfo = @{status='unavailable'; source='windows-installer'; collectedAt=$now; os='windows'; architecture='amd64'; memoryBytes=[long]0; gpuMemoryBytes=[long]0}
    try {
        $hostInfo.memoryBytes = [long](Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).TotalPhysicalMemory
        if ($hostInfo.memoryBytes -gt 0) { $hostInfo.status = 'ready' }
    } catch { Write-Warning 'Could not read physical RAM.' }
    $path = Join-Path ([IO.Path]::GetTempPath()) ("om-display-" + [guid]::NewGuid() + ".xml")
    try {
        $process = Start-Process dxdiag.exe -ArgumentList "/whql:off /x `"$path`"" -PassThru -WindowStyle Hidden
        if (!$process.WaitForExit(30000)) {
            $process.Kill()
            $process.WaitForExit()
            throw 'Display probe timed out.'
        }
        $gpu = Get-OmDedicatedGpu ([xml][IO.File]::ReadAllText($path))
        if ($gpu) { $hostInfo.gpuName = $gpu.name; $hostInfo.gpuMemoryBytes = $gpu.bytes }
    } catch { Write-Warning 'Dedicated GPU memory could not be determined.' }
    finally { if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path } }
    $unknown = @{status='unavailable'; source='windows-installer'; collectedAt=$now}
    return @{version=1; collectedAt=$now; host=$hostInfo; docker=$unknown; ollama=$unknown}
}

function Get-OmModelPair($Policy, $Hardware) {
    if ($Policy.version -ne 1) { throw 'Unsupported installer model policy.' }
    if ($Hardware.status -ne 'ready' -or $Hardware.gpuMemoryBytes -le 0) { return }
    return $Policy.dedicated | Where-Object { [long]$_.minGiB * 1GB -le $Hardware.gpuMemoryBytes } | Select-Object -Last 1
}

function Read-OmTag([string]$Role, [string]$Suggested) {
    $label = "$Role model"
    if ($Suggested) { $label += " [$Suggested]" }
    $tag = (Read-Host $label).Trim()
    if (!$tag) { $tag = $Suggested }
    if ($tag -notmatch '^[a-zA-Z0-9][a-zA-Z0-9._/:@-]{0,254}$') { throw "Enter a valid Ollama tag for $Role." }
    if (($tag -split '/')[-1] -notmatch '[:@]') { $tag += ':latest' }
    return $tag
}

function Set-OmFirstRunModels([string]$UiUrl, $Hardware, $Policy) {
    $settingsUrl = "$UiUrl/api/settings/models"
    $settings = Invoke-RestMethod $settingsUrl -TimeoutSec 30
    if ($settings.setupCompleted) { return }
    if ($settings.status -ne 'ready') { throw 'OpenMission could not reach Ollama.' }
    if ($settings.hostCapabilities.host.os -eq 'windows') { $Hardware = $settings.hostCapabilities.host }
    $tier = Get-OmModelPair $Policy $Hardware
    Write-Host ("Windows RAM: {0:N1} GiB. Dedicated GPU memory: {1:N1} GiB." -f ($Hardware.memoryBytes / 1GB), ($Hardware.gpuMemoryBytes / 1GB))
    if ($tier.coding) { Write-Host "Recommended thinking model: $($tier.thinking). Coding model: $($tier.coding)." }
    else { Write-Host 'No automatic pair is available for this hardware. Enter your preferred Ollama models.' }
    $thinking = Read-OmTag 'Thinking' $tier.thinking
    $coding = Read-OmTag 'Coding' $tier.coding
    $missing = @()
    foreach ($tag in (@($thinking, $coding) | Select-Object -Unique)) {
        if ($settings.models.name -contains $tag) { Write-Host "$tag is installed." }
        else { Write-Host "$tag needs to be downloaded."; $missing += $tag }
    }
    if ((Read-Host 'Use these models and download any missing ones? [y/N]') -notin @('y','yes')) { return }
    $pullUrl = "$settingsUrl/pull"
    foreach ($tag in $missing) {
        $pull = Invoke-RestMethod $pullUrl -TimeoutSec 30
        if ($pull.status -in @('queued','running')) {
            if ($pull.model -ne $tag) { throw "Another model is downloading: $($pull.model)" }
        } else {
            $pull = Invoke-RestMethod $pullUrl -Method Post -ContentType 'application/json' -Body (@{model=$tag} | ConvertTo-Json) -TimeoutSec 30
        }
        $id = $pull.id
        Write-Host "Downloading $tag..."
        while ($pull.status -in @('queued','running')) {
            Start-Sleep -Seconds 1
            $pull = Invoke-RestMethod $pullUrl -TimeoutSec 30
            if (!$id -or $pull.id -ne $id) { throw 'Model download changed. Run setup again.' }
        }
        if ($pull.status -ne 'succeeded') { throw "Ollama could not download $tag. $($pull.error)" }
    }
    $current = Invoke-RestMethod $settingsUrl -TimeoutSec 30
    if ($current.setupCompleted) { return }
    $choice = @{thinkingModel=$thinking; codingModel=$coding} | ConvertTo-Json
    $saved = Invoke-RestMethod $settingsUrl -Method Put -ContentType 'application/json' -Body $choice -TimeoutSec 30
    if (!$saved.setupCompleted -or $saved.defaults.thinkingModel -ne $thinking -or $saved.defaults.codingModel -ne $coding) {
        throw 'OpenMission could not confirm the saved models.'
    }
}
