# WinTunex © 2026 Richard Cabanêz. Todos os direitos reservados. Criado e de propriedade de Richard Cabanêz (uso conforme LICENCA.txt).
# Memória RAM: leitura (livre, em espera, modificada) e liberação.
# Invoke-PBRamClean faz o mesmo que o menu Empty do RAMMap, chamando as mesmas APIs do Windows:
#   Empty Working Sets            tira dos processos a memória que não usam agora (volta sob demanda)
#   Empty System Working Set      esvazia o working set do cache de arquivos do sistema
#   Empty Modified Page List      grava as páginas modificadas no disco/paginação e as libera
#   Empty Standby List            esvazia o cache "em espera" (arquivos que o Windows guardou na RAM)
#   Empty Priority 0 Standby List esvazia o cache em espera de prioridade 0
# Quando o usuário pede (botão), roda sempre, sem a trava de "não é necessário". A versão "inteligente" (só age
# quando a RAM está apertada) continua sendo usada no Otimizar agora e na manutenção automática.
# Nativo via ntdll/psapi; o RAMMap da Sysinternals é opcional (baixado sob pedido, nunca embutido).

function Initialize-PBMemoryNative {
    if ("WinTunex.MemNative" -as [type]) { return }
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

namespace WinTunex
{
    public static class MemNative
    {
        [DllImport("psapi.dll", SetLastError = true)] static extern bool EmptyWorkingSet(IntPtr hProcess);
        [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool CloseHandle(IntPtr h);
        [DllImport("ntdll.dll")] static extern int NtSetSystemInformation(int infoClass, IntPtr info, int length);
        [DllImport("advapi32.dll", SetLastError = true)] static extern bool OpenProcessToken(IntPtr proc, uint access, out IntPtr token);
        [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
        [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool LookupPrivilegeValue(string system, string name, out long luid);
        [DllImport("advapi32.dll", SetLastError = true)] static extern bool AdjustTokenPrivileges(IntPtr token, bool disableAll, ref TokenPriv state, int len, IntPtr prev, IntPtr ret);

        [StructLayout(LayoutKind.Sequential, Pack = 1)]
        struct TokenPriv { public int Count; public long Luid; public int Attr; }

        public static bool EnablePrivilege(string name)
        {
            IntPtr token;
            if (!OpenProcessToken(GetCurrentProcess(), 0x28, out token)) return false;
            try
            {
                TokenPriv tp = new TokenPriv();
                tp.Count = 1; tp.Attr = 2;
                if (!LookupPrivilegeValue(null, name, out tp.Luid)) return false;
                AdjustTokenPrivileges(token, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero);
                return Marshal.GetLastWin32Error() == 0;
            }
            finally { CloseHandle(token); }
        }

        // 0x0100 = PROCESS_SET_QUOTA, 0x0400 = PROCESS_QUERY_INFORMATION
        public static bool TrimProcess(int pid)
        {
            IntPtr h = OpenProcess(0x0500, false, pid);
            if (h == IntPtr.Zero) return false;
            try { return EmptyWorkingSet(h); } finally { CloseHandle(h); }
        }

        // Empty System Working Set do RAMMap: SystemFileCacheInformation = 21 com Minimum = Maximum = (SIZE_T)-1.
        // Estrutura SYSTEM_FILECACHE_INFORMATION: x64 = 64 bytes (Min em 24, Max em 32); x86 = 36 bytes (Min em 12, Max em 16).
        public static int FlushSystemFileCache()
        {
            int size = IntPtr.Size == 8 ? 64 : 36;
            int minOff = IntPtr.Size == 8 ? 24 : 12;
            int maxOff = IntPtr.Size == 8 ? 32 : 16;
            IntPtr p = Marshal.AllocHGlobal(size);
            try
            {
                for (int i = 0; i < size; i++) Marshal.WriteByte(p, i, 0);
                Marshal.WriteIntPtr(p, minOff, new IntPtr(-1));
                Marshal.WriteIntPtr(p, maxOff, new IntPtr(-1));
                return NtSetSystemInformation(21, p, size);
            }
            finally { Marshal.FreeHGlobal(p); }
        }

        // SystemMemoryListInformation = 80. Comandos: 2 = esvaziar working sets, 3 = gravar lista modificada,
        // 4 = esvaziar lista standby, 5 = esvaziar standby de baixa prioridade.
        public static int MemoryListCommand(int command)
        {
            IntPtr p = Marshal.AllocHGlobal(4);
            try { Marshal.WriteInt32(p, command); return NtSetSystemInformation(80, p, 4); }
            finally { Marshal.FreeHGlobal(p); }
        }
    }
}
"@
}

function Get-PBMemoryInfo {
    $o = [ordered]@{ TotalBytes = 0.0; FreeBytes = 0.0; UsedBytes = 0.0; UsedPercent = 0; StandbyBytes = 0.0; ModifiedBytes = 0.0; AvailableNote = "" }
    if (-not (Test-PBWindows)) { return [pscustomobject]$o }
    try {
        $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
        $o.TotalBytes = [double]$os.TotalVisibleMemorySize * 1KB
        $o.FreeBytes = [double]$os.FreePhysicalMemory * 1KB
        $o.UsedBytes = $o.TotalBytes - $o.FreeBytes
        $o.UsedPercent = [int][math]::Round(100 * $o.UsedBytes / $o.TotalBytes)
    }
    catch { }
    try {
        $m = Get-CimInstance Win32_PerfFormattedData_PerfOS_Memory -ErrorAction Stop
        $o.StandbyBytes = [double]($m.StandbyCacheNormalPriorityBytes + $m.StandbyCacheReserveBytes + $m.StandbyCacheCoreBytes)
        $o.ModifiedBytes = [double]$m.ModifiedPageListBytes
    }
    catch { }
    return [pscustomobject]$o
}

function Test-PBMemoryCleanupUseful {
    # Esvaziar o cache "em espera" só compensa quando a RAM livre está baixa e há bastante cache. Fora disso, o Windows
    # só vai reler os mesmos arquivos do SSD (mais leitura, mais lentidão) e nada melhora.
    param ($Info)
    $freePct = 100
    if ($Info.TotalBytes -gt 0) { $freePct = 100 * $Info.FreeBytes / $Info.TotalBytes }
    if ($freePct -ge 25) { return "A memória livre está em {0:N0}% (folgada): limpar agora só faria o Windows reler arquivos do SSD, sem ganho. Nada foi feito." -f $freePct }
    if ($Info.StandbyBytes -lt 512MB) { return "O cache em espera tem só $(Format-PBBytes $Info.StandbyBytes): não há o que liberar. Nada foi feito." }
    return $null
}

function Invoke-PBMemoryCleanup {
    <#
    Libera o cache "em espera" (standby) pela API do Windows, o mesmo efeito de "Empty Standby List" do RAMMap.
      Light: só a parte de baixa prioridade do cache.   Full: todo o cache em espera.
    NÃO reduz o working set dos programas e NÃO grava a lista modificada: essas duas operações forçam escrita em disco
    (arquivo de paginação/SSD) e fazem os programas voltarem a buscar memória em seguida, o que deixa o PC mais lento.
    Só age quando compensa (Test-PBMemoryCleanupUseful); -Force ignora essa checagem.
    Devolve quantos bytes ficaram livres a mais.
    #>
    param ([ValidateSet("Light", "Full")][string]$Level = "Light", [switch]$Force)

    Write-PBLog "Liberar cache de RAM (modo $Level)" -Level Step
    $before = Get-PBMemoryInfo
    Write-PBLog ("Antes: livre {0} | em espera {1} | em uso {2}%" -f (Format-PBBytes $before.FreeBytes), (Format-PBBytes $before.StandbyBytes), $before.UsedPercent) -Level Info

    if (-not $Force) {
        $why = Test-PBMemoryCleanupUseful -Info $before
        if ($why) { Write-PBLog $why -Level Info; return 0 }
    }

    if (Test-PBDryRun) {
        Write-PBLog "SIMULAÇÃO > NtSetSystemInformation(SystemMemoryListInformation, PurgeStandbyList)" -Level Sim
        return 0
    }

    try { Initialize-PBMemoryNative } catch { Write-PBLog "Não foi possível carregar as funções nativas de memória: $($_.Exception.Message)" -Level Error; return 0 }
    [void][WinTunex.MemNative]::EnablePrivilege("SeProfileSingleProcessPrivilege")

    $cmd = 5; $name = "PurgeLowPriorityStandbyList"
    if ($Level -eq "Full") { $cmd = 4; $name = "PurgeStandbyList" }
    Write-PBLog "> NtSetSystemInformation(SystemMemoryListInformation, $name)" -Level Cmd
    $r = [WinTunex.MemNative]::MemoryListCommand($cmd)
    if ($r -ne 0) { Write-PBLog ("O Windows recusou o comando (0x{0:X}); execute como Administrador." -f $r) -Level Warn }

    Start-Sleep -Milliseconds 500
    $after = Get-PBMemoryInfo
    $gain = $after.FreeBytes - $before.FreeBytes
    Write-PBLog ("Depois: livre {0} | em espera {1} | em uso {2}%" -f (Format-PBBytes $after.FreeBytes), (Format-PBBytes $after.StandbyBytes), $after.UsedPercent) -Level Info
    if ($gain -gt 0) { Write-PBLog ("Ganho: {0} de RAM livre." -f (Format-PBBytes $gain)) -Level Ok }
    Add-PBJournal -Action "memory" -Target $Level -Detail ("ganho {0}" -f (Format-PBBytes $gain))
    return $gain
}


function Get-PBRamCleanSteps {
    # Mesmas operações do menu Empty do RAMMap, na ordem em que ele as executa ("Empty All").
    return @(
        [pscustomobject]@{ Id = "ws"; Name = "Working sets dos processos"; RamMap = "Empty Working Sets"; Switch = "-Ew"; Command = "EmptyWorkingSets"; Detail = "Tira dos aplicativos a memória que não estão usando agora. Voltam a pedir o que precisam." }
        [pscustomobject]@{ Id = "sws"; Name = "Working set do sistema"; RamMap = "Empty System Working Set"; Switch = "-Es"; Command = "FlushSystemFileCache"; Detail = "Esvazia o working set do cache de arquivos do próprio Windows." }
        [pscustomobject]@{ Id = "mod"; Name = "Lista modificada (paginação)"; RamMap = "Empty Modified Page List"; Switch = "-Em"; Command = "FlushModifiedList"; Detail = "Grava no disco/arquivo de paginação as páginas alteradas e libera a RAM delas. Gera escrita em disco." }
        [pscustomobject]@{ Id = "stb"; Name = "Lista em espera (standby)"; RamMap = "Empty Standby List"; Switch = "-Et"; Command = "PurgeStandbyList"; Detail = "Descarta o cache de arquivos guardado na RAM. O que for preciso de novo é relido do disco." }
        [pscustomobject]@{ Id = "stb0"; Name = "Em espera, prioridade 0"; RamMap = "Empty Priority 0 Standby List"; Switch = "-E0"; Command = "PurgeLowPriorityStandbyList"; Detail = "Descarta só a parte do cache em espera de menor prioridade." }
    )
}

function Invoke-PBRamClean {
    <#
    Limpeza de RAM igual à do RAMMap. Roda sempre que chamada (sem a checagem de "compensa").
      -Steps  quais operações (padrão: as cinco, na ordem do RAMMap "Empty All").
    Efeito colateral esperado (é o mesmo do RAMMap): os aplicativos podem ficar 1-3 s mais lentos logo depois, porque
    voltam a buscar páginas, e a lista modificada é gravada no disco. Devolve quantos bytes de RAM livre ganhou.
    #>
    param ([string[]]$Steps = @("ws", "sws", "mod", "stb", "stb0"))

    $all = @(Get-PBRamCleanSteps)
    $run = @($all | Where-Object { $Steps -contains $_.Id })
    Write-PBLog "Limpeza de RAM (igual ao RAMMap)" -Level Step
    if ($run.Count -eq 0) { Write-PBLog "Nenhuma operação selecionada." -Level Warn; return 0 }

    $before = Get-PBMemoryInfo
    Write-PBLog ("Antes:  livre {0} | em espera {1} | modificada {2} | em uso {3}%" -f (Format-PBBytes $before.FreeBytes), (Format-PBBytes $before.StandbyBytes), (Format-PBBytes $before.ModifiedBytes), $before.UsedPercent) -Level Info
    Write-PBLog "Aviso: os aplicativos podem ficar alguns segundos mais lentos logo depois (voltam a carregar páginas) e a lista modificada é gravada no disco. Evite rodar no meio de um jogo." -Level Info

    if (Test-PBDryRun) {
        foreach ($s in $run) { Write-PBLog ("SIMULAÇÃO > {0}  [{1}]" -f $s.RamMap, $s.Command) -Level Sim }
        return 0
    }

    try { Initialize-PBMemoryNative } catch { Write-PBLog "Não foi possível carregar as funções nativas de memória: $($_.Exception.Message)" -Level Error; return 0 }
    $p1 = [WinTunex.MemNative]::EnablePrivilege("SeProfileSingleProcessPrivilege")
    $p2 = [WinTunex.MemNative]::EnablePrivilege("SeIncreaseQuotaPrivilege")
    if (-not $p1) { Write-PBLog "Não consegui habilitar o privilégio de perfil do sistema (execute como Administrador)." -Level Warn }

    $failed = 0
    $i = 0
    foreach ($s in $run) {
        $i++
        Write-PBProgress -Percent ([int](100 * ($i - 1) / $run.Count)) -Text $s.Name
        Write-PBLog ("> {0}  [{1}]" -f $s.RamMap, $s.Command) -Level Cmd
        $r = 0
        switch ($s.Id) {
            "ws" { $r = [WinTunex.MemNative]::MemoryListCommand(2) }
            "sws" { $r = [WinTunex.MemNative]::FlushSystemFileCache() }
            "mod" { $r = [WinTunex.MemNative]::MemoryListCommand(3) }
            "stb" { $r = [WinTunex.MemNative]::MemoryListCommand(4) }
            "stb0" { $r = [WinTunex.MemNative]::MemoryListCommand(5) }
        }
        if ($r -ne 0) { $failed++; Write-PBLog ("   o Windows recusou ({0}: 0x{1:X8})." -f $s.Name, $r) -Level Warn }
        Start-Sleep -Milliseconds 250
    }
    Start-Sleep -Milliseconds 700
    $after = Get-PBMemoryInfo
    $gain = $after.FreeBytes - $before.FreeBytes
    Write-PBLog ("Depois: livre {0} | em espera {1} | modificada {2} | em uso {3}%" -f (Format-PBBytes $after.FreeBytes), (Format-PBBytes $after.StandbyBytes), (Format-PBBytes $after.ModifiedBytes), $after.UsedPercent) -Level Info
    if ($gain -gt 0) { Write-PBLog ("Ganho: {0} de RAM livre." -f (Format-PBBytes $gain)) -Level Ok }
    else { Write-PBLog "A RAM livre não aumentou (o Windows já tinha pouco cache ou reocupou a memória na hora)." -Level Info }
    if ($failed -gt 0) { Write-PBLog "$failed operação(ões) recusada(s): rode o WinTunex como Administrador." -Level Warn }
    Write-PBProgress -Percent 100 -Text "Concluído"
    Add-PBJournal -Action "memory" -Target "rammap-like" -Detail ("{0} operações, ganho {1}" -f $run.Count, (Format-PBBytes $gain))
    return $gain
}

# --- RAMMap (opcional) -------------------------------------------------------------------------------------

function Get-PBRamMapPath {
    $dirs = @((Join-Path (Get-PBRoot) "tools"), (Get-PBSubPath "tools"))
    foreach ($d in $dirs) {
        foreach ($n in @("RAMMap64.exe", "RAMMap.exe")) {
            $p = Join-Path $d $n
            if (Test-Path -LiteralPath $p) { return $p }
        }
    }
    return $null
}

function Install-PBRamMap {
    # Baixa o RAMMap64.exe oficial da Sysinternals (live.sysinternals.com). Ao baixar, valem os termos da Microsoft.
    $dest = Join-Path (Get-PBSubPath "tools") "RAMMap64.exe"
    if (-not (Get-PBPolicy).allowDownloads) { Write-PBLog "Downloads bloqueados pela política da empresa." -Level Warn; return $null }
    Write-PBLog "Baixando RAMMap da Sysinternals (https://live.sysinternals.com/RAMMap64.exe)" -Level Step
    Write-PBLog "Ao usar o RAMMap você aceita a licença da Sysinternals/Microsoft." -Level Info
    if (Test-PBDryRun) { Write-PBLog "SIMULAÇÃO > download para $dest" -Level Sim; return $dest }
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri "https://live.sysinternals.com/RAMMap64.exe" -OutFile $dest -UseBasicParsing -ErrorAction Stop
        Unblock-File -LiteralPath $dest -ErrorAction SilentlyContinue
        if (-not (Test-PBMicrosoftSigned -Path $dest)) {
            Remove-Item -LiteralPath $dest -Force -ErrorAction SilentlyContinue
            Write-PBLog "O arquivo baixado NÃO tem assinatura digital válida da Microsoft: foi apagado e não será executado." -Level Error
            return $null
        }
        Write-PBLog "RAMMap salvo em $dest (assinatura digital da Microsoft confirmada)." -Level Ok
        return $dest
    }
    catch {
        Write-PBLog "Falha no download: $($_.Exception.Message)" -Level Error
        return $null
    }
}

function Invoke-PBRamMapCleanup {
    # Roda o RAMMap oficial (Sysinternals) com as mesmas operações do menu Empty. Sem trava de "compensa".
    param ([string[]]$Steps = @("ws", "sws", "mod", "stb", "stb0"))
    $before = Get-PBMemoryInfo
    $exe = Get-PBRamMapPath
    if ($null -eq $exe) { $exe = Install-PBRamMap }
    if ($null -eq $exe -and -not (Test-PBDryRun)) { return }
    if ($null -ne $exe -and -not (Test-PBDryRun) -and -not (Test-PBMicrosoftSigned -Path $exe)) { Write-PBLog "O RAMMap encontrado não tem assinatura válida da Microsoft; não será executado." -Level Error; return }
    foreach ($s in @(Get-PBRamCleanSteps | Where-Object { $Steps -contains $_.Id })) {
        [void](Invoke-PBNative -FilePath $exe -Arguments ("-accepteula " + $s.Switch) -TimeoutSeconds 120 -Quiet)
    }
    $after = Get-PBMemoryInfo
    Write-PBLog ("RAM livre: {0} -> {1}" -f (Format-PBBytes $before.FreeBytes), (Format-PBBytes $after.FreeBytes)) -Level Ok
    Add-PBJournal -Action "memory" -Target "rammap"
}

Export-ModuleMember -Function *
