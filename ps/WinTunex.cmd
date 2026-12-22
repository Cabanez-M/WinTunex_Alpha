@echo off
rem WinTunex (c) 2026 Richard Cabanez. All rights reserved. Created and owned by Richard Cabanez.
rem WinTunex - abre a janela. Para o menu de texto, use WinTunex-Console.cmd.
setlocal
cd /d "%~dp0"

if not exist "%~dp0WinTunex.Gui.ps1" goto faltam
if not exist "%~dp0modules\Modules.psd1" goto faltam
if not exist "%~dp0gui\MainWindow.xaml" goto faltam

rem Remove a marca de "baixado da internet" dos arquivos extraidos, so na primeira vez (nao toca nos arquivos a cada abertura).
if not exist "%LOCALAPPDATA%\WinTunex\unblocked.flag" (
  set "WINTUNEX_ROOT=%~dp0"
  powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Get-ChildItem -LiteralPath $env:WINTUNEX_ROOT -Recurse -File | Unblock-File; New-Item -Force -ItemType File -Path (Join-Path $env:LOCALAPPDATA 'WinTunex\unblocked.flag') | Out-Null" >nul 2>&1
)

rem PowerShell de 64 bits (Sysnative so existe para processos de 32 bits).
set "WINTUNEX_PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" set "WINTUNEX_PS=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"

start "" "%WINTUNEX_PS%" -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "%~dp0WinTunex.Gui.ps1"
endlocal
exit /b 0

:faltam
echo.
echo   Faltam arquivos do WinTunex nesta pasta.
echo   Extraia o zip inteiro ("Extrair tudo") e abra o WinTunex.cmd da pasta nova.
echo.
pause
endlocal & exit /b 1
