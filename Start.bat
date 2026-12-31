@echo off
setlocal
cd /d "%~dp0"

where node.exe >nul 2>nul
if errorlevel 1 (
    if not exist "%~dp0node.exe" (
        echo [ERROR] Node.js (node.exe) was not found in PATH or the application folder.
        echo Please install Node.js LTS from https://nodejs.org/ and try again.
        pause
        exit /b 1
    )
)

set "HAS_BUNDLE=0"
if exist "%~dp0dist\parse-csgo-demo.bundle.js" if exist "%~dp0dist\export-csgo-to-dtr.bundle.js" (
    set "HAS_BUNDLE=1"
)

if "%HAS_BUNDLE%"=="0" if not exist "%~dp0node_modules\demofile" (
    echo Installing Node.js dependency ^(demofile^)...
    call npm install --omit=dev
    if errorlevel 1 (
        echo [ERROR] Failed to install dependencies. Please check your network and run npm install manually.
        pause
        exit /b 1
    )
)

if exist "%~dp0CSGO2CS2.exe" (
    start "" "%~dp0CSGO2CS2.exe" %*
) else (
    powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0CSGO2CS2.ps1" %*
)
