@echo off
rem WinTunex (c) 2026 Richard Cabanez. All rights reserved. Created and owned by Richard Cabanez.
rem WinTunex - diagnostico: roda o teste interno com a tela visivel e salva o resultado em WinTunex-diagnostico.txt
setlocal
cd /d "%~dp0"
set "WINTUNEX_PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" set "WINTUNEX_PS=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
net session >nul 2>&1
if %errorlevel% neq 0 (
  powershell.exe -NoProfile -Command "Start-Process -FilePath '%WINTUNEX_PS%' -Verb RunAs -ArgumentList '-NoProfile -ExecutionPolicy Bypass -STA -NoExit -File \"%~dp0WinTunex.Console.ps1\" -Action SelfTest'"
  exit /b 0
)
"%WINTUNEX_PS%" -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0WinTunex.Console.ps1" -Action SelfTest
echo.
pause
