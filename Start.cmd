@echo off
setlocal
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -File "%~dp0Venix.ps1" -Mode Menu
if errorlevel 1 (
    echo Venix could not start. Review the PowerShell message above.
    pause
    exit /b 1
)
