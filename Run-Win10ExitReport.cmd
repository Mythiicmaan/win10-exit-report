@echo off
rem Win10ExitReport double-click launcher.
rem Runs the read-only report without installing anything and without admin rights,
rem saves it in the "reports" folder next to this file, and opens it in the browser.
rem Extra arguments are passed through, e.g.:  Run-Win10ExitReport.cmd -OutputPath D:\Reports
setlocal
set "W10ER_PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
"%W10ER_PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0Win10ExitReport.ps1" -Open %*
set "W10ER_RC=%ERRORLEVEL%"
echo.
pause
exit /b %W10ER_RC%
