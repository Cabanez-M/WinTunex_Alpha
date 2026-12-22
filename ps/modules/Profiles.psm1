# WinTunex © 2026 Richard Cabanêz. Todos os direitos reservados. Criado e de propriedade de Richard Cabanêz (uso conforme LICENCA.txt).
# Perfis: conjuntos de ajustes aplicados/desfeitos com um clique. Tudo passa por Tweaks.psm1, então
# cada perfil é reversível e respeita o modo simulação.

function Get-PBGameTweakIds {
    return @("game_mode", "game_dvr_off", "fullscreen_opt_off", "mmcss_games", "mouse_accel_off", "power_high", "pcie_aspm_off", "transparency_off", "bg_apps_off", "animations_off", "usb_suspend_off", "wifi_power_max", "cpu_parking_off", "network_throttle_off", "timer_res_global", "dxgi_flip_model")
}

function Get-PBProfileCatalog {
    return @(
        [pscustomobject]@{
            Id = "games"; Name = "Games"; Icon = "🎮"
            Description = "Máximo desempenho: Modo de Jogo, sem captura em segundo plano, prioridade multimídia e de rede, mouse 1:1, plano Alto desempenho, sem suspensão de USB/Wi-Fi e núcleos sempre ativos, ASPM do PCIe desligado e visual leve."
            Apply = @("game_mode", "game_dvr_off", "fullscreen_opt_off", "mmcss_games", "network_throttle_off", "mouse_accel_off", "power_high", "usb_suspend_off", "wifi_power_max", "cpu_parking_off", "pcie_aspm_off", "transparency_off", "bg_apps_off", "timer_res_global", "dxgi_flip_model")
            Revert = @(); TrimMemory = $false
        }
        [pscustomobject]@{
            Id = "games_stable"; Name = "Games estável (GPU)"; Icon = "🛡️"
            Description = "Foco em eliminar crashes/tela preta (ex.: RX 5700 XT com OC/undervolt): HAGS desligado, TDR ampliado, ASPM desligado, inicialização rápida desligada, Windows Update sem trocar o driver de vídeo, USB sem suspensão, sem captura de jogo, plano Alto desempenho."
            Apply = @("hags_off", "tdr_delay", "pcie_aspm_off", "fast_startup_off", "wu_exclude_drivers", "usb_suspend_off", "game_dvr_off", "game_mode", "power_high")
            Revert = @(); TrimMemory = $false
        }
        [pscustomobject]@{
            Id = "work"; Name = "Trabalho"; Icon = "💼"
            Description = "Equilíbrio: plano Equilibrado, sem anúncios/dicas, extensões de arquivo visíveis, pesquisa local no Iniciar, sem reinício automático do Windows Update; desfaz os ajustes específicos de jogo."
            Apply = @("power_balanced", "ads_off", "tips_off", "show_extensions", "search_web_off", "wu_no_autoreboot")
            Revert = @("game_mode", "game_dvr_off", "fullscreen_opt_off", "mmcss_games", "network_throttle_off", "mouse_accel_off", "pcie_aspm_off", "usb_suspend_off", "wifi_power_max", "cpu_parking_off", "timer_res_global", "dxgi_flip_model"); TrimMemory = $false
        }
        [pscustomobject]@{
            Id = "economy"; Name = "Economia"; Icon = "🔋"
            Description = "Menos consumo e calor: plano Economia, apps em segundo plano bloqueados, transparência e animações reduzidas, Widgets e Edge em segundo plano desligados."
            Apply = @("power_saver", "bg_apps_off", "transparency_off", "animations_off", "delivery_opt_off", "widgets_off", "edge_boost_off")
            Revert = @("mmcss_games", "pcie_aspm_off", "usb_suspend_off", "wifi_power_max", "cpu_parking_off", "timer_res_global", "dxgi_flip_model"); TrimMemory = $false
        }
        [pscustomobject]@{
            Id = "default"; Name = "Padrão do Windows"; Icon = "↩️"
            Description = "Desfaz TUDO o que o WinTunex aplicou e devolve cada valor original."
            Apply = @(); Revert = @("*"); TrimMemory = $false
        }
    )
}

function Get-PBProfileById {
    param ([string]$Id)
    foreach ($p in (Get-PBProfileCatalog)) { if ($p.Id -eq $Id) { return $p } }
    return $null
}

function Get-PBProfileStatus {
    # Percentual dos ajustes do perfil que estão aplicados.
    param ([Parameter(Mandatory)]$Profile, $Store = $null)
    if ($Profile.Apply.Count -eq 0) {
        if ($null -eq $Store) { $Store = Get-PBBackupStore }
        return [pscustomobject]@{ Applied = 0; Total = 0; Percent = 0; Active = ($Store.Count -eq 0) }
    }
    if ($null -eq $Store) { $Store = Get-PBBackupStore }
    $n = 0
    foreach ($id in $Profile.Apply) {
        $t = Get-PBTweakById $id
        if ($null -ne $t -and (Get-PBTweakState -Tweak $t -Store $Store) -eq "Applied") { $n++ }
    }
    $total = $Profile.Apply.Count
    return [pscustomobject]@{ Applied = $n; Total = $total; Percent = [int](100 * $n / $total); Active = ($n -eq $total) }
}

function Invoke-PBProfileApply {
    param ([Parameter(Mandatory)][string]$Id, [switch]$SkipRestorePoint)

    $p = Get-PBProfileById $Id
    if ($null -eq $p) { Write-PBLog "Perfil desconhecido: $Id" -Level Error; return $false }

    Write-PBLog "=== Perfil: $($p.Name) ===" -Level Step
    Write-PBLog $p.Description -Level Info
    if (Test-PBDryRun) { Write-PBLog "MODO SIMULAÇÃO: nada será alterado." -Level Sim }

    if ($p.Id -eq "default") {
        return (Invoke-PBRevertAll)
    }

    if (-not $SkipRestorePoint) { Invoke-PBAutoRestorePoint -Description "WinTunex: perfil $($p.Name)" }

    $ok = $true
    $steps = @($p.Revert | Where-Object { $_ -ne "*" }) + @($p.Apply)
    $i = 0
    foreach ($tid in @($p.Revert | Where-Object { $_ -ne "*" })) {
        $i++
        Write-PBProgress -Percent ([int](100 * $i / $steps.Count)) -Text $tid
        if (-not (Invoke-PBTweakRevert -Id $tid)) { $ok = $false }
    }
    foreach ($tid in $p.Apply) {
        $i++
        Write-PBProgress -Percent ([int](100 * $i / $steps.Count)) -Text $tid
        if (-not (Invoke-PBTweakApply -Id $tid)) { $ok = $false }
    }


    Add-PBJournal -Action "profile" -Target $p.Id -Detail $p.Name -Result $(if ($ok) { "ok" } else { "partial" })
    if ($ok) { Write-PBLog "Perfil '$($p.Name)' aplicado." -Level Ok } else { Write-PBLog "Perfil '$($p.Name)' aplicado com ressalvas (veja o log)." -Level Warn }
    return $ok
}

Export-ModuleMember -Function *
