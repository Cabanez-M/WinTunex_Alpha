# WinTunex © 2026 Richard Cabanêz. Todos os direitos reservados. Criado e de propriedade de Richard Cabanêz (uso conforme LICENCA.txt).
# Verificação de saúde do PC: cada checagem devolve Status (ok/warn/bad/info), um texto e, quando existe, a ação
# que corrige. A nota final (0-100) é 100 menos os pontos descontados por cada checagem; cada desconto é GRADUADO
# (curva contínua sobre a medição real, não degraus fixos) e mostrado ao usuário. Itens que não puderam ser lidos
# não descontam nem somam: aparecem como "não medido". A nota avalia saúde e manutenção do Windows, não FPS. Nada é alterado aqui.

function New-PBCheck {
    # Penalty = pontos descontados da nota (0 = nada); Max = o máximo que este item pode descontar; Measured = $false quando não foi possível ler.
    param ([string]$Id, [string]$Name, [string]$Status, [string]$Detail, [string]$Fix = "", [string]$FixLabel = "", [double]$Penalty = 0, [double]$Max = 0, [bool]$Measured = $true)
    if ($Penalty -lt 0) { $Penalty = 0 }
    if ($Max -gt 0 -and $Penalty -gt $Max) { $Penalty = $Max }
    return [pscustomobject]@{ Id = $Id; Name = $Name; Status = $Status; Detail = $Detail; Fix = $Fix; FixLabel = $FixLabel
        Penalty = [math]::Round($Penalty, 1); Max = $Max; Measured = $Measured }
}

function Get-PBCurve {
    # Interpolação linear por partes. Pontos = pares (x, desconto) em x crescente; fora da faixa, usa a ponta.
    param ([double]$Value, [object[]]$Points)
    $first = $Points[0]; $last = $Points[$Points.Count - 1]
    if ($Value -le $first[0]) { return [double]$first[1] }
    if ($Value -ge $last[0]) { return [double]$last[1] }
    for ($i = 1; $i -lt $Points.Count; $i++) {
        $a = $Points[$i - 1]; $b = $Points[$i]
        if ($Value -le $b[0]) {
            $span = [double]($b[0] - $a[0])
            if ($span -le 0) { return [double]$b[1] }
            return [double]($a[1] + ($b[1] - $a[1]) * (($Value - $a[0]) / $span))
        }
    }
    return [double]$last[1]
}

function Get-PBPendingRebootReasons {
    $r = @()
    if (Test-Path -LiteralPath "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending") { $r += "componentes do Windows (servicing)" }
    if (Test-Path -LiteralPath "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired") { $r += "Windows Update" }
    $v = Get-PBRegValue -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager" -Name "PendingFileRenameOperations"
    if ($v.Exists) { $r += "arquivos a substituir no próximo boot (instalador/atualização)" }
    return $r
}

function Test-PBPendingReboot {
    return (@(Get-PBPendingRebootReasons).Count -gt 0)
}

function Get-PBHealthChecks {
    param ([switch]$Fast)

    $c = New-Object System.Collections.Generic.List[object]
    if (-not (Test-PBWindows)) { return $c.ToArray() }

    # Espaço em disco (unidade do Windows): desconto pelo MAIOR entre % livre e GB livres
    try {
        $sysDrive = $env:SystemDrive.TrimEnd(":")
        $vol = Get-Volume -DriveLetter $sysDrive -ErrorAction Stop
        $pct = 100 * $vol.SizeRemaining / $vol.Size
        $gb = $vol.SizeRemaining / 1GB
        $txt = "{0} livres de {1} ({2:N0}%)" -f (Format-PBBytes $vol.SizeRemaining), (Format-PBBytes $vol.Size), $pct
        $pen = [math]::Max((Get-PBCurve $pct @(@(0, 20), @(5, 13), @(10, 7), @(15, 3), @(25, 0))), (Get-PBCurve $gb @(@(0, 20), @(10, 13), @(20, 6), @(40, 0))))
        $st = "ok"
        if ($vol.SizeRemaining -lt 10GB -or $pct -lt 5) { $st = "bad" } elseif ($vol.SizeRemaining -lt 20GB -or $pct -lt 10) { $st = "warn" }
        $fix = ""; $fixLabel = ""
        if ($pen -ge 1) { $fix = "cleanup"; $fixLabel = "Ir para Limpeza" }
        $c.Add((New-PBCheck "disk_space" "Espaço na unidade do Windows ($($env:SystemDrive))" $st $txt $fix $fixLabel -Penalty $pen -Max 20))
    }
    catch { $c.Add((New-PBCheck "disk_space" "Espaço na unidade do Windows" "info" "Não foi possível ler." -Measured $false)) }

    # Saúde física dos discos: status do Windows + desgaste, temperatura e erros não corrigidos (quando o disco informa)
    try {
        foreach ($d in (Get-PhysicalDisk -ErrorAction Stop)) {
            $st = "ok"; $pen = 0.0; $notes = @()
            if ($d.HealthStatus -eq "Unhealthy") { $st = "bad"; $pen += 25; $notes += "Windows marca o disco como NÃO saudável" }
            elseif ($d.HealthStatus -ne "Healthy") { $st = "warn"; $pen += 10; $notes += "Windows marca o disco como " + $d.HealthStatus }
            $smart = "SMART não informado por este disco"
            try {
                $rc = $d | Get-StorageReliabilityCounter -ErrorAction Stop
                if ($null -ne $rc) {
                    $bits = @()
                    if ($null -ne $rc.Wear) {
                        $w = [int]$rc.Wear; $bits += "desgaste $w%"
                        $pw = Get-PBCurve $w @(@(50, 0), @(80, 5), @(95, 12), @(100, 15))
                        if ($pw -gt 0) { $pen += $pw; $notes += "desgaste alto" }
                    }
                    if ($null -ne $rc.Temperature -and [int]$rc.Temperature -gt 0) {
                        $tp = [int]$rc.Temperature; $bits += "$tp °C"
                        $pt = Get-PBCurve $tp @(@(60, 0), @(70, 3), @(80, 8))
                        if ($pt -gt 0) { $pen += $pt; $notes += "temperatura alta" }
                    }
                    $unc = [int64]0
                    if ($null -ne $rc.ReadErrorsUncorrected) { $unc += [int64]$rc.ReadErrorsUncorrected }
                    if ($null -ne $rc.WriteErrorsUncorrected) { $unc += [int64]$rc.WriteErrorsUncorrected }
                    if ($unc -gt 0) { $pen += [math]::Min(15, 6 + $unc); $notes += "$unc erro(s) de leitura/escrita não corrigidos"; $bits += "$unc erro(s) não corrigidos" }
                    if ($bits.Count -gt 0) { $smart = "SMART: " + ($bits -join ", ") }
                }
            }
            catch { }
            if ($pen -ge 10 -and $st -eq "ok") { $st = "warn" }
            if ($pen -ge 20) { $st = "bad" }
            $detail = "{0} — {1} — {2}; {3}" -f $d.HealthStatus, $d.MediaType, (Format-PBBytes $d.Size), $smart
            if ($notes.Count -gt 0) { $detail += " (" + ($notes -join "; ") + ")" }
            $fix = ""; $fixLabel = ""; if ($pen -ge 1) { $fix = "disk"; $fixLabel = "Ver Discos e SSD" }
            $c.Add((New-PBCheck "disk_health_$($d.DeviceId)" "Disco: $($d.FriendlyName)" $st $detail $fix $fixLabel -Penalty $pen -Max 30))
        }
    }
    catch { }

    # RAM: pressão real = o que NÃO está disponível; o cache em espera é reaproveitável e conta como disponível
    try {
        $m = Get-PBMemoryInfo
        $avail = $m.FreeBytes + $m.StandbyBytes
        $standbyRead = ($m.StandbyBytes -gt 0)
        $pressure = $m.UsedPercent
        if ($m.TotalBytes -gt 0 -and $standbyRead) { $pressure = [math]::Round(100 * (1 - [math]::Min($m.TotalBytes, $avail) / $m.TotalBytes)) }
        $pen = Get-PBCurve $pressure @(@(70, 0), @(80, 3), @(90, 8), @(100, 12))
        $st = "ok"; if ($pressure -ge 90) { $st = "bad" } elseif ($pressure -ge 80) { $st = "warn" }
        $fix = ""; $fixLabel = ""; if ($pen -ge 1) { $fix = "memory"; $fixLabel = "Liberar RAM" }
        $note = ""; if (-not $standbyRead) { $note = " (cache em espera não lido: usando só a RAM livre)" }
        $c.Add((New-PBCheck "ram" "Pressão de memória RAM" $st ("{0:N0}% indisponível; {1}% ocupada por programas e cache ({2} de {3}); em espera/reaproveitável: {4}{5}" -f $pressure, $m.UsedPercent, (Format-PBBytes $m.UsedBytes), (Format-PBBytes $m.TotalBytes), (Format-PBBytes $m.StandbyBytes), $note) $fix $fixLabel -Penalty $pen -Max 12))
    }
    catch { $c.Add((New-PBCheck "ram" "Pressão de memória RAM" "info" "Não foi possível ler." -Measured $false)) }

    # Tempo ligado e reinício pendente
    try {
        $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
        $days = ((Get-Date) - $os.LastBootUpTime).TotalDays
        $pen = Get-PBCurve $days @(@(7, 0), @(14, 2), @(21, 4), @(45, 6))
        $st = "ok"; if ($pen -ge 3) { $st = "warn" }
        $c.Add((New-PBCheck "uptime" "Tempo desde o último boot completo" $st ("{0:N1} dias (com inicialização rápida ligada, 'desligar' não reinicia o kernel)" -f $days) -Penalty $pen -Max 6))
    }
    catch { $c.Add((New-PBCheck "uptime" "Tempo desde o último boot completo" "info" "Não foi possível ler." -Measured $false)) }
    $rr = @(Get-PBPendingRebootReasons)
    if ($rr.Count -gt 0) { $c.Add((New-PBCheck "reboot" "Reinício pendente" "warn" ("Aguardando reinício: " + ($rr -join "; ") + ". Reiniciar o PC resolve; a otimização não consegue.") -Penalty 5 -Max 5)) }
    else { $c.Add((New-PBCheck "reboot" "Reinício pendente" "ok" "Nenhum." -Max 5)) }

    # Defender: proteção em tempo real e idade das definições
    try {
        $mp = Get-MpComputerStatus -ErrorAction Stop
        $age = [int]$mp.AntivirusSignatureAge
        $st = "ok"; $d = "Proteção em tempo real ligada; definições com $age dia(s)."
        $pen = Get-PBCurve $age @(@(3, 0), @(7, 3), @(30, 8))
        if (-not $mp.RealTimeProtectionEnabled) { $st = "bad"; $d = "Proteção em tempo real DESLIGADA."; $pen = 25 }
        elseif ($age -gt 7) { $st = "warn" }
        $c.Add((New-PBCheck "defender" "Microsoft Defender" $st $d -Penalty $pen -Max 25))
    }
    catch { $c.Add((New-PBCheck "defender" "Antivírus" "info" "Não foi possível consultar o Defender (outro antivírus instalado?). Não conta na nota." -Measured $false)) }

    # Firewall do Windows
    try {
        $fw = @(Get-NetFirewallProfile -ErrorAction Stop)
        $off = @($fw | Where-Object { -not $_.Enabled })
        if ($off.Count -gt 0) { $c.Add((New-PBCheck "firewall" "Firewall do Windows" "warn" ("Desligado em: " + (($off | ForEach-Object { $_.Name }) -join ", ") + ". Se outro firewall gerencia a rede, é esperado.") -Penalty ([math]::Min(10, 4 * $off.Count)) -Max 10)) }
        else { $c.Add((New-PBCheck "firewall" "Firewall do Windows" "ok" "Ligado nos perfis Domínio, Privado e Público." -Max 10)) }
    }
    catch { $c.Add((New-PBCheck "firewall" "Firewall do Windows" "info" "Não foi possível consultar." -Measured $false)) }

    # Inicialização
    try {
        $items = @(Get-PBStartupItems)
        $on = @($items | Where-Object Enabled).Count
        $pen = Get-PBCurve $on @(@(10, 0), @(15, 2), @(25, 6), @(40, 8))
        $st = "ok"; if ($on -gt 25) { $st = "bad" } elseif ($on -gt 15) { $st = "warn" }
        $fix = ""; $fixLabel = ""; if ($pen -ge 1) { $fix = "startup"; $fixLabel = "Ver inicialização" }
        $c.Add((New-PBCheck "startup" "Programas na inicialização" $st "$on ativos de $($items.Count) listados" $fix $fixLabel -Penalty $pen -Max 8))
    }
    catch { }

    # Ponto de restauração
    try {
        $rp = @(Get-ComputerRestorePoint -ErrorAction Stop | Sort-Object CreationTime -Descending)
        if ($rp.Count -gt 0) {
            $when = [Management.ManagementDateTimeConverter]::ToDateTime($rp[0].CreationTime)
            $age = ((Get-Date) - $when).TotalDays
            $st = "ok"; $pen = 0.0; if ($age -gt 60) { $st = "info"; $pen = 1 }
            $c.Add((New-PBCheck "restore" "Ponto de restauração" $st ("Último: {0:dd/MM/yyyy} ({1:N0} dias)" -f $when, $age) -Penalty $pen -Max 2))
        }
        else { $c.Add((New-PBCheck "restore" "Ponto de restauração" "info" "Nenhum. O WinTunex cria um antes de aplicar perfis." -Penalty 2 -Max 2)) }
    }
    catch { $c.Add((New-PBCheck "restore" "Ponto de restauração" "info" "Proteção do sistema desligada ou indisponível." -Penalty 2 -Max 2)) }

    if (-not $Fast) {
        # Estabilidade (eventos de GPU/hardware, 7 dias): desconto por contagem de cada tipo de evento
        try {
            $rep = Get-PBStabilityReport -Days 7
            $st = $rep.Score
            $pen = [math]::Min(25, 3 * $rep.Tdr + 8 * $rep.Whea + 10 * $rep.BugCheck + 4 * $rep.KernelPower41 + [math]::Min(5, [int]$rep.GpuDriverErrors))
            $d = ("{0} reset(s) de driver de vídeo, {1} erro(s) WHEA, {2} reinício(s) inesperado(s), {3} tela(s) azul(is) em 7 dias" -f $rep.Tdr, $rep.Whea, $rep.KernelPower41, $rep.BugCheck)
            $fix = ""; $fixLabel = ""; if ($st -ne "ok") { $fix = "gpu"; $fixLabel = "Diagnóstico de GPU" }
            $c.Add((New-PBCheck "stability" "Estabilidade (GPU/hardware)" $st $d $fix $fixLabel -Penalty $pen -Max 25))
        }
        catch { $c.Add((New-PBCheck "stability" "Estabilidade (GPU/hardware)" "info" "Não foi possível ler o log do sistema." -Measured $false)) }

        # Atualizações do Windows: idade da última correção instalada (só a data; não baixa nada)
        try {
            $hf = @(Get-HotFix -ErrorAction Stop | Where-Object { $null -ne $_.InstalledOn } | Sort-Object InstalledOn -Descending)
            if ($hf.Count -gt 0) {
                $age = ((Get-Date) - [datetime]$hf[0].InstalledOn).TotalDays
                $pen = Get-PBCurve $age @(@(45, 0), @(90, 3), @(180, 8))
                $st = "ok"; if ($pen -ge 3) { $st = "warn" }
                $c.Add((New-PBCheck "updates" "Atualizações do Windows" $st ("Última correção instalada em {0:dd/MM/yyyy} ({1:N0} dias)" -f [datetime]$hf[0].InstalledOn, $age) -Penalty $pen -Max 8))
            }
            else { $c.Add((New-PBCheck "updates" "Atualizações do Windows" "info" "O Windows não informou a data das correções instaladas. Não conta na nota." -Measured $false)) }
        }
        catch { $c.Add((New-PBCheck "updates" "Atualizações do Windows" "info" "Não foi possível consultar as correções instaladas. Não conta na nota." -Measured $false)) }
    }

    # Ajustes aplicados pelo WinTunex (informativo)
    try {
        $n = (Get-PBBackupStore).Count
        $c.Add((New-PBCheck "tweaks" "Ajustes do WinTunex aplicados" "info" "$n (todos reversíveis em Histórico e desfazer)"))
    }
    catch { }

    return $c.ToArray()
}

function Get-PBHealthScore {
    # Nota = 100 - soma dos descontos graduados. Devolve também o detalhamento (quem descontou quanto) e quantos itens foram medidos.
    param ($Checks)
    $lost = 0.0
    $items = @()
    $unmeasured = @()
    $measured = 0
    foreach ($x in @($Checks)) {
        $pen = 0.0; if ($null -ne $x.Penalty) { $pen = [double]$x.Penalty }
        $isMeasured = $true; if ($null -ne $x.Measured) { $isMeasured = [bool]$x.Measured }
        # compatibilidade: checagens antigas sem Penalty usam os degraus antigos
        if ($null -eq $x.Penalty) { if ($x.Status -eq "bad") { $pen = 15 } elseif ($x.Status -eq "warn") { $pen = 6 } }
        if (-not $isMeasured) { $unmeasured += $x.Name; continue }
        if ($x.Id -ne "tweaks") { $measured++ }
        if ($pen -gt 0) {
            $lost += $pen
            $items += [pscustomobject]@{ Id = $x.Id; Name = $x.Name; Lost = [math]::Round($pen, 1); Detail = $x.Detail; Fix = $x.Fix; FixLabel = $x.FixLabel }
        }
    }
    $score = [int][math]::Round(100 - $lost)
    if ($score -lt 0) { $score = 0 }
    if ($score -gt 100) { $score = 100 }
    $grade = "Excelente"
    if ($score -lt 90) { $grade = "Bom" }
    if ($score -lt 75) { $grade = "Atenção" }
    if ($score -lt 55) { $grade = "Crítico" }
    $sorted = @($items | Sort-Object -Property Lost -Descending)
    return [pscustomobject]@{ Score = $score; Grade = $grade; Lost = [math]::Round($lost, 1); Breakdown = $sorted; Measured = $measured; Unmeasured = @($unmeasured) }
}

function Invoke-PBHealthCheck {
    Write-PBLog "Verificando a saúde do PC..." -Level Step
    $checks = Get-PBHealthChecks
    foreach ($x in $checks) {
        $lvl = switch ($x.Status) { "ok" { "Ok" } "warn" { "Warn" } "bad" { "Error" } default { "Info" } }
        Write-PBLog ("{0}: {1}" -f $x.Name, $x.Detail) -Level $lvl
    }
    $s = Get-PBHealthScore $checks
    Write-PBLog ("Nota de saúde: {0}/100 ({1}); {2} ponto(s) descontados em {3} item(ns)." -f $s.Score, $s.Grade, $s.Lost, @($s.Breakdown).Count) -Level Step
    foreach ($b in $s.Breakdown) { Write-PBLog ("  -{0}  {1}" -f $b.Lost, $b.Name) -Level Info }
    if (@($s.Unmeasured).Count -gt 0) { Write-PBLog ("  Não medidos (não contam na nota): " + (@($s.Unmeasured) -join ", ")) -Level Info }
    Add-PBJournal -Action "health" -Target "check" -Detail ("{0}/100" -f $s.Score)
    return $checks
}

Export-ModuleMember -Function *
