@echo off
setlocal
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0Initialize-Database.ps1" -SitePath "%~dp0."
set "initExitCode=%errorlevel%"
echo.
pause
exit /b %initExitCode%
