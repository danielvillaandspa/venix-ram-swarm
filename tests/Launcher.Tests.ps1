#requires -Version 5.1
# No Pester dependency. Only the temp directory receives mock files and reports.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$temp = [IO.Path]::Combine([IO.Path]::GetTempPath(),('Venix tests ' + [guid]::NewGuid().ToString('N')))
$reports = Join-Path $temp 'local reports'
$launcher = Join-Path $temp 'Venix.ps1'
$sourcePath = Join-Path $root 'Venix.ps1'
$count = 0
function Assert-Venix([bool]$Condition,[string]$Description) {
    if (-not $Condition) { throw "Launcher check failed - $Description" }
    $script:count++
}
function Read-Host([string]$Prompt) {
    if ($answers.Count -eq 0) { throw "Unexpected prompt $Prompt" }
    $answers.Dequeue()
}
function Start-Sleep([int]$Seconds) { $measurements.wait += $Seconds }
function Invoke-Item([string]$LiteralPath) { $measurements.opened++ }
function Get-Payload([string]$ModeName) {
    $file = Get-ChildItem -LiteralPath $reports -Filter "Venix-$ModeName-*.html" | Select-Object -First 1
    $content = [IO.File]::ReadAllText($file.FullName)
    if ($content -notmatch '^<script>([A-Za-z0-9+/=]+)</script>$') { throw 'Missing or unsafe payload.' }
    $json = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Matches[1]))
    ConvertFrom-Json -InputObject $json
}
$answers = [Collections.Queue]::new()
$measurements = @{ wait=0; opened=0; calls=0; scenario='normal' }
try {
    $engine = Join-Path $temp 'engine'
    [void][IO.Directory]::CreateDirectory($engine)
    $template = Join-Path $temp 'dashboard.html'
    $fixture = '<script>__VENIX_DATA__</script>'
    [IO.File]::WriteAllText($template,$fixture)
    $scriptText = [IO.File]::ReadAllText($sourcePath)
    [IO.File]::WriteAllText($launcher,$scriptText)
    $write = @{ OutDirectory=$reports; NoOpen=$true }
    & $launcher -Mode Demo @write 6>$null
    & $launcher -Mode Demo @write 6>$null
    $files = @(Get-ChildItem -LiteralPath $reports)
    Assert-Venix ($files.Count -eq 2) 'saved reports have distinct filenames'
    Assert-Venix ([IO.File]::ReadAllText($files[0].FullName) -ceq $fixture) 'untouched demo'
    Assert-Venix ($measurements.opened -eq 0) 'NoOpen honored'
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        $failed = $false
        try { & $launcher -Mode Capture @write 6>$null } catch { $failed = $_.Exception.Message -match 'Windows' }
        Assert-Venix $failed 'native platform guard'
    }
    # Substitute the OS detection in the isolated copy only. Neither real engine is copied.
    $probe = '$onWindows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT'
    Assert-Venix ($scriptText.Contains($probe)) 'platform probe found'
    [IO.File]::WriteAllText($launcher, $scriptText.Replace($probe,'$onWindows = $true'))
    [IO.File]::WriteAllText((Join-Path $engine 'Relief.ps1'),"throw 'Unexpected action engine load.'")
    [IO.File]::WriteAllText((Join-Path $engine 'Measure.ps1'),@'
function Get-VenixSnapshot {
    $measurements.calls++
    $n = $measurements.calls
    $ram = 110 - 10 * $n
    $since = '2026-01-01T00:00:00Z'
    if ($measurements.scenario -eq 'partial') { $ram = $null }
    if ($measurements.scenario -eq 'unknown') { $since = $null }
    if ($measurements.scenario -eq 'restart' -and $n -gt 1) { $since = '2026-01-02T00:00:00Z' }
    $processes = @(
        [pscustomobject]@{pid=222;parent=6;session=1;started=$since;kind='game';name='RobloxPlayerBeta.exe';privateMiB=$ram;workingMiB=555;commitMiB=670;cpu=$null}
        [pscustomobject]@{pid=6;parent=$null;session=1;started='2025-01-01T00:00:00Z';kind='manager';name='Roblox Account Manager.exe';privateMiB=20;workingMiB=77;commitMiB=80;cpu=0}
    )
    if ($measurements.scenario -eq 'empty') { $processes = @() }
    if ($measurements.scenario -eq 'renamed' -and $n -gt 1) { $processes[0].name = 'RobloxPlayer.exe' }
    $alerts = @()
    if ($measurements.scenario -eq 'cpuOnly') { $alerts = @('System CPU counter unavailable.') }
    if ($measurements.scenario -eq 'ambiguous') { $alerts = @('An ambiguous process ID was omitted.') }
    [pscustomobject]@{time='2026-02-01T00:00:00Z';totalMiB=12288;availableMiB=3456;cpu=15;session=1;processes=$processes;warnings=$alerts}
}
'@)
    $summary = & $launcher -Samples 1 @write 6>&1 | Out-String -Width 150
    $payload = Get-Payload 'Capture'
    Assert-Venix ($payload.version -eq '1.0.0' -and $payload.mode -eq 'capture') 'schema version and mode'
    Assert-Venix ($payload.a -is [array] -and $payload.a.Count -eq 1 -and $payload.b -is [array] -and $payload.b.Count -eq 0) 'array shape'
    Assert-Venix ($payload.a[0].processes[0].pid -eq 222 -and $null -eq $payload.a[0].processes[0].cpu) 'PID and null preservation'
    Assert-Venix ($summary -match '120[.,]0 MiB' -and $summary -match 'RobloxPlayerBeta' -and $summary -match 'Sess') 'private total and final process table'
    $measurements.calls = 0
    $answers.Enqueue('B')
    $summary = & $launcher -Mode Compare -Samples 2 -IntervalSeconds 1 @write 6>&1 | Out-String -Width 150
    $payload = Get-Payload 'Compare'
    Assert-Venix ($measurements.calls -eq 4 -and $measurements.wait -eq 2) 'equal sampling windows and waits'
    Assert-Venix ($payload.a.Count -eq 2 -and $payload.b.Count -eq 2 -and $payload.mode -eq 'compare') 'comparison arrays'
    Assert-Venix ($summary -match '115[.,]0 MiB' -and $summary -match '95[.,]0 MiB' -and $summary -match '\-20[.,]0 MiB') 'difference of means'
    $measurements.calls = 0
    $measurements.scenario = 'cpuOnly'
    $answers.Enqueue('B')
    $summary = & $launcher -Mode Compare -Samples 1 -ConsoleOnly @write 6>&1 3>$null | Out-String -Width 150
    Assert-Venix ($summary -match '\-10[.,]0 MiB') 'missing CPU does not corrupt RAM deltas'
    foreach ($case in 'ambiguous','partial','restart','empty','renamed','unknown') {
        $measurements.calls = 0
        $measurements.scenario = $case
        $answers.Enqueue('B')
        $summary = & $launcher -Mode Compare -Samples 1 -ConsoleOnly @write 6>&1 | Out-String -Width 150
        Assert-Venix ($summary -match 'Delta withheld') "suppress misleading difference for $case"
    }
    $measurements.calls = 0
    $answers.Enqueue('')
    & $launcher -Mode Compare -Samples 1 @write 6>$null
    Assert-Venix ($measurements.calls -eq 1) 'operator cancels before second window'
    $answers.Enqueue('5')
    $answers.Enqueue('0')
    & $launcher -Mode Menu @write 6>$null
    Assert-Venix ($measurements.calls -eq 2) 'one-shot console menu'
    Assert-Venix (@(Get-ChildItem -LiteralPath $reports).Count -eq 4) 'no file from cancellation or console-only'
    foreach ($bad in @(@{Samples=0},@{Samples=61},@{IntervalSeconds=31},@{TargetId=222},@{Mode='Relief';TargetId=0})) {
        $failed = $false
        try { & $launcher @bad @write 6>$null } catch { $failed = $true }
        Assert-Venix $failed 'reject invalid arguments'
    }
    foreach ($text in 'missing',($fixture + $fixture)) {
        [IO.File]::WriteAllText($template,$text)
        $failed = $false
        try { & $launcher -Mode Demo @write 6>$null } catch { $failed = $_.Exception.Message -match 'marker' }
        Assert-Venix $failed 'reject a missing or repeated marker'
    }
    # Route selection to an inert substitute, never to the native action implementation.
    [IO.File]::WriteAllText((Join-Path $engine 'Relief.ps1'),@'
function Invoke-VenixRelief([int]$TargetId,[string]$ExpectedStartUtc) {
    $measurements.selected = $TargetId
    $measurements.started = $ExpectedStartUtc
}
'@)
    $measurements.scenario = 'normal'
    $measurements.selected = $null
    if ([Environment]::UserInteractive -and -not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected) {
        $failed = $false
        try { & $launcher -Mode Relief -TargetId 6 6>$null } catch { $failed = $_.Exception.Message -match 'one listed game' }
        Assert-Venix ($failed -and $null -eq $measurements.selected) 'manager cannot be selected'
        $answers.Enqueue('')
        & $launcher -Mode Relief 6>$null
        Assert-Venix ($null -eq $measurements.selected) 'empty selection cancels'
        $answers.Enqueue('222')
        & $launcher -Mode Relief 6>$null
        Assert-Venix ($measurements.selected -eq 222 -and $measurements.started -eq '2026-01-01T00:00:00Z') 'PID and start timestamp reach the mock together'
    } else {
        $failed = $false
        try { & $launcher -Mode Relief -TargetId 222 6>$null } catch { $failed = $_.Exception.Message -match 'interactive console' }
        Assert-Venix ($failed -and $null -eq $measurements.selected) 'no action with redirected input or output'
    }
    Write-Host "Launcher tests passed ($count checks)."
} finally {
    if ([IO.Directory]::Exists($temp)) { [IO.Directory]::Delete($temp,$true) }
}
