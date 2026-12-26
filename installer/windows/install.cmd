@echo off
setlocal
rem mpv PlayKit installer launcher. Original code, GPL-3.0-or-later.
rem Register this extracted package in place. Use -Silent to skip the GUI.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1" %*
if errorlevel 1 (
    echo.
    echo Installation failed. See the message above.
    pause
)
endlocal
