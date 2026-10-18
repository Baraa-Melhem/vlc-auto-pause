@echo off
setlocal
title VLC Auto-Pause Analyzer - Install
set "AP_DIR=%~dp0"

if not exist "%AP_DIR%files\setup.ps1" goto notextracted
if not exist "%AP_DIR%files\vlc_auto_pause.lua" goto notextracted

rem The script is loaded as text, so it runs even where .ps1 files are blocked.
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "& ([scriptblock]::Create([IO.File]::ReadAllText($env:AP_DIR + 'files\setup.ps1'))) -Action Install -PackageDir $env:AP_DIR"
echo.
pause
exit /b

:notextracted
echo.
echo  This window was opened from inside the zip file.
echo  Please right-click the zip, choose "Extract All...", open the
echo  extracted folder and double-click Install.cmd there.
echo.
pause
