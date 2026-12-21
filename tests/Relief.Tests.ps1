# Standalone offline checks. No process handle is opened and no page is evicted.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$source = Join-Path (Split-Path -Parent $PSScriptRoot) 'engine/Relief.ps1'
$results = @(. $source)
if ($results.Count -ne 0) { throw 'Dot sourcing must be silent.' }
Initialize-VenixReliefType
Initialize-VenixReliefType

function Assert-ReliefCheck {
    param([bool]$Verified, [string]$Message)
    if (-not $Verified) { throw $Message }
    $script:passed++
}
$script:passed = 0
$folder = 'C:\Program Files (x86)'
$game = $folder + '\Roblox\Versions\version-0123456789aBcDeF\RobloxPlayerBeta.exe'
Assert-ReliefCheck ([Venix.ReliefTarget]::StandardPath($game, $folder)) 'Expected official layout.'
Assert-ReliefCheck ([Venix.ReliefTarget]::StandardPath($game.ToLowerInvariant(), "$folder\")) 'Canonical comparison.'
foreach ($invalid in @(
    "$game.bak", ($game -replace 'PlayerBeta','Account Manager'),
    ($game -replace '0123','xyz!'), ($game -replace '0123','01'),
    ($game -replace 'Versions','Versions\staging'), ($game -replace 'Roblox\x5c','Other\'),
    ($game -replace 'RobloxPlayer','..\RobloxPlayer'), ($game -replace 'version-', 'version-1'),
    ($game -replace 'C:', 'D:'), '', 'RobloxPlayerBeta.exe'
)) {
    Assert-ReliefCheck (-not [Venix.ReliefTarget]::StandardPath($invalid, $folder)) "Rejected nonstandard layout: $invalid"
}
Assert-ReliefCheck (-not [Venix.ReliefTarget]::StandardPath($game, '')) 'Empty known folder.'
Assert-ReliefCheck (-not [Venix.ReliefTarget]::StandardPath($game, '\\server\share')) 'UNC root.'
Assert-ReliefCheck ([Venix.ReliefTarget]::SameUserSession($true, 2, 2, 0, 0)) 'Same user in interactive session.'
Assert-ReliefCheck (-not [Venix.ReliefTarget]::SameUserSession($false, 2, 2, 0, 0)) 'Different owner.'
Assert-ReliefCheck (-not [Venix.ReliefTarget]::SameUserSession($true, 1, 2, 0, 0)) 'Cross session.'
Assert-ReliefCheck (-not [Venix.ReliefTarget]::SameUserSession($true, 0, 0, 0, 0)) 'Service context.'
Assert-ReliefCheck (-not [Venix.ReliefTarget]::SameUserSession($true, 2, 2, 1, 0)) 'Elevated caller.'
Assert-ReliefCheck (-not [Venix.ReliefTarget]::SameUserSession($true, 2, 2, 0, 1)) 'Elevated target.'

# Shadow all interaction and native entry points in this test scope.
function Open-VenixReliefTarget {
    param([int]$TargetId)
    $script:opens++
    if ($script:scenario -eq 'deny') { throw 'private-local-path' }
    $item = [pscustomobject]@{
        Session = 3
        StartedUtc = [datetime]::new(2026,1,1,12,0,0,[DateTimeKind]::Utc)
        calls = 0
        samples = @(1024.0, 512.0, 900.0, 1088.0)
    }
    Add-Member -InputObject $item -MemberType ScriptMethod -Name MeasureMiB -Value {
        $this.calls++
        if ($this.calls -eq 3 -and $script:scenario -eq 'exited') { throw 'private-local-path' }
        return $this.samples[$this.calls-1]
    }
    Add-Member -InputObject $item -MemberType ScriptMethod -Name TrimOnce -Value {
        param($phrase)
        $script:requests++
        if ($phrase -cne 'TRIM 42' -or $script:scenario -eq 'refused') { throw 'private-local-path' }
        return 1000.0
    }
    Add-Member -InputObject $item -MemberType ScriptMethod -Name Dispose -Value {
        $script:closed++
    }
    return $item
}
function Read-Host {
    param([string]$Prompt)
    $script:prompts++
    if ($script:scenario -eq 'no-input') { throw 'private-local-path' }
    return $script:answer
}
function Wait-VenixReliefSample {
    param($Clock, $Seconds)
    $script:times += $Seconds
}
function Write-Host {
    param($Object)
    $script:lines += [string]$Object
}
function Test-ReliefAction {
    param([string]$Scenario, [string]$Answer, [int]$Chosen = 42)
    $script:opens = 0
    $script:requests = 0
    $script:closed = 0
    $script:prompts = 0
    $script:lines = @()
    $script:times = @()
    $script:scenario = $Scenario
    $script:answer = $Answer
    $script:failure = ''
    $output = @()
    $params = @{ TargetId = $Chosen }
    if ($Scenario -eq 'replaced') { $params.ExpectedStartUtc = '2026-01-01T12:00:00.0010000Z' }
    if ($Scenario -eq 'ok') { $params.ExpectedStartUtc = '2026-01-01T12:00:00.0000009Z' }
    if ($Scenario -eq 'no-start') { $params.ExpectedStartUtc = '' }
    try { $output = @(Invoke-VenixRelief @params) }
    catch { $script:failure = $_.Exception.Message }
    Assert-ReliefCheck ($output.Count -eq 0) 'Unexpected pipeline output.'
    Assert-ReliefCheck (($script:failure + ($script:lines -join ' ')) -notmatch 'private-local-path') 'Sensitive error leaked.'
}

Test-ReliefAction 'invalid' 'TRIM 0' 0
Assert-ReliefCheck ($script:opens -eq 0 -and $script:failure.Length -gt 0) 'Reject zero PID at binding.'
Test-ReliefAction 'deny' 'TRIM 42'
Assert-ReliefCheck ($script:prompts -eq 0 -and $script:failure -like 'Cannot verify*') 'Refuse unverified target before prompt.'
foreach ($condition in 'replaced','no-start') {
    Test-ReliefAction $condition 'TRIM 42'
    Assert-ReliefCheck ($script:prompts -eq 0 -and $script:closed -eq 1 -and $script:failure -like 'The game changed*') 'Refuse absent or mismatched creation time.'
}
Test-ReliefAction 'no-input' ''
Assert-ReliefCheck ($script:requests -eq 0 -and $script:closed -eq 1 -and $script:failure -like 'Confirmation*') 'Input unavailable.'
foreach ($reply in @('', 'Y', 'TRIM 41', 'trim 42', 'TRIM 42 ', 'TRIM 42,43')) {
    Test-ReliefAction 'cancel' $reply
    Assert-ReliefCheck ($script:closed -eq 1 -and $script:requests -eq 0 -and $script:failure -eq '' -and $script:times.Count -eq 0) 'Cancellation must release target and stop.'
}
Test-ReliefAction 'refused' 'TRIM 42'
Assert-ReliefCheck ($script:closed -eq 1 -and $script:requests -eq 1 -and $script:times.Count -eq 0 -and $script:failure -like 'The safety*') 'No automatic retry.'
Test-ReliefAction 'exited' 'TRIM 42'
Assert-ReliefCheck ($script:opens -eq 1 -and $script:requests -eq 1 -and $script:closed -eq 1 -and $script:failure -like 'The trim ran once*') 'PID disappearance ends observation.'
Test-ReliefAction 'ok' 'TRIM 42'
Assert-ReliefCheck ($script:failure -eq '') 'Expected successful mock.'
Assert-ReliefCheck ($script:opens -eq 1 -and $script:requests -eq 1 -and $script:prompts -eq 1 -and $script:closed -eq 1) 'One target, confirmation and request.'
Assert-ReliefCheck (($script:times -join ',') -eq '30,60') 'Expected cumulative sample times.'
Assert-ReliefCheck (($script:lines -join ' ').Contains(('+{0:F1} MiB' -f 88.0))) 'Use the immediate baseline instead of stale preview.'
Assert-ReliefCheck (($script:lines -join ' ').Contains(('+{0:F1} MiB' -f 576.0))) 'Report rebound.'
Write-Output "Relief tests passed ($script:passed checks, no native trim)."
