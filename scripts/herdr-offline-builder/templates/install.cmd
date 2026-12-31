@echo off
rem ASCII-only launcher so cmd.exe parses it identically on any OEM codepage.
setlocal
set "PAUSE_AT_END=1"
if /i "%~1"=="-NoPause" (
    set "PAUSE_AT_END=0"
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1" %2 %3 %4 %5 %6 %7 %8 %9
) else (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1" %*
)
set "RC=%ERRORLEVEL%"
if "%PAUSE_AT_END%"=="1" (
    echo.
    if not "%RC%"=="0" echo Install failed with exit code %RC%. See messages above.
    pause
)
endlocal & exit /b %RC%
