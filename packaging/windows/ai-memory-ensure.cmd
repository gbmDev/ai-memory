@echo off
rem ai-memory-ensure.cmd - thin wrapper for hooks and scheduled tasks. Always exits 0 (fail-open).
rem Fast path without PowerShell: when the server already answers, it returns in ~40 ms.
rem Any argument (-Force / -StartServices / -Status / -Doctor / -Loud) goes to the PowerShell script.
setlocal
if "%AI_MEMORY_DATA_DIR%"=="" set "AI_MEMORY_DATA_DIR=%LOCALAPPDATA%\ai-memory"
if "%AI_MEMORY_PORT%"=="" set "AI_MEMORY_PORT=49374"
if exist "%AI_MEMORY_DATA_DIR%\.maintenance" exit /b 0
if "%~1"=="" (
  where curl.exe >nul 2>&1
  if not errorlevel 1 (
    curl.exe -s -m 2 -o nul "http://127.0.0.1:%AI_MEMORY_PORT%/mcp" >nul 2>&1
    if not errorlevel 1 exit /b 0
  )
)
powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%~dp0ai-memory-ensure.ps1" %*
exit /b 0
