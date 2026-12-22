# WinTunex © 2026 Richard Cabanêz. Todos os direitos reservados. Criado e de propriedade de Richard Cabanêz (uso conforme LICENCA.txt).
# Automação: manutenção mensal agendada e monitor na bandeja (inicia com o Windows).

$script:PBMaintTask = "WinTunex Manutencao Mensal"
$script:PBAgentTask = "WinTunex Monitor"

function Get-PBPowerShellExe {
    $p = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
    if (Test-Path -LiteralPath $p) { return $p }
    return "powershell.exe"
}

function Get-PBScheduleState {
    $r = [ordered]@{ Maintenance = $false; Agent = $false; NextRun = $null }
    if (-not (Test-PBWindows)) { return [pscustomobject]$r }
    try {
        $t = Get-ScheduledTask -TaskName $script:PBMaintTask -ErrorAction Stop
        $r.Maintenance = $true
        $r.NextRun = (Get-ScheduledTaskInfo -TaskName $script:PBMaintTask -ErrorAction SilentlyContinue).NextRunTime
    }
    catch { }
    try { $null = Get-ScheduledTask -TaskName $script:PBAgentTask -ErrorAction Stop; $r.Agent = $true } catch { }
    return [pscustomobject]$r
}

function Register-PBMaintenance {
    param ([int]$DayOfMonth = 1, [string]$Time = "03:00")
    $root = Get-PBRoot
    $script1 = Join-Path $root "WinTunex.Console.ps1"
    Write-PBLog "Agendando manutenção mensal (dia $DayOfMonth às $Time)" -Level Step
    if (Test-PBDryRun) { Write-PBLog "SIMULAÇÃO > Register-ScheduledTask '$($script:PBMaintTask)'" -Level Sim; return $true }
    try {
        $action = New-ScheduledTaskAction -Execute (Get-PBPowerShellExe) -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script1`" -Action Maintenance"
        # Gatilho mensal via CIM (New-ScheduledTaskTrigger não tem -Monthly no Windows PowerShell 5.1)
        $trigger = $null
        try {
            $cls = Get-CimClass -ClassName MSFT_TaskMonthlyTrigger -Namespace "Root/Microsoft/Windows/TaskScheduler" -ErrorAction Stop
            $trigger = New-CimInstance -CimClass $cls -ClientOnly -Property @{ DaysOfMonth = [uint32](1 -shl ($DayOfMonth - 1)); MonthsOfYear = [uint16]4095; StartBoundary = ((Get-Date).Date.Add([timespan]::Parse($Time))).ToString("s"); Enabled = $true }
        }
        catch { $trigger = New-ScheduledTaskTrigger -Weekly -WeeksInterval 4 -DaysOfWeek Sunday -At $Time }
        $principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
        $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 1) -Priority 7 -RunOnlyIfIdle -IdleDuration (New-TimeSpan -Minutes 5) -IdleWaitTimeout (New-TimeSpan -Hours 6)
        Register-ScheduledTask -TaskName $script:PBMaintTask -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
        Write-PBLog "Manutenção mensal agendada (limpeza segura de temporários + relatório)." -Level Ok
        Add-PBJournal -Action "schedule" -Target "maintenance"
        return $true
    }
    catch { Write-PBLog "Falha ao agendar: $($_.Exception.Message)" -Level Error; return $false }
}

function Unregister-PBMaintenance {
    Write-PBLog "Removendo manutenção mensal agendada" -Level Step
    if (Test-PBDryRun) { Write-PBLog "SIMULAÇÃO > Unregister-ScheduledTask '$($script:PBMaintTask)'" -Level Sim; return $true }
    try { Unregister-ScheduledTask -TaskName $script:PBMaintTask -Confirm:$false -ErrorAction Stop; Write-PBLog "Removida." -Level Ok; Add-PBJournal -Action "unschedule" -Target "maintenance"; return $true }
    catch { Write-PBLog "Nada a remover ou falhou: $($_.Exception.Message)" -Level Warn; return $false }
}

function Register-PBAgentStartup {
    $agent = Join-Path (Get-PBRoot) "WinTunex.Agent.ps1"
    Write-PBLog "Ativando o monitor na bandeja (inicia com o Windows)" -Level Step
    if (Test-PBDryRun) { Write-PBLog "SIMULAÇÃO > Register-ScheduledTask '$($script:PBAgentTask)' (ao entrar no Windows)" -Level Sim; return $true }
    try {
        $action = New-ScheduledTaskAction -Execute (Get-PBPowerShellExe) -Argument "-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File `"$agent`""
        $trigger = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
        $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Highest
        $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([timespan]::Zero) -Priority 7
        Register-ScheduledTask -TaskName $script:PBAgentTask -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
        Write-PBLog "Monitor ativado. Ele inicia no próximo login; para iniciar agora, use 'Iniciar monitor agora'." -Level Ok
        Add-PBJournal -Action "schedule" -Target "agent"
        return $true
    }
    catch { Write-PBLog "Falha: $($_.Exception.Message)" -Level Error; return $false }
}

function Unregister-PBAgentStartup {
    Write-PBLog "Desativando o monitor na bandeja" -Level Step
    if (Test-PBDryRun) { Write-PBLog "SIMULAÇÃO > Unregister-ScheduledTask '$($script:PBAgentTask)'" -Level Sim; return $true }
    try { Unregister-ScheduledTask -TaskName $script:PBAgentTask -Confirm:$false -ErrorAction Stop } catch { }
    Stop-PBAgent
    Add-PBJournal -Action "unschedule" -Target "agent"
    Write-PBLog "Monitor desativado." -Level Ok
    return $true
}

function Get-PBAgentStopEventName { return "Local\WinTunex.Agent.Stop" }

function Start-PBAgentNow {
    $agent = Join-Path (Get-PBRoot) "WinTunex.Agent.ps1"
    if (Test-PBDryRun) { Write-PBLog "SIMULAÇÃO > iniciar $agent" -Level Sim; return }
    Start-Process -FilePath (Get-PBPowerShellExe) -ArgumentList "-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File `"$agent`"" -WindowStyle Hidden
    Write-PBLog "Monitor iniciado (ícone perto do relógio)." -Level Ok
}

function Stop-PBAgent {
    try {
        $ev = [System.Threading.EventWaitHandle]::OpenExisting((Get-PBAgentStopEventName))
        [void]$ev.Set(); $ev.Dispose()
    }
    catch { }
}

function Invoke-PBMaintenance {
    # Manutenção sem perguntas: só o que é seguro. Roda agendada ou pelo botão.
    Write-PBLog "=== Manutenção automática ===" -Level Step
    # Só temporários com mais de 24 h. Nada de RAM, miniaturas ou cache do Windows Update (geram releitura/escrita).
    [void](Invoke-PBCleanup -Ids @("user_temp", "win_temp"))
    $dir = Get-PBSubPath "reports"
    $p = New-PBReport -Directory $dir -SkipStability
    # mantém só os 12 relatórios mais recentes
    try {
        Get-ChildItem -LiteralPath $dir -Filter "wintunex-*.*" -File | Sort-Object LastWriteTime -Descending | Select-Object -Skip 24 | Remove-Item -Force -ErrorAction SilentlyContinue
    }
    catch { }
    Add-PBJournal -Action "maintenance" -Target "auto" -Detail $p
    Write-PBLog "Manutenção concluída. Relatório: $p" -Level Ok
    return $p
}

Export-ModuleMember -Function *
