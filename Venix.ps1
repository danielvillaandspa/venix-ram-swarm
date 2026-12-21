#requires -Version 5.1
<#
.SYNOPSIS
Inspect local game processes by Windows session without modifying them.
.DESCRIPTION
Capture and Compare create offline HTML reports. Demo uses synthetic data.
Relief is separate, interactive, and restricted to one verified desktop game.
.EXAMPLE
.\Venix.ps1 -Mode Capture -Samples 1 -ConsoleOnly
.EXAMPLE
.\Venix.ps1 -Mode Compare -Samples 6 -IntervalSeconds 3
.EXAMPLE
.\Venix.ps1 -Mode Demo -NoOpen
#>
[CmdletBinding()]
param(
    [ValidateSet('Menu','Capture','Compare','Relief','Demo')]
    [string]$Mode = 'Capture',
    [ValidateRange(1,60)][int]$Samples = 6,
    [ValidateRange(1,30)][int]$IntervalSeconds = 3,
    [switch]$NoOpen,
    [switch]$ConsoleOnly,
    [string]$OutDirectory,
    [ValidateRange(1,2147483647)][int]$TargetId
)

$ErrorActionPreference = 'Stop'
if ($PSBoundParameters.ContainsKey('TargetId') -and $Mode -ne 'Relief') {
    throw 'Use -TargetId only with -Mode Relief.'
}
$onWindows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT

function Format-VenixValue($Number) {
    if ($null -eq $Number) { return '?' }
    return ('{0:F1}' -f $Number)
}

function Show-VenixTable($Snapshot) {
    Write-Host ("{0}   Available {1} / {2} MiB   Host CPU {3}%" -f $Snapshot.time,
        (Format-VenixValue $Snapshot.availableMiB), (Format-VenixValue $Snapshot.totalMiB),
        (Format-VenixValue $Snapshot.cpu))
    if (-not $Snapshot.processes) {
        Write-Host 'No tracked processes observed.'
        return
    }
    $fmt = '{0,5} {1,7} {2,-7} {3,9} {4,9} {5,9} {6}'
    Write-Host ($fmt -f 'Sess','PID','Role','Priv MiB','WS MiB','CPU %','Image')
    foreach ($row in ($Snapshot.processes | Sort-Object session,kind,pid)) {
        $sid = if ($null -eq $row.session) { '?' } else { $row.session }
        Write-Host ($fmt -f $sid,$row.pid,$row.kind,(Format-VenixValue $row.privateMiB),
            (Format-VenixValue $row.workingMiB),(Format-VenixValue $row.cpu),$row.name)
    }
    Write-Host 'Priv = private resident RAM. WS includes shared pages. ? = unavailable.'
}

function Read-VenixSeries([string]$Label) {
    $rows = @(for ($i = 1; $i -le $Samples; $i++) {
        if ($i -gt 1) { Start-Sleep -Seconds $IntervalSeconds }
        Write-Host ("{0}  Reading {1}/{2}" -f $Label,$i,$Samples)
        Get-VenixSnapshot
    })
    Show-VenixTable $rows[-1]
    $warnings = @($rows | ForEach-Object { $_.warnings } | Where-Object { $_ } | Sort-Object -Unique)
    foreach ($message in $warnings) { Write-Warning $message }
    $sum = 0.0
    $complete = 0
    $identified = $true
    $cohorts = @(foreach ($snapshot in $rows) {
        $blocked = -not $snapshot.processes
        $ids = foreach ($p in $snapshot.processes) {
            if ($null -eq $p.privateMiB) { $blocked = $true }
            $startedAt = [datetime]::MinValue
            if ($null -eq $p.session -or -not $p.started -or -not [datetime]::TryParse($p.started,[ref]$startedAt)) { $identified = $false }
            '{0}/{1}/{2}/{3}/{4}' -f $p.session,$p.pid,$p.started,$p.kind,$p.name
        }
        if (-not $blocked) {
            $sum += ($snapshot.processes | Measure-Object -Property privateMiB -Sum).Sum
            $complete++
        }
        ($ids | Sort-Object) -join ','
    })
    $mean = $null
    if ($complete -eq $rows.Count) {
        $mean = $sum / $complete
        Write-Host ("{0}  Mean tracked private RAM {1:F1} MiB across {2} readings." -f $Label,$mean,$complete)
    } else {
        Write-Host ("{0}  Mean unavailable. Complete private RAM readings {1}/{2}." -f $Label,$complete,$rows.Count)
    }
    $groups = @($cohorts | Sort-Object -CaseSensitive -Unique)
    # RAM remains comparable if only CPU, total WS or commit counters are absent.
    # Missing private data independently blocks the mean above.
    $independent = @('System CPU counter unavailable.',
        'Processor count unavailable. Per-process CPU omitted.',
        'Some process measurements are unavailable.')
    $blocking = @($warnings | Where-Object { $_ -notin $independent })
    $stable = $identified -and $null -ne $mean -and $groups.Count -eq 1 -and $blocking.Count -eq 0
    if (-not $stable) { Write-Host 'Process coverage changed or is uncertain. Interpret totals with care.' }
    return [pscustomobject]@{ rows=$rows; mean=$mean; stable=$stable; cohort=$cohorts[0] }
}

function Test-VenixOutputPath([string]$Folder) {
    # Reject existing links and junctions, including an ancestor of a new folder.
    $dir = [IO.DirectoryInfo]::new($Folder)
    while ($null -ne $dir) {
        if ($dir.Exists -and ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Choose a local folder without directory links or junctions.'
        }
        $dir = $dir.Parent
    }
}

function Save-VenixReport([string]$Action, $Payload) {
    if ($ConsoleOnly) {
        if ($Action -eq 'Demo') { Write-Host 'Demo is an HTML sample. Omit -ConsoleOnly to create it.' }
        return
    }
    $source = [IO.File]::ReadAllBytes((Join-Path $PSScriptRoot 'dashboard.html'))
    $marker = '__VENIX_DATA__'
    $html = [Text.Encoding]::UTF8.GetString($source)
    if ([regex]::Matches($html,$marker).Count -ne 1) { throw 'Expected one data marker in dashboard.html.' }
    if ($Action -ne 'Demo') {
        $json = ConvertTo-Json -InputObject $Payload -Compress -Depth 10
        $data = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json))
        if ($data.Length -gt 16777216) { throw 'Report exceeds 16 MiB encoded. Try fewer samples.' }
        $source = [Text.Encoding]::UTF8.GetBytes($html.Replace($marker,$data))
    }
    $folder = $OutDirectory
    if ([string]::IsNullOrWhiteSpace($folder)) {
        $base = [Environment]::GetFolderPath('LocalApplicationData')
        if (-not $base) { throw 'Specify a local -OutDirectory.' }
        $folder = [IO.Path]::Combine($base,'Venix RAM Swarm','Reports')
    }
    if ($folder -match '^[\\/]{2}|::') { throw 'Choose a local filesystem folder.' }
    $folder = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($folder)
    if ($onWindows) {
        if ($folder -match '^[\\/]{2}' -or [IO.DriveInfo]::new([IO.Path]::GetPathRoot($folder)).DriveType -eq 'Network') {
            throw 'Choose a local filesystem folder.'
        }
    }
    Test-VenixOutputPath $folder
    $fileName = 'Venix-{0}-{1:yyyyMMdd-HHmmss}-{2}.html' -f $Action,[DateTime]::Now,([guid]::NewGuid().ToString('N').Substring(0,12))
    $path = [IO.Path]::Combine($folder,$fileName)
    try {
        [void][IO.Directory]::CreateDirectory($folder)
        Test-VenixOutputPath $folder
        $stream = [IO.File]::Open($path,'CreateNew','Write','None')
        try { $stream.Write($source,0,$source.Length) } finally { $stream.Dispose() }
    } catch {
        throw 'Report write failed. Choose a writable local -OutDirectory or use -ConsoleOnly.'
    }
    Write-Host "Report saved to $path"
    if (-not $NoOpen) {
        try { Invoke-Item -LiteralPath $path } catch { Write-Warning 'Could not open the browser. Open the saved file manually.' }
    }
}

function Start-VenixRelief {
    if (-not [Environment]::UserInteractive -or [Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
        throw 'Relief requires a local interactive console.'
    }
    $snapshot = Get-VenixSnapshot
    $clients = @($snapshot.processes | Where-Object {
        $_.kind -eq 'game' -and $_.name -eq 'RobloxPlayerBeta.exe' -and
        $null -ne $_.session -and $_.session -eq $snapshot.session -and $_.started
    })
    if (-not $clients) { Write-Host 'No eligible desktop Roblox player visible in this session.'; return }
    $snapshot.processes = $clients
    Show-VenixTable $snapshot
    $chosen = $TargetId
    if (-not $chosen) {
        $answer = Read-Host 'Enter one game PID from this session or press Enter to cancel'
        if (-not $answer) { return }
        if ($answer -notmatch '^[0-9]+$' -or -not [int]::TryParse($answer,[ref]$chosen)) {
            throw 'Enter a single numeric PID.'
        }
    }
    $matchesById = @($clients | Where-Object { $_.pid -eq $chosen })
    if ($chosen -le 0 -or $matchesById.Count -ne 1) {
        throw 'Choose one listed game PID in this session.'
    }
    $selected = $matchesById[0]
    . (Join-Path $PSScriptRoot 'engine/Relief.ps1')
    Invoke-VenixRelief -TargetId $chosen -ExpectedStartUtc $selected.started
}

function Start-VenixAction([string]$Action) {
    if ($Action -eq 'Demo') { Save-VenixReport 'Demo' $null; return }
    if (-not $onWindows) { throw 'Live measurements require Windows 10 or 11. Try -Mode Demo.' }
    . (Join-Path $PSScriptRoot 'engine/Measure.ps1')
    if ($Action -eq 'Relief') { Start-VenixRelief; return }
    if ($Action -eq 'Compare') {
        Write-Host 'Keep the same processes, sessions and scene for both runs. Start with your usual settings.'
    }
    $first = Read-VenixSeries 'A'
    $secondRows = @()
    if ($Action -eq 'Compare') {
        Write-Host 'Change one setting manually, for example graphics quality in one client. Let it settle.'
        $answer = Read-Host 'Type B to repeat the measurement or press Enter to cancel'
        if ($answer -ne 'B') { Write-Host 'Comparison canceled. No file written.'; return }
        $second = Read-VenixSeries 'B'
        $secondRows = $second.rows
        if ($first.stable -and $second.stable -and $first.cohort -ceq $second.cohort) {
            Write-Host ('B minus A, mean tracked private RAM {0:+0.0;-0.0;0.0} MiB. Observed change only.' -f ($second.mean - $first.mean))
        } else {
            Write-Host 'Delta withheld. A and B need the same processes, known identities and complete coverage.'
        }
    }
    $payload = [ordered]@{ version='1.0.0'; mode=$Action.ToLowerInvariant(); a=$first.rows; b=$secondRows }
    Save-VenixReport $Action $payload
}

Write-Host 'Venix RAM Swarm 1.0.0  |  Local memory diagnostics'
if ($Mode -ne 'Menu') { Start-VenixAction $Mode; return }
while ($true) {
    Write-Host ''
    Write-Host '1  Capture     Inspect the current workload'
    Write-Host '2  Compare     Measure before and after one manual change'
    Write-Host '3  Relief      Optional one-time working set trim, one local game'
    Write-Host '4  Demo        Open an offline report with sample data'
    Write-Host '5  Console     Take one reading without saving a file'
    Write-Host '0  Quit'
    $option = Read-Host 'Choice'
    if (-not $option -or $option -in '0','q') { break }
    try {
        switch ($option) {
            '1' { Start-VenixAction 'Capture' }
            '2' { Start-VenixAction 'Compare' }
            '3' { Start-VenixAction 'Relief' }
            '4' { Start-VenixAction 'Demo' }
            '5' { & { $Samples = 1; $ConsoleOnly = $true; Start-VenixAction 'Capture' } }
            default { Write-Host 'Choose a number from 0 to 5.' }
        }
    } catch { Write-Warning $_.Exception.Message }
}
