# WinTunex © 2026 Richard Cabanêz. Todos os direitos reservados. Criado e de propriedade de Richard Cabanêz (uso conforme LICENCA.txt).
# Catálogo de GPUs (NVIDIA, AMD e Intel Arc) e recomendações por família.
# O WinTunex não escreve clock/tensão/ventoinha da placa: isso é com o driver (NVIDIA App/Painel, Adrenalin).
# Aqui ele reconhece o modelo, informa o que o Windows controla (HAGS, TDR, energia, atualização de driver) e
# indica os ajustes certos para a geração da placa.

function Get-PBGpuFamilies {
    if ($null -ne $script:PBGpuFamilies) { return $script:PBGpuFamilies }
    $nvCommon = @(
        "No driver da NVIDIA (Painel de Controle > Gerenciar configurações 3D), use 'Modo de gerenciamento de energia: Preferir desempenho máximo' apenas por jogo, não global: assim a placa não fica em clock alto no desktop.",
        "Se aparecer stutter ou travamento depois de atualizar o driver, reinstale com 'Instalação limpa' marcada. Em PCs com G-SYNC/FreeSync, limite o FPS 3 abaixo da taxa do monitor.",
        "Overlays (NVIDIA App/GeForce Experience, Discord, MSI Afterburner/RTSS) e filtros podem fechar o jogo ou causar stutter: teste sem eles."
    )
    $amdCommon = @(
        "No Adrenalin, se o jogo travar ou tiver stutter, desligue Radeon Chill, Boost e Anti-Lag e reative um por vez para achar o culpado. Ao atualizar com problemas, use 'Reset de fábrica' no instalador.",
        "Mantenha o driver Adrenalin estável (não necessariamente o mais novo). O ajuste 'Windows Update não troca drivers' do WinTunex evita que o Windows sobrescreva o seu driver."
    )
    $barNote = "Resizable BAR / Smart Access Memory: se o BIOS e a CPU oferecerem, ative 'Above 4G Decoding' e 'Re-Size BAR Support' no BIOS (ganho varia por jogo)."
    $f = @{}
    $f["nv_blackwell"] = @{ Name = "NVIDIA GeForce RTX série 50 (Blackwell)"; Vendor = "NVIDIA"; Hags = "on"; HagsNote = "HAGS ligado é o recomendado; alguns jogos o exigem para o Frame Generation."
        Rec = @("game_mode", "game_dvr_off", "hags_on", "power_high", "usb_suspend_off"); Tips = @($nvCommon + $barNote + "Mantenha o driver Game Ready atualizado: recursos como DLSS e Frame Generation dependem da versão do driver e do jogo.") }
    $f["nv_ada"] = @{ Name = "NVIDIA GeForce RTX série 40 (Ada Lovelace)"; Vendor = "NVIDIA"; Hags = "on"; HagsNote = "HAGS ligado é o recomendado; alguns jogos o exigem para o Frame Generation (DLSS 3)."
        Rec = @("game_mode", "game_dvr_off", "hags_on", "power_high", "usb_suspend_off"); Tips = @($nvCommon + $barNote) }
    $f["nv_ampere"] = @{ Name = "NVIDIA GeForce RTX série 30 (Ampere)"; Vendor = "NVIDIA"; Hags = "optional"; HagsNote = "Suporta HAGS. Ligado costuma ser neutro; se houver stutter ou travamento, teste desligado (ajustes 'HAGS')."
        Rec = @("game_mode", "game_dvr_off", "power_high", "usb_suspend_off"); Tips = @($nvCommon + $barNote + "Séries 30 com pico de consumo alto: confirme se a fonte e os cabos PCIe (um cabo por conector) são adequados; reinícios sem erro de driver apontam para a fonte.") }
    $f["nv_turing"] = @{ Name = "NVIDIA GeForce RTX série 20 / GTX 16 (Turing)"; Vendor = "NVIDIA"; Hags = "optional"; HagsNote = "Suporta HAGS, com pouca diferença nesta geração. Deixe no padrão do driver."
        Rec = @("game_mode", "game_dvr_off", "power_high", "usb_suspend_off"); Tips = @($nvCommon) }
    $f["nv_pascal"] = @{ Name = "NVIDIA GeForce GTX série 10 (Pascal)"; Vendor = "NVIDIA"; Hags = "optional"; HagsNote = "Suporta HAGS, com pouco ou nenhum ganho. Deixe no padrão do driver."
        Rec = @("game_mode", "game_dvr_off", "power_high", "usb_suspend_off"); Tips = @($nvCommon + "Geração antiga: se o driver mais novo causar problema, volte para a versão anterior estável em vez de insistir.") }
    $f["amd_rdna4"] = @{ Name = "AMD Radeon RX série 9000 (RDNA 4)"; Vendor = "AMD"; Hags = "default"; HagsNote = "HAGS no padrão do driver; se houver tela preta ou travamento, teste desligado."
        Rec = @("game_mode", "game_dvr_off", "wu_exclude_drivers", "power_high", "usb_suspend_off"); Tips = @($amdCommon + $barNote) }
    $f["amd_rdna3"] = @{ Name = "AMD Radeon RX série 7000 (RDNA 3)"; Vendor = "AMD"; Hags = "default"; HagsNote = "HAGS no padrão do driver; se houver tela preta ou travamento, teste desligado."
        Rec = @("game_mode", "game_dvr_off", "wu_exclude_drivers", "power_high", "usb_suspend_off"); Tips = @($amdCommon + $barNote) }
    $f["amd_rdna2"] = @{ Name = "AMD Radeon RX série 6000 (RDNA 2)"; Vendor = "AMD"; Hags = "default"; HagsNote = "HAGS no padrão do driver; se houver tela preta ou travamento, teste desligado."
        Rec = @("game_mode", "game_dvr_off", "wu_exclude_drivers", "power_high", "usb_suspend_off"); Tips = @($amdCommon + $barNote) }
    $f["amd_rdna1"] = @{ Name = "AMD Radeon RX série 5000 (RDNA 1)"; Vendor = "AMD"; Hags = "off"; HagsNote = "HAGS é fonte conhecida de tela preta/travamento nesta geração: o mais estável é deixar desligado."
        Rec = @("hags_off", "tdr_delay", "pcie_aspm_off", "fast_startup_off", "wu_exclude_drivers", "usb_suspend_off", "game_dvr_off", "game_mode", "power_high")
        Tips = @($amdCommon + "RDNA 1 (ex.: RX 5700 XT): o undervolt/overclock estável varia muito entre placas; não existe número universal. Volte ao padrão de fábrica no Adrenalin, reteste e só então mexa em passos pequenos." + "Crash em ociosidade ou ao assistir vídeo é típico de undervolt baixo demais no estado de menor clock: suba um pouco a tensão mínima." + "Use um cabo PCIe separado para cada conector da placa (não o cabo com dois conectores em 'Y').") }
    $f["amd_gcn"] = @{ Name = "AMD Radeon Polaris / Vega / Radeon VII (GCN)"; Vendor = "AMD"; Hags = "unsupported"; HagsNote = "Esta geração não suporta HAGS: o ajuste não se aplica."
        Rec = @("game_mode", "game_dvr_off", "wu_exclude_drivers", "power_high", "usb_suspend_off"); Tips = @($amdCommon + "Geração antiga: drivers novos trazem pouco ganho; prefira uma versão estável conhecida.") }
    $f["intel_arc"] = @{ Name = "Intel Arc (Alchemist / Battlemage)"; Vendor = "Intel"; Hags = "default"; HagsNote = "HAGS no padrão do driver."
        Rec = @("game_mode", "game_dvr_off", "power_high"); Tips = @("Placas Arc dependem muito de Resizable BAR: ative 'Above 4G Decoding' e 'Re-Size BAR Support' no BIOS, ou o desempenho cai bastante.", "Mantenha o driver Intel Graphics atualizado: a maior parte do ganho de desempenho vem de atualizações de driver.") }
    $script:PBGpuFamilies = $f
    return $f
}

function Get-PBGpuCatalog {
    # Cada linha: família | memória | modelo. A ordem de busca é do nome mais longo para o mais curto
    # (assim "RTX 3060 Ti" é testado antes de "RTX 3060").
    if ($null -ne $script:PBGpuCatalog) { return $script:PBGpuCatalog }
    $lines = @(
        "nv_blackwell|32 GB|RTX 5090", "nv_blackwell|16 GB|RTX 5080", "nv_blackwell|16 GB|RTX 5070 Ti", "nv_blackwell|12 GB|RTX 5070", "nv_blackwell|8 ou 16 GB|RTX 5060 Ti", "nv_blackwell|8 GB|RTX 5060",
        "nv_ada|24 GB|RTX 4090", "nv_ada|16 GB|RTX 4080 SUPER", "nv_ada|16 GB|RTX 4080", "nv_ada|16 GB|RTX 4070 Ti SUPER", "nv_ada|12 GB|RTX 4070 Ti", "nv_ada|12 GB|RTX 4070 SUPER", "nv_ada|12 GB|RTX 4070", "nv_ada|8 ou 16 GB|RTX 4060 Ti", "nv_ada|8 GB|RTX 4060", "nv_ada|6 GB (notebook)|RTX 4050",
        "nv_ampere|24 GB|RTX 3090 Ti", "nv_ampere|24 GB|RTX 3090", "nv_ampere|12 GB|RTX 3080 Ti", "nv_ampere|10 ou 12 GB|RTX 3080", "nv_ampere|8 GB|RTX 3070 Ti", "nv_ampere|8 GB|RTX 3070", "nv_ampere|8 GB|RTX 3060 Ti", "nv_ampere|12 GB (existe versão de 8 GB)|RTX 3060", "nv_ampere|8 GB (existe versão de 6 GB)|RTX 3050",
        "nv_turing|11 GB|RTX 2080 Ti", "nv_turing|8 GB|RTX 2080 SUPER", "nv_turing|8 GB|RTX 2080", "nv_turing|8 GB|RTX 2070 SUPER", "nv_turing|8 GB|RTX 2070", "nv_turing|8 GB|RTX 2060 SUPER", "nv_turing|6 GB (existe versão de 12 GB)|RTX 2060",
        "nv_turing|6 GB|GTX 1660 Ti", "nv_turing|6 GB|GTX 1660 SUPER", "nv_turing|6 GB|GTX 1660", "nv_turing|4 GB|GTX 1650 SUPER", "nv_turing|4 GB|GTX 1650", "nv_turing|4 GB|GTX 1630",
        "nv_pascal|11 GB|GTX 1080 Ti", "nv_pascal|8 GB|GTX 1080", "nv_pascal|8 GB|GTX 1070 Ti", "nv_pascal|8 GB|GTX 1070", "nv_pascal|3 ou 6 GB|GTX 1060", "nv_pascal|4 GB|GTX 1050 Ti", "nv_pascal|2 a 4 GB|GTX 1050",
        "amd_rdna4|16 GB|RX 9070 XT", "amd_rdna4|16 GB|RX 9070", "amd_rdna4|8 ou 16 GB|RX 9060 XT",
        "amd_rdna3|24 GB|RX 7900 XTX", "amd_rdna3|20 GB|RX 7900 XT", "amd_rdna3|16 GB|RX 7900 GRE", "amd_rdna3|16 GB|RX 7800 XT", "amd_rdna3|12 GB|RX 7700 XT", "amd_rdna3|16 GB|RX 7600 XT", "amd_rdna3|8 GB|RX 7600",
        "amd_rdna2|16 GB|RX 6950 XT", "amd_rdna2|16 GB|RX 6900 XT", "amd_rdna2|16 GB|RX 6800 XT", "amd_rdna2|16 GB|RX 6800", "amd_rdna2|12 GB|RX 6750 XT", "amd_rdna2|12 GB|RX 6700 XT", "amd_rdna2|10 GB|RX 6700", "amd_rdna2|8 GB|RX 6650 XT", "amd_rdna2|8 GB|RX 6600 XT", "amd_rdna2|8 GB|RX 6600", "amd_rdna2|4 GB|RX 6500 XT", "amd_rdna2|4 GB|RX 6400",
        "amd_rdna1|8 GB|RX 5700 XT", "amd_rdna1|8 GB|RX 5700", "amd_rdna1|6 GB|RX 5600 XT", "amd_rdna1|6 GB|RX 5600", "amd_rdna1|4 ou 8 GB|RX 5500 XT",
        "amd_gcn|16 GB|Radeon VII", "amd_gcn|8 GB|RX Vega 64", "amd_gcn|8 GB|RX Vega 56", "amd_gcn|8 GB|RX 590", "amd_gcn|4 ou 8 GB|RX 580", "amd_gcn|4 ou 8 GB|RX 570", "amd_gcn|2 ou 4 GB|RX 560", "amd_gcn|4 ou 8 GB|RX 480", "amd_gcn|4 GB|RX 470",
        "intel_arc|12 GB|Arc B580", "intel_arc|10 GB|Arc B570", "intel_arc|8 ou 16 GB|Arc A770", "intel_arc|8 GB|Arc A750", "intel_arc|8 GB|Arc A580", "intel_arc|6 GB|Arc A380"
    )
    $list = @()
    foreach ($l in $lines) {
        $p = $l -split "\|"
        $tokens = @($p[2] -split "\s+" | ForEach-Object { [regex]::Escape($_) })
        $rx = "(?<![0-9A-Za-z])" + ($tokens -join "\s*") + "(?![0-9A-Za-z])"
        $list += [pscustomobject]@{ Family = $p[0]; Vram = $p[1]; Model = $p[2]; Regex = $rx }
    }
    $script:PBGpuCatalog = @($list | Sort-Object { $_.Model.Length } -Descending)
    return $script:PBGpuCatalog
}

function Find-PBGpuModel {
    # Reconhece o modelo pelo nome que o Windows informa. Devolve $null se não estiver no catálogo.
    param ([string]$Name)
    $clean = ($Name -replace "\(TM\)|\(R\)|™|®", "")
    foreach ($m in (Get-PBGpuCatalog)) {
        if ($clean -match $m.Regex) { return $m }
    }
    return $null
}

function Get-PBGpuAdvice {
    <#
    Junta, para uma GPU detectada: modelo reconhecido, memória do modelo, o que fazer com o HAGS, ajustes do WinTunex
    recomendados (só os que existem no catálogo) e dicas. O Windows informa a VRAM com teto de 4 GB (campo de 32 bits),
    por isso a memória mostrada vem do catálogo.
    #>
    param ($Gpu)
    $fam = Get-PBGpuFamilies
    $laptop = [bool]($Gpu.Name -match "Laptop|Max-Q|Mobile|Notebook")
    $m = Find-PBGpuModel -Name $Gpu.Name
    $r = [ordered]@{ Name = $Gpu.Name; Vendor = $Gpu.Vendor; Known = $false; Model = ""; Family = ""; FamilyName = ""; Vram = ""; Laptop = $laptop; HagsNote = ""; RecTweaks = @(); Tips = @() }
    $tips = New-Object System.Collections.Generic.List[string]

    if ($null -ne $m) {
        $fm = $fam[$m.Family]
        $r.Known = $true; $r.Model = $m.Model; $r.Family = $m.Family; $r.FamilyName = $fm.Name; $r.Vram = $m.Vram; $r.HagsNote = $fm.HagsNote
        $ids = @($fm.Rec)
        if ($laptop) { $ids = @($ids | Where-Object { $_ -ne "power_high" }) }
        $valid = @(); foreach ($id in $ids) { if ($null -ne (Get-PBTweakById $id)) { $valid += $id } }
        $r.RecTweaks = $valid
        foreach ($t in $fm.Tips) { $tips.Add($t) }
        $gb = 0
        if ($laptop) { $r.Vram = "varia na versão notebook" }
        elseif ($m.Vram -match "^(\d+)") { $gb = [int]$Matches[1] }
        if ($gb -gt 0 -and $gb -le 6) { $tips.Add("Memória de vídeo de $gb GB é pouca para jogos recentes: use texturas em 'Médio' e acompanhe a VRAM no Monitor (acima de ~90% causa stutter).") }
        elseif ($gb -gt 6 -and $gb -le 8) { $tips.Add("Com 8 GB, jogos recentes em 1440p/4K ou com texturas máximas podem estourar a VRAM: acompanhe a VRAM no Monitor e reduza as texturas se passar de ~90%.") }
    }
    else {
        switch ($Gpu.Vendor) {
            "NVIDIA" { foreach ($t in @("Modelo NVIDIA fora do catálogo: aplicam-se as dicas gerais abaixo.")) { $tips.Add($t) } }
            "AMD" { $tips.Add("Modelo AMD fora do catálogo (ou gráfico integrado): aplicam-se as dicas gerais abaixo.") }
            default { }
        }
        $ids = @("game_mode", "game_dvr_off")
        $valid = @(); foreach ($id in $ids) { if ($null -ne (Get-PBTweakById $id)) { $valid += $id } }
        $r.RecTweaks = $valid
    }
    if ($laptop) { $tips.Add("Notebook com GPU dedicada: em Configurações > Sistema > Tela > Elementos gráficos, defina cada jogo como 'Alto desempenho' para não rodar na GPU integrada. O plano 'Alto desempenho' não foi sugerido para não gastar bateria.") }
    $r.Tips = @($tips)
    return [pscustomobject]$r
}

function Invoke-PBGpuRecommended {
    # Aplica os ajustes recomendados para a GPU (todos com backup e desfazer). Sem -Name usa a primeira GPU dedicada.
    param ([string]$Name = "")
    $gpus = @(Get-PBGpuInfo)
    $gpu = $null
    if ($Name) { $gpu = $gpus | Where-Object { $_.Name -eq $Name } | Select-Object -First 1 }
    if ($null -eq $gpu) { $gpu = $gpus | Where-Object { $_.Vendor -in @("NVIDIA", "AMD") } | Select-Object -First 1 }
    if ($null -eq $gpu) { Write-PBLog "Nenhuma GPU NVIDIA/AMD encontrada." -Level Warn; return }
    $adv = Get-PBGpuAdvice -Gpu $gpu
    Write-PBLog ("Ajustes recomendados para {0}{1}" -f $gpu.Name, $(if ($adv.Known) { " (" + $adv.FamilyName + ")" } else { "" })) -Level Step
    Invoke-PBAutoRestorePoint -Description "WinTunex: ajustes da GPU"
    $n = 0
    foreach ($id in $adv.RecTweaks) { if (Invoke-PBTweakApply -Id $id) { $n++ } }
    Write-PBLog ("{0} de {1} ajuste(s) aplicado(s)." -f $n, @($adv.RecTweaks).Count) -Level Ok
    Add-PBJournal -Action "gpu-recommended" -Target $gpu.Name -Detail ("{0} ajustes" -f $n)
}

Export-ModuleMember -Function *
