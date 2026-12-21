# Deterministic, in-process mocks. No dependency on Windows, Pester or Roblox.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path $PSScriptRoot -Parent) 'engine/Measure.ps1')

$checks = 0
function Confirm-Condition([bool]$Passed, [string]$Reason) {
    if (-not $Passed) { throw "Failed test: $Reason" }
    $script:checks++
}

function New-Image([int]$Number, [string]$Image, $Session, $Offset, [int]$Parent = 0) {
    $stamp = $null
    if ($null -ne $Offset) {
        $stamp = ([datetime]'2026-04-02T10:00:00Z').ToUniversalTime().AddSeconds($Offset)
    }
    [pscustomobject]@{
        ProcessId = [uint32]$Number
        ParentProcessId = [uint32]$Parent
        Name = $Image
        SessionId = $Session
        CreationDate = $stamp
        WorkingSetSize = 42MB
        UserName = 'do-not-emit'
        CommandLine = 'do-not-emit'
    }
}

function New-Counter([int]$Number, $Unique = 15MB, $Resident = 30MB, $Time = 160) {
    [pscustomobject]@{
        IDProcess = [uint32]$Number
        WorkingSet = $Resident
        WorkingSetPrivate = $Unique
        PrivateBytes = 50MB
        PercentProcessorTime = $Time
    }
}

function Reset-Fixture {
    $script:before = @()
    $script:after = $null
    $script:counters = @()
    $script:inventoryReads = 0
    $script:perfReads = 0
    $script:failClasses = @()
    $script:systemPercent = 77
    $script:cores = 16
    $script:freeKiB = 3MB
    $script:calls = [System.Collections.Generic.List[object]]::new()
}

# Never delegate to a live cmdlet, including on Windows test hosts.
function Get-CimInstance {
    [CmdletBinding()]
    param([string]$ClassName, [string[]]$Property, [string]$Filter, [int]$OperationTimeoutSec)
    $script:calls.Add([pscustomobject]@{fields = $Property; query = $Filter; timeout = $OperationTimeoutSec})
    if ($ClassName -in $script:failClasses) { throw 'do-not-emit host or user name' }
    switch ($ClassName) {
        'Win32_OperatingSystem' {
            [pscustomobject]@{ TotalVisibleMemorySize = 24MB; FreePhysicalMemory = $script:freeKiB }
        }
        'Win32_ComputerSystem' {
            [pscustomobject]@{NumberOfLogicalProcessors = $script:cores}
        }
        'Win32_PerfFormattedData_PerfOS_Processor' {
            [pscustomobject]@{PercentProcessorTime = $script:systemPercent}
        }
        'Win32_Process' {
            $script:inventoryReads++
            if ($script:inventoryReads -gt 1 -and $null -ne $script:after) {
                $script:after
            }
            else { $script:before }
        }
        'Win32_PerfFormattedData_PerfProc_Process' {
            $script:perfReads++
            if ($Filter -notmatch '^IDProcess=\d+( OR IDProcess=\d+){0,39}$') {
                throw 'Expected a bounded, numeric PID query.'
            }
            $indexes = [regex]::Matches($Filter, '\d+') | ForEach-Object { [int]$_.Value }
            $script:counters | Where-Object { [int]$_.IDProcess -in $indexes }
        }
        default { throw "Unexpected class $ClassName" }
    }
}

Reset-Fixture
$before = @(
    New-Image 101 'Roblox Account Manager.exe' 2 0
    New-Image 102 'RobloxPlayerBeta.exe' 2 1 101
    New-Image 103 'msedgewebview2.exe' 2 2 101
    New-Image 104 'msedgewebview2.exe' 2 3 103
    New-Image 105 'DevRealm - Anime Adventures v3.1.0.exe' 2 4
    New-Image 106 'RobloxPlayerBeta.exe' 3 5 101
    New-Image 107 'msedgewebview2.exe' 3 6 101
    New-Image 108 'RobloxPlayerBeta.exe' 4 7
    New-Image 109 'RobloxGameClient.exe' 5 8
    New-Image 110 'Roblox-player-stealer.exe' 2 0
    New-Image 111 'DevRealm-do-not-emit.exe' 2 0
    New-Image 112 'msedgewebview2.exe' 2 -5 101
    New-Image 113 'msedgewebview2.exe' 2 9 114
    New-Image 114 'msedgewebview2.exe' 2 10 113
    New-Image 115 'C:\do-not-emit\RobloxPlayerBeta.exe' 2 0
    New-Image 116 "DevRealm.exe`n" 2 0
)
$counters = @(foreach ($number in (109..101)) { New-Counter $number (($number - 100) * 1MB) })
$result = Get-VenixSnapshot
$rows = $result.processes
Confirm-Condition ($result.totalMiB -eq 24576 -and $result.availableMiB -eq 3072) 'System KiB to MiB'
Confirm-Condition ($result.cpu -eq 77 -and $result.time -match 'Z$') 'UTC sample timestamp and total CPU'
Confirm-Condition ($result.session -is [int]) 'Current Windows session'
Confirm-Condition ($rows.Count -eq 8 -and $rows[0].kind -eq 'manager') 'Four clients, manager, macro and two related helpers'
Confirm-Condition ($rows[1].kind -eq 'game' -and $rows[1].parent -eq 101) 'A launched game is still a game'
Confirm-Condition ($rows[1].started -eq '2026-04-02T10:00:01.0000000Z') 'UTC creation identity'
Confirm-Condition ($rows[1].privateMiB -eq 2 -and $rows[1].workingMiB -eq 30 -and $rows[1].commitMiB -eq 50) 'Private resident, full resident and private commit stay distinct'
Confirm-Condition ($rows[1].cpu -eq 10) 'Per-processor rate normalized to host'
Confirm-Condition ($rows[3].kind -eq 'helper' -and $rows[3].parent -eq 103) 'Helper grandchild'
Confirm-Condition ($rows[4].kind -eq 'macro') 'Versioned DevRealm name'
Confirm-Condition ($rows[5].pid -eq 106 -and $null -eq $rows[5].parent) 'No cross-session ancestry'
Confirm-Condition ($rows[7].privateMiB -eq 9) 'Correct PID despite reversed order and missing siblings'
Confirm-Condition ($result.warnings -is [array] -and $result.warnings.Count -eq 0) 'Empty warning array'
Confirm-Condition (($result | ConvertTo-Json -Depth 5) -notmatch 'do-not-emit') 'Untrusted metadata excluded'
foreach ($call in $calls) {
    Confirm-Condition (($call.fields -join ',') -notmatch 'CommandLine|Path|Owner|Username|\*') 'Limited CIM projection'
    Confirm-Condition ($call.timeout -gt 0 -and $call.timeout -le 10) 'Bounded call timeout'
}

Reset-Fixture
$before = @(New-Image 201 'msedgewebview2.exe' 1 0 999)
$result = Get-VenixSnapshot
Confirm-Condition ($result.processes -is [array] -and $result.processes.Count -eq 0) 'Ignore unrelated browsers'
Confirm-Condition ($perfReads -eq 0) 'No performance query for unrelated helpers'

Reset-Fixture
$before = @(New-Image 211 'RobloxPlayerBeta.exe' 1 1)
$counters = @(New-Counter 211 0 0 0)
$systemPercent = 0
$freeKiB = 0
$result = Get-VenixSnapshot
Confirm-Condition ($result.processes -is [array] -and $result.processes.Count -eq 1) 'Singleton process array'
Confirm-Condition ($result.cpu -eq 0 -and $result.availableMiB -eq 0 -and $result.processes[0].privateMiB -eq 0) 'Measured zero is valid'

Reset-Fixture
$before = @(New-Image 212 'RobloxPlayerBeta.exe' 3 1)
$after = @(New-Image 212 'RobloxPlayerBeta.exe' 3 2)
$counters = @(New-Counter 212)
$result = Get-VenixSnapshot
Confirm-Condition ($null -eq $result.processes[0].privateMiB -and $null -eq $result.processes[0].cpu) 'Same-name PID reuse drops stale counters'
Confirm-Condition ($result.processes[0].workingMiB -eq 42 -and $result.warnings.Count -gt 0) 'Fallback uses fresh inventory only'
$inventoryReads = 0
$after = @()
$result = Get-VenixSnapshot
Confirm-Condition ($result.processes.Count -eq 0) 'A process that exited is absent'

Reset-Fixture
$before = @(
    New-Image 220 'RobloxAccountManager.exe' 2 0
    New-Image 221 'DevRealm.exe' $null 1
    New-Image 222 'RobloxPlayerBeta.exe' 3 $null
    New-Image 223 'Windows10Universal.exe' 3 0
    New-Image 224 'ROBLOXPLAYERBETA.EXE' 4 0
)
$counters = @(
    New-Counter 220 121MB 100MB
    New-Counter 221
    New-Counter 222
    New-Counter 223
    New-Counter 223
    New-Counter 224 $null 35MB 159
)
$result = Get-VenixSnapshot
Confirm-Condition ($result.processes.Count -eq 5) 'Keep named processes when identity is incomplete'
foreach ($row in $result.processes) {
    Confirm-Condition ($null -eq $row.privateMiB) 'Missing, inconsistent and ambiguous measurements remain unknown'
}
Confirm-Condition ($result.processes[-1].cpu -eq 9.94) 'Round fractional percentage'

Reset-Fixture
$before = @(New-Image 225 'DevRealm.exe' 7 1)
$failClasses = @('Win32_PerfFormattedData_PerfProc_Process', 'Win32_PerfFormattedData_PerfOS_Processor')
$result = Get-VenixSnapshot
Confirm-Condition ($null -eq $result.cpu -and $null -eq $result.processes[0].commitMiB) 'Missing counters never masquerade as zero'
Confirm-Condition ($result.processes[0].workingMiB -eq 42 -and $result.warnings.Count -gt 0) 'Report degraded sampling'
Confirm-Condition (($result.warnings -join ' ') -notmatch 'do-not-emit') 'Provider failures sanitized'

Reset-Fixture
$before = @(foreach ($number in 1..83) { New-Image $number 'RobloxPlayerBeta.exe' $number 0 })
$counters = @(foreach ($number in 1..83) { New-Counter $number })
$result = Get-VenixSnapshot
Confirm-Condition ($perfReads -eq 3 -and $result.processes.Count -eq 83 -and $result.warnings.Count -eq 0) 'Multi-batch counter join'

foreach ($className in 'Win32_OperatingSystem','Win32_Process') {
    Reset-Fixture
    $failClasses = @($className)
    $message = ''
    try { $null = Get-VenixSnapshot }
    catch { $message = $_.Exception.Message }
    Confirm-Condition ($message.Length -gt 0 -and $message -notmatch 'do-not-emit') 'Required provider errors sanitized'
}

Write-Output "Measure tests passed ($checks checks)."
