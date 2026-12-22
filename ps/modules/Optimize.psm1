# WinTunex © 2026 Richard Cabanêz. Todos os direitos reservados. Criado e de propriedade de Richard Cabanêz (uso conforme LICENCA.txt).
# Otimização inteligente: uma ação só que faz apenas o que compensa naquele momento.
#  1) mede (saúde, RAM, programas na inicialização, ajustes recomendados ainda não aplicados);
#  2) limpa temporários antigos (sempre seguro);
#  3) libera o cache de RAM só se a memória livre estiver baixa (Test-PBMemoryCleanupUseful);
#  4) opcionalmente aplica os ajustes "básicos" de risco Seguro (todos reversíveis, com backup).
# Nada aqui reduz working set, grava a lista modificada ou liga proteção do sistema.

# Histórico das otimizações reais (simulações não entram): permite mostrar "primeira nota -> agora" mesmo depois de várias execuções.
function Get-PBOptimizeHistory {
    $d = Read-PBJson -Path (Join-Path (Get-PBDataPath) "optimize-history.json")
    if ($null -eq $d -or $null -eq $d.runs) { return @() }
    return @($d.runs)
}

function Add-PBOptimizeRun {
    param ([int]$Before, [int]$After, [double]$Freed, [int]$Applied)
    try {
        $runs = New-Object System.Collections.ArrayList
        foreach ($r in (Get-PBOptimizeHistory)) { [void]$runs.Add([ordered]@{ when = [string]$r.when; before = [int]$r.before; after = [int]$r.after; freed = [double]$r.freed; applied = [int]$r.applied }) }
        [void]$runs.Add([ordered]@{ when = (Get-Date).ToString("s"); before = $Before; after = $After; freed = $Freed; applied = $Applied })
        while ($runs.Count -gt 30) { $runs.RemoveAt(0) }
        Save-PBJson -Path (Join-Path (Get-PBDataPath) "optimize-history.json") -Data ([ordered]@{ runs = @($runs.ToArray()) })
    }
    catch { Write-PBLog ("Não consegui gravar o histórico de otimizações: {0}" -f $_.Exception.Message) -Level Warn }
}

function Get-PBBaselineTweakIds {
    # Só ajustes de risco Seguro, sem reinício, que ajudam em qualquer PC.
    return @("game_mode", "game_dvr_off", "bg_apps_off", "startup_delay_off", "ntfs_lastaccess_off", "delivery_opt_off", "ads_off", "tips_off", "edge_boost_off", "wu_no_autoreboot")
}

function Get-PBOptimizeAdvice {
    # Lê o estado atual e devolve o que ainda vale a pena fazer. Barato: sem processos externos além dos já em cache.
    $adv = [ordered]@{ Pending = @(); StartupHeavy = 0; MemoryNote = ""; Hibernate = $false }
    try {
        $store = Get-PBBackupStore
        $pending = @()
        foreach ($id in (Get-PBBaselineTweakIds)) {
            $t = Get-PBTweakById $id
            if ($null -ne $t -and (Get-PBTweakState -Tweak $t -Store $store) -ne "Applied") { $pending += $id }
        }
        $adv.Pending = @($pending)
    }
    catch { }
    try { $adv.StartupHeavy = @(Get-PBStartupItems | Where-Object { $_.Enabled }).Count } catch { }
    try {
        $why = Test-PBMemoryCleanupUseful -Info (Get-PBMemoryInfo)
        if ($null -ne $why) { $adv.MemoryNote = [string]$why }
    }
    catch { }
    try { $adv.Hibernate = (Get-PBHibernateEnabled) } catch { }
    return [pscustomobject]$adv
}

function Invoke-PBSmartOptimize {
    param ([switch]$ApplyBaseline)

    Write-PBLog "=== Otimizar agora ===" -Level Step
    if (Test-PBDryRun) { Write-PBLog "MODO SIMULAÇÃO: nada será alterado." -Level Sim }

    Write-PBProgress -Percent 5 -Text "Medindo"
    $checks = Get-PBHealthChecks
    $before = Get-PBHealthScore $checks
    Write-PBLog ("Nota de saúde antes: {0}/100 ({1})" -f $before.Score, $before.Grade) -Level Info

    Write-PBProgress -Percent 25 -Text "Limpando temporários"
    $freed = [double](Invoke-PBCleanup -Ids @("user_temp", "win_temp") | Select-Object -Last 1)

    Write-PBProgress -Percent 55 -Text "Memória"
    $memFreed = 0.0
    $info = Get-PBMemoryInfo
    $why = Test-PBMemoryCleanupUseful -Info $info
    if ($null -eq $why) { [void](Invoke-PBMemoryCleanup -Level Light) }
    else { Write-PBLog $why -Level Info }

    $applied = 0
    if ($ApplyBaseline) {
        Write-PBProgress -Percent 70 -Text "Ajustes básicos"
        $adv = Get-PBOptimizeAdvice
        $n = 0
        foreach ($id in $adv.Pending) {
            $n++
            if (Invoke-PBTweakApply -Id $id) { $applied++ }
        }
        if ($adv.Pending.Count -eq 0) { Write-PBLog "Os ajustes básicos já estavam todos aplicados." -Level Info }
    }

    Write-PBProgress -Percent 90 -Text "Conferindo"
    Clear-PBStateCache
    $advice = Get-PBOptimizeAdvice
    $afterChecks = Get-PBHealthChecks
    $after = Get-PBHealthScore $afterChecks
    Write-PBData -Name health -Object $afterChecks

    # O que de fato mudou na nota, item por item (antes -> depois), e o que ainda desconta e esta rotina não altera.
    $changes = @()
    foreach ($a in @($afterChecks)) {
        $b = @($checks | Where-Object { $_.Id -eq $a.Id }) | Select-Object -First 1
        if ($null -eq $b) { continue }
        $pb = 0.0; if ($null -ne $b.Penalty) { $pb = [double]$b.Penalty }
        $pa = 0.0; if ($null -ne $a.Penalty) { $pa = [double]$a.Penalty }
        if ([math]::Abs($pb - $pa) -ge 0.1) { $changes += [pscustomobject]@{ Name = $a.Name; From = $pb; To = $pa } }
    }
    $first = $null; $firstWhen = ""; $runCount = 0
    if (-not (Test-PBDryRun)) { Add-PBOptimizeRun -Before $before.Score -After $after.Score -Freed $freed -Applied $applied }
    $hist = @(Get-PBOptimizeHistory)
    $runCount = $hist.Count
    if ($runCount -gt 0) { $first = [int]$hist[0].before; $firstWhen = [string]$hist[0].when }

    $result = [pscustomobject]@{
        ScoreBefore = $before.Score; ScoreAfter = $after.Score; Grade = $after.Grade
        Changes = @($changes); Remaining = @($after.Breakdown); Unmeasured = @($after.Unmeasured)
        FirstScore = $first; FirstWhen = $firstWhen; RunCount = $runCount; When = (Get-Date).ToString("s")
        FreedBytes = $freed; AppliedTweaks = $applied
        PendingTweaks = @($advice.Pending); StartupEnabled = $advice.StartupHeavy; MemoryNote = $advice.MemoryNote
        DryRun = [bool](Test-PBDryRun)
    }
    Write-PBData -Name "optimize" -Object $result
    Write-PBProgress -Percent 100 -Text "Concluído"

    $verb = if (Test-PBDryRun) { "poderia liberar" } else { "liberado" }
    Write-PBLog ("Resultado: {0} {1}; nota {2} -> {3}/100." -f $verb, (Format-PBBytes $freed), $before.Score, $after.Score) -Level Ok
    foreach ($ch in $changes) { Write-PBLog ("  {0}: -{1} -> -{2} ponto(s)" -f $ch.Name, $ch.From, $ch.To) -Level Info }
    if ($before.Score -eq $after.Score) {
        Write-PBLog "A nota não mudou: a otimização limpa temporários, libera cache de RAM quando compensa e aplica ajustes básicos. Ela não altera os itens que ainda descontam pontos:" -Level Info
        foreach ($rm in @($after.Breakdown) | Select-Object -First 5) { Write-PBLog ("  -{0}  {1}" -f $rm.Lost, $rm.Name) -Level Info }
    }
    if ($advice.Pending.Count -gt 0 -and -not $ApplyBaseline) {
        Write-PBLog ("Ainda há {0} ajuste(s) básico(s) seguros para aplicar (use 'Otimizar + ajustes básicos')." -f $advice.Pending.Count) -Level Info
    }
    if ($advice.StartupEnabled -gt 12) {
        Write-PBLog ("Há {0} programas iniciando com o Windows: revise na página Inicialização." -f $advice.StartupEnabled) -Level Warn
    }
    Add-PBJournal -Action "optimize" -Target $(if ($ApplyBaseline) { "baseline" } else { "light" }) -Detail ("{0} / {1} ajustes" -f (Format-PBBytes $freed), $applied)
    return $result
}

Export-ModuleMember -Function *
