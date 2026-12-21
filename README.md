[العربية](README.ar.md) · [Testing](docs/TESTING.md) · [MIT license](LICENSE)

![Venix RAM Swarm](artwork/cover.png)

# Venix RAM Swarm

Is the launcher really using two gigabytes? Task Manager can group a game with its launcher. Venix separates Roblox, Roblox Account Manager, DevRealm and recognized helpers by process and Windows session, including visible Remote Desktop sessions.

**Version 1.0.0 · Free, portable and experimental.** The scripts are unsigned. Capture and Compare are read-only. The optional Relief experiment can cause stutter. Start with a measurement.

## Try it

Open `dashboard.html` in a modern browser to explore synthetic data in English or Arabic. No game or PowerShell session is needed for the demo.

<img src="artwork/report-en.png" width="640" alt="Sample report comparing private RAM across Windows sessions using synthetic data">

For live readings, use Windows 10 or 11 with Windows PowerShell 5.1 and local CIM performance counters. The interactive report needs JavaScript.

1. [Download the project ZIP](https://github.com/danielvillaandspa/venix-ram-swarm/archive/refs/heads/main.zip) and extract the entire folder.
2. Review the scripts and double-click **Start.cmd** as a standard user. If Windows blocks the script, respect the policy and use the offline demo. Run on the host where the games run. A remote viewer by itself cannot see processes on the other computer.
3. Choose **1** for Capture. Venix takes six readings with a three-second pause between them and opens the saved report.

| Menu | Use it for |
| --- | --- |
| 1 · Capture | Find the session and process using the most private RAM. |
| 2 · Compare | Take reading set A, change one setting, let the scene settle and type `B` to measure again. |
| 3 · Relief | Review a single eligible player and decide whether to try a one-time trim. |
| 4 · Demo | Save and open a report with sample data. |
| 5 · Console | Take one reading without writing a report. |
| 0 · Quit | Close the menu. |

From Command Prompt in the extracted folder, run either command.

```bat
powershell.exe -NoProfile -File .\Venix.ps1 -Mode Capture -Samples 1 -ConsoleOnly
powershell.exe -NoProfile -File .\Venix.ps1 -Mode Compare -Samples 10 -IntervalSeconds 3
```

## Read the difference

Compare **private RAM** across processes. Total working sets include shared pages, so adding them can count the same memory twice. Missing counters and unfamiliar executable names can limit coverage. The report only tracks selected applications.

Try lowering graphics quality in one client while keeping the same scene and windows open. Compare shows the change in mean tracked private RAM from A to B. It withholds the difference if process identities change or readings are incomplete.

## Optional Relief

Run inside the player's own Windows session. Venix checks the owner, session, process identity, installation path and publisher signature of one desktop `RobloxPlayerBeta.exe`. Press Enter to cancel or type the exact confirmation shown. Elevated processes are ineligible.

Windows may reload pages immediately after a trim. The console shows total working set before, immediately after and around 30 and 60 seconds later. A drop can be temporary and does not establish a speed improvement or a memory cap.

## Privacy and development

Reports are offline snapshots in `%LOCALAPPDATA%\Venix RAM Swarm\Reports`. HTML includes executable names, local IDs and timestamps. **Export CSV** uses fresh aliases for visible rows. Review the file before sharing.

To uninstall, remove the extracted folder. Your saved reports remain in their own directory.

See [testing notes](docs/TESTING.md) for validation and limitations. The [1,000-line English Swarm prompt](docs/VENIX-RAM-SWARM-1000.md) describes future engineering work. Some proposed features remain unimplemented.

Independent project. No affiliation with Roblox Corporation.
