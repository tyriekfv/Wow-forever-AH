@echo off
rem WoW Forever: opens Claude Code (Sonnet) with the question "what is best to craft right now?".
rem The chat stays open for follow-up questions; type /exit to close it.
chcp 65001 >nul
cd /d "%USERPROFILE%"
set "CLAUDE=claude"
if exist "%USERPROFILE%\.local\bin\claude.exe" set "CLAUDE=%USERPROFILE%\.local\bin\claude.exe"
"%CLAUDE%" --model sonnet "what is best to craft right now?"
if errorlevel 1 (
  echo.
  echo Claude Code did not start or is not installed. Nothing was installed or changed.
  pause
)
