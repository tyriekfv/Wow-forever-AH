@echo off
rem Setup for the wow-forever skill (for humans; agents call setup.ps1 -NonInteractive directly).
rem   setup.cmd            full setup    setup.cmd -AddonOnly   reinstall the addon
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\setup\setup.ps1" %*
if errorlevel 1 pause
