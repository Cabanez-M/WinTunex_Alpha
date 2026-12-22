# WinTunex © 2026 Richard Cabanêz. Todos os direitos reservados. Criado e de propriedade de Richard Cabanêz (uso conforme LICENCA.txt).
# Saúde, temperatura, desempenho e reparo de SSD/HDD.
#   Saúde:   status do Windows, contadores de confiabilidade (SMART: temperatura, desgaste, horas, erros) e eventos do
#            sistema (disk/Ntfs/stornvme/storahci) dos últimos dias. O WinTunex só lê; nada é alterado.
#   Teste:   leitura/escrita sequencial e acesso aleatório 4K, sem cache do Windows (arquivo temporário apagado ao fim).
#   Reparo:  verifica e corrige o sistema de arquivos (chkdsk), reenvia TRIM no SSD e agenda a verificação offline quando
#            o volume está em uso. Não recupera desgaste de SSD nem setores físicos ruins: isso só trocando o disco.

function Initialize-PBDiskBenchNative {
    if ("WinTunex.DiskBench" -as [type]) { return }
    Add-Type -TypeDefinition @"
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace WinTunex
{
    public static class DiskBench
    {
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr sec, uint disp, uint flags, IntPtr tmpl);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool ReadFile(SafeFileHandle h, IntPtr buf, uint n, out uint read, IntPtr ov);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool WriteFile(SafeFileHandle h, IntPtr buf, uint n, out uint written, IntPtr ov);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool SetFilePointerEx(SafeFileHandle h, long dist, out long newPos, uint method);

        const uint GENERIC_READ = 0x80000000, GENERIC_WRITE = 0x40000000, CREATE_ALWAYS = 2, OPEN_EXISTING = 3;
        const uint FLAG_NO_BUFFERING = 0x20000000, FLAG_WRITE_THROUGH = 0x80000000;
        public static int LastError = 0;

        static SafeFileHandle Open(string path, bool write, bool create)
        {
            uint access = write ? (GENERIC_READ | GENERIC_WRITE) : GENERIC_READ;
            SafeFileHandle h = CreateFile(path, access, 0, IntPtr.Zero, create ? CREATE_ALWAYS : OPEN_EXISTING, FLAG_NO_BUFFERING | FLAG_WRITE_THROUGH, IntPtr.Zero);
            if (h.IsInvalid) LastError = Marshal.GetLastWin32Error();
            return h;
        }

        static IntPtr Align(IntPtr raw) { long a = (raw.ToInt64() + 4095L) & ~4095L; return new IntPtr(a); }

        // MB/s ou -1 em erro (ver LastError). Dados pseudoaleatórios (não comprimíveis).
        public static double SeqWrite(string path, long total, int block)
        {
            LastError = 0;
            IntPtr raw = Marshal.AllocHGlobal(block + 4096);
            try
            {
                IntPtr buf = Align(raw);
                byte[] tmp = new byte[block]; new Random().NextBytes(tmp); Marshal.Copy(tmp, 0, buf, block);
                using (SafeFileHandle h = Open(path, true, true))
                {
                    if (h.IsInvalid) return -1;
                    Stopwatch sw = Stopwatch.StartNew();
                    long done = 0; long n = 0;
                    while (done < total)
                    {
                        Marshal.WriteInt64(buf, 0, n++);
                        uint w;
                        if (!WriteFile(h, buf, (uint)block, out w, IntPtr.Zero) || w == 0) { LastError = Marshal.GetLastWin32Error(); return -1; }
                        done += w;
                    }
                    sw.Stop();
                    return (done / 1048576.0) / Math.Max(0.001, sw.Elapsed.TotalSeconds);
                }
            }
            finally { Marshal.FreeHGlobal(raw); }
        }

        public static double SeqRead(string path, long total, int block)
        {
            LastError = 0;
            IntPtr raw = Marshal.AllocHGlobal(block + 4096);
            try
            {
                IntPtr buf = Align(raw);
                using (SafeFileHandle h = Open(path, false, false))
                {
                    if (h.IsInvalid) return -1;
                    Stopwatch sw = Stopwatch.StartNew();
                    long done = 0;
                    while (done < total)
                    {
                        uint r;
                        if (!ReadFile(h, buf, (uint)block, out r, IntPtr.Zero)) { LastError = Marshal.GetLastWin32Error(); return -1; }
                        if (r == 0) break;
                        done += r;
                    }
                    sw.Stop();
                    return (done / 1048576.0) / Math.Max(0.001, sw.Elapsed.TotalSeconds);
                }
            }
            finally { Marshal.FreeHGlobal(raw); }
        }

        // Operações por segundo (profundidade de fila 1) em posições aleatórias alinhadas, por "millis" ms.
        public static double Rand(string path, long fileBytes, int block, int millis, bool write)
        {
            LastError = 0;
            IntPtr raw = Marshal.AllocHGlobal(block + 4096);
            try
            {
                IntPtr buf = Align(raw);
                byte[] tmp = new byte[block]; new Random().NextBytes(tmp); Marshal.Copy(tmp, 0, buf, block);
                long blocks = fileBytes / block;
                if (blocks < 2) { LastError = 87; return -1; }
                Random rnd = new Random();
                using (SafeFileHandle h = Open(path, write, false))
                {
                    if (h.IsInvalid) return -1;
                    Stopwatch sw = Stopwatch.StartNew();
                    long ops = 0;
                    while (sw.ElapsedMilliseconds < millis)
                    {
                        long pos = (long)(rnd.NextDouble() * (blocks - 1)) * block;
                        long np;
                        if (!SetFilePointerEx(h, pos, out np, 0)) { LastError = Marshal.GetLastWin32Error(); return -1; }
                        uint n; bool ok;
                        if (write) { Marshal.WriteInt64(buf, 0, ops); ok = WriteFile(h, buf, (uint)block, out n, IntPtr.Zero); }
                        else ok = ReadFile(h, buf, (uint)block, out n, IntPtr.Zero);
                        if (!ok) { LastError = Marshal.GetLastWin32Error(); return -1; }
                        ops++;
                    }
                    sw.Stop();
                    return ops / Math.Max(0.001, sw.Elapsed.TotalSeconds);
                }
            }
            finally { Marshal.FreeHGlobal(raw); }
        }
    }
}
"@
}

# ---------------------------------------------------------------------------------------------------------------------
# Saúde
# ---------------------------------------------------------------------------------------------------------------------
function Get-PBDiskEventIds { return @(7, 11, 15, 51, 55, 98, 129, 153, 157) }

function Get-PBDiskEvents {
    # Eventos de disco/sistema de arquivos. Devolve objetos {Id, Time, Disk (número ou -1), Letter (ou ""), Provider}.
    param ([int]$Days = 30)
    $list = @()
    if (-not (Test-PBWindows)) { return $list }
    try {
        $f = @{ LogName = "System"; ProviderName = @("disk", "Ntfs", "Microsoft-Windows-Ntfs", "stornvme", "storahci"); Id = (Get-PBDiskEventIds); StartTime = (Get-Date).AddDays(-$Days) }
        foreach ($e in @(Get-WinEvent -FilterHashtable $f -MaxEvents 400 -ErrorAction SilentlyContinue)) {
            $msg = [string]$e.Message
            $disk = -1; $letter = ""
            if ($msg -match "Harddisk(\d+)") { $disk = [int]$Matches[1] }
            if ($msg -match "\b([A-Za-z]):") { $letter = $Matches[1].ToUpper() }
            $list += [pscustomobject]@{ Id = [int]$e.Id; Time = $e.TimeCreated; Disk = $disk; Letter = $letter; Provider = [string]$e.ProviderName }
        }
    }
    catch { }
    return $list
}

function Get-PBDiskHealth {
    <#
    Uma entrada por disco físico, com status (ok / warn / bad / unknown), achados e ações. Só lê.
    Status: bad = precisa de ação agora (faça backup); warn = merece atenção; ok = sem sinais.
    #>
    param ([int]$Days = 30)

    if (-not (Test-PBWindows)) { return @() }
    $vols = @(); try { $vols = @(Get-PBVolumes) } catch { }
    $events = @(Get-PBDiskEvents -Days $Days)
    $result = @()
    $pds = @()
    try { $pds = @(Get-PhysicalDisk -ErrorAction Stop) } catch { Write-PBLog "Não consegui listar os discos físicos: $($_.Exception.Message)" -Level Warn; return @() }
    $trim = Get-PBTrimStatus
    $predict = $false
    try { foreach ($p in @(Get-CimInstance -Namespace "root\wmi" -ClassName MSStorageDriver_FailurePredictStatus -ErrorAction Stop)) { if ($p.PredictFailure) { $predict = $true } } } catch { }

    foreach ($pd in $pds) {
        $num = -1; try { $num = [int]$pd.DeviceId } catch { }
        $bus = [string]$pd.BusType
        $media = [string]$pd.MediaType
        if ($bus -eq "NVMe") { $media = "SSD" }
        if ($media -notin @("SSD", "HDD")) { $media = "Desconhecido" }
        $d = [ordered]@{
            Number = $num; Name = [string]$pd.FriendlyName; Bus = $bus; Media = $media; SizeBytes = [double]$pd.Size
            Health = [string]$pd.HealthStatus; Operational = (@($pd.OperationalStatus) -join ", ")
            HasSmart = $false; TempC = $null; TempMaxC = $null; WearPct = $null; PowerOnHours = $null
            ReadErrors = $null; ReadErrorsUncorrected = $null; WriteErrors = $null; WriteErrorsUncorrected = $null
            Letters = @(); EventCount = 0; Status = "ok"; Findings = @(); Actions = @()
        }
        $d.Letters = @($vols | Where-Object { $_.DiskNumber -eq $num } | ForEach-Object { $_.Letter })

        try {
            $rc = $pd | Get-StorageReliabilityCounter -ErrorAction Stop
            if ($null -ne $rc) {
                $d.HasSmart = $true
                if ($null -ne $rc.Temperature -and [int]$rc.Temperature -gt 0) { $d.TempC = [int]$rc.Temperature }
                if ($null -ne $rc.TemperatureMax -and [int]$rc.TemperatureMax -gt 0) { $d.TempMaxC = [int]$rc.TemperatureMax }
                if ($null -ne $rc.Wear) { $d.WearPct = [int]$rc.Wear }
                if ($null -ne $rc.PowerOnHours) { $d.PowerOnHours = [int]$rc.PowerOnHours }
                if ($null -ne $rc.ReadErrorsTotal) { $d.ReadErrors = [int64]$rc.ReadErrorsTotal }
                if ($null -ne $rc.ReadErrorsUncorrected) { $d.ReadErrorsUncorrected = [int64]$rc.ReadErrorsUncorrected }
                if ($null -ne $rc.WriteErrorsTotal) { $d.WriteErrors = [int64]$rc.WriteErrorsTotal }
                if ($null -ne $rc.WriteErrorsUncorrected) { $d.WriteErrorsUncorrected = [int64]$rc.WriteErrorsUncorrected }
            }
        }
        catch { }

        $mine = @($events | Where-Object { $_.Disk -eq $num -or ($_.Disk -lt 0 -and $_.Letter -and $d.Letters -contains $_.Letter) -or ($_.Disk -lt 0 -and -not $_.Letter -and @($pds).Count -eq 1) })
        $d.EventCount = $mine.Count
        $cnt = @{}; foreach ($e in $mine) { $k = [string]$e.Id; if ($cnt.ContainsKey($k)) { $cnt[$k]++ } else { $cnt[$k] = 1 } }

        $find = New-Object System.Collections.Generic.List[string]
        $act = New-Object System.Collections.Generic.List[string]
        $lv = @{ L = 0 }   # 0 ok, 1 warn, 2 bad

        # Status do Windows
        if ($d.Health -eq "Unhealthy") { $lv.L = [math]::Max($lv.L, 2); $find.Add("O Windows classifica este disco como NÃO SAUDÁVEL."); $act.Add("Faça backup dos dados importantes agora e planeje a troca do disco.") }
        elseif ($d.Health -eq "Warning") { $lv.L = [math]::Max($lv.L, 1); $find.Add("O Windows classifica este disco como EM ALERTA."); $act.Add("Faça backup e acompanhe; rode o reparo e reavalie em alguns dias.") }
        elseif ($d.Health -notin @("Healthy", "")) { $lv.L = [math]::Max($lv.L, 1); $find.Add("Status do Windows: " + $d.Health + ".") }
        if ($predict) { $lv.L = [math]::Max($lv.L, 1); $find.Add("O sistema reporta uma falha prevista (SMART) em algum disco deste PC."); $act.Add("Confira a saúde de todos os discos e faça backup do que estiver no que apresentar sinais.") }

        # Temperatura
        if ($null -ne $d.TempC) {
            $warnT = 70; $badT = 80; if ($d.Media -eq "HDD") { $warnT = 50; $badT = 60 }
            if ($d.TempC -ge $badT) { $lv.L = [math]::Max($lv.L, 2); $find.Add("Temperatura crítica: " + $d.TempC + " °C."); $act.Add("Melhore a ventilação (fluxo de ar sobre o disco, dissipador no NVMe) e evite poeira; o disco reduz a velocidade para se proteger.") }
            elseif ($d.TempC -ge $warnT) { $lv.L = [math]::Max($lv.L, 1); $find.Add("Temperatura alta: " + $d.TempC + " °C."); if ($d.Media -eq "HDD") { $act.Add("Verifique a ventilação do gabinete e a distância entre os discos.") } else { $act.Add("Verifique a ventilação do gabinete; para NVMe, um dissipador costuma resolver.") } }
        }
        else { $find.Add("Temperatura não disponível para este dispositivo (não exposta ao Windows).") }

        # Desgaste e horas
        if ($null -ne $d.WearPct -and $d.Media -eq "SSD") {
            if ($d.WearPct -ge 95) { $lv.L = [math]::Max($lv.L, 2); $find.Add("Desgaste do SSD em " + $d.WearPct + "% da vida útil."); $act.Add("Troque o SSD em breve e mantenha backup atualizado.") }
            elseif ($d.WearPct -ge 80) { $lv.L = [math]::Max($lv.L, 1); $find.Add("Desgaste do SSD em " + $d.WearPct + "% da vida útil."); $act.Add("Planeje a troca e evite gravações desnecessárias.") }
        }
        if ($null -ne $d.PowerOnHours -and $d.Media -eq "HDD" -and $d.PowerOnHours -ge 40000) { $lv.L = [math]::Max($lv.L, 1); $find.Add("HDD com " + $d.PowerOnHours + " h ligado (mais de 4,5 anos de uso contínuo): a taxa de falha sobe com a idade."); $act.Add("Mantenha backup em outro dispositivo.") }

        # Erros de leitura/escrita
        $unc = 0; if ($null -ne $d.ReadErrorsUncorrected) { $unc += $d.ReadErrorsUncorrected }; if ($null -ne $d.WriteErrorsUncorrected) { $unc += $d.WriteErrorsUncorrected }
        if ($unc -gt 0) { $lv.L = [math]::Max($lv.L, 2); $find.Add("Erros de leitura/escrita NÃO corrigidos: " + $unc + "."); $act.Add("Faça backup imediatamente; erros sem correção costumam indicar mídia danificada.") }
        else {
            $tot = 0; if ($null -ne $d.ReadErrors) { $tot += $d.ReadErrors }; if ($null -ne $d.WriteErrors) { $tot += $d.WriteErrors }
            if ($tot -gt 0) { $lv.L = [math]::Max($lv.L, 1); $find.Add("Erros de leitura/escrita corrigidos pelo disco: " + $tot + "."); $act.Add("Acompanhe: se o número crescer, o disco está degradando.") }
        }

        # Eventos
        $hard = 0; foreach ($k in @("7", "11", "55")) { if ($cnt.ContainsKey($k)) { $hard += $cnt[$k] } }
        if ($hard -gt 0) {
            $lv.L = [math]::Max($lv.L, 2)
            $find.Add("Eventos graves do Windows nos últimos $Days dias (blocos defeituosos, erro de controlador ou sistema de arquivos corrompido): " + $hard + ".")
            $act.Add("Rode 'Reparar' (verifica e corrige o sistema de arquivos) e faça backup. Erro de controlador (ID 11) também pode ser cabo SATA/energia ruim: troque o cabo.")
        }
        $soft = 0; foreach ($k in @("15", "51", "129", "153", "157")) { if ($cnt.ContainsKey($k)) { $soft += $cnt[$k] } }
        if ($soft -ge 3) { $lv.L = [math]::Max($lv.L, 1); $find.Add("Eventos de reinício/repetição de operação do disco nos últimos $Days dias: " + $soft + " (IDs 15, 51, 129, 153, 157)."); $act.Add("Atualize o firmware do disco e o driver do controlador (NVMe/SATA); em SATA, reencaixe ou troque o cabo.") }

        if (-not $d.HasSmart) { $find.Add("Este dispositivo não expõe dados SMART ao Windows (comum em caixas/adaptadores USB). A análise usa só o status do Windows e os eventos.") }

        # Espaço livre e TRIM, por volume
        foreach ($v in @($vols | Where-Object { $_.DiskNumber -eq $num })) {
            if ($v.SizeBytes -gt 0) {
                $freePct = [math]::Round(100 * $v.FreeBytes / $v.SizeBytes)
                if ($freePct -lt 10) { $lv.L = [math]::Max($lv.L, 1); $find.Add("Volume " + $v.Letter + ": só " + $freePct + "% livre."); if ($d.Media -eq "SSD") { $act.Add("Libere espaço em " + $v.Letter + ": (página Limpeza). SSD muito cheio escreve mais devagar e se desgasta mais rápido; mantenha pelo menos 15% livre.") } else { $act.Add("Libere espaço em " + $v.Letter + ": (página Limpeza); HDD muito cheio fica lento.") } }
            }
        }
        if ($d.Media -eq "SSD" -and $trim -eq $false) { $lv.L = [math]::Max($lv.L, 1); $find.Add("O TRIM do Windows está desativado."); $act.Add("Ative o TRIM (botão na página Discos).") }

        if ($find.Count -eq 0) { $find.Add("Sem sinais de problema nos dados disponíveis.") }
        $d.Status = switch ($lv.L) { 2 { "bad" } 1 { "warn" } default { "ok" } }
        if ($d.Status -eq "ok" -and -not $d.HasSmart) { $d.Status = "unknown" }
        $d.Findings = @($find)
        $d.Actions = @($act | Select-Object -Unique)
        $result += [pscustomobject]$d
    }
    return $result
}

# ---------------------------------------------------------------------------------------------------------------------
# Teste de velocidade
# ---------------------------------------------------------------------------------------------------------------------
function Get-PBDiskBenchPath { return (Join-Path (Get-PBDataPath) "diskbench.json") }

function Get-PBDiskBenchSaved {
    $o = Read-PBJson -Path (Get-PBDiskBenchPath)
    $h = @{}
    if ($null -ne $o) { foreach ($p in $o.PSObject.Properties) { $h[$p.Name] = $p.Value } }
    return $h
}

function Invoke-PBDiskBenchmark {
    <#
    Teste de velocidade do volume. Grava um arquivo temporário (padrão 1 GB no SSD, 256 MB no HDD) em <volume>:\WinTunex-bench,
    lê de volta sem cache do Windows, mede acesso aleatório 4K por 4 s (leitura e escrita) e apaga tudo ao final.
    O desgaste do SSD com isso é desprezível (~1 GB). Não rode durante um jogo ou outra tarefa pesada de disco.
    #>
    param ([Parameter(Mandatory)][string]$Letter, [int]$SizeMB = 0)

    $Letter = $Letter.TrimEnd(":").ToUpper()
    Write-PBLog ("Teste de velocidade de " + $Letter + ":") -Level Step
    $vol = @(Get-PBVolumes | Where-Object { $_.Letter -eq $Letter }) | Select-Object -First 1
    $media = "Desconhecido"; $bus = ""; $free = 0.0; $model = ""
    if ($null -ne $vol) { $media = $vol.Media; $bus = $vol.Bus; $free = $vol.FreeBytes; $model = $vol.Model }
    if ($SizeMB -le 0) { if ($media -eq "HDD") { $SizeMB = 256 } else { $SizeMB = 1024 } }

    if (Test-PBDryRun) {
        Write-PBLog ("SIMULAÇÃO > gravar " + $SizeMB + " MB em " + $Letter + ":\WinTunex-bench, ler sem cache, 4K aleatório (4 s leitura + 4 s escrita) e apagar") -Level Sim
        return $null
    }
    if (-not (Test-PBWindows)) { Write-PBLog "O teste só funciona no Windows." -Level Warn; return $null }
    if ($free -gt 0 -and $free -lt ([double]$SizeMB * 1MB * 2 + 512MB)) {
        Write-PBLog ("Pouco espaço livre em " + $Letter + ": (" + (Format-PBBytes $free) + "). O teste precisa de cerca de " + (Format-PBBytes ([double]$SizeMB * 1MB * 2 + 512MB)) + ".") -Level Warn
        return $null
    }
    try { Initialize-PBDiskBenchNative } catch { Write-PBLog ("Não foi possível carregar o teste de disco: " + $_.Exception.Message) -Level Error; return $null }

    $dir = $Letter + ":\WinTunex-bench"
    $file = Join-Path $dir "bench.tmp"
    $total = [int64]$SizeMB * 1MB
    $res = [ordered]@{ Letter = $Letter; Media = $media; Bus = $bus; Model = $model; SizeMB = $SizeMB; When = (Get-Date).ToString("s"); SeqWrite = $null; SeqRead = $null; Rand4kRead = $null; Rand4kWrite = $null; Verdict = "ok"; Notes = @() }
    $err = $null
    try {
        if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
        [void](New-Item -ItemType Directory -Path $dir -Force)

        Write-PBProgress -Percent 5 -Text "Escrita sequencial"
        Write-PBLog ("Escrita sequencial de " + $SizeMB + " MB (blocos de 1 MB, sem cache)...") -Level Info
        $w = [WinTunex.DiskBench]::SeqWrite($file, $total, 1048576)
        if ($w -lt 0) { throw ("escrita falhou (erro Win32 " + [WinTunex.DiskBench]::LastError + ")") }
        $res.SeqWrite = [math]::Round($w, 1)
        Write-PBLog ("   " + $res.SeqWrite + " MB/s") -Level Ok

        Write-PBProgress -Percent 35 -Text "Leitura sequencial"
        Write-PBLog "Leitura sequencial (sem cache do Windows)..." -Level Info
        $r = [WinTunex.DiskBench]::SeqRead($file, $total, 1048576)
        if ($r -lt 0) { throw ("leitura falhou (erro Win32 " + [WinTunex.DiskBench]::LastError + ")") }
        $res.SeqRead = [math]::Round($r, 1)
        Write-PBLog ("   " + $res.SeqRead + " MB/s") -Level Ok

        Write-PBProgress -Percent 60 -Text "4K aleatório (leitura)"
        Write-PBLog "Acesso aleatório 4K, leitura (4 s)..." -Level Info
        $rr = [WinTunex.DiskBench]::Rand($file, $total, 4096, 4000, $false)
        if ($rr -lt 0) { throw ("4K leitura falhou (erro Win32 " + [WinTunex.DiskBench]::LastError + ")") }
        $res.Rand4kRead = [int][math]::Round($rr)
        Write-PBLog ("   " + $res.Rand4kRead + " operações/s (" + [math]::Round($rr * 4096 / 1MB, 1) + " MB/s)") -Level Ok

        Write-PBProgress -Percent 80 -Text "4K aleatório (escrita)"
        Write-PBLog "Acesso aleatório 4K, escrita (4 s)..." -Level Info
        $rw = [WinTunex.DiskBench]::Rand($file, $total, 4096, 4000, $true)
        if ($rw -lt 0) { throw ("4K escrita falhou (erro Win32 " + [WinTunex.DiskBench]::LastError + ")") }
        $res.Rand4kWrite = [int][math]::Round($rw)
        Write-PBLog ("   " + $res.Rand4kWrite + " operações/s (" + [math]::Round($rw * 4096 / 1MB, 1) + " MB/s)") -Level Ok
    }
    catch { $err = $_.Exception.Message; Write-PBLog ("Teste interrompido: " + $err) -Level Error }
    finally {
        try { if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction Stop } } catch { Write-PBLog ("Apague manualmente a pasta " + $dir) -Level Warn }
    }
    if ($null -ne $err) { $res.Verdict = "erro"; $res.Notes = @("Teste interrompido: " + $err); }
    else {
        # Referências típicas (não são garantia do fabricante): servem para apontar algo muito abaixo do esperado.
        $notes = New-Object System.Collections.Generic.List[string]
        $v = "ok"
        $usb = ($bus -eq "USB")
        $minRead = 0; $minWrite = 0; $minIops = 0
        if ($media -eq "SSD" -and $bus -eq "NVMe") { $minRead = 700; $minWrite = 300; $minIops = 6000 }
        elseif ($media -eq "SSD") { $minRead = 350; $minWrite = 200; $minIops = 5000 }
        elseif ($media -eq "HDD") { $minRead = 60; $minWrite = 50; $minIops = 0 }
        if ($usb) { $minRead = [math]::Min($minRead, 30); $minWrite = [math]::Min($minWrite, 20); $minIops = 0 }
        if ($res.SeqRead -lt $minRead) { $v = "warn"; $notes.Add("Leitura sequencial (" + $res.SeqRead + " MB/s) abaixo do esperado para este tipo de disco (referência mínima ~" + $minRead + " MB/s).") }
        if ($res.SeqWrite -lt $minWrite) { $v = "warn"; $notes.Add("Escrita sequencial (" + $res.SeqWrite + " MB/s) abaixo do esperado (referência mínima ~" + $minWrite + " MB/s). Em SSD, costuma ser disco muito cheio, TRIM desativado ou cache de escrita esgotado.") }
        if ($minIops -gt 0 -and $res.Rand4kRead -lt $minIops) { $v = "warn"; $notes.Add("Acesso aleatório 4K (" + $res.Rand4kRead + " op/s) abaixo do esperado (referência mínima ~" + $minIops + " op/s).") }
        if ($v -eq "warn") { $notes.Add("Se o resultado persistir: ative o TRIM, libere espaço (mantenha 15% livre), confira o modo AHCI/NVMe, o cabo SATA e o driver do controlador, e rode 'Reparar'.") }
        else { $notes.Add("Resultados dentro do esperado para o tipo de disco.") }
        $res.Verdict = $v; $res.Notes = @($notes)
        foreach ($n in $notes) { Write-PBLog $n -Level $(if ($v -eq "warn") { "Warn" } else { "Ok" }) }
    }
    Write-PBProgress -Percent 100 -Text "Concluído"
    try { $saved = Get-PBDiskBenchSaved; $saved[$Letter] = [pscustomobject]$res; Save-PBJson -Path (Get-PBDiskBenchPath) -Data $saved } catch { }
    Add-PBJournal -Action "disk-benchmark" -Target ($Letter + ":") -Detail ("leitura {0} MB/s, escrita {1} MB/s" -f $res.SeqRead, $res.SeqWrite)
    $o = [pscustomobject]$res
    Write-PBData -Name ("diskbench-" + $Letter) -Object $o
    return $o
}

# ---------------------------------------------------------------------------------------------------------------------
# Relatório
# ---------------------------------------------------------------------------------------------------------------------
function Export-PBDiskReport {
    <# Relatório HTML com a saúde de cada disco, o último teste de velocidade e a conclusão "precisa de atenção?". #>
    param ([switch]$Open, $Health = $null)

    Write-PBLog "Gerando relatório de armazenamento" -Level Step
    if ($null -eq $Health) { $Health = @(Get-PBDiskHealth -Days 30) }
    $Health = @($Health)
    $bench = Get-PBDiskBenchSaved
    $smap = @{}; try { if (Get-Command Get-PBSurfaceSaved -ErrorAction SilentlyContinue) { $smap = Get-PBSurfaceSaved } } catch { }
    $vols = @(); try { $vols = @(Get-PBVolumes) } catch { }
    $bad = @($Health | Where-Object { $_.Status -eq "bad" }).Count
    $warn = @($Health | Where-Object { $_.Status -eq "warn" }).Count
    $benchWarn = 0; foreach ($k in $bench.Keys) { if ($bench[$k].Verdict -eq "warn") { $benchWarn++ } }

    $verdict = "Nenhum dispositivo precisa de atenção"; $vcls = "ok"
    if ($bad -gt 0) { $verdict = "PRECISA DE ATENÇÃO AGORA: $bad dispositivo(s) com sinais graves. Faça backup antes de qualquer outra coisa."; $vcls = "bad" }
    elseif ($warn -gt 0 -or $benchWarn -gt 0) { $verdict = "Atenção: $warn dispositivo(s) com alertas e $benchWarn volume(s) com velocidade abaixo do esperado."; $vcls = "warn" }
    elseif ($Health.Count -eq 0) { $verdict = "Não foi possível ler os dispositivos de armazenamento (execute como Administrador)."; $vcls = "warn" }
    $mapBad = @(); foreach ($k in $smap.Keys) { if ($smap[$k].Verdict -eq "bad") { $mapBad += ([string]$k + ":") } }
    if ($mapBad.Count -gt 0) { $verdict = "PRECISA DE ATENÇÃO: o mapa de setores de " + ($mapBad -join ", ") + " achou áreas ilegíveis. Faça backup antes de qualquer outra coisa."; $vcls = "bad" }

    $h = New-Object System.Text.StringBuilder
    [void]$h.AppendLine('<!doctype html><html lang="pt-BR"><head><meta charset="utf-8"><title>Relatório de armazenamento - WinTunex</title>')
    [void]$h.AppendLine('<style>body{font-family:Segoe UI,Arial,sans-serif;background:#0f1218;color:#e6e9ef;margin:0;padding:32px;max-width:980px;margin:auto}h1{margin:0 0 4px}h2{margin-top:30px;border-bottom:1px solid #2a3140;padding-bottom:6px}h3{margin:18px 0 6px}table{border-collapse:collapse;width:100%;font-size:14px}td,th{padding:6px 10px;border-bottom:1px solid #222a38;text-align:left;vertical-align:top}.ok{color:#4ade80}.warn{color:#fbbf24}.bad{color:#f87171}.muted{color:#8b95a7}.box{padding:14px 18px;border-radius:10px;border:1px solid #2a3140;background:#141a26;font-size:18px;font-weight:600}ul{margin:6px 0 6px 18px}</style></head><body>')
    [void]$h.AppendLine("<h1>WinTunex — Armazenamento</h1><div class='muted'>$(Get-Date -Format 'dd/MM/yyyy HH:mm') · $(ConvertTo-PBHtml $env:COMPUTERNAME) · build $(Get-PBBuild)</div>")
    [void]$h.AppendLine("<h2>Conclusão</h2><div class='box $vcls'>$(ConvertTo-PBHtml $verdict)</div>")
    [void]$h.AppendLine("<h2>Saúde dos dispositivos</h2>")
    foreach ($d in $Health) {
        $lbl = switch ($d.Status) { "bad" { "Crítico" } "warn" { "Atenção" } "ok" { "Saudável" } default { "Sem dados" } }
        $temp = "n/d"; if ($null -ne $d.TempC) { $temp = "$($d.TempC) °C" }
        $wear = "n/d"; if ($null -ne $d.WearPct -and $d.Media -eq "SSD") { $wear = "$($d.WearPct)% usado" }
        $hrs = "n/d"; if ($null -ne $d.PowerOnHours) { $hrs = "$($d.PowerOnHours) h" }
        [void]$h.AppendLine("<h3>$(ConvertTo-PBHtml $d.Name) <span class='$($d.Status)'>· $lbl</span></h3>")
        [void]$h.AppendLine("<table><tr><th>Tipo</th><td>$(ConvertTo-PBHtml $d.Media) ($(ConvertTo-PBHtml $d.Bus)) · $(Format-PBBytes $d.SizeBytes) · volumes $(ConvertTo-PBHtml (($d.Letters | ForEach-Object { $_ + ':' }) -join ' '))</td></tr><tr><th>Status do Windows</th><td>$(ConvertTo-PBHtml $d.Health) $(ConvertTo-PBHtml $d.Operational)</td></tr><tr><th>Temperatura</th><td>$temp</td></tr><tr><th>Desgaste</th><td>$wear</td></tr><tr><th>Tempo ligado</th><td>$hrs</td></tr><tr><th>Eventos de disco (30 dias)</th><td>$($d.EventCount)</td></tr></table>")
        [void]$h.AppendLine("<ul>"); foreach ($f in @($d.Findings)) { [void]$h.AppendLine("<li>$(ConvertTo-PBHtml $f)</li>") }; [void]$h.AppendLine("</ul>")
        if (@($d.Actions).Count -gt 0) { [void]$h.AppendLine("<b>O que fazer</b><ul>"); foreach ($a in @($d.Actions)) { [void]$h.AppendLine("<li>$(ConvertTo-PBHtml $a)</li>") }; [void]$h.AppendLine("</ul>") }
    }
    [void]$h.AppendLine("<h2>Teste de velocidade</h2>")
    if ($bench.Count -eq 0) { [void]$h.AppendLine("<p class='muted'>Nenhum teste feito ainda. Use 'Teste de velocidade' na página Discos e SSD.</p>") }
    else {
        [void]$h.AppendLine("<table><tr><th>Volume</th><th>Leitura seq.</th><th>Escrita seq.</th><th>4K leitura</th><th>4K escrita</th><th>Quando</th><th>Resultado</th></tr>")
        foreach ($k in ($bench.Keys | Sort-Object)) {
            $b = $bench[$k]
            [void]$h.AppendLine("<tr><th>$(ConvertTo-PBHtml $k):</th><td>$($b.SeqRead) MB/s</td><td>$($b.SeqWrite) MB/s</td><td>$($b.Rand4kRead) op/s</td><td>$($b.Rand4kWrite) op/s</td><td class='muted'>$(ConvertTo-PBHtml $b.When)</td><td class='$($b.Verdict)'>$(ConvertTo-PBHtml (@($b.Notes) -join ' '))</td></tr>")
        }
        [void]$h.AppendLine("</table>")
    }
    [void]$h.AppendLine("<h2>Mapa de setores</h2>")
    if ($smap.Count -eq 0) { [void]$h.AppendLine("<p class='muted'>Nenhum mapa feito ainda. Use 'Mapa de setores' na página Discos e SSD.</p>") }
    else {
        [void]$h.AppendLine("<table><tr><th>Volume</th><th>Varredura</th><th>Bom</th><th>Lento</th><th>Muito lento</th><th>Não leu</th><th>Quando</th><th>Resultado</th></tr>")
        foreach ($k in ($smap.Keys | Sort-Object)) {
            $m = $smap[$k]
            $rl = switch ($m.Verdict) { "bad" { "ilegível" } "warn" { "atenção" } default { "ok" } }
            [void]$h.AppendLine("<tr><th>$(ConvertTo-PBHtml $k):</th><td>$(ConvertTo-PBHtml $m.Mode)</td><td>$($m.Good)</td><td>$($m.Slow)</td><td>$($m.VerySlow)</td><td>$($m.Bad)</td><td class='muted'>$(ConvertTo-PBHtml $m.When)</td><td class='$($m.Verdict)'>$rl</td></tr>")
        }
        [void]$h.AppendLine("</table>")
    }
    [void]$h.AppendLine("<h2>Volumes</h2><table><tr><th>Volume</th><th>Tipo</th><th>Sistema</th><th>Livre</th></tr>")
    foreach ($v in $vols) { [void]$h.AppendLine("<tr><th>$(ConvertTo-PBHtml $v.Letter):</th><td>$(ConvertTo-PBHtml $v.Media)</td><td>$(ConvertTo-PBHtml $v.FileSystem)</td><td>$(Format-PBBytes $v.FreeBytes) de $(Format-PBBytes $v.SizeBytes)</td></tr>") }
    [void]$h.AppendLine("</table><p class='muted'>Limites: o WinTunex lê os dados que o disco expõe ao Windows. Um disco pode falhar sem aviso prévio; backup é a única proteção real. Referências de velocidade são típicas, não garantia do fabricante.</p><p class='muted'>$(ConvertTo-PBHtml (Get-PBBrandLine))</p></body></html>")

    $dir = Get-PBSubPath "reports"
    $path = Join-Path $dir ("WinTunex-armazenamento-{0}.html" -f (Get-Date -Format "yyyyMMdd-HHmmss"))
    [System.IO.File]::WriteAllText($path, $h.ToString(), (New-Object System.Text.UTF8Encoding($true)))
    Write-PBLog ("Relatório salvo: " + $path) -Level Ok
    Write-PBLog $verdict -Level $(if ($vcls -eq "ok") { "Ok" } else { "Warn" })
    Add-PBJournal -Action "disk-report" -Target $path
    if ($Open) { try { Start-Process -FilePath $path } catch { } }
    return $path
}

# ---------------------------------------------------------------------------------------------------------------------
# Reparo
# ---------------------------------------------------------------------------------------------------------------------
function Invoke-PBDiskRepair {
    <#
    Reparo do volume, em etapas e só com ferramentas do Windows:
      1. chkdsk /scan           verificação online (somente leitura)
      2. chkdsk /spotfix        corrige o que achou (volume que não é o do sistema)
         -ScheduleOffline       se restar erro ou o volume for o do sistema, agenda a verificação completa para a próxima
                                reinicialização (marca o volume como "sujo": fsutil dirty set)
      3. TRIM (SSD)             defrag /L; ativa o TRIM do Windows se estiver desligado
      4. Reavalia a saúde e diz o que ainda precisa de atenção
    Não recupera desgaste de SSD nem setores físicos ruins: se a saúde está crítica, o reparo só protege o sistema de
    arquivos; faça backup e troque o disco.
    #>
    param ([Parameter(Mandatory)][string]$Letter, [switch]$ScheduleOffline)

    $Letter = $Letter.TrimEnd(":").ToUpper()
    $drive = $Letter + ":"
    $sys = ([string]$env:SystemDrive).TrimEnd(":").ToUpper()
    $isSys = ($Letter -eq $sys)
    Write-PBLog ("Reparo de " + $drive) -Level Step

    $vol = @(Get-PBVolumes | Where-Object { $_.Letter -eq $Letter }) | Select-Object -First 1
    $media = "Desconhecido"; if ($null -ne $vol) { $media = $vol.Media }
    if ($null -ne $vol -and $vol.FileSystem -and $vol.FileSystem -ne "NTFS") { Write-PBLog ("Sistema de arquivos " + $vol.FileSystem + ": o chkdsk /scan e /spotfix só valem para NTFS; seguirei só com as outras etapas.") -Level Warn }

    $chk = Join-Path $env:SystemRoot "System32\chkdsk.exe"
    $fsu = Join-Path $env:SystemRoot "System32\fsutil.exe"
    $ntfs = ($null -eq $vol -or $vol.FileSystem -eq "NTFS")
    $remaining = $false
    $scheduled = $false

    # Estado antes
    $before = $null
    if ($null -ne $vol) { try { $before = @(Get-PBDiskHealth -Days 30 | Where-Object { $_.Letters -contains $Letter }) | Select-Object -First 1 } catch { } }
    if ($null -ne $before -and $before.Status -eq "bad") { Write-PBLog "Atenção: este disco está em estado CRÍTICO. O reparo só protege o sistema de arquivos; faça backup dos dados agora." -Level Warn }

    if ($ntfs) {
        Write-PBLog "Etapa 1/3: verificando o sistema de arquivos (somente leitura)" -Level Info
        Write-PBProgress -Percent 10 -Text "chkdsk /scan"
        $code = Invoke-PBNative -FilePath $chk -Arguments ($drive + " /scan") -TimeoutSeconds 7200 -CloseStdin
        if ($code -ge 3) {
            $remaining = $true
            Write-PBLog ("O chkdsk terminou com código " + $code + ": há erros no sistema de arquivos ou a verificação não pôde ser concluída (confirme que está como Administrador).") -Level Warn
            if (-not $isSys) {
                Write-PBLog "Etapa 2/3: corrigindo (chkdsk /spotfix)" -Level Info
                Write-PBProgress -Percent 45 -Text "chkdsk /spotfix"
                $code2 = Invoke-PBNative -FilePath $chk -Arguments ($drive + " /spotfix") -TimeoutSeconds 7200 -CloseStdin
                Add-PBJournal -Action "disk-repair" -Target $drive -Detail ("spotfix codigo " + $code2)
                $code3 = Invoke-PBNative -FilePath $chk -Arguments ($drive + " /scan") -TimeoutSeconds 7200 -CloseStdin
                if ($code3 -lt 3) { $remaining = $false; Write-PBLog "Reverificação: sem erros." -Level Ok }
                else { Write-PBLog "Ainda restam erros que só podem ser corrigidos com o volume desmontado." -Level Warn }
            }
        }
        else { Write-PBLog "Sistema de arquivos sem erros." -Level Ok }

        if ($remaining) {
            if ($ScheduleOffline) {
                Write-PBLog "Agendando verificação completa na próxima reinicialização (fsutil dirty set)." -Level Info
                $c = Invoke-PBNative -FilePath $fsu -Arguments ("dirty set " + $drive) -Quiet
                if ($c -eq 0) { $scheduled = $true; Write-PBLog ("Agendado: reinicie o PC e deixe a verificação de " + $drive + " terminar (pode levar de minutos a horas; não desligue).") -Level Ok; Add-PBJournal -Action "disk-repair" -Target $drive -Detail "agendado chkdsk offline" }
                else { Write-PBLog "Não foi possível agendar. Em um Prompt de Comando como Administrador: chkdsk $drive /f" -Level Warn }
            }
            else { Write-PBLog ("Para concluir, rode o reparo com o agendamento autorizado, ou use: chkdsk " + $drive + " /f (em um Prompt como Administrador).") -Level Warn }
        }
    }

    Write-PBLog "Etapa 3/3: otimização de desempenho" -Level Info
    Write-PBProgress -Percent 75 -Text "TRIM / otimização"
    if ($media -eq "SSD") {
        if ((Get-PBTrimStatus) -eq $false) { [void](Enable-PBTrim) }
        Invoke-PBDiskOptimize -Letters @($Letter)
    }
    elseif ($media -eq "HDD") { Write-PBLog "HDD: a desfragmentação não é feita automaticamente aqui (demora horas). Use 'Otimizar' neste volume se precisar." -Level Info }

    # Estado depois
    Write-PBProgress -Percent 92 -Text "Reavaliando"
    $after = $null; $all = @()
    try { $all = @(Get-PBDiskHealth -Days 30); $after = @($all | Where-Object { $_.Letters -contains $Letter }) | Select-Object -First 1 } catch { }
    if ($null -ne $after) {
        Write-PBLog ("Avaliação atual do disco: " + $(switch ($after.Status) { "bad" { "CRÍTICO" } "warn" { "ATENÇÃO" } "ok" { "saudável" } default { "sem dados" } })) -Level $(if ($after.Status -eq "ok") { "Ok" } else { "Warn" })
        foreach ($a in @($after.Actions)) { Write-PBLog ("   • " + $a) -Level Warn }
    }
    Write-PBLog "Lembrete: o reparo corrige o sistema de arquivos e restaura o desempenho; ele não recupera desgaste de SSD nem setores físicos ruins (isso só trocando o disco)." -Level Info
    if ($scheduled) { Write-PBLog "Reinicie para concluir o reparo." -Level Warn }
    Write-PBProgress -Percent 100 -Text "Concluído"
    Add-PBJournal -Action "disk-repair" -Target $drive -Detail ("concluido; restante=" + $remaining + "; agendado=" + $scheduled)
    try { Write-PBData -Name disks -Object @{ Volumes = @(Get-PBVolumes); Trim = (Get-PBTrimStatus) }; Write-PBData -Name diskhealth -Object $all } catch { }
}

Export-ModuleMember -Function *
