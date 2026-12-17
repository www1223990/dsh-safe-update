@echo off
setlocal
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0safe-update.ps1" %*
echo.
echo Press any key to close...
pause >nul
