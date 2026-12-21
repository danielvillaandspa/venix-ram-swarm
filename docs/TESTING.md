# Verification and scope

Venix RAM Swarm 1.0.0 is an experimental source distribution. No benchmark in this project represents a user's device. The artwork is original and the dashboard screenshots use the bundled synthetic example.

## Repeat the automated checks

In the root folder, run these from PowerShell using a local policy that permits the source scripts. There is no Pester dependency.

```powershell
.\tests\Measure.Tests.ps1
.\tests\Launcher.Tests.ps1
.\tests\Relief.Tests.ps1
```

The scripts mock the measurement providers, use a temporary output directory and substitute an inert target for the Windows action. The Relief check compiles its C# declarations, without trimming a live process. Launcher tests select different checks for a real console and redirected input.

On a Windows test computer, run the optional read-only smoke check from PowerShell.

```powershell
.\tests\WindowsSmoke.ps1
```

It queries Windows system memory and the current shell's private working set, saves one report to a fresh temporary directory and removes its own test output. It never selects a game for Relief.

The optional browser suite uses Node.js, Playwright and Chromium. These tools are for contributors only. Run the following in a development checkout with the browser dependencies installed.

```sh
node tests/dashboard.test.cjs
```

Set the environment variable `CHROMIUM_PATH` to an existing Chromium executable to use it in place of Playwright's default. The suite tests English and Arabic, screen widths of 320 and 390 pixels, saved data, measured zero, missing counters, changing process identity, filtering, printing, CSV contents and the absence of network requests.

## Scope of verification

- Local development tests ran with PowerShell 7.4.19 on Linux and a headless Chromium browser. Mocks cover what happens when a process exits, when a numeric ID is reused and when the user declines an action.
- Windows smoke checks exercise the host APIs where a Windows runner is available. Check the result for the revision you download.
- No real game process was trimmed in the development tests. Live Roblox compatibility, handling of specific launcher versions and actual RAM changes on a busy RDP host remain unverified.

## Compare with Windows

1. Use Task Manager's Details view and enable PID, Session ID and private working set columns.
2. On that same machine, run `.\Venix.ps1 -Mode Capture -Samples 1 -ConsoleOnly` near the time of the Task Manager reading.
3. Match the PID and session. A launcher and a game can have different PIDs within one session. Compare the equivalent memory measure and allow for time between samples.
4. Repeat under steady load. The app uses the process private working set for totals and normalizes the formatted CPU counter by logical processor count.
5. For Compare, use the same clients and scene. A missing private value, uncertain identity or changed group prevents a delta. A missing CPU measurement alone leaves a usable RAM comparison intact.

## Boundaries

Local process collection uses a restricted name list. A helper needs a known earlier parent in its own session. Classification by name is for display. Manual Relief additionally validates ownership, session, process lifetime, desktop install layout and a cached trust check for the signed publisher. A missing trust chain, incompatible layout or missing Windows rights can prevent an action. Keep all normal protections in place.

The report uses a JavaScript viewer on a static local file. CSV exposes only the current filtered rows with new labels. Never share the raw HTML publicly without reviewing the local identifiers it contains. No separate server or scheduled task is required.

## Implementation references

- [Windows working sets and paging](https://learn.microsoft.com/en-us/windows/win32/memory/working-set)
- [EmptyWorkingSet requirements](https://learn.microsoft.com/en-us/windows/win32/api/psapi/nf-psapi-emptyworkingset)
- [Windows trust verification API](https://learn.microsoft.com/en-us/windows/win32/api/wintrust/nf-wintrust-winverifytrust)
- [Windows PowerShell script policies](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_execution_policies?view=powershell-5.1)
