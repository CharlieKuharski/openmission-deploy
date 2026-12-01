# Maintainer smoke test on a provisioned x64 Windows PC. Uses Windows PowerShell
# 5.1 so the shipped assembly executes on the same CLR as the installed launcher.
[CmdletBinding()]
param([string]$Launcher = (Join-Path $env:LOCALAPPDATA 'OpenMission\OpenMission.exe'))
$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSEdition -ne 'Desktop' -or ![Environment]::Is64BitProcess) {
    throw 'Run this test in x64 Windows PowerShell 5.1.'
}
$assembly = [Reflection.Assembly]::LoadFrom((Resolve-Path $Launcher).Path)
$type = $assembly.GetType('Launcher', $true)
$flags = [Reflection.BindingFlags]'Static, NonPublic'
$find = $type.GetMethod('InstalledFile', $flags)
if (!$find.Invoke($null, @('OpenMission-test-missing-path', 'cmd.exe'))) { throw 'Windows PATH lookup failed.' }
function Invoke-Checked($Executable, [string[]]$Arguments) {
    $output = & $Executable @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Executable $Arguments failed with exit $LASTEXITCODE" }
    $output
}
$root = Join-Path ([IO.Path]::GetTempPath()) ("OpenMission command test " + [guid]::NewGuid())
$null = New-Item -ItemType Directory -Path $root
try {
    $cli = (Get-Command docker.exe -CommandType Application | Select-Object -First 1).Source
    if ((Invoke-Checked $cli @('info', '--format', '{{.OSType}}')) -ne 'linux') { throw 'Expected Linux containers.' }
    Invoke-Checked $cli @('compose', 'version', '--short')
    if (!(Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory) { throw 'RAM query failed.' }
    $report = Join-Path $root 'display.xml'
    $proc = Start-Process (Join-Path ([Environment]::SystemDirectory) 'dxdiag.exe') -ArgumentList "/whql:off /x `"$report`"" -PassThru
    if (!$proc.WaitForExit(30000)) { $proc.Kill(); throw 'dxdiag timed out.' }
    if ($proc.ExitCode -or !([xml][IO.File]::ReadAllText($report)).DxDiag) { throw 'dxdiag XML report missing.' }
    $tags = Invoke-RestMethod 'http://127.0.0.1:11434/api/tags' -TimeoutSec 5
    if (!$tags.PSObject.Properties['models']) { throw 'Ollama did not return its models list.' }
    'Windows Framework API, native Docker, hardware and Ollama command checks passed.'
} finally { Remove-Item -LiteralPath $root -Recurse -Force }
