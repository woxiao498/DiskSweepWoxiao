@echo off
setlocal
pushd "%~dp0" || exit /b 1
chcp 65001 >nul
echo DiskSweep v2.0.1 - Opening your browser. Keep the minimized window running.
start "DiskSweep - Local only" /min powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File ".\app\engine\server.ps1"
popd
endlocal
