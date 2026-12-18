@echo off
rem WoW Forever: one double-click = Claude reads your saved game data and writes the auction house plan into the addon.
rem Before this: in game press Scan market (and your TSM scan), then Save + Reload. After it: /reload in game and press Next.
chcp 65001 >nul
cd /d "%USERPROFILE%"
set "CLAUDE=claude"
if exist "%USERPROFILE%\.local\bin\claude.exe" set "CLAUDE=%USERPROFILE%\.local\bin\claude.exe"
rem make sure the plugin is there (first run, or after a reinstall of Claude Code)
"%CLAUDE%" plugin list 2>nul | findstr /i "wow-forever" >nul
if errorlevel 1 (
  echo Installing the wow-forever plugin...
  "%CLAUDE%" plugin marketplace add tyriekfv/Wow-forever-AH
  "%CLAUDE%" plugin install wow-forever@wow-forever
)
"%CLAUDE%" "Use the wow-forever skill: make my auction house trade plan now (docs\trade.md: plan.ps1 -Draft, then write it with plan.ps1 -Steps). Decide everything yourself, do not ask me anything. Then tell me in a few short lines what was checked and found (snipes, disenchant, merchant buys, slow sellers skipped) and what to press in game."
if errorlevel 1 (
  echo.
  echo Claude Code did not start. Is it installed? Nothing was changed.
  pause
)
