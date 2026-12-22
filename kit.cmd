@echo off
if exist "%~dp0bin\kit.exe" goto run
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\install-helper.ps1" -NoPause
if not exist "%~dp0bin\kit.exe" (
  if "%~1"=="" pause
  exit /b 1
)
:run
"%~dp0bin\kit.exe" %*
if errorlevel 1 (
  if "%~1"=="" pause
  exit /b 1
)
