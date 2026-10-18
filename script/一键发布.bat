@echo off
setlocal enabledelayedexpansion
REM ============================================================
REM One-click publish: build frontend -> PyInstaller onefile exe
REM -> release zip -> publish to GitHub Releases.
REM All parameters come from script\config.json (github_release).
REM
REM Usage: double-click this file.
REM Dry-run (no GitHub calls):  set GH_DRY_RUN=1  then run again.
REM Token priority: env GH_TOKEN > local .env (gitignored)
REM                 > git credential store.
REM Business text output is delegated to build-publish.ps1 (UTF-8).
REM ============================================================
set "SCRIPT_DIR=%~dp0"
chcp 65001 >nul 2>nul
powershell -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%build-publish.ps1" %*
set "RC=%errorlevel%"
if %RC% neq 0 (
  echo [FAIL] build-publish exited with code %RC%
)
echo %* | findstr /i "nopause" >nul 2>nul
if not errorlevel 1 ( endlocal & exit /b %RC% )
pause >nul
endlocal
exit /b %RC%
