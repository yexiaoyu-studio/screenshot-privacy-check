@echo off
setlocal
set "TEST="
if /I "%~1"=="-SelfTest" set "TEST=-SelfTest"
if /I "%~1"=="-UiTest" set "TEST=-UiTest"
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0Screenshot-Privacy-Check.ps1" %TEST%
set "RESULT=%ERRORLEVEL%"
if not "%RESULT%"=="0" if not defined TEST pause
exit /b %RESULT%
