@echo off
rem Installs or updates the CraftAdvisor addon in WoW Forever. Close the game first, then double-click this file.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0skills\wow-forever\scripts\setup\setup.ps1" -AddonOnly %*
echo.
echo Done. Start WoW (restart it if it was open).
pause
