# WinTunex © 2026 Richard Cabanêz. Todos os direitos reservados. Criado e de propriedade de Richard Cabanêz (uso conforme LICENCA.txt).
# Ajustes reversíveis orientados a dados.
# Cada ajuste é uma lista de "passos" (registro, serviço, plano de energia, configuração de energia). Antes de mudar,
# o valor original de cada passo é gravado em backups.json; desfazer devolve exatamente o que estava lá (inclusive
# "o valor não existia"). Em modo simulação (dry-run) nada é gravado nem alterado.

$script:PBCatalog = $null

# ---------------------------------------------------------------------------
# Construtores de passos
# ---------------------------------------------------------------------------

function New-PBRegStep {
    param ([string]$Path, [string]$Name, $Value, [string]$Kind = "DWord")
    return @{ Type = "Registry"; Path = $Path; Name = $Name; Value = $Value; Kind = $Kind }
}

function New-PBServiceStep {
    param ([string]$Name, [string]$StartType = "Disabled")
    return @{ Type = "Service"; Name = $Name; StartType = $StartType }
}

function New-PBPlanStep {
    param ([string]$Guid)
    return @{ Type = "PowerPlan"; Guid = $Guid }
}

function New-PBPowerSettingStep {
    param ([string]$Sub, [string]$Setting, [int]$Ac, [int]$Dc = -1)
    return @{ Type = "PowerSetting"; Sub = $Sub; Setting = $Setting; Ac = $Ac; Dc = $Dc }
}

function New-PBDnsStep {
    param ([string[]]$Servers)
    return @{ Type = "Dns"; Servers = @($Servers) }
}

function New-PBHibernateStep {
    param ([bool]$Enabled = $false)
    return @{ Type = "Hibernate"; Enabled = $Enabled }
}

function New-PBBcdStep {
    # Valor do BCD (bcdedit /set). Só nomes fora da lista negra (ver $script:PBBcdDenied).
    param ([string]$Name, [string]$Value)
    return @{ Type = "Bcdedit"; Name = $Name; Value = $Value }
}

function New-PBRegListStep {
    # Uma chave "Nome=Valor;" dentro de um valor de texto do registro com lista separada por ";" (ex.: DirectXUserGlobalSettings).
    # Mexe SÓ nessa chave e preserva as demais (VRR, Auto HDR...), ao aplicar e ao desfazer.
    param ([string]$Path, [string]$Name, [string]$Key, [string]$Value)
    return @{ Type = "RegList"; Path = $Path; Name = $Name; Key = $Key; Value = $Value }
}

# Flags do BCD que NUNCA são gravadas: causam stutter/instabilidade moderna e anti-cheats (Vanguard, EAC, BattlEye) os rejeitam.
$script:PBBcdDenied = @("useplatformclock", "useplatformtick", "disabledynamictick", "tscsyncpolicy", "testsigning", "nointegritychecks", "nx", "loadoptions", "debug")

function New-PBTweak {
    param (
        [string]$Id, [string]$Name, [string]$Category, [string]$Description,
        [string]$Risk = "Seguro", [bool]$Reboot = $false, [string]$Group = "", [object[]]$Steps
    )
    return [pscustomobject]@{
        Id = $Id; Name = $Name; Category = $Category; Description = $Description
        Risk = $Risk; Reboot = $Reboot; Group = $Group; Steps = @($Steps)
    }
}

# ---------------------------------------------------------------------------
# Catálogo
# ---------------------------------------------------------------------------

function Get-PBGpuPciIds {
    # IDs PnP (PCI\VEN_...) das GPUs NVIDIA/AMD ativas, para o ajuste de modo MSI.
    if (-not (Test-PBWindows)) { return @() }
    $ids = @()
    try {
        foreach ($g in @(Get-CimInstance Win32_VideoController -ErrorAction Stop)) {
            $id = [string]$g.PNPDeviceID
            if ($id -like "PCI\*" -and ([string]$g.Name) -match "NVIDIA|GeForce|AMD|Radeon") { $ids += $id }
        }
    }
    catch { }
    return @($ids)
}

function Get-PBTweakCatalog {
    if ($null -ne $script:PBCatalog) { return $script:PBCatalog }

    $hklmGfx = "HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers"
    $mm = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile"
    $gcs = "HKCU:\System\GameConfigStore"
    $cdm = "HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"
    $personalize = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"

    $c = New-Object System.Collections.Generic.List[object]

    # --- Jogos -------------------------------------------------------------------------------------------------
    $c.Add((New-PBTweak -Id "game_mode" -Name "Modo de Jogo do Windows ligado" -Category "Jogos" `
            -Description "Prioriza o jogo em primeiro plano e evita que o Windows Update instale drivers/reinicie durante a partida." `
            -Steps @(
                (New-PBRegStep "HKCU:\Software\Microsoft\GameBar" "AutoGameModeEnabled" 1),
                (New-PBRegStep "HKCU:\Software\Microsoft\GameBar" "AllowAutoGameMode" 1))))

    $c.Add((New-PBTweak -Id "game_dvr_off" -Name "Desligar Game DVR / captura em segundo plano" -Category "Jogos" `
            -Description "A gravação em segundo plano consome GPU/disco e é fonte conhecida de stutter e travamentos. Não afeta o Radeon ReLive/Adrenalin." `
            -Steps @(
                (New-PBRegStep $gcs "GameDVR_Enabled" 0),
                (New-PBRegStep "HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR" "AppCaptureEnabled" 0),
                (New-PBRegStep "HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR" "AllowGameDVR" 0))))

    $c.Add((New-PBTweak -Id "fullscreen_opt_off" -Name "Desativar otimizações de tela cheia" -Category "Jogos" -Risk "Moderado" `
            -Description "Faz jogos em tela cheia usarem o modo exclusivo real. Em alguns jogos reduz input lag; em outros não muda nada." `
            -Steps @(
                (New-PBRegStep $gcs "GameDVR_FSEBehaviorMode" 2),
                (New-PBRegStep $gcs "GameDVR_HonorUserFSEBehaviorMode" 1),
                (New-PBRegStep $gcs "GameDVR_FSEBehavior" 2),
                (New-PBRegStep $gcs "GameDVR_DXGIHonorFSEWindowsCompatible" 1))))

    $c.Add((New-PBTweak -Id "mmcss_games" -Name "Prioridade de multimídia para jogos (MMCSS)" -Category "Jogos" `
            -Description "Eleva a prioridade de CPU/GPU da tarefa 'Games' no agendador multimídia e reduz a reserva para tarefas de fundo." `
            -Steps @(
                (New-PBRegStep "$mm\Tasks\Games" "GPU Priority" 8),
                (New-PBRegStep "$mm\Tasks\Games" "Priority" 6),
                (New-PBRegStep "$mm\Tasks\Games" "Scheduling Category" "High" "String"),
                (New-PBRegStep "$mm\Tasks\Games" "SFIO Priority" "High" "String"),
                (New-PBRegStep $mm "SystemResponsiveness" 10))))

    $c.Add((New-PBTweak -Id "mouse_accel_off" -Name "Desligar aceleração do mouse" -Category "Jogos" -Reboot $true `
            -Description "Remove 'Aprimorar precisão do ponteiro': movimento 1:1, melhor para mira. Vale após sair e entrar no Windows." `
            -Steps @(
                (New-PBRegStep "HKCU:\Control Panel\Mouse" "MouseSpeed" "0" "String"),
                (New-PBRegStep "HKCU:\Control Panel\Mouse" "MouseThreshold1" "0" "String"),
                (New-PBRegStep "HKCU:\Control Panel\Mouse" "MouseThreshold2" "0" "String"))))

    # --- GPU / estabilidade ------------------------------------------------------------------------------------
    $c.Add((New-PBTweak -Id "hags_on" -Name "Ligar agendamento de GPU acelerado por hardware (HAGS)" -Category "GPU e estabilidade" -Risk "Moderado" -Reboot $true -Group "hags" `
            -Description "Recomendado para NVIDIA RTX série 40/50 (alguns jogos o pedem para o Frame Generation) e opcional nas séries 20/30 e AMD recentes. Se houver tela preta/travamento, use 'Desligar HAGS'. Exclusivo com ele." `
            -Steps @((New-PBRegStep $hklmGfx "HwSchMode" 2))))

    $c.Add((New-PBTweak -Id "hags_off" -Name "Desligar agendamento de GPU acelerado por hardware (HAGS)" -Category "GPU e estabilidade" -Risk "Moderado" -Reboot $true -Group "hags" `
            -Description "HAGS é fonte frequente de crashes/tela preta em algumas combinações de driver AMD. Desligar é o estado mais estável; pode custar poucos FPS em alguns jogos." `
            -Steps @((New-PBRegStep $hklmGfx "HwSchMode" 1))))

    $c.Add((New-PBTweak -Id "mpo_off" -Name "Desligar Multiplane Overlay (MPO) do Windows" -Category "GPU e estabilidade" -Risk "Moderado" -Reboot $true `
            -Description "Correção conhecida (AMD e NVIDIA) para piscadas, tela preta e travamentos com vários monitores ou ao reproduzir vídeo/jogar em janela. Pode aumentar um pouco o uso de GPU em vídeo. Reinicie depois." `
            -Steps @((New-PBRegStep "HKLM:\SOFTWARE\Microsoft\Windows\Dwm" "OverlayTestMode" 5))))

    $c.Add((New-PBTweak -Id "tdr_delay" -Name "Aumentar o tempo limite de resposta da GPU (TDR)" -Category "GPU e estabilidade" -Risk "Moderado" -Reboot $true `
            -Description "Dá 8 s (padrão: 2 s) para a GPU responder antes de o Windows reiniciar o driver. Evita resets por picos de carga; NÃO corrige instabilidade causada por overclock/undervolt." `
            -Steps @(
                (New-PBRegStep $hklmGfx "TdrDelay" 8),
                (New-PBRegStep $hklmGfx "TdrDdiDelay" 10))))

    $c.Add((New-PBTweak -Id "pcie_aspm_off" -Name "Desligar economia de energia do link PCI Express (ASPM)" -Category "GPU e estabilidade" `
            -Description "Impede o link da GPU de entrar em estados de baixo consumo durante o uso; remove uma causa de travamentos e picos de latência." `
            -Steps @((New-PBPowerSettingStep "501a4d13-42af-4429-9fd1-a8218c268e20" "ee12f906-d277-404b-b6da-e5fa1a576df5" 0 0))))

    $c.Add((New-PBTweak -Id "fast_startup_off" -Name "Desligar inicialização rápida" -Category "GPU e estabilidade" -Reboot $true `
            -Description "A inicialização rápida guarda o estado do kernel/drivers entre desligamentos; desligar garante driver de vídeo limpo a cada boot e corrige muitos problemas de 'só funciona após reiniciar'." `
            -Steps @((New-PBRegStep "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power" "HiberbootEnabled" 0))))

    # --- Energia (mutuamente exclusivos) ---------------------------------------------------------------------
    $c.Add((New-PBTweak -Id "power_high" -Name "Plano de energia: Alto desempenho" -Category "Energia" -Group "powerplan" `
            -Description "Mantém clocks de CPU altos e sem estacionamento de núcleos. Maior consumo e calor." `
            -Steps @((New-PBPlanStep "8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c"))))
    $c.Add((New-PBTweak -Id "power_balanced" -Name "Plano de energia: Equilibrado" -Category "Energia" -Group "powerplan" `
            -Description "Padrão do Windows; bom para trabalho e uso misto." `
            -Steps @((New-PBPlanStep "381b4222-f694-41f0-9685-ff5bb260df2e"))))
    $c.Add((New-PBTweak -Id "power_saver" -Name "Plano de energia: Economia" -Category "Energia" -Group "powerplan" `
            -Description "Limita desempenho para poupar bateria/energia." `
            -Steps @((New-PBPlanStep "a1841308-3541-4fab-bc81-f71556f20b4a"))))

    # --- Desempenho ----------------------------------------------------------------------------------------------
    $c.Add((New-PBTweak -Id "bg_apps_off" -Name "Impedir apps da Microsoft Store em segundo plano" -Category "Desempenho" `
            -Description "Apps UWP deixam de rodar escondidos consumindo CPU, rede e bateria." `
            -Steps @((New-PBRegStep "HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications" "GlobalUserDisabled" 1))))

    $c.Add((New-PBTweak -Id "startup_delay_off" -Name "Remover atraso artificial dos programas de inicialização" -Category "Desempenho" `
            -Description "O Windows espera cerca de 10 s antes de iniciar os programas do usuário; isto zera a espera." `
            -Steps @((New-PBRegStep "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Serialize" "StartupDelayInMSec" 0))))

    $c.Add((New-PBTweak -Id "ntfs_lastaccess_off" -Name "Parar de gravar 'último acesso' em cada arquivo (NTFS)" -Category "Desempenho" -Reboot $true `
            -Description "Reduz escritas em disco ao ler arquivos. Sem efeito visível, exceto alguns programas de backup que usam o último acesso." `
            -Steps @((New-PBRegStep "HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem" "NtfsDisableLastAccessUpdate" 1))))

    $c.Add((New-PBTweak -Id "sysmain_off" -Name "Desativar o SysMain (Superfetch)" -Category "Desempenho" -Risk "Moderado" `
            -Description "Útil em SSD (o pré-carregamento quase não ajuda e gera I/O). Em HDD, deixe ligado." `
            -Steps @((New-PBServiceStep "SysMain" "Disabled"))))

    $c.Add((New-PBTweak -Id "delivery_opt_off" -Name "Desligar compartilhamento de atualizações (Otimização de Entrega)" -Category "Desempenho" `
            -Description "O PC deixa de enviar partes de atualizações do Windows a outros computadores pela internet." `
            -Steps @((New-PBRegStep "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DeliveryOptimization\Config" "DODownloadMode" 0))))

    # --- Visual --------------------------------------------------------------------------------------------------
    $c.Add((New-PBTweak -Id "transparency_off" -Name "Desligar transparência do Windows" -Category "Visual" `
            -Description "Menos carga na GPU/iGPU; visual um pouco mais sólido." `
            -Steps @((New-PBRegStep $personalize "EnableTransparency" 0))))

    $c.Add((New-PBTweak -Id "animations_off" -Name "Reduzir animações de janelas e da barra de tarefas" -Category "Visual" -Reboot $true `
            -Description "Janelas abrem/fecham sem animação; interface com sensação mais rápida." `
            -Steps @(
                (New-PBRegStep "HKCU:\Control Panel\Desktop\WindowMetrics" "MinAnimate" "0" "String"),
                (New-PBRegStep "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" "TaskbarAnimations" 0),
                (New-PBRegStep "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects" "VisualFXSetting" 3))))

    # --- Privacidade / ruído ---------------------------------------------------------------------------------
    $c.Add((New-PBTweak -Id "ads_off" -Name "Desligar ID de publicidade e sugestões" -Category "Privacidade" `
            -Description "Remove ID de publicidade, sugestões no Iniciar e instalação silenciosa de apps promovidos." `
            -Steps @(
                (New-PBRegStep "HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo" "Enabled" 0),
                (New-PBRegStep $cdm "SystemPaneSuggestionsEnabled" 0),
                (New-PBRegStep $cdm "SilentInstalledAppsEnabled" 0),
                (New-PBRegStep $cdm "SoftLandingEnabled" 0))))

    $c.Add((New-PBTweak -Id "tips_off" -Name "Desligar dicas e notificações de 'sugestões' do Windows" -Category "Privacidade" `
            -Description "Remove notificações de dicas, 'aproveite ao máximo o Windows' e anúncios na tela de bloqueio." `
            -Steps @(
                (New-PBRegStep $cdm "SubscribedContent-338389Enabled" 0),
                (New-PBRegStep $cdm "SubscribedContent-310093Enabled" 0),
                (New-PBRegStep $cdm "SubscribedContent-338387Enabled" 0),
                (New-PBRegStep "HKCU:\Software\Microsoft\Windows\CurrentVersion\UserProfile Engagement" "ScoobeSystemSettingEnabled" 0))))

    $c.Add((New-PBTweak -Id "telemetry_min" -Name "Reduzir telemetria ao mínimo permitido" -Category "Privacidade" -Risk "Moderado" `
            -Description "Define coleta mínima e desativa o serviço DiagTrack. Em edições Home/Pro o mínimo é 'Necessário'." `
            -Steps @(
                (New-PBRegStep "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection" "AllowTelemetry" 0),
                (New-PBServiceStep "DiagTrack" "Disabled"))))

    # --- Jogos (extras) -----------------------------------------------------------------------------------------
    $c.Add((New-PBTweak -Id "network_throttle_off" -Name "Desligar o limitador de rede do multimídia" -Category "Jogos" `
            -Description "O Windows limita a taxa de pacotes quando há áudio/vídeo tocando (NetworkThrottlingIndex). Desligar reduz picos de ping em jogos online com música/stream aberto." `
            -Steps @((New-PBRegStep $mm "NetworkThrottlingIndex" -1))))

    # --- Energia (extras) ---------------------------------------------------------------------------------------
    $c.Add((New-PBTweak -Id "power_ultimate" -Name "Plano de energia: Desempenho máximo" -Category "Energia" -Group "powerplan" -Risk "Moderado" `
            -Description "Plano oculto do Windows (sem micro-latências de economia). Consumo e calor altos; ideal só para desktop ligado na tomada. Exclusivo com os outros planos." `
            -Steps @((New-PBPlanStep "e9a42b02-d5df-448d-aa00-03f14749eb61"))))

    $c.Add((New-PBTweak -Id "usb_suspend_off" -Name "Desligar suspensão seletiva de USB (tomada)" -Category "Energia" `
            -Description "Evita que mouse, teclado, headset e controle 'durmam' e acordem com atraso ou desconectem no meio da partida. Vale só com o PC na tomada." `
            -Steps @((New-PBPowerSettingStep "2a737441-1930-4402-8d77-b2bebba308a3" "48e6b7a6-50f5-4782-a5d4-53bb8f07e226" 0))))

    $c.Add((New-PBTweak -Id "wifi_power_max" -Name "Wi-Fi em desempenho máximo (tomada)" -Category "Energia" `
            -Description "O adaptador Wi-Fi deixa de reduzir potência/economizar energia: menos picos de latência e quedas. Sem efeito em conexão cabeada." `
            -Steps @((New-PBPowerSettingStep "19cbb8fa-5279-450e-9fac-8a3d5fedd0c1" "12bbebe6-58d6-4636-95bb-3217ef867c1a" 0))))

    $c.Add((New-PBTweak -Id "cpu_parking_off" -Name "Desligar estacionamento de núcleos da CPU (tomada)" -Category "Energia" `
            -Description "Mantém 100% dos núcleos sempre disponíveis, evitando a latência de 'acordar' núcleos no começo de cargas de jogo. Aumenta um pouco o consumo em repouso." `
            -Steps @((New-PBPowerSettingStep "54533251-82be-4824-96c1-47b60b740d00" "0cc5b647-c1df-4637-891a-dec35c318583" 100))))

    $c.Add((New-PBTweak -Id "cpu_boost_aggressive" -Name "Boost de CPU agressivo (tomada)" -Category "Energia" `
            -Description "Modo de boost do processador em 'Agressivo' (PERFBOOSTMODE=2) com o PC na tomada: a CPU sobe a frequência mais rápido ao receber carga. Mais calor e consumo sob carga; sem efeito em bateria." `
            -Steps @((New-PBPowerSettingStep "54533251-82be-4824-96c1-47b60b740d00" "be337238-0d82-4146-a960-4f3749d470c7" 2))))

    $c.Add((New-PBTweak -Id "hibernate_off" -Name "Desligar hibernação e apagar o hiberfil.sys" -Category "Energia" -Risk "Moderado" `
            -Description "Libera vários GB no SSD (o arquivo equivale a ~40% da RAM) e evita regravá-lo a cada desligamento. Em notebook você perde a hibernação; suspender continua funcionando." `
            -Steps @((New-PBHibernateStep $false))))

    # --- Desempenho (extras) ------------------------------------------------------------------------------------
    $c.Add((New-PBTweak -Id "shutdown_fast" -Name "Desligar mais rápido (tempo de espera de apps e serviços)" -Category "Desempenho" -Risk "Moderado" -Reboot $true `
            -Description "Reduz de 5-20 s para 2 s a espera por apps/serviços travados ao desligar. Apps lentos para salvar podem ser encerrados antes de terminar; feche seus arquivos antes." `
            -Steps @(
                (New-PBRegStep "HKCU:\Control Panel\Desktop" "WaitToKillAppTimeout" "2000" "String"),
                (New-PBRegStep "HKCU:\Control Panel\Desktop" "HungAppTimeout" "2000" "String"),
                (New-PBRegStep "HKLM:\SYSTEM\CurrentControlSet\Control" "WaitToKillServiceTimeout" "2000" "String"))))

    $c.Add((New-PBTweak -Id "win32_priority" -Name "Ajustar divisão de CPU entre primeiro e segundo plano (0x26)" -Category "Desempenho" -Group "win32prio" -Risk "Moderado" -Reboot $true `
            -Description "Win32PrioritySeparation = 0x26 (fatia curta, variável, reforço 3:1 ao app em primeiro plano). Pelo que entendo da tabela de bits, isso fica muito próximo do padrão do Windows cliente, então o ganho esperado é pequeno: meça (CapFrameX) e reverta se não notar diferença. Exclusivo com a variante 0x2A." `
            -Steps @((New-PBRegStep "HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl" "Win32PrioritySeparation" 38))))

    $c.Add((New-PBTweak -Id "error_reporting_off" -Name "Desligar relatório de erros do Windows (WER)" -Category "Desempenho" -Risk "Moderado" `
            -Description "Impede a gravação de dumps e o envio de relatórios após travamentos de apps (menos escrita em disco e CPU). Você perde esses dumps para depuração; o Visualizador de Eventos continua registrando." `
            -Steps @((New-PBRegStep "HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting" "Disabled" 1))))

    $c.Add((New-PBTweak -Id "edge_boost_off" -Name "Impedir o Edge de iniciar/ficar em segundo plano" -Category "Desempenho" `
            -Description "Desliga o 'Startup Boost' e a execução em segundo plano do Edge: menos RAM e processos residentes, sem afetar o uso normal do navegador." `
            -Steps @(
                (New-PBRegStep "HKLM:\SOFTWARE\Policies\Microsoft\Edge" "StartupBoostEnabled" 0),
                (New-PBRegStep "HKLM:\SOFTWARE\Policies\Microsoft\Edge" "BackgroundModeEnabled" 0))))

    # --- Visual / usabilidade (extras) --------------------------------------------------------------------------
    $c.Add((New-PBTweak -Id "menu_delay_fast" -Name "Menus abrem mais rápido" -Category "Visual" -Reboot $true `
            -Description "Reduz o atraso de abertura de menus de 400 ms para 100 ms." `
            -Steps @((New-PBRegStep "HKCU:\Control Panel\Desktop" "MenuShowDelay" "100" "String"))))

    $c.Add((New-PBTweak -Id "show_extensions" -Name "Mostrar extensões de arquivos" -Category "Visual" `
            -Description "Mostra .exe, .pdf, .zip etc. nos nomes; ajuda a identificar arquivos disfarçados (ex.: fatura.pdf.exe)." `
            -Steps @((New-PBRegStep "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" "HideFileExt" 0))))

    $c.Add((New-PBTweak -Id "widgets_off" -Name "Desligar Widgets / Notícias e interesses" -Category "Visual" `
            -Description "Encerra o processo de widgets da barra de tarefas (RAM e rede em segundo plano). Pode exigir sair e entrar no Windows." `
            -Steps @((New-PBRegStep "HKLM:\SOFTWARE\Policies\Microsoft\Dsh" "AllowNewsAndInterests" 0))))

    $c.Add((New-PBTweak -Id "copilot_off" -Name "Desligar o Copilot do Windows" -Category "Visual" `
            -Description "Remove o botão e o painel do Copilot (política do usuário). Não desinstala nada." `
            -Steps @(
                (New-PBRegStep "HKCU:\Software\Policies\Microsoft\Windows\WindowsCopilot" "TurnOffWindowsCopilot" 1),
                (New-PBRegStep "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" "ShowCopilotButton" 0))))

    $c.Add((New-PBTweak -Id "search_web_off" -Name "Pesquisa do Iniciar só no PC (sem Bing)" -Category "Visual" `
            -Description "Pesquisar no Iniciar deixa de enviar o que você digita à web e de carregar resultados online: mais rápido e mais privado." `
            -Steps @(
                (New-PBRegStep "HKCU:\Software\Policies\Microsoft\Windows\Explorer" "DisableSearchBoxSuggestions" 1),
                (New-PBRegStep "HKCU:\Software\Microsoft\Windows\CurrentVersion\Search" "BingSearchEnabled" 0))))

    # --- Privacidade (extras) -----------------------------------------------------------------------------------
    $c.Add((New-PBTweak -Id "activity_off" -Name "Desligar histórico de atividades (Linha do tempo)" -Category "Privacidade" `
            -Description "O Windows deixa de registrar e sincronizar os apps/arquivos que você usou." `
            -Steps @(
                (New-PBRegStep "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System" "EnableActivityFeed" 0),
                (New-PBRegStep "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System" "PublishUserActivities" 0),
                (New-PBRegStep "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System" "UploadUserActivities" 0))))

    # --- Windows Update -------------------------------------------------------------------------------------------
    $wu = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate"
    $c.Add((New-PBTweak -Id "wu_exclude_drivers" -Name "Windows Update não troca drivers (mantém o driver AMD)" -Category "Atualizações" `
            -Description "Impede o Windows Update de substituir o driver de vídeo por uma versão genérica/antiga: causa clássica de instabilidade após atualizações em placas AMD. Atualize o driver pelo Adrenalin." `
            -Steps @((New-PBRegStep $wu "ExcludeWUDriversInQualityUpdate" 1))))

    $c.Add((New-PBTweak -Id "wu_no_autoreboot" -Name "Windows Update não reinicia com você logado" -Category "Atualizações" `
            -Description "Evita reinício automático no meio de partida, edição ou download. A atualização continua sendo instalada e pede reinício quando você puder." `
            -Steps @((New-PBRegStep "$wu\AU" "NoAutoRebootWithLoggedOnUsers" 1))))

    # --- Rede (DNS; mutuamente exclusivos) ----------------------------------------------------------------------
    $c.Add((New-PBTweak -Id "dns_cloudflare" -Name "DNS: Cloudflare (1.1.1.1)" -Category "Rede" -Group "dns" `
            -Description "Resolução de nomes geralmente mais rápida que a do provedor. Aplica nos adaptadores físicos ativos; desfazer restaura o DNS automático (DHCP) ou o que estava fixo." `
            -Steps @((New-PBDnsStep @("1.1.1.1", "1.0.0.1")))))
    $c.Add((New-PBTweak -Id "dns_google" -Name "DNS: Google (8.8.8.8)" -Category "Rede" -Group "dns" `
            -Description "Alternativa estável e rápida. Exclusivo com os outros DNS." `
            -Steps @((New-PBDnsStep @("8.8.8.8", "8.8.4.4")))))
    $c.Add((New-PBTweak -Id "dns_quad9" -Name "DNS: Quad9 (9.9.9.9, com bloqueio de domínios maliciosos)" -Category "Rede" -Group "dns" `
            -Description "Resolve nomes e bloqueia domínios de malware/phishing conhecidos. Exclusivo com os outros DNS." `
            -Steps @((New-PBDnsStep @("9.9.9.9", "149.112.112.112")))))

    # --- Gaming Runtime (1.6) -------------------------------------------------------------------------------------
    $c.Add((New-PBTweak -Id "timer_res_global" -Name "Resolução de timer global (Windows 11)" -Category "Jogos" -Reboot $true `
            -Description "GlobalTimerResolutionRequests = 1: devolve o comportamento antigo em que o pedido de timer de alta resolução de um app vale para o sistema todo. No Windows 11 pode estabilizar o pacing de jogos que pedem 0,5 ms; no Windows 10 não tem efeito. Pequeno e dependente do jogo; aumenta um pouco o consumo em repouso." `
            -Steps @((New-PBRegStep "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\kernel" "GlobalTimerResolutionRequests" 1))))

    $c.Add((New-PBTweak -Id "dxgi_flip_model" -Name "Modelo flip do DXGI para jogos em janela/sem borda" -Category "Jogos" `
            -Description "Liga SwapEffectUpgradeEnable em Configurações > Gráficos (mesmo efeito de 'Otimizações para jogos em janela'): jogos DX10/11 em janela ou sem borda usam o modo flip, com menos latência e suporte a VRR. Só altera essa chave e preserva as outras do mesmo valor (VRR, Auto HDR)." `
            -Steps @((New-PBRegListStep "HKCU:\Software\Microsoft\DirectX\UserGpuPreferences" "DirectXUserGlobalSettings" "SwapEffectUpgradeEnable" "1"))))

    $c.Add((New-PBTweak -Id "win32_priority_stream" -Name "Divisão de CPU 0x2A (jogo com OBS/encoder aberto)" -Category "Desempenho" -Group "win32prio" -Risk "Moderado" -Reboot $true `
            -Description "Win32PrioritySeparation = 0x2A (fatia curta e FIXA, reforço 3:1). Pensado para jogar com OBS/encoder em segundo plano; efeito pequeno e dependente da carga. Exclusivo com o 0x26." `
            -Steps @((New-PBRegStep "HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl" "Win32PrioritySeparation" 42))))

    $c.Add((New-PBTweak -Id "vbs_off" -Name "Desligar VBS / Integridade de Memória (HVCI) e o hipervisor" -Category "Jogos" -Risk "Avançado" -Reboot $true `
            -Description "REDUZ A SEGURANÇA. Em jogos limitados por CPU o VBS/HVCI pode custar de poucos % a ~10% de FPS, conforme CPU e jogo. Desliga a Integridade de Memória, o VBS e o hipervisor (bcdedit hypervisorlaunchtype off). Quebra WSL2, Hyper-V, Windows Sandbox, Docker/WSA e emuladores baseados em Hyper-V; alguns anti-cheats (ex.: FACEIT) podem exigir a proteção ligada. Não funciona se o VBS estiver travado pela UEFI ou por política da empresa. Faz cópia do BCD antes. Só use se medir ganho." `
            -Steps @(
                (New-PBRegStep "HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard" "EnableVirtualizationBasedSecurity" 0),
                (New-PBRegStep "HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity" "Enabled" 0),
                (New-PBBcdStep "hypervisorlaunchtype" "off"))))

    $msiSteps = @()
    foreach ($pci in @(Get-PBGpuPciIds)) {
        $msiSteps += , (New-PBRegStep ("HKLM:\SYSTEM\CurrentControlSet\Enum\" + $pci + "\Device Parameters\Interrupt Management\MessageSignaledInterruptProperties") "MSISupported" 1)
    }
    if ($msiSteps.Count -gt 0) {
        $c.Add((New-PBTweak -Id "msi_gpu" -Name "Modo MSI (interrupções) para a GPU" -Category "GPU e estabilidade" -Risk "Moderado" -Reboot $true `
                -Description "MSISupported = 1 na GPU (menos latência de interrupção que o modo legado). Drivers recentes da NVIDIA e da AMD normalmente já vêm com MSI ligado; se já estiver em 1, aparece como aplicado e nada muda. Não mexe em prioridade de dispositivo. Se a tela não subir depois, reverta pelo modo de segurança (o valor original fica guardado)." `
                -Steps $msiSteps))
    }

    $script:PBCatalog = $c.ToArray()
    return $script:PBCatalog
}

function Get-PBTweakById {
    param ([Parameter(Mandatory)][string]$Id)
    foreach ($t in (Get-PBTweakCatalog)) { if ($t.Id -eq $Id) { return $t } }
    return $null
}

# ---------------------------------------------------------------------------
# Backups (originais)
# ---------------------------------------------------------------------------

function Get-PBBackupPath { return (Join-Path (Get-PBDataPath) "backups.json") }

function ConvertTo-PBHashtable {
    param ($Object)
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) {
        $h = [ordered]@{}
        foreach ($k in $Object.Keys) { $h[$k] = ConvertTo-PBHashtable $Object[$k] }
        return $h
    }
    if ($Object -is [pscustomobject]) {
        $h = [ordered]@{}
        foreach ($p in $Object.PSObject.Properties) { $h[$p.Name] = ConvertTo-PBHashtable $p.Value }
        return $h
    }
    if ($Object -is [System.Collections.IEnumerable] -and $Object -isnot [string]) {
        return , @($Object | ForEach-Object { ConvertTo-PBHashtable $_ })
    }
    return $Object
}

function Get-PBBackupStore {
    $raw = Read-PBJson -Path (Get-PBBackupPath)
    if ($null -eq $raw) { return [ordered]@{} }
    $h = ConvertTo-PBHashtable $raw
    if ($null -eq $h) { return [ordered]@{} }
    return $h
}

function Save-PBBackupStore {
    param ($Store)
    Invoke-PBLock { Save-PBJson -Path (Get-PBBackupPath) -Data $Store }
}

# ---------------------------------------------------------------------------
# Passos: leitura, comparação, aplicação, restauração
# ---------------------------------------------------------------------------

function ConvertTo-PBRegKeyText {
    # "HKLM:\SOFTWARE\X" -> "HKLM\SOFTWARE\X" (para mostrar o comando reg equivalente)
    param ([string]$Path)
    return ($Path -replace "^(HK[A-Z_]+):\\", '$1\')
}

function Get-PBRegValue {
    param ([string]$Path, [string]$Name)
    $r = @{ Exists = $false; Value = $null; Kind = $null }
    try {
        if (-not (Test-Path -LiteralPath $Path)) { return $r }
        $key = Get-Item -LiteralPath $Path -ErrorAction Stop
        $names = $key.GetValueNames()
        if ($names -contains $Name) {
            $r.Exists = $true
            $r.Value = $key.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            $r.Kind = $key.GetValueKind($Name).ToString()
        }
    }
    catch { }
    return $r
}

function Get-PBKvValue {
    # Valor da chave em "A=1;B=2;" (ignora maiúsculas); $null se a chave não existe.
    param ([string]$Text, [string]$Key)
    foreach ($p in @(([string]$Text) -split ";")) {
        $q = $p.Trim(); if (-not $q) { continue }
        $kv = $q -split "=", 2
        if ($kv[0].Trim() -ieq $Key) { if ($kv.Count -gt 1) { return $kv[1].Trim() } else { return "" } }
    }
    return $null
}

function Set-PBKvString {
    # Devolve o texto com Key=Value definido (ou a chave removida quando $Value é $null). Preserva as demais chaves.
    param ([string]$Text, [string]$Key, $Value)
    $parts = New-Object System.Collections.Generic.List[string]
    $found = $false
    foreach ($p in @(([string]$Text) -split ";")) {
        $q = $p.Trim(); if (-not $q) { continue }
        $kv = $q -split "=", 2
        if ($kv[0].Trim() -ieq $Key) {
            if (-not $found -and $null -ne $Value) { [void]$parts.Add("$Key=$Value") }
            $found = $true
        }
        else { [void]$parts.Add($q) }
    }
    if (-not $found -and $null -ne $Value) { [void]$parts.Add("$Key=$Value") }
    if ($parts.Count -eq 0) { return "" }
    return (($parts -join ";") + ";")
}

function Get-PBBcdValue {
    # Valor atual de um item do BCD da entrada atual ("{current}"); Exists = $false se não está definido.
    param ([Parameter(Mandatory)][string]$Name)
    return (Get-PBCachedValue -CacheKey ("bcd:" + $Name) -Factory {
            $r = @{ Exists = $false; Value = "" }
            if (-not (Test-PBWindows)) { return $r }
            try {
                $out = & bcdedit.exe /enum '{current}' 2>$null
                foreach ($l in @($out)) {
                    $m = [regex]::Match([string]$l, ("^\s*" + [regex]::Escape($Name) + "\s+(\S.*?)\s*$"), "IgnoreCase")
                    if ($m.Success) { $r.Exists = $true; $r.Value = $m.Groups[1].Value.Trim().ToLower(); break }
                }
            }
            catch { }
            return $r
        }.GetNewClosure() -Seconds 4)
}

function Format-PBRegValueForCompare {
    param ($Value, [string]$Kind)
    if ($null -eq $Value) { return "" }
    if ($Kind -eq "DWord") { try { return ([uint32]([BitConverter]::ToUInt32([BitConverter]::GetBytes([int]$Value), 0))).ToString() } catch { return [string]$Value } }
    if ($Value -is [byte[]]) { return ([BitConverter]::ToString($Value)) }
    return [string]$Value
}

# Cache curto das leituras que custam um processo (powercfg) ou uma consulta CIM. Várias telas leem o estado de
# todos os ajustes de uma vez; sem isto cada renderização disparava dezenas de processos. Limpo após qualquer mudança.
$script:PBStateCache = @{}

function Clear-PBStateCache { $script:PBStateCache = @{} }

function Get-PBCachedValue {
    param ([Parameter(Mandatory)][string]$CacheKey, [Parameter(Mandatory)][scriptblock]$Factory, [int]$Seconds = 4)
    $entry = $script:PBStateCache[$CacheKey]
    if ($null -ne $entry -and ((Get-Date) - $entry.Time).TotalSeconds -lt $Seconds) { return $entry.Value }
    $val = & $Factory
    $script:PBStateCache[$CacheKey] = @{ Time = (Get-Date); Value = $val }
    return $val
}

function Get-PBActivePlanGuid {
    # Lê direto do registro (sem iniciar processo); powercfg só se o registro não tiver o valor.
    $v = Get-PBRegValue -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Power\User\PowerSchemes" -Name "ActivePowerScheme"
    if ($v.Exists -and $v.Value) { return ([string]$v.Value).ToLower() }
    return (Get-PBCachedValue -CacheKey "activeplan" -Factory {
            $out = & powercfg.exe /getactivescheme 2>$null
            $m = [regex]::Match(($out -join " "), "[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")
            if ($m.Success) { $m.Value.ToLower() } else { $null }
        })
}

function Test-PBPlanExists {
    param ([string]$Guid)
    if (Test-Path -LiteralPath ("HKLM:\SYSTEM\CurrentControlSet\Control\Power\User\PowerSchemes\" + $Guid)) { return $true }
    $out = & powercfg.exe /list 2>$null
    return (($out -join " ").ToLower() -like "*$($Guid.ToLower())*")
}

function Get-PBPowerSettingValues {
    # Devolve @{ Ac = int; Dc = int } da configuração no plano ativo (ou $null).
    param ([string]$Sub, [string]$Setting)
    return (Get-PBCachedValue -CacheKey "pset|$Sub|$Setting" -Factory {
            try {
                $out = & powercfg.exe /query SCHEME_CURRENT $Sub $Setting 2>$null
                $hex = @([regex]::Matches(($out -join "`n"), "0x[0-9a-fA-F]{8}") | ForEach-Object { $_.Value })
                if ($hex.Count -ge 2) { @{ Ac = [Convert]::ToInt32($hex[$hex.Count - 2], 16); Dc = [Convert]::ToInt32($hex[$hex.Count - 1], 16) } } else { $null }
            }
            catch { $null }
        })
}

function Get-PBServiceInfo {
    param ([string]$Name)
    return (Get-PBCachedValue -CacheKey "svc|$Name" -Factory {
            try {
                $s = Get-CimInstance -ClassName Win32_Service -Filter ("Name='{0}'" -f $Name) -ErrorAction Stop
                if ($null -eq $s) { $null }
                else {
                    $mode = switch ($s.StartMode) { "Auto" { if ($s.DelayedAutoStart) { "delayed-auto" } else { "auto" } } "Manual" { "demand" } "Disabled" { "disabled" } default { "demand" } }
                    @{ StartMode = $mode; State = $s.State }
                }
            }
            catch { $null }
        })
}

function Get-PBNetAdapters {
    # Adaptadores físicos ativos (Ethernet/Wi-Fi), lidos pelo .NET (instantâneo, sem consulta CIM). VPNs e virtuais ficam de fora.
    return @(Get-PBCachedValue -CacheKey "netadapters" -Seconds 30 -Factory {
            $list = @()
            try {
                foreach ($ni in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
                    if ($ni.OperationalStatus -ne [System.Net.NetworkInformation.OperationalStatus]::Up) { continue }
                    $type = [string]$ni.NetworkInterfaceType
                    if ($type -ne "Ethernet" -and $type -ne "Wireless80211" -and $type -ne "GigabitEthernet") { continue }
                    if ($ni.Description -match "Virtual|VPN|TAP-|Hyper-V|VMware|VirtualBox|Loopback|Bluetooth|Tunnel|WAN Miniport|Npcap|Wintun|vEthernet") { continue }
                    $idx = 0
                    try { $idx = [int]$ni.GetIPProperties().GetIPv4Properties().Index } catch { continue }
                    $list += , @{ Alias = [string]$ni.Name; Index = $idx; Guid = ([string]$ni.Id).ToLower() }
                }
            }
            catch { }
            , $list
        })
}

function Get-PBDnsStaticValue {
    # Servidores DNS IPv4 fixos do adaptador, lidos do registro ("" = automático/DHCP).
    param ([string]$Guid)
    $v = Get-PBRegValue -Path ("HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\" + $Guid) -Name "NameServer"
    if ($v.Exists -and $v.Value) { return ([string]$v.Value).Trim() }
    return ""
}

function Get-PBHibernateEnabled {
    $v = Get-PBRegValue -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Power" -Name "HibernateEnabled"
    if (-not $v.Exists) { return $true }
    return ([int]$v.Value -ne 0)
}

function Get-PBStepOriginal {
    param ($Step)
    switch ($Step.Type) {
        "Registry" {
            $v = Get-PBRegValue -Path $Step.Path -Name $Step.Name
            return @{ Type = "Registry"; Exists = $v.Exists; Value = $v.Value; Kind = $v.Kind }
        }
        "Service" {
            $i = Get-PBServiceInfo -Name $Step.Name
            if ($null -eq $i) { return @{ Type = "Service"; Exists = $false } }
            return @{ Type = "Service"; Exists = $true; StartMode = $i.StartMode; State = $i.State }
        }
        "PowerPlan" { return @{ Type = "PowerPlan"; Guid = (Get-PBActivePlanGuid); CreatedGuid = "" } }
        "Dns" {
            $list = @()
            foreach ($a in @(Get-PBNetAdapters)) {
                $s = Get-PBDnsStaticValue -Guid $a.Guid
                $list += , @{ Alias = $a.Alias; Guid = $a.Guid; Static = [bool]($s -ne ""); Servers = $s }
            }
            return @{ Type = "Dns"; Adapters = @($list) }
        }
        "Bcdedit" {
            $b = Get-PBBcdValue -Name $Step.Name
            return @{ Type = "Bcdedit"; Exists = [bool]$b.Exists; Value = [string]$b.Value }
        }
        "RegList" {
            $v = Get-PBRegValue -Path $Step.Path -Name $Step.Name
            $kv = $null; if ($v.Exists) { $kv = Get-PBKvValue -Text ([string]$v.Value) -Key $Step.Key }
            return @{ Type = "RegList"; Exists = $v.Exists; Value = $(if ($v.Exists) { [string]$v.Value } else { "" }); KeyExists = ($null -ne $kv); KeyValue = $(if ($null -ne $kv) { [string]$kv } else { "" }) }
        }
        "Hibernate" { return @{ Type = "Hibernate"; Enabled = (Get-PBHibernateEnabled) } }
        "PowerSetting" {
            $v = Get-PBPowerSettingValues -Sub $Step.Sub -Setting $Step.Setting
            if ($null -eq $v) { return @{ Type = "PowerSetting"; Known = $false } }
            return @{ Type = "PowerSetting"; Known = $true; Ac = $v.Ac; Dc = $v.Dc; Plan = (Get-PBActivePlanGuid) }
        }
    }
    return @{ Type = $Step.Type }
}

function Test-PBStepApplied {
    param ($Step, $Record = $null)
    switch ($Step.Type) {
        "Registry" {
            $v = Get-PBRegValue -Path $Step.Path -Name $Step.Name
            if (-not $v.Exists) { return $false }
            $kind = $Step.Kind
            return ((Format-PBRegValueForCompare $v.Value $kind) -eq (Format-PBRegValueForCompare $Step.Value $kind))
        }
        "Service" {
            $i = Get-PBServiceInfo -Name $Step.Name
            if ($null -eq $i) { return $true }   # serviço inexistente: nada a fazer
            $want = switch ($Step.StartType) { "Disabled" { "disabled" } "Manual" { "demand" } default { "auto" } }
            return ($i.StartMode -eq $want)
        }
        "PowerPlan" {
            $active = Get-PBActivePlanGuid
            if ($active -eq $Step.Guid.ToLower()) { return $true }
            if ($null -ne $Record -and $Record.Contains("steps")) {
                foreach ($s in @($Record.steps)) { if ($s.Type -eq "PowerPlan" -and $s.CreatedGuid -and $s.CreatedGuid.ToLower() -eq $active) { return $true } }
            }
            return $false
        }
        "Dns" {
            $ads = @(Get-PBNetAdapters)
            if ($ads.Count -eq 0) { return $false }
            $want = (@($Step.Servers) -join ",")
            foreach ($a in $ads) { if ((Get-PBDnsStaticValue -Guid $a.Guid) -ne $want) { return $false } }
            return $true
        }
        "Bcdedit" {
            $b = Get-PBBcdValue -Name $Step.Name
            return ($b.Exists -and $b.Value -eq ([string]$Step.Value).ToLower())
        }
        "RegList" {
            $v = Get-PBRegValue -Path $Step.Path -Name $Step.Name
            if (-not $v.Exists) { return $false }
            $kv = Get-PBKvValue -Text ([string]$v.Value) -Key $Step.Key
            return ($null -ne $kv -and $kv -ieq [string]$Step.Value)
        }
        "Hibernate" { return ((Get-PBHibernateEnabled) -eq [bool]$Step.Enabled) }
        "PowerSetting" {
            # Sem registro de backup o ajuste nunca foi aplicado pelo WinTunex: evita um processo powercfg por ajuste.
            if ($null -eq $Record) { return $false }
            $v = Get-PBPowerSettingValues -Sub $Step.Sub -Setting $Step.Setting
            if ($null -eq $v) { return $false }
            if ($v.Ac -ne $Step.Ac) { return $false }
            if ($Step.Dc -ge 0 -and $v.Dc -ne $Step.Dc) { return $false }
            return $true
        }
    }
    return $false
}

function Set-PBStep {
    # Aplica o passo. Devolve $true se deu certo (ou foi simulado). $Original pode receber CreatedGuid (plano).
    param ($Step, $Original)

    switch ($Step.Type) {
        "Registry" {
            $reg = ConvertTo-PBRegKeyText $Step.Path
            $kindReg = switch ($Step.Kind) { "String" { "REG_SZ" } "QWord" { "REG_QWORD" } default { "REG_DWORD" } }
            $text = "reg add `"$reg`" /v `"$($Step.Name)`" /t $kindReg /d $($Step.Value) /f"
            if (Test-PBDryRun) { Write-PBLog "SIMULAÇÃO > $text" -Level Sim; return $true }
            Write-PBLog "> $text" -Level Cmd
            try {
                if (-not (Test-Path -LiteralPath $Step.Path)) { [void](New-Item -Path $Step.Path -Force -ErrorAction Stop) }
                [void](New-ItemProperty -LiteralPath $Step.Path -Name $Step.Name -Value $Step.Value -PropertyType $Step.Kind -Force -ErrorAction Stop)
                return $true
            }
            catch { Write-PBLog "Falhou ($($Step.Path)\$($Step.Name)): $($_.Exception.Message)" -Level Error; return $false }
        }
        "Service" {
            $i = Get-PBServiceInfo -Name $Step.Name
            if ($null -eq $i) { Write-PBLog "Serviço $($Step.Name) não existe neste Windows; ignorado." -Level Info; return $true }
            $mode = switch ($Step.StartType) { "Disabled" { "disabled" } "Manual" { "demand" } default { "auto" } }
            $code = Invoke-PBNative -FilePath "sc.exe" -Arguments "config $($Step.Name) start= $mode" -Quiet
            if ($mode -eq "disabled") { [void](Invoke-PBNative -FilePath "sc.exe" -Arguments "stop $($Step.Name)" -Quiet) }
            return ($code -eq 0)
        }
        "PowerPlan" {
            $guid = $Step.Guid.ToLower()
            if (Test-PBDryRun) { Write-PBLog "SIMULAÇÃO > powercfg /setactive $guid" -Level Sim; return $true }
            if (-not (Test-PBPlanExists $guid)) {
                Write-PBLog "Plano $guid não está listado; duplicando do modelo do Windows." -Level Info
                $out = & powercfg.exe -duplicatescheme $guid 2>&1
                Write-PBLog "> powercfg -duplicatescheme $guid" -Level Cmd
                $m = [regex]::Match(($out -join " "), "[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")
                if (-not $m.Success) { Write-PBLog "Não foi possível criar o plano de energia." -Level Error; return $false }
                $guid = $m.Value.ToLower()
                if ($null -ne $Original) { $Original["CreatedGuid"] = $guid }
            }
            $code = Invoke-PBNative -FilePath "powercfg.exe" -Arguments "/setactive $guid" -Quiet
            return ($code -eq 0)
        }
        "Dns" {
            $ads = @(Get-PBNetAdapters)
            if ($ads.Count -eq 0) { Write-PBLog "Nenhum adaptador de rede físico ativo; DNS não alterado." -Level Warn; return $false }
            $list = (@($Step.Servers) -join ",")
            $ok = $true
            foreach ($a in $ads) {
                $text = "Set-DnsClientServerAddress -InterfaceAlias `"$($a.Alias)`" -ServerAddresses $list"
                if (Test-PBDryRun) { Write-PBLog "SIMULAÇÃO > $text" -Level Sim; continue }
                Write-PBLog "> $text" -Level Cmd
                try { Set-DnsClientServerAddress -InterfaceIndex $a.Index -ServerAddresses @($Step.Servers) -ErrorAction Stop }
                catch { Write-PBLog "Falhou em $($a.Alias): $($_.Exception.Message)" -Level Error; $ok = $false }
            }
            if (-not (Test-PBDryRun)) { [void](Invoke-PBNative -FilePath "ipconfig.exe" -Arguments "/flushdns" -Quiet) }
            else { Write-PBLog "SIMULAÇÃO > ipconfig /flushdns" -Level Sim }
            return $ok
        }
        "Bcdedit" {
            if ($script:PBBcdDenied -contains ([string]$Step.Name).ToLower()) { Write-PBLog "Recusado: bcdedit '$($Step.Name)' fica fora do WinTunex (anti-cheats e estabilidade)." -Level Error; return $false }
            if (-not (Test-PBDryRun)) {
                $bk = Join-Path (Get-PBSubPath "bcd") ("bcd-{0}.bak" -f (Get-Date -Format "yyyyMMdd-HHmmss"))
                [void](Invoke-PBNative -FilePath "bcdedit.exe" -Arguments ("/export `"{0}`"" -f $bk) -Quiet)
                Write-PBLog "Cópia do BCD: $bk (restaura com: bcdedit /import `"$bk`")" -Level Info
            }
            return ((Invoke-PBNative -FilePath "bcdedit.exe" -Arguments ("/set {0} {1}" -f $Step.Name, $Step.Value) -Quiet) -eq 0)
        }
        "RegList" {
            $cur = Get-PBRegValue -Path $Step.Path -Name $Step.Name
            $new = Set-PBKvString -Text $(if ($cur.Exists) { [string]$cur.Value } else { "" }) -Key $Step.Key -Value $Step.Value
            $text = "reg add `"$(ConvertTo-PBRegKeyText $Step.Path)`" /v `"$($Step.Name)`" /t REG_SZ /d `"$new`" /f"
            if (Test-PBDryRun) { Write-PBLog "SIMULAÇÃO > $text" -Level Sim; return $true }
            Write-PBLog "> $text" -Level Cmd
            try {
                if (-not (Test-Path -LiteralPath $Step.Path)) { [void](New-Item -Path $Step.Path -Force -ErrorAction Stop) }
                [void](New-ItemProperty -LiteralPath $Step.Path -Name $Step.Name -Value $new -PropertyType String -Force -ErrorAction Stop)
                return $true
            }
            catch { Write-PBLog "Falhou ($($Step.Path)\$($Step.Name)): $($_.Exception.Message)" -Level Error; return $false }
        }
        "Hibernate" {
            $arg = if ($Step.Enabled) { "/hibernate on" } else { "/hibernate off" }
            if (Test-PBDryRun) { Write-PBLog "SIMULAÇÃO > powercfg $arg" -Level Sim; return $true }
            return ((Invoke-PBNative -FilePath "powercfg.exe" -Arguments $arg -Quiet) -eq 0)
        }
        "PowerSetting" {
            $ok = $true
            $args1 = "/setacvalueindex SCHEME_CURRENT $($Step.Sub) $($Step.Setting) $($Step.Ac)"
            if ((Invoke-PBNative -FilePath "powercfg.exe" -Arguments $args1 -Quiet) -ne 0) { $ok = $false }
            if ($Step.Dc -ge 0) {
                $args2 = "/setdcvalueindex SCHEME_CURRENT $($Step.Sub) $($Step.Setting) $($Step.Dc)"
                if ((Invoke-PBNative -FilePath "powercfg.exe" -Arguments $args2 -Quiet) -ne 0) { $ok = $false }
            }
            [void](Invoke-PBNative -FilePath "powercfg.exe" -Arguments "/setactive SCHEME_CURRENT" -Quiet)
            return $ok
        }
    }
    return $false
}

function Restore-PBStep {
    # $Step = definição; $Orig = original gravado (hashtable) ou $null (usa o padrão do Windows: remove o valor).
    param ($Step, $Orig)

    switch ($Step.Type) {
        "Registry" {
            $reg = ConvertTo-PBRegKeyText $Step.Path
            if ($null -ne $Orig -and $Orig.Exists) {
                $kindReg = switch ($Orig.Kind) { "String" { "REG_SZ" } "QWord" { "REG_QWORD" } "Binary" { "REG_BINARY" } "ExpandString" { "REG_EXPAND_SZ" } default { "REG_DWORD" } }
                $text = "reg add `"$reg`" /v `"$($Step.Name)`" /t $kindReg /d $($Orig.Value) /f"
                if (Test-PBDryRun) { Write-PBLog "SIMULAÇÃO > $text" -Level Sim; return $true }
                Write-PBLog "> $text" -Level Cmd
                try {
                    $kind = if ($Orig.Kind) { [string]$Orig.Kind } else { $Step.Kind }
                    [void](New-ItemProperty -LiteralPath $Step.Path -Name $Step.Name -Value $Orig.Value -PropertyType $kind -Force -ErrorAction Stop)
                    return $true
                }
                catch { Write-PBLog "Falhou ao restaurar $($Step.Name): $($_.Exception.Message)" -Level Error; return $false }
            }
            $text = "reg delete `"$reg`" /v `"$($Step.Name)`" /f"
            if (Test-PBDryRun) { Write-PBLog "SIMULAÇÃO > $text" -Level Sim; return $true }
            Write-PBLog "> $text" -Level Cmd
            try {
                if (Test-Path -LiteralPath $Step.Path) { Remove-ItemProperty -LiteralPath $Step.Path -Name $Step.Name -ErrorAction SilentlyContinue }
                return $true
            }
            catch { Write-PBLog "Falhou ao remover $($Step.Name): $($_.Exception.Message)" -Level Error; return $false }
        }
        "Service" {
            if ($null -eq $Orig -or -not $Orig.Exists) { return $true }
            $code = Invoke-PBNative -FilePath "sc.exe" -Arguments "config $($Step.Name) start= $($Orig.StartMode)" -Quiet
            if ($Orig.StartMode -eq "auto" -or $Orig.StartMode -eq "delayed-auto") {
                if ($Orig.State -eq "Running") { [void](Invoke-PBNative -FilePath "sc.exe" -Arguments "start $($Step.Name)" -Quiet) }
            }
            return ($code -eq 0)
        }
        "PowerPlan" {
            $target = $null
            if ($null -ne $Orig -and $Orig.Guid) { $target = [string]$Orig.Guid }
            if (-not $target) { $target = "381b4222-f694-41f0-9685-ff5bb260df2e" }
            if (-not (Test-PBDryRun) -and -not (Test-PBPlanExists $target)) { $target = "381b4222-f694-41f0-9685-ff5bb260df2e" }
            $code = Invoke-PBNative -FilePath "powercfg.exe" -Arguments "/setactive $target" -Quiet
            if ($null -ne $Orig -and $Orig.CreatedGuid) {
                [void](Invoke-PBNative -FilePath "powercfg.exe" -Arguments "/delete $($Orig.CreatedGuid)" -Quiet)
            }
            return ($code -eq 0)
        }
        "Dns" {
            $ok = $true
            $current = @(Get-PBNetAdapters)
            $targets = @()
            if ($null -ne $Orig -and $Orig.Adapters) {
                foreach ($o in @($Orig.Adapters)) {
                    foreach ($a in $current) { if ($a.Guid -eq ([string]$o.Guid).ToLower()) { $targets += , @{ Adapter = $a; Orig = $o } } }
                }
            }
            else { foreach ($a in $current) { $targets += , @{ Adapter = $a; Orig = $null } } }
            foreach ($tg in $targets) {
                $a = $tg.Adapter; $o = $tg.Orig
                $static = ($null -ne $o -and $o.Static -and $o.Servers)
                if ($static) { $text = "Set-DnsClientServerAddress -InterfaceAlias `"$($a.Alias)`" -ServerAddresses $($o.Servers)" }
                else { $text = "Set-DnsClientServerAddress -InterfaceAlias `"$($a.Alias)`" -ResetServerAddresses" }
                if (Test-PBDryRun) { Write-PBLog "SIMULAÇÃO > $text" -Level Sim; continue }
                Write-PBLog "> $text" -Level Cmd
                try {
                    if ($static) { Set-DnsClientServerAddress -InterfaceIndex $a.Index -ServerAddresses @(([string]$o.Servers) -split ",") -ErrorAction Stop }
                    else { Set-DnsClientServerAddress -InterfaceIndex $a.Index -ResetServerAddresses -ErrorAction Stop }
                }
                catch { Write-PBLog "Falhou em $($a.Alias): $($_.Exception.Message)" -Level Error; $ok = $false }
            }
            if (-not (Test-PBDryRun)) { [void](Invoke-PBNative -FilePath "ipconfig.exe" -Arguments "/flushdns" -Quiet) }
            return $ok
        }
        "Bcdedit" {
            if ($null -ne $Orig -and $Orig.Exists -and $Orig.Value) {
                return ((Invoke-PBNative -FilePath "bcdedit.exe" -Arguments ("/set {0} {1}" -f $Step.Name, $Orig.Value) -Quiet) -eq 0)
            }
            return ((Invoke-PBNative -FilePath "bcdedit.exe" -Arguments ("/deletevalue {0}" -f $Step.Name) -Quiet) -eq 0)
        }
        "RegList" {
            $cur = Get-PBRegValue -Path $Step.Path -Name $Step.Name
            if (-not $cur.Exists) { return $true }
            $back = $null
            if ($null -ne $Orig -and $Orig.KeyExists) { $back = [string]$Orig.KeyValue }
            $new = Set-PBKvString -Text ([string]$cur.Value) -Key $Step.Key -Value $back
            $dropValue = ($new -eq "" -and ($null -eq $Orig -or -not $Orig.Exists))
            $text = if ($dropValue) { "reg delete `"$(ConvertTo-PBRegKeyText $Step.Path)`" /v `"$($Step.Name)`" /f" } else { "reg add `"$(ConvertTo-PBRegKeyText $Step.Path)`" /v `"$($Step.Name)`" /t REG_SZ /d `"$new`" /f" }
            if (Test-PBDryRun) { Write-PBLog "SIMULAÇÃO > $text" -Level Sim; return $true }
            Write-PBLog "> $text" -Level Cmd
            try {
                if ($dropValue) { Remove-ItemProperty -LiteralPath $Step.Path -Name $Step.Name -ErrorAction Stop }
                else { [void](New-ItemProperty -LiteralPath $Step.Path -Name $Step.Name -Value $new -PropertyType String -Force -ErrorAction Stop) }
                return $true
            }
            catch { Write-PBLog "Falhou ao restaurar $($Step.Name): $($_.Exception.Message)" -Level Error; return $false }
        }
        "Hibernate" {
            if ($null -ne $Orig -and $Orig.Enabled -eq $false) { return $true }   # já estava desligada antes
            if (Test-PBDryRun) { Write-PBLog "SIMULAÇÃO > powercfg /hibernate on" -Level Sim; return $true }
            return ((Invoke-PBNative -FilePath "powercfg.exe" -Arguments "/hibernate on" -Quiet) -eq 0)
        }
        "PowerSetting" {
            if ($null -eq $Orig -or -not $Orig.Known) { Write-PBLog "Valor original de energia desconhecido; mantido." -Level Warn; return $true }
            $a1 = "/setacvalueindex SCHEME_CURRENT $($Step.Sub) $($Step.Setting) $($Orig.Ac)"
            $a2 = "/setdcvalueindex SCHEME_CURRENT $($Step.Sub) $($Step.Setting) $($Orig.Dc)"
            $r1 = Invoke-PBNative -FilePath "powercfg.exe" -Arguments $a1 -Quiet
            $r2 = Invoke-PBNative -FilePath "powercfg.exe" -Arguments $a2 -Quiet
            [void](Invoke-PBNative -FilePath "powercfg.exe" -Arguments "/setactive SCHEME_CURRENT" -Quiet)
            return ($r1 -eq 0 -and $r2 -eq 0)
        }
    }
    return $false
}

# ---------------------------------------------------------------------------
# Estado e operações por ajuste
# ---------------------------------------------------------------------------

function Get-PBTweakState {
    # "Applied", "Partial" ou "Off"
    param ([Parameter(Mandatory)]$Tweak, $Store = $null)
    if ($null -eq $Store) { $Store = Get-PBBackupStore }
    $rec = $null
    if ($Store.Contains($Tweak.Id)) { $rec = $Store[$Tweak.Id] }
    $total = 0; $ok = 0
    foreach ($s in $Tweak.Steps) {
        $total++
        if (Test-PBStepApplied -Step $s -Record $rec) { $ok++ }
    }
    if ($total -gt 0 -and $ok -eq $total) { return "Applied" }
    if ($ok -gt 0) { return "Partial" }
    return "Off"
}

function Get-PBTweakOverview {
    # Lista para a interface/CLI.
    if (-not (Test-PBWindows)) {
        return @(Get-PBTweakCatalog | ForEach-Object { [pscustomobject]@{ Tweak = $_; State = "Off"; HasBackup = $false } })
    }
    $store = Get-PBBackupStore
    return @(Get-PBTweakCatalog | ForEach-Object {
            [pscustomobject]@{ Tweak = $_; State = (Get-PBTweakState -Tweak $_ -Store $store); HasBackup = $store.Contains($_.Id) }
        })
}

function Invoke-PBTweakApply {
    param ([Parameter(Mandatory)][string]$Id, [switch]$NoGroupRevert)

    $t = Get-PBTweakById $Id
    if ($null -eq $t) { Write-PBLog "Ajuste desconhecido: $Id" -Level Error; return $false }
    $why = Get-PBPolicyBlockReason -Tweak $t
    if ($why) { Write-PBLog ("Bloqueado: " + $t.Name + " (" + $why + ").") -Level Warn; return $false }

    if (Get-Command Get-PBTweakHardwareBlock -ErrorAction SilentlyContinue) {
        $hw = Get-PBTweakHardwareBlock -Tweak $t
        if ($hw) { Write-PBLog ("Não aplicado: " + $t.Name + " (" + $hw + ").") -Level Info; return $true }
    }

    Write-PBLog "Aplicando: $($t.Name)" -Level Step
    Clear-PBStateCache
    $store = Get-PBBackupStore

    if ((Get-PBTweakState -Tweak $t -Store $store) -eq "Applied") {
        Write-PBLog "Já estava aplicado." -Level Info
        return $true
    }

    # Grupo exclusivo (planos de energia): desfaz o outro antes.
    if ($t.Group -and -not $NoGroupRevert) {
        foreach ($other in (Get-PBTweakCatalog)) {
            if ($other.Group -eq $t.Group -and $other.Id -ne $t.Id -and $store.Contains($other.Id)) {
                Write-PBLog "Desfazendo '$($other.Name)' (exclusivo com este)." -Level Info
                [void](Invoke-PBTweakRevert -Id $other.Id)
            }
        }
        $store = Get-PBBackupStore
    }

    # Ajuste que mexe no BCD (inicialização): ponto de restauração antes, se a Proteção do Sistema já estiver ligada.
    if (@($t.Steps | Where-Object { $_.Type -eq "Bcdedit" }).Count -gt 0) { [void](New-PBRestorePoint -Description ("WinTunex: " + $t.Name)) }

    $originals = @()
    foreach ($s in $t.Steps) { $originals += , (Get-PBStepOriginal -Step $s) }

    $allOk = $true
    for ($i = 0; $i -lt $t.Steps.Count; $i++) {
        $res = Set-PBStep -Step $t.Steps[$i] -Original $originals[$i]
        if (-not $res) { $allOk = $false }
    }

    if (-not (Test-PBDryRun)) {
        $store[$t.Id] = [ordered]@{ time = (Get-Date).ToString("s"); name = $t.Name; steps = @($originals) }
        Save-PBBackupStore $store
    }

    Clear-PBStateCache
    if ($allOk) { Write-PBLog "OK: $($t.Name)" -Level Ok } else { Write-PBLog "Concluído com falhas: $($t.Name)" -Level Warn }
    if ($t.Reboot) { Write-PBLog "Este ajuste só vale por completo depois de reiniciar (ou sair e entrar no Windows)." -Level Warn }
    Add-PBJournal -Action "apply" -Target $t.Id -Detail $t.Name -Result $(if ($allOk) { "ok" } else { "partial" })
    return $allOk
}

function Invoke-PBTweakRevert {
    param ([Parameter(Mandatory)][string]$Id)

    $t = Get-PBTweakById $Id
    if ($null -eq $t) { Write-PBLog "Ajuste desconhecido: $Id" -Level Error; return $false }

    $store = Get-PBBackupStore
    $rec = $null
    if ($store.Contains($Id)) { $rec = $store[$Id] }

    if ($null -eq $rec -and (Get-PBTweakState -Tweak $t -Store $store) -eq "Off") {
        Write-PBLog "Desfazer: $($t.Name) — nada a fazer." -Level Info
        return $true
    }

    Write-PBLog "Desfazendo: $($t.Name)" -Level Step
    Clear-PBStateCache
    if ($null -eq $rec) { Write-PBLog "Sem backup do original: voltando ao padrão do Windows (valor removido)." -Level Warn }

    $allOk = $true
    for ($i = 0; $i -lt $t.Steps.Count; $i++) {
        $orig = $null
        if ($null -ne $rec -and $i -lt @($rec.steps).Count) { $orig = @($rec.steps)[$i] }
        if (-not (Restore-PBStep -Step $t.Steps[$i] -Orig $orig)) { $allOk = $false }
    }

    if (-not (Test-PBDryRun) -and $allOk -and $store.Contains($Id)) {
        $store.Remove($Id)
        Save-PBBackupStore $store
    }

    Clear-PBStateCache
    if ($allOk) { Write-PBLog "Revertido: $($t.Name)" -Level Ok } else { Write-PBLog "Reversão com falhas: $($t.Name)" -Level Warn }
    Add-PBJournal -Action "revert" -Target $t.Id -Detail $t.Name -Result $(if ($allOk) { "ok" } else { "partial" })
    return $allOk
}

function Invoke-PBRevertAll {
    # Desfaz tudo o que o WinTunex aplicou (todos os ajustes com backup), na ordem inversa.
    $store = Get-PBBackupStore
    $ids = @($store.Keys)
    if ($ids.Count -eq 0) { Write-PBLog "Nada para desfazer: o WinTunex não tem ajustes aplicados." -Level Info; return $true }
    Write-PBLog "Desfazendo $($ids.Count) ajuste(s) do WinTunex..." -Level Step
    [array]::Reverse($ids)
    $ok = $true
    $n = 0
    foreach ($id in $ids) {
        $n++
        Write-PBProgress -Percent ([int](100 * $n / $ids.Count)) -Text $id
        if (-not (Invoke-PBTweakRevert -Id $id)) { $ok = $false }
    }
    return $ok
}

function Export-PBBackups {
    param ([string]$Destination)
    if (-not $Destination) { $Destination = Join-Path ([Environment]::GetFolderPath("Desktop")) ("WinTunex-backup-{0}.json" -f (Get-Date -Format "yyyyMMdd-HHmm")) }
    $src = Get-PBBackupPath
    if (-not (Test-Path -LiteralPath $src)) { Write-PBLog "Ainda não há backups para exportar." -Level Info; return $null }
    Copy-Item -LiteralPath $src -Destination $Destination -Force
    Write-PBLog "Backup exportado para $Destination" -Level Ok
    return $Destination
}

Export-ModuleMember -Function *
