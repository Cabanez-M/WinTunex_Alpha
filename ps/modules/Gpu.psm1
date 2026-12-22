# WinTunex © 2026 Richard Cabanêz. Todos os direitos reservados. Criado e de propriedade de Richard Cabanêz (uso conforme LICENCA.txt).
# GPU: identificação (AMD/NVIDIA/Intel), diagnóstico de estabilidade a partir dos eventos do Windows e
# recomendações. O WinTunex NÃO escreve clocks/tensões da GPU: isso é feito no Radeon Software (Adrenalin), e valores
# estáveis variam de placa para placa. Aqui o foco é descobrir SE e POR QUE o PC está travando/resetando o driver.

function Get-PBGpuInfo {
    if (-not (Test-PBWindows)) { return @() }
    $list = @()
    try {
        foreach ($g in (Get-CimInstance Win32_VideoController -ErrorAction Stop)) {
            $vendor = "Outro"
            if ($g.Name -match "AMD|Radeon|ATI") { $vendor = "AMD" }
            elseif ($g.Name -match "NVIDIA|GeForce|Quadro") { $vendor = "NVIDIA" }
            elseif ($g.Name -match "Intel") { $vendor = "Intel" }
            $date = ""
            try { if ($g.DriverDate) { $date = ([datetime]$g.DriverDate).ToString("dd/MM/yyyy") } } catch { }
            $list += [pscustomobject]@{
                Name = $g.Name; Vendor = $vendor; DriverVersion = $g.DriverVersion; DriverDate = $date
                Status = $g.Status; Resolution = ("{0}x{1} @ {2} Hz" -f $g.CurrentHorizontalResolution, $g.CurrentVerticalResolution, $g.CurrentRefreshRate)
            }
        }
    }
    catch { }
    return $list
}

function Get-PBHagsState {
    $v = Get-PBRegValue -Path "HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers" -Name "HwSchMode"
    if (-not $v.Exists) { return "padrão do driver" }
    if ([int]$v.Value -eq 2) { return "ligado" }
    return "desligado"
}

function Get-PBStabilityReport {
    <#
    Lê o log do sistema e resume sinais de instabilidade nos últimos $Days dias:
      - Display 4101: driver de vídeo parou de responder e foi recuperado (TDR)
      - Kernel-Power 41: reinício inesperado (queda de energia, travamento total, BSOD sem dump)
      - WHEA-Logger 1/17/18/19/47: erros de hardware corrigidos/fatais (CPU, PCIe/GPU, RAM, undervolt/OC)
      - BugCheck 1001 (BSOD) e LiveKernelEvent 141 (GPU hang)
      - amdkmdag / amdwddmg / nvlddmkm: erros do driver de vídeo
    #>
    param ([int]$Days = 30)

    $since = (Get-Date).AddDays(-$Days)
    $r = [ordered]@{ Days = $Days; Tdr = 0; KernelPower41 = 0; Whea = 0; BugCheck = 0; GpuDriverErrors = 0; LiveKernel141 = 0; Minidumps = 0; Events = @(); Findings = @(); Score = "ok" }
    if (-not (Test-PBWindows)) { return [pscustomobject]$r }

    $events = New-Object System.Collections.Generic.List[object]
    $queries = @(
        @{ Kind = "TDR"; Filter = @{ LogName = "System"; ProviderName = "Display"; Id = 4101; StartTime = $since } },
        @{ Kind = "KernelPower41"; Filter = @{ LogName = "System"; ProviderName = "Microsoft-Windows-Kernel-Power"; Id = 41; StartTime = $since } },
        @{ Kind = "WHEA"; Filter = @{ LogName = "System"; ProviderName = "Microsoft-Windows-WHEA-Logger"; StartTime = $since } },
        @{ Kind = "BugCheck"; Filter = @{ LogName = "System"; ProviderName = "Microsoft-Windows-WER-SystemErrorReporting"; Id = 1001; StartTime = $since } },
        @{ Kind = "GpuDriver"; Filter = @{ LogName = "System"; ProviderName = @("amdkmdag", "amdwddmg", "nvlddmkm", "atikmpag"); StartTime = $since } }
    )
    foreach ($q in $queries) {
        try {
            foreach ($e in (Get-WinEvent -FilterHashtable $q.Filter -MaxEvents 300 -ErrorAction Stop)) {
                $msg = ""
                if ($e.Message) { $msg = (($e.Message -split "`r?`n")[0]).Trim() }
                $events.Add([pscustomobject]@{ Time = $e.TimeCreated; Kind = $q.Kind; Id = $e.Id; Provider = $e.ProviderName; Message = $msg })
            }
        }
        catch { }   # "Nenhum evento encontrado" também cai aqui; é o resultado bom
    }
    try {
        foreach ($e in (Get-WinEvent -FilterHashtable @{ LogName = "System"; ProviderName = "Microsoft-Windows-Kernel-LiveDump"; StartTime = $since } -MaxEvents 50 -ErrorAction Stop)) {
            $events.Add([pscustomobject]@{ Time = $e.TimeCreated; Kind = "LiveKernel141"; Id = $e.Id; Provider = $e.ProviderName; Message = "Live kernel dump (possível GPU hang)" })
        }
    }
    catch { }

    $r.Tdr = @($events | Where-Object Kind -eq "TDR").Count
    $r.KernelPower41 = @($events | Where-Object Kind -eq "KernelPower41").Count
    $r.Whea = @($events | Where-Object Kind -eq "WHEA").Count
    $r.BugCheck = @($events | Where-Object Kind -eq "BugCheck").Count
    $r.GpuDriverErrors = @($events | Where-Object Kind -eq "GpuDriver").Count
    $r.LiveKernel141 = @($events | Where-Object Kind -eq "LiveKernel141").Count
    $dumpDir = Join-Path $env:SystemRoot "Minidump"
    if (Test-Path -LiteralPath $dumpDir) { $r.Minidumps = @(Get-ChildItem -LiteralPath $dumpDir -Filter *.dmp -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -gt $since }).Count }
    $r.Events = @($events | Sort-Object Time -Descending | Select-Object -First 80)

    $f = New-Object System.Collections.Generic.List[string]
    if ($r.Tdr -gt 0) {
        $f.Add("O driver de vídeo parou de responder e foi reiniciado $($r.Tdr) vez(es) (Display 4101). É o sintoma clássico de GPU instável: overclock/undervolt agressivo, driver com problema, HAGS ou superaquecimento.")
    }
    if ($r.Whea -gt 0) {
        $f.Add("$($r.Whea) evento(s) WHEA: o hardware relatou erro (CPU, PCI Express/GPU ou memória). Com GPU em OC/undervolt, isto aponta para instabilidade elétrica — volte o perfil da placa ao padrão no Adrenalin e reteste.")
    }
    if ($r.KernelPower41 -gt 0 -and ($r.Tdr -gt 0 -or $r.Whea -gt 0 -or $r.GpuDriverErrors -gt 0)) {
        $f.Add("$($r.KernelPower41) reinício(s) inesperado(s) (Kernel-Power 41) junto com erros de GPU/hardware: o PC travou por inteiro, não só o driver. Verifique também a fonte (picos de consumo da placa) e as temperaturas.")
    }
    elseif ($r.KernelPower41 -gt 0) {
        $f.Add("$($r.KernelPower41) reinício(s) inesperado(s) (Kernel-Power 41) sem erro de GPU registrado: pode ser fonte de energia, queda de energia, superaquecimento da CPU ou desligamento manual forçado.")
    }
    if ($r.BugCheck -gt 0) { $f.Add("$($r.BugCheck) tela(s) azul(is) registrada(s). Os dumps ficam em C:\Windows\Minidump; o código de erro aparece no evento 1001 (veja a lista abaixo).") }
    if ($r.LiveKernel141 -gt 0) { $f.Add("Eventos de live kernel dump (GPU hang) detectados: o Windows recuperou o sistema de um travamento de GPU.") }
    if ($f.Count -eq 0) { $f.Add("Nenhum sinal de instabilidade de GPU/hardware nos últimos $Days dias. Se o jogo ainda fecha sozinho, o problema tende a ser do próprio jogo, de overlay (Discord/MSI/ReLive) ou de RAM/XMP.") }
    $r.Findings = @($f)

    if ($r.Tdr -gt 3 -or $r.Whea -gt 0 -or $r.BugCheck -gt 0) { $r.Score = "bad" }
    elseif ($r.Tdr -gt 0 -or $r.KernelPower41 -gt 0 -or $r.GpuDriverErrors -gt 0) { $r.Score = "warn" }
    return [pscustomobject]$r
}

function Get-PBGpuRecommendations {
    # Passos práticos, na ordem em que costumam resolver. Não prometem resultado. As dicas específicas vêm do
    # catálogo de GPUs (GpuDb) conforme o modelo detectado.
    param ($Gpus, $Report)
    $rec = New-Object System.Collections.Generic.List[string]
    if ($Report.Score -ne "ok") {
        $rec.Add("1) Volte qualquer ajuste manual de clock/tensão/limite de energia da GPU ao padrão de fábrica (Adrenalin ou MSI Afterburner) e jogue até reproduzir ou não o problema. Só reintroduza undervolt/OC depois, em passos pequenos.")
        $rec.Add("2) Aplique 'Aplicar ajustes recomendados' na página GPU (ou o perfil 'Games estável (GPU)'): HAGS/TDR/energia conforme a geração da sua placa.")
        $rec.Add("3) Se a tela pisca ou fica preta com mais de um monitor, teste o ajuste 'Desligar Multiplane Overlay (MPO)'; é uma correção conhecida para AMD e NVIDIA.")
    }
    foreach ($g in @($Gpus)) {
        try {
            $adv = Get-PBGpuAdvice -Gpu $g
            if ($adv.Known -or $adv.Tips.Count -gt 0) { foreach ($t in $adv.Tips) { if (-not $rec.Contains($t)) { $rec.Add($t) } } }
        }
        catch { }
    }
    $rec.Add("Overlays (Discord, MSI Afterburner/RTSS, ReLive, Steam) e captura de jogo podem causar fechamento do jogo: teste sem eles.")
    $rec.Add("Confirme que o XMP/DOCP da RAM está estável (MemTest86) e que a fonte entrega os picos da placa; ambos causam sintomas idênticos aos de GPU instável.")
    return @($rec)
}

Export-ModuleMember -Function *
