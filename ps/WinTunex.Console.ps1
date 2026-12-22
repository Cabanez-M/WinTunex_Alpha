# WinTunex © 2026 Richard Cabanêz. Todos os direitos reservados. Criado e de propriedade de Richard Cabanêz (uso conforme LICENCA.txt).
#requires -Version 5.1
<#
.SYNOPSIS
    WinTunex pela linha de comando (menu de texto e ações para scripts/agendador).
.EXAMPLE
    WinTunex-Console.cmd -Action Check -Json
    WinTunex-Console.cmd -Action Profile -Name games -DryRun
    WinTunex-Console.cmd -Action Revert
#>
[CmdletBinding()]
param (
    [ValidateSet("Menu", "SelfTest", "Check", "Status", "Report", "Profile", "Tweak", "Revert", "Memory", "Stability", "Clean", "Maintenance", "Optimize", "Monitor", "Disk", "License", "InstallLicense", "Integrity", "DiskHealth", "DiskBench", "DiskRepair", "DiskMap", "DiskMapRepair", "DiskReport", "Storage", "Gpu", "Support", "Game", "GameChecks", "GameCache", "GameShortcuts", "GameEpic", "GameDefender", "GameStandby")]
    [string]$Action = "Menu",
    [string]$Name = "",
    [string]$ReportDirectory = "",
    [switch]$Json,
    [switch]$DryRun,
    [switch]$Undo,
    [switch]$Full,
    [switch]$CloseLaunchers,   # Game/GameCache: fecha Discord/Steam/Epic abertos para limpar o cache
    [switch]$Schedule   # DiskRepair: agenda a verificação completa na próxima reinicialização
)

$ErrorActionPreference = "Continue"
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
foreach ($m in @((Import-PowerShellDataFile -LiteralPath (Join-Path $root "modules\Modules.psd1")).Common)) {
    Import-Module (Join-Path $root "modules\$m.psm1") -Force -DisableNameChecking -Global -ErrorAction Stop
}
$global:PBDryRun = [bool]$DryRun
$script:Lic = Initialize-PBLicense
$script:Integ = Test-PBIntegrity
if ((Test-PBLocked) -or $script:Lic.Status -eq "eval") { Write-Host $script:Lic.Message -ForegroundColor Yellow }
if ($script:Integ.Status -in @("modified", "badsig")) { Write-Host ("Integridade: " + $script:Integ.Message) -ForegroundColor Red; if ((Get-PBPolicy).blockOnTamper) { $global:PBLocked = $true; $global:PBDryRun = $true } }

$changing = @("Profile", "Tweak", "Revert", "Memory", "Clean", "Maintenance", "Optimize", "Disk", "DiskBench", "DiskRepair", "DiskMap", "DiskMapRepair", "Game", "GameCache", "GameShortcuts", "GameEpic", "GameDefender", "GameStandby")
if (-not (Test-PBAdmin) -and (($changing -contains $Action) -or $Action -eq "Menu") -and -not $DryRun) {
    Write-Host "Esta ação precisa de Administrador. Abra o WinTunex-Console.cmd (ele pede a permissão) ou use -DryRun." -ForegroundColor Yellow
    exit 2
}

function Show-Status {
    $s = Get-PBSystemSummary
    Write-Host ("{0} | {1} | {2}" -f $s.Computer, $s.OS, $s.CPU)
    $m = Get-PBMemoryInfo
    Write-Host ("RAM: {0}% de {1} | em espera {2}" -f $m.UsedPercent, (Format-PBBytes $m.TotalBytes), (Format-PBBytes $m.StandbyBytes))
    Write-Host "Ajustes:"
    foreach ($o in (Get-PBTweakOverview)) {
        $mark = switch ($o.State) { "Applied" { "[x]" } "Partial" { "[~]" } default { "[ ]" } }
        Write-Host ("  {0} {1,-22} {2}" -f $mark, $o.Tweak.Id, $o.Tweak.Name)
    }
    Write-Host "Perfis:"
    $store = Get-PBBackupStore
    foreach ($p in (Get-PBProfileCatalog)) {
        if ($p.Apply.Count -eq 0) { continue }
        $st = Get-PBProfileStatus -Profile $p -Store $store
        Write-Host ("  {0,-14} {1}/{2}{3}" -f $p.Id, $st.Applied, $st.Total, $(if ($st.Active) { "  (ativo)" } else { "" }))
    }
}

function Show-Menu {
    while ($true) {
        Write-Host ""
        Write-Host "=== WinTunex $(Get-PBBuild) ===" -ForegroundColor Cyan
        Write-Host (Get-PBBrandLine) -ForegroundColor DarkGray
        Write-Host " 1) Status            6) Limpar RAM (RAMMap)"
        Write-Host " 2) Verificar saúde   7) Limpeza segura"
        Write-Host " 3) Perfil Games      8) Diagnóstico de GPU"
        Write-Host " 4) Perfil Trabalho   9) Relatório HTML"
        Write-Host " 5) Perfil Economia   R) Desfazer TUDO"
        Write-Host " O) Otimizar agora    B) Otimizar + ajustes básicos"
        Write-Host " D) Otimizar discos (TRIM no SSD)   H) Saúde dos discos   G) Info da GPU   P) Pacote de suporte"
        Write-Host " A) Analisar espaço (o que mais ocupa o disco)"
        Write-Host " J) Gaming Runtime (preparar para jogar)   K) Checklist de prontidão para jogos"
        Write-Host " S) Alternar simulação (agora: $(if ($global:PBDryRun) { 'LIGADA' } else { 'desligada' }))     0) Sair"
        $c = (Read-Host "Escolha").Trim().ToUpper()
        switch ($c) {
            "1" { Show-Status }
            "2" { [void](Invoke-PBHealthCheck) }
            "3" { [void](Invoke-PBProfileApply -Id games) }
            "4" { [void](Invoke-PBProfileApply -Id work) }
            "5" { [void](Invoke-PBProfileApply -Id economy) }
            "6" { [void](Invoke-PBRamClean) }
            "7" { [void](Invoke-PBCleanup -Ids @("user_temp", "win_temp")) }
            "8" { $r = Get-PBStabilityReport -Days 30; $r.Findings | ForEach-Object { Write-Host " - $_" }; Write-Host ("TDR {0} | WHEA {1} | Kernel-Power 41 {2} | BSOD {3}" -f $r.Tdr, $r.Whea, $r.KernelPower41, $r.BugCheck) }
            "9" { [void](New-PBReport -Open) }
            "D" { Invoke-PBDiskOptimize }
            "H" { foreach ($d in @(Get-PBDiskHealth -Days 30)) { Write-Host ("[{0,-7}] {1} temp={2} desgaste={3}" -f $d.Status.ToUpper(), $d.Name, $d.TempC, $d.WearPct); foreach ($f in $d.Findings) { Write-Host "   - $f" } } }
            "G" { foreach ($g in @(Get-PBGpuInfo)) { $a = Get-PBGpuAdvice -Gpu $g; Write-Host (" {0} | reconhecida: {1} {2}" -f $g.Name, $a.Known, $a.FamilyName); foreach ($x in $a.Tips) { Write-Host "   - $x" } } }
            "P" { [void](Export-PBSupportBundle) }
            "A" {
                $sp = (Read-Host "Pasta ou unidade (Enter = $($env:SystemDrive)\)").Trim()
                if (-not $sp) { $sp = $env:SystemDrive + "\" }
                $ss = New-PBStorageScan -Path $sp
                if ($null -ne $ss) { [void](Invoke-PBStorageScan -Scan $ss); Show-PBStorageReport -Scan $ss }
            }
            "J" { [void](Invoke-PBGamingPrep) }
            "K" { foreach ($c in @(Get-PBGameChecks)) { Write-Host ("[{0,-4}] {1}: {2}" -f $c.Status.ToUpper(), $c.Title, $c.Detail) } }
            "O" { [void](Invoke-PBSmartOptimize) }
            "B" { [void](Invoke-PBSmartOptimize -ApplyBaseline) }
            "R" { if ((Read-Host "Desfazer todos os ajustes? (s/N)") -match "^[sS]") { [void](Invoke-PBRevertAll) } }
            "S" { $global:PBDryRun = -not $global:PBDryRun }
            "0" { return }
        }
    }
}

function Invoke-SelfTest {
    $fail = 0
    function Test-Step { param ([string]$Name, [scriptblock]$Block)
        try { $r = & $Block; Write-Host ("[ OK ] {0}{1}" -f $Name, $(if ($r) { " - $r" } else { "" })) -ForegroundColor Green }
        catch { $script:fail++; Write-Host ("[FALHA] {0}: {1}" -f $Name, $_.Exception.Message) -ForegroundColor Red }
    }
    $script:fail = 0
    Test-Step "PowerShell" { "$($PSVersionTable.PSVersion) ($([IntPtr]::Size * 8) bits)" }
    Test-Step "Administrador" { if (-not (Test-PBAdmin)) { throw "nao esta como Administrador" } "sim" }
    Test-Step "Pasta de dados" { Get-PBDataPath }
    Test-Step "Catalogo de ajustes" { "{0} ajustes, {1} perfis, {2} comandos" -f @(Get-PBTweakCatalog).Count, @(Get-PBProfileCatalog).Count, @(Get-PBCommandCatalog).Count }
    Test-Step "Leitura do registro" { $v = Get-PBRegValue -Path "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion" -Name "ProductName"; if (-not $v.Exists) { throw "nao leu o registro" } $v.Value }
    Test-Step "Plano de energia" { $g = Get-PBActivePlanGuid; if (-not $g) { throw "powercfg sem resposta" } $g }
    Test-Step "Estado dos ajustes" { $o = @(Get-PBTweakOverview); "{0} lidos" -f $o.Count }
    Test-Step "Memoria (CIM)" { $m = Get-PBMemoryInfo; if ($m.TotalBytes -le 0) { throw "sem dados" } "{0}% em uso" -f $m.UsedPercent }
    Test-Step "Monitor (CPU/GPU/disco/rede)" { $s = Get-PBSnapshot -NoProcesses; "CPU {0}% GPU {1}% Disco {2}%" -f $s.Cpu, $s.GpuUtil, $s.Disk }
    Test-Step "GPU" { (@(Get-PBGpuInfo) | ForEach-Object { $_.Name }) -join "; " }
    Test-Step "RAM (API nativa, sem limpar)" { Initialize-PBMemoryNative; if (-not ("WinTunex.MemNative" -as [type])) { throw "tipo nativo nao carregou" } $p = [WinTunex.MemNative]::EnablePrivilege("SeProfileSingleProcessPrivilege"); "privilegio de limpeza: {0}" -f $p }
    Test-Step "Discos (SSD/HDD e TRIM)" { $v = @(Get-PBVolumes); "{0} volume(s): {1}; TRIM={2}" -f $v.Count, (($v | ForEach-Object { $_.Letter + "=" + $_.Media }) -join ", "), (Get-PBTrimStatus) }
    Test-Step "Saude dos discos" { $h = @(Get-PBDiskHealth -Days 30); if ($h.Count -eq 0) { throw "nenhum disco lido (Get-PhysicalDisk)" }; ($h | ForEach-Object { $_.Name + "=" + $_.Status + $(if ($null -ne $_.TempC) { " " + $_.TempC + "C" } else { "" }) }) -join "; " }
    Test-Step "Mapa de setores (leitor nativo)" { Initialize-PBSurfaceNative; if (-not ("WinTunex.Surface" -as [type]) -or -not ("WinTunex.Refresher" -as [type])) { throw "tipo nativo nao carregou" }; "pronto" }
    Test-Step "Analisador de espaco (leitor nativo)" { Initialize-PBStorageNative; if (-not ("WinTunex.StorageScan" -as [type])) { throw "tipo nativo nao carregou" }; $ss = New-PBStorageScan -Path $root -MaxDepth 3; [void](Invoke-PBStorageScan -Scan $ss -Quiet); if ($ss.Files -le 0) { throw "nao leu a pasta do WinTunex" }; "{0} arquivos, {1}" -f $ss.Files, (Format-PBBytes $ss.Bytes) }
    Test-Step "Teste de disco (API nativa)" { Initialize-PBDiskBenchNative; if (-not ("WinTunex.DiskBench" -as [type])) { throw "tipo nativo nao carregou" }; "pronto" }
    Test-Step "GPU (catalogo)" { (@(Get-PBGpuInfo) | ForEach-Object { $a = Get-PBGpuAdvice -Gpu $_; "{0}: {1}" -f $_.Name, $(if ($a.Known) { "reconhecida (" + $a.Model + ")" } else { "fora do catalogo" }) }) -join "; " }
    Test-Step "Gaming Runtime" { $c = @(Get-PBGameChecks); $x = Get-PBCpuTopology; "{0} verificacoes; CPU X3D dual-CCD={1}; limite de FPS sugerido={2}" -f $c.Count, $x.IsDualCcdX3D, (Get-PBFrameCapAdvice).CapFps }
    Test-Step "Inicializacao" { "{0} itens" -f @(Get-PBStartupItems).Count }
    Test-Step "Limpeza (analise)" { "{0} alvos" -f @(Get-PBCleanupTargets).Count }
    Test-Step "Otimizacao (conselhos)" { $a = Get-PBOptimizeAdvice; "{0} ajustes basicos pendentes, {1} itens na inicializacao" -f @($a.Pending).Count, $a.StartupHeavy }
    Test-Step "Tarefas agendadas" { $s = Get-PBScheduleState; "manutencao={0} monitor={1}" -f $s.Maintenance, $s.Agent }
    Test-Step "Janela WPF (XAML)" {
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
        if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne "STA") { throw "execute com -STA (o WinTunex-Diagnostico.cmd ja faz isso)" }
        [xml]$x = Get-Content -LiteralPath (Join-Path $root "gui\MainWindow.xaml") -Raw -Encoding UTF8
        $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $x))
        if ($null -eq $w.FindName("PageHost")) { throw "XAML sem PageHost" }
        [xml]$x2 = Get-Content -LiteralPath (Join-Path $root "gui\MainWindow.basic.xaml") -Raw -Encoding UTF8
        $w2 = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $x2))
        if ($null -eq $w2.FindName("PageHost")) { throw "XAML basico sem PageHost" }
        "tema novo e basico carregaram"
    }
    Write-Host ""
    if ($script:fail -eq 0) { Write-Host "Tudo certo: o WinTunex deve abrir normalmente." -ForegroundColor Green } else { Write-Host ("{0} verificacao(oes) falharam. Envie esta tela." -f $script:fail) -ForegroundColor Yellow }
}

switch ($Action) {
    "SelfTest" { Invoke-SelfTest }
    "Menu" { Show-Menu }
    "Status" { Show-Status }
    "Check" {
        $checks = @(Get-PBHealthChecks)
        $score = Get-PBHealthScore $checks
        if ($Json) { [pscustomobject]@{ build = (Get-PBBuild); score = $score.Score; grade = $score.Grade; pointsLost = $score.Lost; measured = $score.Measured; unmeasured = $score.Unmeasured; breakdown = $score.Breakdown; checks = $checks } | ConvertTo-Json -Depth 6 }
        else {
            foreach ($c in $checks) {
                $pt = ""; if ($null -ne $c.Penalty -and $c.Measured -and $c.Penalty -gt 0) { $pt = (" [-{0}]" -f $c.Penalty) } elseif ($c.Measured -eq $false) { $pt = " [nao medido]" }
                Write-Host ("[{0,-4}] {1}: {2}{3}" -f $c.Status.ToUpper(), $c.Name, $c.Detail, $pt)
            }
            Write-Host ("Nota: {0}/100 ({1}); {2} ponto(s) descontados; {3} itens medidos" -f $score.Score, $score.Grade, $score.Lost, $score.Measured)
        }
        if ($score.Score -lt 55) { exit 1 }
    }
    "Report" { $p = if ($ReportDirectory) { New-PBReport -Directory $ReportDirectory } else { New-PBReport }; Write-Host $p }
    "Profile" {
        if (-not $Name) { Write-Host "Use -Name games | games_stable | work | economy | default"; exit 2 }
        if (-not (Invoke-PBProfileApply -Id $Name)) { exit 1 }
    }
    "Tweak" {
        if (-not $Name) { Show-Status; exit 0 }
        $ok = if ($Undo) { Invoke-PBTweakRevert -Id $Name } else { Invoke-PBTweakApply -Id $Name }
        if (-not $ok) { exit 1 }
    }
    "Revert" { if (-not (Invoke-PBRevertAll)) { exit 1 } }
    "Memory" { if ($Full) { [void](Invoke-PBRamClean) } else { [void](Invoke-PBMemoryCleanup -Level Light -Force) } }
    "License" { $l = $script:Lic; Write-Host (Get-PBBrandLine); Write-Host ("Edição: {0} | Estado: {1} | {2}" -f $l.Edition, $l.Status, $l.Message); if ($Json) { $l | ConvertTo-Json } ; if ($l.Lock) { exit 3 } }
    "InstallLicense" { if (-not $Name) { Write-Host "Use -Name <caminho do .lic>"; exit 2 }; if (-not (Install-PBLicense -Path $Name)) { exit 1 } }
    "Integrity" { $r = Test-PBIntegrity; Write-Host $r.Message; foreach ($x in @($r.Modified)) { Write-Host "  alterado: $x" }; foreach ($x in @($r.Missing)) { Write-Host "  ausente: $x" }; foreach ($x in @($r.Extra)) { Write-Host "  extra: $x" }; if ($r.Status -in @("modified", "badsig")) { exit 1 } }
    "Disk" { Invoke-PBDiskOptimize }
    "DiskHealth" {
        $h = @(Get-PBDiskHealth -Days 30)
        if ($Json) { $h | ConvertTo-Json -Depth 6 }
        else {
            foreach ($d in $h) { Write-Host ("[{0,-7}] {1} ({2} {3}, {4}) temp={5} desgaste={6}" -f $d.Status.ToUpper(), $d.Name, $d.Media, $d.Bus, (Format-PBBytes $d.SizeBytes), $d.TempC, $d.WearPct); foreach ($f in $d.Findings) { Write-Host "   - $f" }; foreach ($a in $d.Actions) { Write-Host "   > $a" } }
            if (@($h | Where-Object { $_.Status -eq "bad" }).Count -gt 0) { exit 1 }
        }
    }
    "Storage" {
        # Analisador de armazenamento (só leitura). -Name <unidade ou pasta>; sem -Name usa a unidade do Windows.
        $sp = $Name; if (-not $sp) { $sp = $env:SystemDrive + "\" }
        $s = New-PBStorageScan -Path $sp
        if ($null -eq $s) { Write-Host ("Pasta nao encontrada: " + $sp); exit 2 }
        $sum = Invoke-PBStorageScan -Scan $s -Quiet
        if ($Json) {
            [pscustomobject]@{ summary = $sum; top = @($s.Tree.Children | ForEach-Object { [pscustomobject]@{ name = $_.Name; path = $_.Path; bytes = $_.Size; files = $_.Files } }); topFiles = @($s.TopFiles | ForEach-Object { [pscustomobject]@{ path = $_.Path; bytes = $_.Size } }) } | ConvertTo-Json -Depth 5
        }
        else { Show-PBStorageReport -Scan $s -Top 20 }
        if ($sum.Error) { exit 1 }
    }
    "DiskBench" { if (-not $Name) { Write-Host "Use -Name <letra>, ex.: -Name C"; exit 2 }; [void](Invoke-PBDiskBenchmark -Letter $Name) }
    "DiskRepair" { if (-not $Name) { Write-Host "Use -Name <letra>, ex.: -Name D"; exit 2 }; Invoke-PBDiskRepair -Letter $Name -ScheduleOffline:$Schedule }
    "DiskMap" {
        # Mapa de setores (só leitura). -Full lê o volume inteiro; sem -Full, amostra rápida.
        if (-not $Name) { Write-Host "Use -Name <letra>, ex.: -Name C  (-Full = varredura completa)"; exit 2 }
        $mode = "Quick"; if ($Full) { $mode = "Full" }
        $s = New-PBSurfaceScan -Letter $Name -Mode $mode
        if ($null -eq $s) { exit 1 }
        $sum = Invoke-PBSurfaceScan -Scan $s
        if ($null -eq $sum) { exit 1 }
        Write-Host ""; Write-Host (Format-PBSurfaceText -Scan $s); Write-Host "Legenda: . bom   s lento   S muito lento   X não leu"
        if ($Json) { $sum | Select-Object * -ExcludeProperty Map | ConvertTo-Json -Depth 4 }
        [void](Export-PBSurfaceReport -Scan $s)
        if ($sum.Verdict -eq "bad") { exit 1 }
    }
    "DiskMapRepair" {
        # Varre, repara pelo mapa (reescreve arquivos nas áreas ruins) e relê. -Schedule agenda o chkdsk /r se sobrar área ilegível.
        if (-not $Name) { Write-Host "Use -Name <letra>, ex.: -Name D  (-Full = varredura completa; -Schedule = agenda chkdsk /r se sobrar área ilegível)"; exit 2 }
        $mode = "Quick"; if ($Full) { $mode = "Full" }
        $s = New-PBSurfaceScan -Letter $Name -Mode $mode
        if ($null -eq $s) { exit 1 }
        $sum = Invoke-PBSurfaceScan -Scan $s
        if ($null -eq $sum) { exit 1 }
        Invoke-PBSurfaceRepair -Scan $s
        Write-Host ""; Write-Host (Format-PBSurfaceText -Scan $s); Write-Host "Legenda: . bom   s lento   S muito lento   X não leu"
        if ($Schedule -and $s.Count(4) -gt 0) { Invoke-PBChkdskSurface -Letter $Name -ScheduleOffline }
        [void](Export-PBSurfaceReport -Scan $s)
        if ($s.Count(4) -gt 0) { exit 1 }
    }
    "DiskReport" { [void](Export-PBDiskReport -Open) }
    "Game" { if (-not (Invoke-PBGamingPrep -CloseLaunchers:$CloseLaunchers)) { exit 1 } }
    "GameChecks" {
        $c = @(Get-PBGameChecks)
        if ($Json) { [pscustomobject]@{ build = (Get-PBBuild); checks = $c; cap = (Get-PBFrameCapAdvice); validation = @(Get-PBGameValidationChecklist) } | ConvertTo-Json -Depth 5 }
        else {
            foreach ($x in $c) { Write-Host ("[{0,-4}] {1}: {2}" -f $x.Status.ToUpper(), $x.Title, $x.Detail) }
            Write-Host "Validação (antes/depois):"; foreach ($l in (Get-PBGameValidationChecklist)) { Write-Host "  - $l" }
        }
        if (@($c | Where-Object { $_.Status -eq "warn" }).Count -gt 0) { exit 1 }
    }
    "GameCache" { [void](Invoke-PBLauncherCachePurge -CloseRunning:$CloseLaunchers) }
    "GameShortcuts" { if (-not (Set-PBLightShortcuts -Enable (-not $Undo))) { exit 1 } }
    "GameEpic" { if (-not (Set-PBEpicLight -Enable (-not $Undo))) { exit 1 } }
    "GameDefender" { if (-not (Set-PBDefenderGameExclusions -Enable (-not $Undo))) { exit 1 } }
    "GameStandby" {
        if ($Name -notin @("on", "off")) { Write-Host "Use -Name on | off  (vigia de standby em jogo, só com RAM <= 16 GB; roda no monitor da bandeja)"; exit 2 }
        Set-PBSetting -Name "gameStandbyWatch" -Value ($Name -eq "on"); Write-Host ("Vigia de standby: " + $Name)
    }
    "Gpu" { foreach ($g in @(Get-PBGpuInfo)) { $a = Get-PBGpuAdvice -Gpu $g; Write-Host ("{0} | reconhecida: {1} {2} {3}" -f $g.Name, $a.Known, $a.Model, $a.FamilyName); foreach ($x in $a.Tips) { Write-Host "  - $x" } } }
    "Support" { [void](Export-PBSupportBundle) }
    "Stability" {
        $r = Get-PBStabilityReport -Days 30
        if ($Json) { $r | ConvertTo-Json -Depth 5 } else { $r.Findings | ForEach-Object { Write-Host "- $_" } }
    }
    "Clean" { [void](Invoke-PBCleanup -Ids @("user_temp", "win_temp")) }
    "Maintenance" { [void](Invoke-PBMaintenance) }
    "Optimize" {
        $r = Invoke-PBSmartOptimize -ApplyBaseline:($Name -eq "baseline")
        if ($Json) { $r | ConvertTo-Json -Depth 4 }
    }
    "Monitor" {
        $proc = @{}; [void](Get-PBTopProcesses -Prev $proc)
        while ($true) {
            $s = Get-PBSnapshot -ProcState $proc
            Write-Host ("CPU {0,3}% | RAM {1,3}% | GPU {2,3}% | VRAM {3} | Disco {4,3}% | Temp {5}" -f $s.Cpu, $s.RamPercent, $s.GpuUtil, (Format-PBBytes $s.GpuVramUsed), $s.Disk, $(if ($null -ne $s.TempC) { "$($s.TempC) C" } else { "n/d" }))
            Start-Sleep -Seconds 2
        }
    }
}
