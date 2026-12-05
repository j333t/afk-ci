@echo off
rem afk-ci: your laptop is your CI. It runs while you're away. Type: afk-ci help
where pwsh >nul 2>nul
if %errorlevel%==0 (
  pwsh -NoProfile -ExecutionPolicy Bypass -File "%~dp0afk-ci.ps1" %*
) else (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0afk-ci.ps1" %*
)
