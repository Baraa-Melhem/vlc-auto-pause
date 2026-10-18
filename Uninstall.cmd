@echo off
setlocal
title VLC Auto-Pause Analyzer - Uninstall
set "AP_DIR=%~dp0"

if not exist "%AP_DIR%files\setup.ps1" goto notextracted

powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "& ([scriptblock]::Create([IO.File]::ReadAllText($env:AP_DIR + 'files\setup.ps1'))) -Action Uninstall -PackageDir $env:AP_DIR"
echo.
pause
exit /b

:notextracted
echo.
echo  Please extract the whole zip first, then run Uninstall.cmd from the
echo  extracted folder.
echo.
pause
