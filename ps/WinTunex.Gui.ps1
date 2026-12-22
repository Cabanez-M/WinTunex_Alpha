# WinTunex (c) 2026 Richard Cabanez. All rights reserved. Created and owned by Richard Cabanez (use under LICENCA.txt).
#requires -Version 5.1
# WinTunex - ponto de entrada da janela (somente ASCII de proposito: nunca falha por codificacao).
# Eleva para Administrador/STA, carrega gui\Gui.Main.ps1 e MOSTRA qualquer erro de inicializacao.
[CmdletBinding()]
param (
    [switch]$Relaunched,
    [string]$Page = "home"
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $MyInvocation.MyCommand.Path

function Write-StartupLog {
    param ([string]$Text)
    try {
        $dir = Join-Path $env:LOCALAPPDATA "WinTunex"
        if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
        Add-Content -LiteralPath (Join-Path $dir "startup.log") -Value ("{0}  {1}" -f (Get-Date -Format "s"), $Text)
    }
    catch { }
}

function Show-StartupMessage {
    param ([string]$Text, [string]$Icon = "Error")
    try {
        Add-Type -AssemblyName PresentationFramework
        [void][System.Windows.MessageBox]::Show($Text, "WinTunex", "OK", $Icon)
    }
    catch { Write-Host $Text }
}

$isAdmin = $false
try { $isAdmin = (New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) } catch { }
$isSta = ([System.Threading.Thread]::CurrentThread.GetApartmentState() -eq [System.Threading.ApartmentState]::STA)

if (-not $isAdmin -or -not $isSta) {
    if ($Relaunched) {
        Write-StartupLog "Relaunch sem sucesso: admin=$isAdmin sta=$isSta"
        if (-not $isAdmin) { Show-StartupMessage "O WinTunex precisa de permissao de Administrador. Abra de novo e clique em Sim no aviso do Windows." "Warning" }
        else { Show-StartupMessage "Nao foi possivel iniciar em modo STA (necessario para a janela)." }
        exit 1
    }
    $argList = "-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File `"$PSCommandPath`" -Relaunched -Page `"$Page`""
    try {
        if ($isAdmin) { Start-Process -FilePath "powershell.exe" -ArgumentList $argList -WindowStyle Hidden }
        else { Start-Process -FilePath "powershell.exe" -ArgumentList $argList -Verb RunAs -WindowStyle Hidden }
    }
    catch {
        Write-StartupLog "Elevacao recusada: $($_.Exception.Message)"
        Show-StartupMessage "O WinTunex so funciona com permissao de Administrador. Abra de novo e clique em Sim no aviso do Windows." "Warning"
    }
    exit
}

$main = Join-Path $root "gui\Gui.Main.ps1"
if (-not (Test-Path -LiteralPath $main)) { Show-StartupMessage "Faltam arquivos do WinTunex. Extraia a pasta inteira do zip e abra o WinTunex.cmd da pasta nova."; exit 1 }

try {
    Write-StartupLog "Iniciando (admin=$isAdmin sta=$isSta ps=$($PSVersionTable.PSVersion))"
    & $main -Page $Page
    Write-StartupLog "Janela encerrada normalmente."
}
catch {
    $msg = $_.Exception.Message
    $where = ""
    try { $where = $_.InvocationInfo.PositionMessage } catch { }
    Write-StartupLog ("ERRO: " + $msg + " | " + $where)
    Show-StartupMessage ("O WinTunex encontrou um erro ao abrir:`n`n" + $msg + "`n`nDetalhes em: " + (Join-Path $env:LOCALAPPDATA "WinTunex\startup.log") + "`nAbra o WinTunex-Diagnostico.cmd e envie o resultado.")
    exit 1
}
