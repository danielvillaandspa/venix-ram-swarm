# Read-only. No live game or network connection is required.
# This check runs with Windows PowerShell on a Windows host.
#requires -Version 5.1
$ErrorActionPreference = 'Stop'
if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) { throw 'Windows required.' }
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'engine/Measure.ps1')
$reading = Get-VenixSnapshot
if ($reading.totalMiB -le 0 -or $reading.availableMiB -lt 0 -or
    $reading.availableMiB -gt $reading.totalMiB) { throw 'Invalid Windows memory values.' }
if ($reading.processes -isnot [array]) { throw 'Expected an array for process inventory.' }
$ownCounter = Get-CimInstance -ClassName Win32_PerfFormattedData_PerfProc_Process -Filter "IDProcess=$PID" -Property WorkingSet,WorkingSetPrivate,PrivateBytes,IDProcess -OperationTimeoutSec 10
if ($null -eq $ownCounter.WorkingSetPrivate -or $ownCounter.WorkingSetPrivate -gt $ownCounter.WorkingSet) {
    throw 'Windows private working set counter unavailable.'
}
$dir = Join-Path ([IO.Path]::GetTempPath()) ('VenixCI-' + [guid]::NewGuid().ToString('N'))
try {
    & (Join-Path $root 'Venix.ps1') -Mode Capture -Samples 1 -OutDirectory $dir -NoOpen 6>$null
    $report = @(Get-ChildItem -LiteralPath $dir -Filter '*.html')
    if ($report.Count -ne 1) { throw 'Expected one report.' }
    $html = [IO.File]::ReadAllText($report[0].FullName)
    if ($html.Contains('__VENIX_DATA__')) { throw 'Data missing.' }
    Write-Output 'CIM, host RAM, private counter and HTML capture passed.'
} finally {
    if ([IO.Directory]::Exists($dir)) { [IO.Directory]::Delete($dir,$true) }
}
