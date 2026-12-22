# WinTunex © 2026 Richard Cabanêz. Todos os direitos reservados. Criado e de propriedade de Richard Cabanêz (uso conforme LICENCA.txt).
# Monitor em tempo real. Usa contadores via CIM (Win32_PerfFormattedData_*), que independem do idioma do Windows
# (Get-Counter falha em pt-BR com nomes em inglês). Temperatura: só o que o Windows expõe (zona térmica ACPI);
# a temperatura real da GPU/CPU exige o software do fabricante e não é inventada aqui.

$script:PBVramTotal = $null

function Get-PBVramTotalBytes {
    if ($null -ne $script:PBVramTotal) { return $script:PBVramTotal }
    $best = 0.0
    try {
        $base = "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}"
        foreach ($k in (Get-ChildItem -LiteralPath $base -ErrorAction SilentlyContinue)) {
            $p = Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction SilentlyContinue
            $v = $p.'HardwareInformation.qwMemorySize'
            if ($null -ne $v) {
                if ($v -is [byte[]]) { $v = [BitConverter]::ToUInt64($v, 0) }
                if ([double]$v -gt $best) { $best = [double]$v }
            }
        }
    }
    catch { }
    if ($best -le 0) {
        try { $best = [double](Get-CimInstance Win32_VideoController -ErrorAction Stop | Sort-Object AdapterRAM -Descending | Select-Object -First 1).AdapterRAM } catch { }
    }
    $script:PBVramTotal = $best
    return $best
}

function Get-PBGpuUsage {
    # Devolve @{ Util = 0..100; VramUsed = bytes }. Util = maior soma por adaptador entre os tipos 3D/Compute/Copy/Video.
    $res = @{ Util = 0; VramUsed = 0.0 }
    try {
        # Filtra no WMI só os motores 3D/Compute (os que contam como "uso da GPU"): bem menos instâncias para processar.
        $eng = Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine -Filter "Name LIKE '%engtype_3D' OR Name LIKE '%engtype_Compute%'" -ErrorAction Stop
        $sums = @{}
        foreach ($e in $eng) {
            if ($e.Name -notmatch "luid_(0x[0-9A-Fa-f]+_0x[0-9A-Fa-f]+)_phys_\d+_eng_\d+_engtype_(\w+)") { continue }
            $luid = $Matches[1]; $type = $Matches[2]
            if ($type -notin @("3D", "Compute_0", "Compute", "VideoDecode", "VideoEncode", "Copy")) { continue }
            $key = "$luid|$type"
            if (-not $sums.ContainsKey($key)) { $sums[$key] = 0.0 }
            $sums[$key] += [double]$e.UtilizationPercentage
        }
        $max = 0.0
        foreach ($v in $sums.Values) { if ($v -gt $max) { $max = $v } }
        $res.Util = [int][math]::Min(100, [math]::Round($max))
    }
    catch { }
    try {
        $mem = Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUAdapterMemory -ErrorAction Stop
        $maxUsed = 0.0
        foreach ($m in $mem) { if ([double]$m.DedicatedUsage -gt $maxUsed) { $maxUsed = [double]$m.DedicatedUsage } }
        $res.VramUsed = $maxUsed
    }
    catch { }
    return $res
}

function Get-PBTemperatureC {
    try {
        $z = Get-CimInstance -Namespace "root/wmi" -ClassName MSAcpi_ThermalZoneTemperature -ErrorAction Stop
        $max = 0.0
        foreach ($t in $z) { $c = ([double]$t.CurrentTemperature / 10) - 273.15; if ($c -gt $max -and $c -lt 130) { $max = $c } }
        if ($max -gt 0) { return [math]::Round($max, 0) }
    }
    catch { }
    return $null
}

function Get-PBTopProcesses {
    # $Prev: hashtable PID -> @{Cpu=segundos; Time=datetime}, atualizada a cada chamada.
    param ([hashtable]$Prev, [int]$Top = 6)

    $now = Get-Date
    $cores = [Environment]::ProcessorCount
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($p in (Get-Process -ErrorAction SilentlyContinue)) {
        $cpu = 0.0
        try { $cpu = $p.TotalProcessorTime.TotalSeconds } catch { continue }
        $pct = 0.0
        if ($Prev.ContainsKey($p.Id)) {
            $dt = ($now - $Prev[$p.Id].Time).TotalSeconds
            if ($dt -gt 0.2) { $pct = [math]::Max(0, ($cpu - $Prev[$p.Id].Cpu) / $dt / $cores * 100) }
        }
        $Prev[$p.Id] = @{ Cpu = $cpu; Time = $now }
        $rows.Add([pscustomobject]@{ Id = $p.Id; Name = $p.ProcessName; Cpu = [math]::Round($pct, 1); RamBytes = [double]$p.WorkingSet64 })
    }
    return [pscustomobject]@{
        ByCpu = @($rows | Sort-Object Cpu -Descending | Select-Object -First $Top)
        ByRam = @($rows | Sort-Object RamBytes -Descending | Select-Object -First $Top)
    }
}

function Get-PBSelfStats {
    # Quanto o próprio WinTunex consome (processo atual): CPU, RAM e bytes gravados em disco desde que abriu.
    # Serve para provar que o programa não pesa nem escreve em excesso.
    param ([hashtable]$State)
    try {
        $me = [System.Diagnostics.Process]::GetCurrentProcess()
        $now = Get-Date
        $cpuSec = $me.TotalProcessorTime.TotalSeconds
        $pct = 0.0
        if ($State.ContainsKey("__selfcpu")) {
            $dt = ($now - $State["__selfcpu"].Time).TotalSeconds
            if ($dt -gt 0.2) { $pct = [math]::Max(0, ($cpuSec - $State["__selfcpu"].Cpu) / $dt / [Environment]::ProcessorCount * 100) }
        }
        $State["__selfcpu"] = @{ Cpu = $cpuSec; Time = $now }
        $written = 0.0
        try {
            $w = Get-CimInstance Win32_Process -Filter ("ProcessId={0}" -f $me.Id) -ErrorAction Stop
            $written = [double]$w.WriteTransferCount
            if (-not $State.ContainsKey("__selfwrite0")) { $State["__selfwrite0"] = $written }
        }
        catch { }
        $base = 0.0; if ($State.ContainsKey("__selfwrite0")) { $base = [double]$State["__selfwrite0"] }
        return [pscustomobject]@{ CpuPercent = [math]::Round($pct, 1); RamBytes = [double]$me.WorkingSet64; WrittenBytes = [math]::Max(0, $written - $base) }
    }
    catch { return $null }
}

function Get-PBSnapshot {
    param ([hashtable]$ProcState = $null, [switch]$NoProcesses, [switch]$NoGpu)

    $s = [ordered]@{
        Time = Get-Date; Cpu = 0; RamPercent = 0; RamUsed = 0.0; RamTotal = 0.0; Disk = 0; DiskRead = 0.0; DiskWrite = 0.0
        NetDown = 0.0; NetUp = 0.0; GpuUtil = 0; GpuVramUsed = 0.0; GpuVramTotal = 0.0; TempC = $null; TopCpu = @(); TopRam = @()
        Self = $null
    }
    if (-not (Test-PBWindows)) { return [pscustomobject]$s }

    try { $s.Cpu = [int](Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'" -ErrorAction Stop).PercentProcessorTime } catch { }
    try {
        $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
        $s.RamTotal = [double]$os.TotalVisibleMemorySize * 1KB
        $s.RamUsed = $s.RamTotal - ([double]$os.FreePhysicalMemory * 1KB)
        $s.RamPercent = [int][math]::Round(100 * $s.RamUsed / $s.RamTotal)
    }
    catch { }
    try {
        $d = Get-CimInstance Win32_PerfFormattedData_PerfDisk_PhysicalDisk -Filter "Name='_Total'" -ErrorAction Stop
        $s.Disk = [int][math]::Min(100, [double]$d.PercentDiskTime)
        $s.DiskRead = [double]$d.DiskReadBytesPersec; $s.DiskWrite = [double]$d.DiskWriteBytesPersec
    }
    catch { }
    try {
        foreach ($n in (Get-CimInstance Win32_PerfFormattedData_Tcpip_NetworkInterface -ErrorAction Stop)) {
            $s.NetDown += [double]$n.BytesReceivedPersec; $s.NetUp += [double]$n.BytesSentPersec
        }
    }
    catch { }
    if (-not $NoGpu) {
        $g = Get-PBGpuUsage
        $s.GpuUtil = $g.Util; $s.GpuVramUsed = $g.VramUsed; $s.GpuVramTotal = Get-PBVramTotalBytes
    }
    $s.TempC = Get-PBTemperatureC
    if ($null -ne $ProcState) { $s.Self = Get-PBSelfStats -State $ProcState }

    if (-not $NoProcesses -and $null -ne $ProcState) {
        $t = Get-PBTopProcesses -Prev $ProcState
        $s.TopCpu = $t.ByCpu; $s.TopRam = $t.ByRam
    }
    return [pscustomobject]$s
}

function Test-PBSnapshotAlerts {
    # Devolve mensagens de alerta para um snapshot (limiares em $T).
    param ($Snap, $T = $null)
    if ($null -eq $T) { $T = @{ Ram = 90; Cpu = 95; Disk = 98; Gpu = 99; Temp = 90 } }
    $a = New-Object System.Collections.Generic.List[string]
    if ($Snap.RamPercent -ge $T.Ram) { $a.Add(("Memória RAM em {0}% — considere liberar RAM." -f $Snap.RamPercent)) }
    if ($Snap.Cpu -ge $T.Cpu) { $a.Add(("CPU em {0}%." -f $Snap.Cpu)) }
    if ($Snap.Disk -ge $T.Disk) { $a.Add(("Disco ocupado em {0}%." -f $Snap.Disk)) }
    if ($null -ne $Snap.TempC -and $Snap.TempC -ge $T.Temp) { $a.Add(("Temperatura ACPI em {0} °C." -f $Snap.TempC)) }
    return @($a)
}

function Start-PBMonitorWorker {
    # Roda a coleta em outro runspace e deixa o último snapshot em $State.Snap (hashtable sincronizada).
    param ([Parameter(Mandatory)]$State, [int]$IntervalMs = 3000)

    $State.Run = $true
    $State.Pause = $false
    $root = Get-PBRoot
    $rs = [runspacefactory]::CreateRunspace()
    $rs.ApartmentState = "MTA"
    $rs.Open()
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript({
            param($State, $Root, $Interval)
            Import-Module (Join-Path $Root "modules\Core.psm1") -Force -DisableNameChecking
            Import-Module (Join-Path $Root "modules\Memory.psm1") -Force -DisableNameChecking
            Import-Module (Join-Path $Root "modules\Monitor.psm1") -Force -DisableNameChecking
            # O monitor nunca compete com o que você está fazendo: prioridade baixa, pausa com a janela minimizada e a
            # lista de processos (a parte mais cara) só a cada 2 coletas.
            [System.Threading.Thread]::CurrentThread.Priority = [System.Threading.ThreadPriority]::BelowNormal
            $proc = @{}
            [void](Get-PBTopProcesses -Prev $proc)   # primeira leitura só marca a base do cálculo de CPU
            $tick = 0
            $lastCpu = @(); $lastRam = @()
            while ($State.Run) {
                if ($State.Pause) { Start-Sleep -Milliseconds 500; continue }
                try {
                    $tick++
                    if (($tick % 2) -eq 1) {
                        $snap = Get-PBSnapshot -ProcState $proc
                        $lastCpu = $snap.TopCpu; $lastRam = $snap.TopRam
                    }
                    else {
                        $snap = Get-PBSnapshot -ProcState $proc -NoProcesses
                        $snap.TopCpu = $lastCpu; $snap.TopRam = $lastRam
                    }
                    $State.Snap = $snap; $State.Error = $null
                }
                catch { $State.Error = $_.Exception.Message }
                $slept = 0
                while ($State.Run -and -not $State.Pause -and $slept -lt $Interval) { Start-Sleep -Milliseconds 200; $slept += 200 }
            }
        }).AddArgument($State).AddArgument($root).AddArgument($IntervalMs)
    $handle = $ps.BeginInvoke()
    return [pscustomobject]@{ PowerShell = $ps; Runspace = $rs; Handle = $handle; State = $State }
}

function Stop-PBMonitorWorker {
    param ($Worker)
    if ($null -eq $Worker) { return }
    try { $Worker.State.Run = $false } catch { }
    try { [void]$Worker.PowerShell.BeginStop($null, $null) } catch { }
    try { $Worker.Runspace.Dispose() } catch { }
}

Export-ModuleMember -Function *
