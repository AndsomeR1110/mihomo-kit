@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\custom-node.ps1" %*
