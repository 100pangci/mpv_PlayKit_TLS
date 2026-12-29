@echo off
rem Test mode: ignore the portable configuration and load only test.conf.
setlocal
set "ROOT=%~dp0..\.."
pushd "%ROOT%" >nul || exit /b 1
if not exist "%ROOT%\mpv.com" (
	powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\windows\language.ps1" -MissingPlayer
	popd >nul
	exit /b 1
)
"%ROOT%\mpv.com" --config=no --include="%ROOT%\installer\modes\test.conf" %*
set "CODE=%ERRORLEVEL%"
popd >nul
exit /b %CODE%