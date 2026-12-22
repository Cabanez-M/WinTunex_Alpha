@echo off
rem WinTunex (c) 2026 Richard Cabanez. All rights reserved. Created and owned by Richard Cabanez.
rem WinTunex - menu de texto e acoes de linha de comando. Exemplos:
rem   WinTunex-Console.cmd -Action Check -Json
rem   WinTunex-Console.cmd -Action Profile -Name games -DryRun
setlocal
cd /d "%~dp0"
if not exist "%~dp0WinTunex.Console.ps1" (
  echo Faltam arquivos do WinTunex. Extraia o zip inteiro.
  pause
  exit /b 1
)
set "WINTUNEX_PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" set "WINTUNEX_PS=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"

rem Eleva para Administrador quando necessario.
net session >nul 2>&1
if %errorlevel% neq 0 (
  powershell.exe -NoProfile -Command "Start-Process -FilePath '%WINTUNEX_PS%' -Verb RunAs -ArgumentList '-NoProfile -ExecutionPolicy Bypass -NoExit -File \"%~dp0WinTunex.Console.ps1\" %*'"
  exit /b 0
)
"%WINTUNEX_PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0WinTunex.Console.ps1" %*
exit /b %errorlevel%
