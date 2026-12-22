# WinTunex © 2026 Richard Cabanêz. Todos os direitos reservados. Criado e de propriedade de Richard Cabanêz (uso conforme LICENCA.txt).
#requires -Version 5.1
<#
.SYNOPSIS
    Monitor na bandeja do WinTunex: avisa quando RAM/CPU/disco/temperatura passam do limite.
    Uma única instância; "Sair" no menu do ícone (ou Stop-PBAgent) encerra.
#>
$ErrorActionPreference = "Continue"
$root = Split-Path -Parent $MyInvocation.MyCommand.Path

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
foreach ($m in @((Import-PowerShellDataFile -LiteralPath (Join-Path $root "modules\Modules.psd1")).Common)) {
    Import-Module (Join-Path $root "modules\$m.psm1") -Force -DisableNameChecking -Global
}

$null = Initialize-PBLicense   # avaliação expirada/política: ações do agente viram simulação

# O monitor nunca compete com o que você está fazendo.
try { [System.Diagnostics.Process]::GetCurrentProcess().PriorityClass = [System.Diagnostics.ProcessPriorityClass]::BelowNormal } catch { }

$created = $false
$mutex = New-Object System.Threading.Mutex($true, "Local\WinTunex.Agent", [ref]$created)
if (-not $created) { exit 0 }

$stopEvent = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::ManualReset, (Get-PBAgentStopEventName))
$script:LastAlert = @{}
$script:IconNormal = [System.Drawing.SystemIcons]::Application

$tray = New-Object System.Windows.Forms.NotifyIcon
$tray.Icon = $script:IconNormal
$tray.Text = "WinTunex"
$tray.Visible = $true

$menu = New-Object System.Windows.Forms.ContextMenuStrip
$miOpen = $menu.Items.Add("Abrir o WinTunex")
$miStatus = $menu.Items.Add("Mostrar status agora")
$miRam = $menu.Items.Add("Limpar RAM agora (igual ao RAMMap)")
[void]$menu.Items.Add("-")
$miExit = $menu.Items.Add("Sair")
$tray.ContextMenuStrip = $menu

function Show-Tip {
    param ([string]$Title, [string]$Text, [string]$Icon = "Info")
    $tray.BalloonTipTitle = $Title; $tray.BalloonTipText = $Text; $tray.BalloonTipIcon = $Icon
    $tray.ShowBalloonTip(6000)
}

function Test-AlertDue {
    param ([string]$Key, [int]$Minutes = 15)
    if ($script:LastAlert.ContainsKey($Key) -and ((Get-Date) - $script:LastAlert[$Key]).TotalMinutes -lt $Minutes) { return $false }
    $script:LastAlert[$Key] = Get-Date
    return $true
}

$miOpen.Add_Click({ Start-Process -FilePath (Join-Path $root "WinTunex.cmd") })
$miStatus.Add_Click({
        $s = Get-PBSnapshot -NoProcesses -NoGpu
        Show-Tip "WinTunex" ("CPU {0}% · RAM {1}% · Disco {2}%" -f $s.Cpu, $s.RamPercent, $s.Disk)
    })
$miRam.Add_Click({
        $g = [double](Invoke-PBRamClean)
        if ($g -gt 0) { Show-Tip "WinTunex" ("RAM liberada: {0}" -f (Format-PBBytes $g)) }
        else { Show-Tip "WinTunex" "Limpeza feita (estilo RAMMap); a RAM livre não aumentou de forma medível." }
    })
$script:Exiting = $false
$miExit.Add_Click({ $script:Exiting = $true; [System.Windows.Forms.Application]::Exit() })
$tray.Add_DoubleClick({ Start-Process -FilePath (Join-Path $root "WinTunex.cmd") })

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 30000
$timer.Add_Tick({
        if ($stopEvent.WaitOne(0)) { [System.Windows.Forms.Application]::Exit(); return }
        try {
            $s = Get-PBSnapshot -NoProcesses -NoGpu
            $tray.Text = ("WinTunex - CPU {0}% RAM {1}%" -f $s.Cpu, $s.RamPercent)
            foreach ($a in (Test-PBSnapshotAlerts -Snap $s)) {
                if (Test-AlertDue $a 15) { Show-Tip "WinTunex" $a "Warning" }
            }
            # vigia de standby em jogo (opt-in nas configurações; só age com jogo aberto, RAM <= 16 GB e pouca RAM livre)
            $gw = Invoke-PBStandbyWatchTick
            if ($gw) { Show-Tip "WinTunex" $gw }
            # disco do Windows quase cheio
            $d = New-Object System.IO.DriveInfo($env:SystemDrive)
            if ($d.IsReady -and $d.AvailableFreeSpace -lt 10GB -and (Test-AlertDue "disk-space" 240)) {
                Show-Tip "WinTunex" ("Pouco espaço em {0}: {1} livres. Abra Limpeza." -f $env:SystemDrive, (Format-PBBytes $d.AvailableFreeSpace)) "Warning"
            }
        }
        catch { }
    })
$timer.Start()

try { [System.Windows.Forms.Application]::Run() }
finally {
    $timer.Stop(); $tray.Visible = $false; $tray.Dispose()
    try { $mutex.ReleaseMutex() } catch { }
    $mutex.Dispose(); $stopEvent.Dispose()
}
