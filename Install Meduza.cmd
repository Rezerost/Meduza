@echo off
rem Double-click to install or update Meduza. Uses install.ps1 next to this file, or downloads it from GitHub.
if exist "%~dp0install.ps1" (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1"
) else (
  powershell -NoProfile -ExecutionPolicy Bypass -Command "irm https://raw.githubusercontent.com/Rezerost/Meduza/main/install.ps1 | iex"
)
echo.
pause
