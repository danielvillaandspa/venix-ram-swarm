# Dot-source this file. No query runs until Get-VenixSnapshot is called.
# The only inputs are local Windows CIM classes and the caller's session ID.
function Get-VenixSnapshot {
    [CmdletBinding()]
    param()

    $issues = [System.Collections.Generic.List[string]]::new()
    function Add-Issue([string]$Message) {
        if (-not $issues.Contains($Message)) { $issues.Add($Message) }
    }

    function ConvertTo-MiB($Bytes) {
        if ($null -ne $Bytes -and [double]$Bytes -ge 0) {
            return [Math]::Round(([double]$Bytes / 1MB), 2)
        }
    }

    function ConvertTo-Percent($Value, [int]$Divisor = 1) {
        if ($null -ne $Value -and $Divisor -gt 0) {
            $result = [double]$Value / $Divisor
            if ($result -ge 0 -and $result -le 100) {
                return [Math]::Round($result, 2)
            }
        }
    }

    # A display classification is not proof of binary identity. Never authorize
    # an action from one of these labels. Reject paths and arbitrary suffixes.
    $games = @(
        'RobloxPlayerBeta.exe', 'RobloxPlayer.exe', 'Roblox.exe',
        'RobloxGameClient.exe', 'Windows10Universal.exe'
    )
    $helpers = @(
        'RobloxCrashHandler.exe', 'RobloxCrashHandler64.exe',
        'msedgewebview2.exe', 'CefSharp.BrowserSubprocess.exe',
        'crashpad_handler.exe', 'QtWebEngineProcess.exe'
    )
    $managerPattern = '^Roblox[ _-]?Account[ _-]?Manager(?:[ _-]?(?:\d{1,2}|\(\d{1,2}\)))?\.exe$'
    $macroPattern = '^DevRealm(?:[ _-]+(?:Anime[ _-]?Adventures|AA))?(?:[ _-]+v?\d{1,3}(?:\.\d{1,3}){0,3})?\.exe$'
    $nameFilter = @("Name LIKE 'Roblox%'", "Name LIKE 'DevRealm%'", "Name='Windows10Universal.exe'")
    foreach ($helperName in $helpers) { $nameFilter += "Name='$helperName'" }
    $inventoryQuery = @{
        ClassName = 'Win32_Process'
        Property = @('Name', 'ProcessId', 'ParentProcessId', 'SessionId', 'CreationDate', 'WorkingSetSize')
        Filter = $nameFilter -join ' OR '
        OperationTimeoutSec = 8
        ErrorAction = 'Stop'
    }

    function Read-Inventory {
        $index = @{}
        foreach ($entry in (Get-CimInstance @inventoryQuery)) {
            $key = [int]$entry.ProcessId
            $image = [string]$entry.Name
            if ($key -le 0 -or $image -cnotmatch '\A[ -~]{1,96}\z') { continue }
            if ($image -in $games) { $group = 'game' }
            elseif ($image -match $managerPattern) { $group = 'manager' }
            elseif ($image -match $macroPattern) { $group = 'macro' }
            elseif ($image -in $helpers) { $group = 'helper' }
            else { continue }

            if ($index.ContainsKey($key)) {
                $index[$key] = $null
                Add-Issue 'An ambiguous process ID was omitted.'
                continue
            }
            $start = $null
            if ($entry.CreationDate -is [datetime]) {
                $start = $entry.CreationDate.ToUniversalTime()
            }
            $sessionId = $null
            if ($null -ne $entry.SessionId) { $sessionId = [int]$entry.SessionId }
            $index[$key] = [pscustomobject]@{
                pid = $key
                name = $image
                kind = $group
                session = $sessionId
                created = $start
                parentId = [int]$entry.ParentProcessId
                resident = $entry.WorkingSetSize
            }
        }
        return $index
    }

    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -Property TotalVisibleMemorySize,FreePhysicalMemory -OperationTimeoutSec 8 -ErrorAction Stop
        # Both counters are KiB. Total physical RAM visible to the OS excludes
        # hardware-reserved memory and differs from installed DIMM capacity.
        if ($null -eq $os -or $os.TotalVisibleMemorySize -le 0 -or
            $null -eq $os.FreePhysicalMemory -or $os.FreePhysicalMemory -lt 0 -or
            $os.FreePhysicalMemory -gt $os.TotalVisibleMemorySize) { throw 'Invalid totals.' }
        $total = [Math]::Round(([double]$os.TotalVisibleMemorySize / 1024), 2)
        $available = [Math]::Round(([double]$os.FreePhysicalMemory / 1024), 2)
    }
    catch { throw 'System RAM unavailable. Check the local Windows CIM service.' }

    $caller = [System.Diagnostics.Process]::GetCurrentProcess()
    try { $ownSession = $caller.SessionId }
    finally { $caller.Dispose() }

    $systemCpu = $null
    try {
        $processor = Get-CimInstance -ClassName Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'" -Property PercentProcessorTime -OperationTimeoutSec 8 -ErrorAction Stop
        if ($null -ne $processor) { $systemCpu = ConvertTo-Percent $processor.PercentProcessorTime }
    }
    catch { $systemCpu = $null }
    if ($null -eq $systemCpu) { Add-Issue 'System CPU counter unavailable.' }

    # Bracket the counter query with two name-filtered inventories. The PID
    # alone is unsafe when a game closes and its numeric ID is reused.
    try { $first = Read-Inventory }
    catch { throw 'Cannot list local processes. Check the Windows CIM service.' }
    $counters = @{}
    $last = $first
    $collected = [datetime]::UtcNow
    $logical = 0
    $hasRoot = $first.Values | Where-Object { $null -ne $_ -and $_.kind -ne 'helper' } | Select-Object -First 1
    if ($null -ne $hasRoot) {
        try {
            $computer = Get-CimInstance -ClassName Win32_ComputerSystem -Property NumberOfLogicalProcessors -OperationTimeoutSec 8 -ErrorAction Stop
            $logical = [int]$computer.NumberOfLogicalProcessors
        }
        catch { $logical = 0 }
        if ($logical -le 0) { Add-Issue 'Processor count unavailable. Per-process CPU omitted.' }

        # Use numeric IDs because performance instance suffixes such as #1
        # can change between samples. Bound query size on multi-user hosts.
        $perfQuery = @{
            ClassName = 'Win32_PerfFormattedData_PerfProc_Process'
            Property = @('IDProcess','WorkingSetPrivate','WorkingSet','PrivateBytes','PercentProcessorTime')
            OperationTimeoutSec = 8
            ErrorAction = 'Stop'
        }
        $keys = @($first.Keys)
        try {
            for ($offset = 0; $offset -lt $keys.Count; $offset += 40) {
                $end = [Math]::Min(($offset + 39), ($keys.Count - 1))
                $batch = $keys[$offset..$end]
                $filter = ($batch | ForEach-Object { "IDProcess=$_" }) -join ' OR '
                foreach ($counter in (Get-CimInstance @perfQuery -Filter $filter)) {
                    $key = [int]$counter.IDProcess
                    if ($key -notin $batch) { continue }
                    if ($counters.ContainsKey($key)) {
                        $counters[$key] = $null
                        Add-Issue 'Ambiguous process counters were ignored.'
                    }
                    else { $counters[$key] = $counter }
                }
            }
        }
        catch {
            $counters.Clear()
            Add-Issue 'Process counters unavailable. Only working set may be visible.'
        }
        $collected = [datetime]::UtcNow
        try { $last = Read-Inventory }
        catch { throw 'Process identity could not be rechecked. Retry the sample.' }
    }

    $tracked = @{}
    $parents = @{}
    $orderedCandidates = $last.Values | Where-Object { $null -ne $_ } | Sort-Object -Property created,pid
    foreach ($item in $orderedCandidates) {
        # A helper must point to a strictly older, tracked process in the
        # same session. Sorting by creation time also bounds recursive chains.
        $parentKey = $null
        $candidate = $tracked[$item.parentId]
        if ($null -ne $candidate -and $null -ne $item.session -and
            $candidate.session -eq $item.session -and $null -ne $candidate.created -and
            $null -ne $item.created -and $candidate.created -lt $item.created) {
            $parentKey = $candidate.pid
        }
        if ($item.kind -eq 'helper' -and $null -eq $parentKey) { continue }
        $tracked[$item.pid] = $item
        $parents[$item.pid] = $parentKey
    }

    $rows = @(foreach ($item in ($tracked.Values | Sort-Object -Property session,pid)) {
        $key = $item.pid
        $initial = $first[$key]
        $counter = $counters[$key]
        $started = $null
        if ($null -ne $item.created) { $started = $item.created.ToString('o') }
        if ($null -eq $initial -or $null -eq $started -or $null -eq $item.session -or
            $initial.created -ne $item.created -or $initial.session -ne $item.session -or
            $initial.name -ne $item.name) {
            $counter = $null
            Add-Issue 'A new or unverifiable process has limited data. Sample again.'
        }
        $privateRam = $commit = $cpu = $working = $null
        if ($null -ne $counter) {
            $working = ConvertTo-MiB $counter.WorkingSet
            $privateRam = ConvertTo-MiB $counter.WorkingSetPrivate
            $commit = ConvertTo-MiB $counter.PrivateBytes
            $cpu = ConvertTo-Percent $counter.PercentProcessorTime $logical
            if ($null -ne $working -and $privateRam -gt $working) {
                $privateRam = $null
                Add-Issue 'An inconsistent private working set was ignored.'
            }
        }
        if ($null -eq $working) { $working = ConvertTo-MiB $item.resident }
        if ($null -eq $privateRam -or $null -eq $working -or $null -eq $commit -or $null -eq $cpu) {
            Add-Issue 'Some process measurements are unavailable.'
        }
        [pscustomobject]@{
            pid = $key
            parent = $parents[$key]
            session = $item.session
            started = $started
            name = $item.name
            kind = $item.kind
            privateMiB = $privateRam
            workingMiB = $working
            commitMiB = $commit
            cpu = $cpu
        }
    })

    [pscustomobject]@{
        time = $collected.ToString('o')
        totalMiB = $total
        availableMiB = $available
        cpu = $systemCpu
        session = $ownSession
        processes = $rows
        warnings = $issues.ToArray()
    }
}
