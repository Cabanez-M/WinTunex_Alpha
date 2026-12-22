# WinTunex © 2026 Richard Cabanêz. Todos os direitos reservados. Criado e de propriedade de Richard Cabanêz (uso conforme LICENCA.txt).
# Analisador de armazenamento: varre uma unidade ou pasta, mostra o que mais ocupa espaço (mapa em blocos e lista) e diz,
# para cada item conhecido, o que ele é e qual a forma segura de liberar espaço.
#   - Só leitura. Não segue junções/atalhos de pasta (evita contar duas vezes e laços) e não conta arquivos que estão só na
#     nuvem (OneDrive "somente online"): eles não ocupam espaço no disco.
#   - Tamanhos são o tamanho lógico dos arquivos (o mesmo que "Tamanho" nas propriedades). O Explorer pode mostrar outro valor
#     ("Tamanho em disco": clusters, compactação, arquivos esparsos). WinSxS aparece inflado porque usa links físicos.
#   - A única exclusão oferecida é "Enviar para a Lixeira" (reversível), com bloqueio de pastas do sistema.

$script:PBStorageCs = @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;

namespace WinTunex
{
    public class StorageNode
    {
        public string Name = "";
        public string Path = "";
        public long Size;
        public long Files;
        public long Dirs;
        public bool IsDir;
        public bool IsOther;
        public bool Truncated;
        public int Cat = -1;
        public List<StorageNode> Children = new List<StorageNode>();
    }

    internal struct StEntry
    {
        public string Name;
        public uint Attr;
        public long Size;
    }

    // Leitura nativa de pasta (kernel32): sem criar objeto FileSystemInfo por arquivo, nome curto dispensado, buffer grande.
    internal static class StNative
    {
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct FindData
        {
            public uint Attr;
            public System.Runtime.InteropServices.ComTypes.FILETIME Created;
            public System.Runtime.InteropServices.ComTypes.FILETIME Accessed;
            public System.Runtime.InteropServices.ComTypes.FILETIME Written;
            public uint SizeHigh;
            public uint SizeLow;
            public uint Res0;
            public uint Res1;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
            public string Name;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 14)]
            public string Alt;
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern IntPtr FindFirstFileExW(string name, int infoLevel, out FindData data, int searchOp, IntPtr filter, int flags);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern bool FindNextFileW(IntPtr h, out FindData data);
        [DllImport("kernel32.dll")]
        static extern bool FindClose(IntPtr h);

        // 0 = ok; outro valor = codigo de erro do Windows (a lista pode estar parcial)
        public static int List(string dir, List<StEntry> into)
        {
            string p = dir;
            if (p.Length >= 240 && !p.StartsWith("\\\\?\\"))
            {
                if (p.StartsWith("\\\\")) p = "\\\\?\\UNC\\" + p.Substring(2); else p = "\\\\?\\" + p;
            }
            if (!p.EndsWith("\\")) p += "\\";
            FindData d;
            IntPtr h = FindFirstFileExW(p + "*", 1, out d, 0, IntPtr.Zero, 2); // FindExInfoBasic, NameMatch, LARGE_FETCH
            if (h == new IntPtr(-1)) return Marshal.GetLastWin32Error();
            int err = 0;
            try
            {
                do
                {
                    string nm = d.Name;
                    if (nm == "." || nm == "..") continue;
                    StEntry e;
                    e.Name = nm; e.Attr = d.Attr; e.Size = ((long)d.SizeHigh << 32) | (long)d.SizeLow;
                    into.Add(e);
                } while (FindNextFileW(h, out d));
                err = Marshal.GetLastWin32Error();
                if (err == 18) err = 0; // ERROR_NO_MORE_FILES
            }
            finally { FindClose(h); }
            return err;
        }
    }

    public class StorageScan
    {
        public string Root = "";
        public int MaxDepth = 6;
        public int ChildLimit = 30;
        public int TopFilesLimit = 50;
        public int MaxNodes = 150000;
        public int Threads = 0;          // 0 = automatico
        public bool UseNative = true;
        public bool NativeUsed;
        public string NativeNote = "";
        public int ParDepth = 3;
        public long DriveTotal;
        public long DriveFree;
        public volatile bool Cancelled;
        public volatile bool Finished;
        public volatile string Current = "";
        public string Error = "";
        public StorageNode Tree;
        public List<StorageNode> TopFiles = new List<StorageNode>();
        public List<string> ErrorPaths = new List<string>();
        public DateTime Started;
        public DateTime Ended;

        public const int CatCount = 11;
        long[] catBytes = new long[CatCount];
        long[] catFiles = new long[CatCount];
        long files, dirs, bytes, errors, skipped, cloudFiles, cloudBytes, nodes;
        long topMin;
        Thread th;
        ManualResetEvent doneEvt = new ManualResetEvent(false);

        const uint AttrDir = 0x10;
        const uint AttrReparse = 0x400;
        const uint CloudMask = 0x1000 | 0x40000 | 0x400000; // Offline, RecallOnOpen, RecallOnDataAccess

        public long Files { get { return Interlocked.Read(ref files); } }
        public long Dirs { get { return Interlocked.Read(ref dirs); } }
        public long Bytes { get { return Interlocked.Read(ref bytes); } }
        public long Errors { get { return Interlocked.Read(ref errors); } }
        public long Skipped { get { return Interlocked.Read(ref skipped); } }
        public long CloudFiles { get { return Interlocked.Read(ref cloudFiles); } }
        public long CloudBytes { get { return Interlocked.Read(ref cloudBytes); } }
        public long CatBytes(int i) { return Interlocked.Read(ref catBytes[i]); }
        public long CatFiles(int i) { return Interlocked.Read(ref catFiles[i]); }

        public StorageScan(string root) { Root = root; }

        // ---- categorias por extensao: 0 videos 1 imagens 2 audio 3 documentos 4 compactados 5 programas 6 discos/VMs 7 dados de jogos 8 desenvolvimento 9 temporarios/logs 10 outros
        static readonly Dictionary<string, int> ExtCat = BuildExt();
        static Dictionary<string, int> BuildExt()
        {
            Dictionary<string, int> m = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
            string[][] g = new string[][] {
                new string[] { ".mp4", ".mkv", ".avi", ".mov", ".wmv", ".flv", ".webm", ".m4v", ".mpg", ".mpeg", ".m2ts", ".vob" },
                new string[] { ".jpg", ".jpeg", ".png", ".gif", ".bmp", ".tif", ".tiff", ".webp", ".heic", ".raw", ".cr2", ".nef", ".arw", ".dng", ".psd", ".svg", ".ico", ".tga" },
                new string[] { ".mp3", ".wav", ".flac", ".aac", ".ogg", ".m4a", ".wma", ".opus", ".mid" },
                new string[] { ".pdf", ".doc", ".docx", ".xls", ".xlsx", ".ppt", ".pptx", ".txt", ".rtf", ".odt", ".csv", ".epub", ".md" },
                new string[] { ".zip", ".rar", ".7z", ".tar", ".gz", ".tgz", ".bz2", ".xz", ".cab", ".zst" },
                new string[] { ".exe", ".dll", ".msi", ".msix", ".sys", ".appx", ".bat", ".cmd", ".com", ".ocx", ".mui", ".winmd" },
                new string[] { ".iso", ".img", ".vhd", ".vhdx", ".vmdk", ".vdi", ".wim", ".esd", ".qcow2", ".ova", ".dmg" },
                new string[] { ".pak", ".bsa", ".ba2", ".vpk", ".uasset", ".ucas", ".utoc", ".wad", ".gcf", ".assets", ".bundle", ".unity3d", ".rpf", ".forge", ".bik", ".big", ".arc", ".pck", ".upk", ".dds", ".ktx", ".wem", ".bnk", ".fsb" },
                new string[] { ".js", ".ts", ".tsx", ".jsx", ".py", ".pyc", ".cs", ".cpp", ".h", ".java", ".class", ".jar", ".go", ".rs", ".o", ".obj", ".pdb", ".nupkg", ".map", ".gradle", ".lib", ".a", ".so", ".rlib", ".node", ".vsix", ".whl" },
                new string[] { ".tmp", ".log", ".etl", ".dmp", ".bak", ".old", ".cache", ".temp", ".chk", ".evtx", ".mdmp", ".hdmp", ".wer" }
            };
            for (int c = 0; c < g.Length; c++) { for (int k = 0; k < g[c].Length; k++) { m[g[c][k]] = c; } }
            return m;
        }
        static int CatOf(string name)
        {
            int dot = name.LastIndexOf('.');
            if (dot < 0 || dot == name.Length - 1) return 10;
            int c;
            if (ExtCat.TryGetValue(name.Substring(dot), out c)) return c;
            return 10;
        }

        public void Start()
        {
            Started = DateTime.Now;
            th = new Thread(Run, 16 * 1024 * 1024);
            th.IsBackground = true;
            th.Priority = ThreadPriority.BelowNormal;
            th.Start();
        }

        public bool Wait(int ms) { return doneEvt.WaitOne(ms); }

        public void Stop()
        {
            Cancelled = true;
            if (th != null) { th.Join(5000); }
        }

        static string Combine(string a, string b)
        {
            if (a.Length > 0)
            {
                char last = a[a.Length - 1];
                if (last == '\\' || last == '/') return a + b;
            }
            return a + System.IO.Path.DirectorySeparatorChar + b;
        }

        static int ListManaged(string dir, List<StEntry> into)
        {
            IEnumerable<FileSystemInfo> en;
            try { en = new DirectoryInfo(dir).EnumerateFileSystemInfos(); }
            catch (Exception) { return 5; }
            int rc = 0;
            try
            {
                foreach (FileSystemInfo fi in en)
                {
                    try
                    {
                        StEntry e;
                        e.Name = fi.Name; e.Attr = (uint)fi.Attributes; e.Size = 0;
                        FileInfo f = fi as FileInfo;
                        if (f != null) e.Size = f.Length;
                        into.Add(e);
                    }
                    catch (Exception) { rc = 5; }
                }
            }
            catch (Exception) { rc = 5; }
            return rc;
        }

        bool nativeOn;
        int ListDir(string dir, List<StEntry> into)
        {
            if (nativeOn)
            {
                try { return StNative.List(dir, into); }
                catch (EntryPointNotFoundException) { nativeOn = false; NativeNote = "leitura nativa indisponivel; usando a leitura padrao"; into.Clear(); }
                catch (DllNotFoundException) { nativeOn = false; NativeNote = "leitura nativa indisponivel; usando a leitura padrao"; into.Clear(); }
            }
            return ListManaged(dir, into);
        }

        static int ByName(StEntry a, StEntry b) { return string.CompareOrdinal(a.Name, b.Name); }

        // Confere a leitura nativa contra a leitura padrao em algumas pastas; se divergir, nao usa a nativa.
        bool ValidateNative()
        {
            int okCount = 0;
            List<string> dirsToCheck = new List<string>();
            dirsToCheck.Add(Root);
            try
            {
                List<StEntry> rootList = new List<StEntry>();
                if (ListManaged(Root, rootList) == 0)
                {
                    foreach (StEntry e in rootList)
                    {
                        if ((e.Attr & AttrDir) != 0 && (e.Attr & AttrReparse) == 0 && dirsToCheck.Count < 5) dirsToCheck.Add(Combine(Root, e.Name));
                    }
                }
            }
            catch (Exception) { }
            foreach (string d in dirsToCheck)
            {
                List<StEntry> a = new List<StEntry>();
                List<StEntry> b = new List<StEntry>();
                int ra, rb;
                try { ra = StNative.List(d, a); rb = ListManaged(d, b); }
                catch (Exception) { return false; }
                if (ra != 0 || rb != 0 || a.Count == 0) continue;
                if (Math.Abs(a.Count - b.Count) > 2) return false;
                a.Sort(ByName); b.Sort(ByName);
                Dictionary<string, StEntry> bm = new Dictionary<string, StEntry>();
                foreach (StEntry e in b) bm[e.Name] = e;
                int nameMiss = 0, sizeMiss = 0, filesWithSize = 0;
                foreach (StEntry e in a)
                {
                    StEntry o;
                    if (!bm.TryGetValue(e.Name, out o)) { nameMiss++; continue; }
                    if (((e.Attr ^ o.Attr) & (AttrDir | AttrReparse)) != 0) return false;
                    if ((e.Attr & AttrDir) == 0 && e.Size > 0) { filesWithSize++; if (e.Size != o.Size) sizeMiss++; }
                }
                if (nameMiss > 2) return false;
                if (sizeMiss > Math.Max(2, filesWithSize / 10)) return false;
                okCount++;
            }
            return okCount > 0;
        }

        void Run()
        {
            try
            {
                if (Threads <= 0) Threads = Math.Max(2, Math.Min(8, Environment.ProcessorCount));
                nativeOn = false;
                if (UseNative && Environment.OSVersion.Platform == PlatformID.Win32NT)
                {
                    bool good = false;
                    try { good = ValidateNative(); } catch (Exception) { good = false; }
                    if (good) { nativeOn = true; NativeNote = "leitura nativa validada"; }
                    else NativeNote = "leitura nativa nao validada; usando a leitura padrao";
                }
                else if (UseNative) NativeNote = "leitura padrao (fora do Windows)";
                NativeUsed = nativeOn;
                Tree = ScanDir(Root, Root, 0);
                Tree.Name = Root;
            }
            catch (Exception e) { Error = e.Message; }
            finally
            {
                lock (TopFiles) { TrimTop(); }
                Ended = DateTime.Now;
                Finished = true;
                doneEvt.Set();
            }
        }

        void Fail(string path)
        {
            Interlocked.Increment(ref errors);
            lock (ErrorPaths) { if (ErrorPaths.Count < 200) ErrorPaths.Add(path); }
        }

        void TrimTop()
        {
            TopFiles.Sort(delegate (StorageNode a, StorageNode b) { return b.Size.CompareTo(a.Size); });
            if (TopFiles.Count > TopFilesLimit) TopFiles.RemoveRange(TopFilesLimit, TopFiles.Count - TopFilesLimit);
            if (TopFiles.Count >= TopFilesLimit) Interlocked.Exchange(ref topMin, TopFiles[TopFiles.Count - 1].Size);
        }

        void AddTop(string path, string name, long len, int cat)
        {
            lock (TopFiles)
            {
                StorageNode f = new StorageNode();
                f.Name = name; f.Path = path; f.Size = len; f.Files = 1; f.Cat = cat;
                TopFiles.Add(f);
                if (TopFiles.Count > TopFilesLimit * 2) TrimTop();
            }
        }

        static int BySizeDesc(StorageNode a, StorageNode b) { return b.Size.CompareTo(a.Size); }

        StorageNode ScanDir(string path, string name, int depth)
        {
            StorageNode n = new StorageNode();
            n.Name = name; n.Path = path; n.IsDir = true;
            Current = path;
            if (depth > 150) { Fail(path); return n; }
            bool retain = depth < MaxDepth && Interlocked.Read(ref nodes) < MaxNodes;

            List<StEntry> list = new List<StEntry>();
            int rc = ListDir(path, list);
            if (rc != 0) { Fail(path); if (list.Count == 0) return n; }

            List<StorageNode> fileKids = retain ? new List<StorageNode>() : null;
            List<int> dirIdx = new List<int>();
            long looseSize = 0, looseCount = 0;

            for (int k = 0; k < list.Count; k++)
            {
                if (Cancelled) break;
                StEntry e = list[k];
                if ((e.Attr & AttrDir) != 0)
                {
                    if ((e.Attr & AttrReparse) != 0) { Interlocked.Increment(ref skipped); continue; }
                    dirIdx.Add(k);
                }
                else
                {
                    long len = e.Size;
                    if ((e.Attr & CloudMask) != 0)
                    {
                        Interlocked.Increment(ref cloudFiles);
                        Interlocked.Add(ref cloudBytes, len);
                        continue;
                    }
                    int cat = CatOf(e.Name);
                    Interlocked.Increment(ref files);
                    Interlocked.Add(ref bytes, len);
                    Interlocked.Add(ref catBytes[cat], len);
                    Interlocked.Increment(ref catFiles[cat]);
                    n.Size += len; n.Files++;
                    if (len > Interlocked.Read(ref topMin) || TopFiles.Count < TopFilesLimit) AddTop(Combine(path, e.Name), e.Name, len, cat);
                    if (fileKids != null)
                    {
                        StorageNode f = new StorageNode();
                        f.Name = e.Name; f.Size = len; f.Files = 1; f.Cat = cat;
                        fileKids.Add(f);
                        if (fileKids.Count > ChildLimit * 2)
                        {
                            fileKids.Sort(BySizeDesc);
                            for (int q = ChildLimit; q < fileKids.Count; q++) { looseSize += fileKids[q].Size; looseCount++; }
                            fileKids.RemoveRange(ChildLimit, fileKids.Count - ChildLimit);
                        }
                    }
                }
            }

            int dc = dirIdx.Count;
            StorageNode[] res = new StorageNode[dc];
            if (dc > 1 && depth < ParDepth && Threads > 1 && !Cancelled)
            {
                ParallelOptions po = new ParallelOptions();
                po.MaxDegreeOfParallelism = Threads;
                try
                {
                    Parallel.For(0, dc, po, delegate (int idx)
                    {
                        if (Cancelled) return;
                        try
                        {
                            StEntry de = list[dirIdx[idx]];
                            res[idx] = ScanDir(Combine(path, de.Name), de.Name, depth + 1);
                        }
                        catch (Exception) { Fail(path); }
                    });
                }
                catch (Exception) { Fail(path); }
            }
            else
            {
                for (int idx2 = 0; idx2 < dc; idx2++)
                {
                    if (Cancelled) break;
                    StEntry de2 = list[dirIdx[idx2]];
                    res[idx2] = ScanDir(Combine(path, de2.Name), de2.Name, depth + 1);
                }
            }

            List<StorageNode> kids = retain ? new List<StorageNode>() : null;
            for (int idx3 = 0; idx3 < dc; idx3++)
            {
                StorageNode ch = res[idx3];
                if (ch == null) continue;
                n.Size += ch.Size; n.Files += ch.Files; n.Dirs += ch.Dirs + 1;
                Interlocked.Increment(ref dirs);
                if (kids != null) kids.Add(ch);
            }

            if (!retain)
            {
                n.Truncated = (n.Files > 0 || n.Dirs > 0);
                return n;
            }

            List<StorageNode> all = new List<StorageNode>(kids.Count + fileKids.Count);
            all.AddRange(kids);
            all.AddRange(fileKids);
            all.Sort(BySizeDesc);
            int keep = Math.Min(ChildLimit, all.Count);
            long otherSize = looseSize, otherCount = looseCount, otherFiles = looseCount;
            for (int q2 = keep; q2 < all.Count; q2++)
            {
                otherSize += all[q2].Size; otherCount++; otherFiles += all[q2].Files;
            }
            if (all.Count > keep) all.RemoveRange(keep, all.Count - keep);
            foreach (StorageNode kept in all)
            {
                if (!kept.IsDir) kept.Path = Combine(n.Path, kept.Name);
            }
            if (otherCount > 0 && otherSize > 0)
            {
                StorageNode o = new StorageNode();
                o.Name = "(outros " + otherCount + " itens)"; o.Path = n.Path; o.Size = otherSize; o.Files = otherFiles;
                o.IsOther = true;
                all.Add(o);
            }
            n.Children = all;
            Interlocked.Add(ref nodes, all.Count);
            return n;
        }
    }
}
'@

function Initialize-PBStorageNative {
    if ("WinTunex.StorageScan" -as [type]) { return }
    Add-Type -TypeDefinition $script:PBStorageCs
}

function New-PBStorageScan {
    <# Prepara a varredura (não lê nada ainda). Path: unidade ("C:\") ou pasta. #>
    param ([Parameter(Mandatory)][string]$Path, [int]$MaxDepth = 6, [int]$ChildLimit = 30, [int]$TopFiles = 50, [int]$Threads = 0, [switch]$NoNative)

    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { Write-PBLog ("Pasta não encontrada: " + $Path) -Level Warn; return $null }
    $full = (Resolve-Path -LiteralPath $Path).ProviderPath
    if ($full.Length -eq 2 -and $full[1] -eq ':') { $full += "\" }
    Initialize-PBStorageNative
    $s = New-Object WinTunex.StorageScan -ArgumentList @($full)
    $s.MaxDepth = [math]::Max(1, $MaxDepth); $s.ChildLimit = [math]::Max(5, $ChildLimit); $s.TopFilesLimit = [math]::Max(10, $TopFiles)
    $s.Threads = $Threads; $s.UseNative = (-not $NoNative)
    try {
        $root = [System.IO.Path]::GetPathRoot($full)
        if ($root) { $di = New-Object System.IO.DriveInfo($root); $s.DriveTotal = [int64]$di.TotalSize; $s.DriveFree = [int64]$di.AvailableFreeSpace }
    }
    catch { }
    return $s
}

function Test-PBStorageIsDriveRoot {
    param ([string]$Path)
    return ($Path -match '^[A-Za-z]:\\?$') -or ($Path -eq "/")
}

$script:PBStorageMedia = @{}
function Get-PBStorageMedia {
    # "SSD", "HDD" ou "" (desconhecido). Só em unidade com letra; resultado guardado na sessão.
    param ([string]$Root)
    if (-not (Test-PBWindows) -or $Root -notmatch '^[A-Za-z]:') { return "" }
    $L = $Root.Substring(0, 1).ToUpper()
    if (-not $script:PBStorageMedia.ContainsKey($L)) {
        $m = ""
        try { $v = @(Get-PBVolumes | Where-Object { $_.Letter -eq $L }) | Select-Object -First 1; if ($null -ne $v -and $v.Media -in @("SSD", "HDD")) { $m = $v.Media } } catch { }
        $script:PBStorageMedia[$L] = $m
    }
    return $script:PBStorageMedia[$L]
}

function Invoke-PBStorageScan {
    <# Roda a varredura (só leitura; vale em modo simulação). Bloqueia até terminar; cancelar a ação interrompe a leitura. #>
    param ([Parameter(Mandatory)]$Scan, [switch]$Quiet)

    if (-not $Quiet) { Write-PBLog ("Analisando " + $Scan.Root + " (só leitura; não segue atalhos de pasta e ignora arquivos só na nuvem).") -Level Step }
    $isDrive = Test-PBStorageIsDriveRoot $Scan.Root
    $used = [double]($Scan.DriveTotal - $Scan.DriveFree)
    if ($Scan.Threads -le 0 -and (Get-PBStorageMedia $Scan.Root) -eq "HDD") { $Scan.Threads = 1; if (-not $Quiet) { Write-PBLog "Disco rígido (HDD) detectado: leitura em uma thread (várias ao mesmo tempo deixariam mais lento)." -Level Info } }
    $Scan.Start()
    try {
        while (-not $Scan.Wait(500)) {
            $pct = 0
            if ($isDrive -and $used -gt 0) { $pct = [int][math]::Min(99, 100.0 * $Scan.Bytes / $used) }
            $cur = [string]$Scan.Current
            if ($cur.Length -gt 60) { $cur = "…" + $cur.Substring($cur.Length - 59) }
            Write-PBProgress -Percent $pct -Text ("{0:N0} arquivos · {1} · {2}" -f $Scan.Files, (Format-PBBytes $Scan.Bytes), $cur)
        }
    }
    finally {
        if (-not $Scan.Finished) { $Scan.Stop() }
    }
    if ($Scan.Error) { Write-PBLog ("Análise interrompida: " + $Scan.Error) -Level Error }
    $sum = Get-PBStorageSummary -Scan $Scan
    if (-not $Quiet) {
        Write-PBLog ("Resultado: {0} em {1:N0} arquivos e {2:N0} pastas ({3:N1} s; {4:N0} arquivos/s; {5} thread(s); {6})." -f (Format-PBBytes $sum.Bytes), $sum.Files, $sum.Dirs, $sum.Seconds, $sum.FilesPerSec, $sum.Threads, $sum.NativeNote) -Level Ok
        if ($sum.Errors -gt 0) { Write-PBLog ("{0:N0} pasta(s)/arquivo(s) sem permissão ou em uso não puderam ser lidos (execute como Administrador para ler mais)." -f $sum.Errors) -Level Warn }
        if ($sum.CloudFiles -gt 0) { Write-PBLog ("{0:N0} arquivo(s) só na nuvem ({1}) não foram contados: não ocupam espaço no disco." -f $sum.CloudFiles, (Format-PBBytes $sum.CloudBytes)) -Level Info }
        if ($sum.Cancelled) { Write-PBLog "Análise cancelada: os valores são parciais." -Level Warn }
        Write-PBProgress -Percent 100 -Text "Concluído"
    }
    Add-PBJournal -Action "storage-scan" -Target $Scan.Root -Detail ("{0} em {1} arquivos" -f (Format-PBBytes $sum.Bytes), $sum.Files)
    return $sum
}

function Get-PBStorageSummary {
    param ([Parameter(Mandatory)]$Scan)
    $end = $Scan.Ended; if (-not $Scan.Finished) { $end = Get-Date }
    $secs = [math]::Max(0.0, ($end - $Scan.Started).TotalSeconds)
    $treeBytes = 0.0; if ($null -ne $Scan.Tree) { $treeBytes = [double]$Scan.Tree.Size }
    $used = [double]($Scan.DriveTotal - $Scan.DriveFree)
    $unacc = 0.0
    if ((Test-PBStorageIsDriveRoot $Scan.Root) -and $used -gt $treeBytes -and $Scan.Finished -and -not $Scan.Cancelled) { $unacc = $used - $treeBytes }
    return [pscustomobject]@{
        Root = $Scan.Root; Bytes = $treeBytes; Files = [int64]$Scan.Files; Dirs = [int64]$Scan.Dirs; Seconds = $secs
        Errors = [int64]$Scan.Errors; ErrorPaths = @($Scan.ErrorPaths.ToArray()); Skipped = [int64]$Scan.Skipped
        CloudFiles = [int64]$Scan.CloudFiles; CloudBytes = [double]$Scan.CloudBytes
        DriveTotal = [double]$Scan.DriveTotal; DriveFree = [double]$Scan.DriveFree
        UsedPct = $(if ($Scan.DriveTotal -gt 0) { [math]::Round(100.0 * $used / $Scan.DriveTotal, 1) } else { 0 })
        Unaccounted = $unacc; Cancelled = [bool]$Scan.Cancelled; Done = [bool]$Scan.Finished; Error = [string]$Scan.Error
        Threads = [int]$Scan.Threads; Native = [bool]$Scan.NativeUsed; NativeNote = [string]$Scan.NativeNote
        FilesPerSec = $(if ($secs -gt 0) { [math]::Round($Scan.Files / $secs) } else { 0 })
    }
}

# ---------------------------------------------------------------------------------------------------------------------
# Mapa em blocos (treemap "squarified"): devolve um retângulo por item com tamanho > 0, na mesma ordem de índice da entrada.
# ---------------------------------------------------------------------------------------------------------------------
function Get-PBTreemapLayout {
    param ([double[]]$Sizes, [double]$Width, [double]$Height)

    $out = New-Object System.Collections.Generic.List[object]
    if ($null -eq $Sizes -or $Sizes.Count -eq 0 -or $Width -le 0 -or $Height -le 0) { return @() }
    $ids = New-Object System.Collections.Generic.List[int]
    $keys = New-Object System.Collections.Generic.List[double]
    for ($i = 0; $i -lt $Sizes.Count; $i++) { if ($Sizes[$i] -gt 0) { $ids.Add($i); $keys.Add($Sizes[$i]) } }
    $m = $ids.Count
    if ($m -eq 0) { return @() }
    $k = $keys.ToArray(); $id = $ids.ToArray()
    [Array]::Sort($k, $id)
    [Array]::Reverse($k); [Array]::Reverse($id)

    $total = 0.0; foreach ($v in $k) { $total += $v }
    $scale = ($Width * $Height) / $total
    $areas = New-Object double[] $m
    for ($i = 0; $i -lt $m; $i++) { $areas[$i] = $k[$i] * $scale }

    $x = 0.0; $y = 0.0; $w = $Width; $h = $Height
    $i = 0
    while ($i -lt $m) {
        if ($w -le 1e-9 -or $h -le 1e-9) {
            # sobra numérica: o que restar vira faixa de área zero na borda
            for (; $i -lt $m; $i++) { $out.Add([pscustomobject]@{ Index = $id[$i]; X = $x; Y = $y; W = 0.0; H = 0.0 }) }
            break
        }
        $short = [math]::Min($w, $h)
        $rowSum = 0.0; $rowMin = [double]::MaxValue; $rowMax = 0.0; $best = [double]::MaxValue
        $j = $i
        while ($j -lt $m) {
            $a = $areas[$j]
            $s2 = $rowSum + $a
            $mn = [math]::Min($rowMin, $a); $mx = [math]::Max($rowMax, $a)
            $worst = [math]::Max(($short * $short * $mx) / ($s2 * $s2), ($s2 * $s2) / ($short * $short * $mn))
            if ($j -gt $i -and $worst -gt $best) { break }
            $best = $worst; $rowSum = $s2; $rowMin = $mn; $rowMax = $mx; $j++
        }
        if ($w -ge $h) {
            $cw = $rowSum / $h; $cy = $y
            if ($j -ge $m) { $cw = $w }
            for ($q = $i; $q -lt $j; $q++) {
                $ch = $areas[$q] / $cw
                if ($q -eq $j - 1) { $ch = ($y + $h) - $cy }
                $out.Add([pscustomobject]@{ Index = $id[$q]; X = $x; Y = $cy; W = $cw; H = $ch }); $cy += $ch
            }
            $x += $cw; $w -= $cw
        }
        else {
            $rh = $rowSum / $w; $cx = $x
            if ($j -ge $m) { $rh = $h }
            for ($q = $i; $q -lt $j; $q++) {
                $rw = $areas[$q] / $rh
                if ($q -eq $j - 1) { $rw = ($x + $w) - $cx }
                $out.Add([pscustomobject]@{ Index = $id[$q]; X = $cx; Y = $y; W = $rw; H = $rh }); $cx += $rw
            }
            $y += $rh; $h -= $rh
        }
        $i = $j
    }
    return $out.ToArray()
}

# ---------------------------------------------------------------------------------------------------------------------
# Categorias por tipo de arquivo (mesma ordem do leitor em C#)
# ---------------------------------------------------------------------------------------------------------------------
$script:PBStorageCats = @(
    @{ Name = "Vídeos"; Color = "#A78BFA" }
    @{ Name = "Imagens"; Color = "#F472B6" }
    @{ Name = "Áudio"; Color = "#FB923C" }
    @{ Name = "Documentos"; Color = "#60A5FA" }
    @{ Name = "Compactados"; Color = "#FBBF24" }
    @{ Name = "Programas e DLLs"; Color = "#34D399" }
    @{ Name = "Discos virtuais e ISOs"; Color = "#F87171" }
    @{ Name = "Dados de jogos"; Color = "#22D3EE" }
    @{ Name = "Desenvolvimento"; Color = "#A3E635" }
    @{ Name = "Temporários e logs"; Color = "#94A3B8" }
    @{ Name = "Outros"; Color = "#64748B" }
)

function Get-PBStorageCategoryDefs { return @($script:PBStorageCats) }

function Get-PBStorageCategories {
    <# Bytes e arquivos por tipo (da análise inteira), do maior para o menor. #>
    param ([Parameter(Mandatory)]$Scan)
    $tot = 0.0
    for ($i = 0; $i -lt $script:PBStorageCats.Count; $i++) { $tot += [double]$Scan.CatBytes($i) }
    $out = @()
    for ($i = 0; $i -lt $script:PBStorageCats.Count; $i++) {
        $b = [double]$Scan.CatBytes($i)
        $pct = 0.0; if ($tot -gt 0) { $pct = 100.0 * $b / $tot }
        $out += [pscustomobject]@{ Index = $i; Name = $script:PBStorageCats[$i].Name; Color = $script:PBStorageCats[$i].Color; Bytes = $b; Files = [int64]$Scan.CatFiles($i); Pct = $pct }
    }
    return @($out | Where-Object { $_.Bytes -gt 0 } | Sort-Object Bytes -Descending)
}

# ---------------------------------------------------------------------------------------------------------------------
# Mapa aninhado (pastas dentro de pastas, como WinDirStat/WizTree). Devolve retângulos absolutos em ordem de desenho:
# o contêiner vem antes dos filhos. Limita a quantidade de retângulos (a interface precisa ser rápida).
# ---------------------------------------------------------------------------------------------------------------------
function Get-PBTreemapNested {
    param (
        [Parameter(Mandatory)]$Node, [double]$Width, [double]$Height,
        [int]$MaxDepth = 3, [int]$MaxRects = 500, [double]$MinSize = 7, [double]$Header = 17, [double]$Pad = 2
    )
    $out = New-Object System.Collections.Generic.List[object]
    $q = New-Object System.Collections.Generic.Queue[object]
    $q.Enqueue(@{ Node = $Node; X = 0.0; Y = 0.0; W = $Width; H = $Height; Depth = 0 })
    while ($q.Count -gt 0 -and $out.Count -lt $MaxRects) {
        $cur = $q.Dequeue()
        $kids = @($cur.Node.Children)
        if ($kids.Count -eq 0) { continue }
        $sizes = New-Object double[] $kids.Count
        for ($i = 0; $i -lt $kids.Count; $i++) { $sizes[$i] = [double]$kids[$i].Size }
        foreach ($r in (Get-PBTreemapLayout -Sizes $sizes -Width $cur.W -Height $cur.H)) {
            if ($out.Count -ge $MaxRects) { break }
            if ($r.W -lt $MinSize -or $r.H -lt $MinSize) { continue }
            $kid = $kids[$r.Index]
            $ax = $cur.X + $r.X; $ay = $cur.Y + $r.Y
            $isCont = $false
            if ($kid.IsDir -and @($kid.Children).Count -gt 0 -and ($cur.Depth + 1) -lt $MaxDepth -and $r.W -ge 80 -and $r.H -ge ($Header + 34)) { $isCont = $true }
            $out.Add([pscustomobject]@{ Node = $kid; X = $ax; Y = $ay; W = $r.W; H = $r.H; Depth = $cur.Depth; Container = $isCont })
            if ($isCont) {
                $q.Enqueue(@{ Node = $kid; X = $ax + $Pad; Y = $ay + $Header; W = ($r.W - 2 * $Pad); H = ($r.H - $Header - $Pad); Depth = ($cur.Depth + 1) })
            }
        }
    }
    return $out.ToArray()
}

function Remove-PBStorageNode {
    <# Tira um item do mapa em memória (depois de enviado à Lixeira) e desconta o tamanho de todas as pastas acima.
       Devolve $false se o item não está guardado no mapa (então só reanalisando). #>
    param ([Parameter(Mandatory)]$Scan, [Parameter(Mandatory)][string]$Path)
    if ($null -eq $Scan.Tree) { return $false }
    $target = $Path.TrimEnd('\', '/')
    if ($target -eq $Scan.Tree.Path.TrimEnd('\', '/')) { return $false }
    # a lista dos maiores arquivos é independente do mapa: limpa sempre
    for ($i = $Scan.TopFiles.Count - 1; $i -ge 0; $i--) {
        $fp = $Scan.TopFiles[$i].Path
        if ($fp -eq $target -or $fp.StartsWith($target + "\") -or $fp.StartsWith($target + "/")) { $Scan.TopFiles.RemoveAt($i) }
    }
    $chain = New-Object System.Collections.Generic.List[object]
    $n = $Scan.Tree
    while ($n.Path.TrimEnd('\', '/') -ne $target) {
        $next = $null
        foreach ($c in $n.Children) {
            if ($c.IsOther) { continue }
            $cp = $c.Path.TrimEnd('\', '/')
            if ($target -eq $cp -or $target.StartsWith($cp + "\") -or $target.StartsWith($cp + "/")) { $next = $c; break }
        }
        if ($null -eq $next) { return $false }
        $chain.Add($n); $n = $next
    }
    if ($chain.Count -eq 0) { return $false }
    $size = [int64]$n.Size; $files = [int64]$n.Files; $dirs = [int64]$n.Dirs; if ($n.IsDir) { $dirs++ }
    $parent = $chain[$chain.Count - 1]
    [void]$parent.Children.Remove($n)
    foreach ($a in $chain) {
        $a.Size = [math]::Max(0, $a.Size - $size); $a.Files = [math]::Max(0, $a.Files - $files); $a.Dirs = [math]::Max(0, $a.Dirs - $dirs)
        $sorted = @($a.Children | Sort-Object Size -Descending)
        $a.Children.Clear()
        if ($sorted.Count -gt 0) { $a.Children.AddRange([WinTunex.StorageNode[]]$sorted) }
    }
    return $true
}

# ---------------------------------------------------------------------------------------------------------------------
# O que é cada coisa e o que fazer. Class: limpavel (há limpeza segura), revisar (decisão sua), nao-mexer, info.
# Cleanup = id do alvo da Limpeza (Cleanup.psm1) que cobre o item.
# ---------------------------------------------------------------------------------------------------------------------
$script:PBStorageRules = @(
    @{ Rx = '\\\$Recycle\.Bin(\\|$)'; Label = "Lixeira"; Advice = "Itens já apagados que ainda ocupam espaço. Esvaziar libera tudo (não dá para recuperar depois)."; Class = "limpavel"; Cleanup = "recycle" }
    @{ Rx = '\\System Volume Information(\\|$)'; Label = "Pontos de restauração"; Advice = "Pontos de restauração e cópias de sombra do Windows. Não apague à mão; ajuste o limite em Proteção do Sistema."; Class = "nao-mexer"; Nav = "tweaks" }
    @{ Rx = '\\Windows\\WinSxS(\\|$)'; Label = "WinSxS (componentes do Windows)"; Advice = "Não apague à mão. O tamanho aparece inflado porque usa links físicos (o real é menor). Para reduzir: DISM /Online /Cleanup-Image /StartComponentCleanup (Launcher de comandos)."; Class = "nao-mexer"; Nav = "launcher" }
    @{ Rx = '\\Windows\\SoftwareDistribution\\Download(\\|$)'; Label = "Cache do Windows Update"; Advice = "Pacotes já baixados; o Windows baixa de novo o que precisar."; Class = "limpavel"; Cleanup = "wu_cache" }
    @{ Rx = '\\Windows\\ServiceProfiles(\\|$)'; Label = "Dados de serviços do Windows"; Advice = "Perfis das contas de serviço (LocalService/NetworkService); não é a sua pasta Temp. A Limpeza do WinTunex não mexe aqui: confira no Explorer o que ocupa espaço antes de qualquer ação."; Class = "revisar" }
    @{ Rx = '\\Windows\\(Minidump|LiveKernelReports)(\\|$)|\\CrashDumps(\\|$)|\\Microsoft\\Windows\\WER(\\|$)'; Label = "Relatórios de erro e dumps"; Advice = "Registros de travamentos. Faça o diagnóstico de GPU antes, se tiver tela azul."; Class = "limpavel"; Cleanup = "crash" }
    @{ Rx = '\\Windows\\Temp(\\|$)'; Label = "Temporários do Windows"; Advice = "Arquivos temporários; a limpeza ignora o que mudou nas últimas 24 h."; Class = "limpavel"; Cleanup = "win_temp" }
    @{ Rx = '\\AppData\\Local\\Temp(\\|$)'; Label = "Temporários do usuário"; Advice = "Arquivos temporários de programas; a limpeza ignora o que mudou nas últimas 24 h."; Class = "limpavel"; Cleanup = "user_temp" }
    @{ Rx = '\\D3DSCache(\\|$)|\\NVIDIA\\(DXCache|GLCache)(\\|$)|\\AMD\\(DxCache|DxcCache|GLCache)(\\|$)'; Label = "Cache de shaders"; Advice = "Recriado pelos jogos (a 1ª abertura de cada jogo fica mais lenta)."; Class = "limpavel"; Cleanup = "shader" }
    @{ Rx = '\\(Google\\Chrome|Microsoft\\Edge)\\User Data\\[^\\]+\\(Cache|Code Cache|GPUCache)(\\|$)'; Label = "Cache do navegador"; Advice = "Recriado conforme você navega. Feche o navegador antes."; Class = "limpavel"; Cleanup = "browser" }
    @{ Rx = '\\Windows\.old(\\|$)'; Label = "Windows.old"; Advice = "Instalação anterior do Windows (permite voltar à versão antiga). Remova em Configurações > Sistema > Armazenamento > Arquivos temporários, não à mão."; Class = "revisar" }
    @{ Rx = '\\hiberfil\.sys$'; Label = "Arquivo de hibernação"; Advice = "Cerca de 40% da RAM. Se não usa hibernar/Inicialização Rápida, o ajuste 'Desligar hibernação' remove o arquivo."; Class = "revisar"; Nav = "tweaks" }
    @{ Rx = '\\(pagefile|swapfile)\.sys$'; Label = "Memória virtual do Windows"; Advice = "Não mexa: desativar causa travamentos e falhas em jogos."; Class = "nao-mexer" }
    @{ Rx = '\\Windows\\Installer(\\|$)'; Label = "Cache do instalador (MSI)"; Advice = "Apagar impede desinstalar e reparar programas. Não mexa."; Class = "nao-mexer" }
    @{ Rx = '\\WindowsApps(\\|$)'; Label = "Apps da Microsoft Store"; Advice = "Protegida pelo Windows. Desinstale pelos Aplicativos instalados."; Class = "nao-mexer" }
    @{ Rx = '\\ProgramData\\Package Cache(\\|$)'; Label = "Cache de instaladores"; Advice = "Usado para reparar/desinstalar programas (Visual C++, .NET, etc.). Só apague se souber que não precisa."; Class = "revisar" }
    @{ Rx = '\\steamapps\\common\\[^\\]+$'; Label = "Jogo da Steam"; Advice = "Desinstale pela Steam (Biblioteca > botão direito > Gerenciar > Desinstalar) para não deixar sobras."; Class = "revisar" }
    @{ Rx = '\\steamapps\\(shadercache|downloading|workshop)(\\|$)'; Label = "Dados da Steam"; Advice = "Cache e downloads parciais da Steam; ela recria o que precisar."; Class = "revisar" }
    @{ Rx = '\\Epic Games\\[^\\]+$'; Label = "Jogo (Epic Games)"; Advice = "Desinstale pelo Epic Games Launcher."; Class = "revisar" }
    @{ Rx = '\\node_modules$'; Label = "Dependências Node.js"; Advice = "Recriadas com npm/yarn/pnpm install. Pode apagar em projetos parados."; Class = "revisar" }
    @{ Rx = '\\\.gradle\\caches(\\|$)|\\\.m2\\repository(\\|$)|\\\.nuget\\packages(\\|$)|\\npm-cache(\\|$)|\\pip\\Cache(\\|$)|\\\.cache(\\|$)'; Label = "Cache de desenvolvimento"; Advice = "Baixado de novo na próxima compilação/instalação."; Class = "revisar" }
    @{ Rx = '\\Docker(\\|$)|ext4\.vhdx$|\.(vhdx|vhd|vmdk|vdi)$'; Label = "Disco virtual (WSL/Docker/VM)"; Advice = "Não apague: contém o sistema da VM/WSL. Para recuperar espaço, limpe dentro dela e compacte o disco virtual."; Class = "revisar" }
    @{ Rx = '\\Downloads$'; Label = "Downloads"; Advice = "Costuma ter instaladores e arquivos esquecidos. Ordene por tamanho e revise."; Class = "revisar" }
    @{ Rx = '\\OneDrive(\\|$)'; Label = "OneDrive"; Advice = "Para liberar espaço sem perder os arquivos: botão direito > Liberar espaço (ficam só na nuvem)."; Class = "info" }
    @{ Rx = '\.(iso|img)$'; Label = "Imagem de disco"; Advice = "Imagens de instalação costumam poder ser apagadas depois do uso."; Class = "revisar" }
    @{ Rx = '\.(zip|rar|7z|tar|gz)$'; Label = "Arquivo compactado"; Advice = "Se já extraiu o conteúdo, pode apagar."; Class = "revisar" }
    @{ Rx = '\.(mp4|mkv|mov|avi|wmv)$'; Label = "Vídeo"; Advice = "Vídeos grandes: mova para um HD externo ou apague o que não usa."; Class = "info" }
    @{ Rx = '^[A-Za-z]:\\Windows(\\(System32|SysWOW64|Fonts|assembly|Microsoft\.NET|servicing))?$'; Label = "Windows"; Advice = "Arquivos do sistema. Não apague nada aqui à mão."; Class = "nao-mexer" }
    @{ Rx = '^[A-Za-z]:\\Program Files( \(x86\))?$'; Label = "Programas instalados"; Advice = "Desinstale pelo Windows (Configurações > Aplicativos). Apagar a pasta deixa lixo no registro."; Class = "info" }
)

$script:PBStorageRxCache = @{}
$script:PBStorageAdviceCache = @{}
$script:PBStorageCleanPaths = $null
$script:PBStorageCleanPathsTried = $false

function Get-PBStorageCleanupPaths {
    # Pastas que cada alvo da Limpeza realmente apaga. $null = não foi possível ler (ex.: fora do Windows).
    if (-not $script:PBStorageCleanPathsTried) {
        $script:PBStorageCleanPathsTried = $true
        try {
            $map = @{}
            foreach ($t in @(Get-PBCleanupTargets)) {
                $list = New-Object System.Collections.Generic.List[string]
                foreach ($tp in @($t.Paths)) { if ($tp) { $list.Add((([string]$tp) -replace '/', '\').TrimEnd('\')) } }
                $map[[string]$t.Id] = $list.ToArray()
            }
            if ($map.Count -gt 0) { $script:PBStorageCleanPaths = $map }
        }
        catch { $script:PBStorageCleanPaths = $null }
    }
    return $script:PBStorageCleanPaths
}

function Test-PBStorageCleanupCovers {
    # O botão "Limpar" só pode aparecer se o alvo da Limpeza realmente cobre esta pasta.
    param ([string]$Id, [string]$Path)
    $map = Get-PBStorageCleanupPaths
    if ($null -eq $map) { return $true }
    if ($Id -eq "recycle") { return $true }
    if (-not $map.ContainsKey($Id)) { return $false }
    foreach ($tp in $map[$Id]) {
        if ($Path.Equals($tp, [System.StringComparison]::OrdinalIgnoreCase) -or $Path.StartsWith($tp + "\", [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}
function Get-PBStorageAdvice {
    param ([Parameter(Mandatory)][string]$Path)
    $p = ($Path -replace '/', '\').TrimEnd('\')
    if ($p.Length -eq 2 -and $p[1] -eq ':') { $p += "\" }
    if ($script:PBStorageAdviceCache.ContainsKey($p)) { return $script:PBStorageAdviceCache[$p] }
    $res = $null
    foreach ($r in $script:PBStorageRules) {
        $rx = $script:PBStorageRxCache[$r.Rx]
        if ($null -eq $rx) { $rx = New-Object System.Text.RegularExpressions.Regex($r.Rx, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase); $script:PBStorageRxCache[$r.Rx] = $rx }
        if ($rx.IsMatch($p)) {
            $cl = ""; if ($r.ContainsKey("Cleanup")) { $cl = [string]$r.Cleanup }
            $nv = ""; if ($r.ContainsKey("Nav")) { $nv = [string]$r.Nav }
            $res = [pscustomobject]@{ Label = $r.Label; Advice = $r.Advice; Class = $r.Class; Cleanup = $cl; Nav = $nv }
            if ($cl -and -not (Test-PBStorageCleanupCovers $cl $p)) {
                $res = [pscustomobject]@{ Label = $r.Label; Advice = ($r.Advice + " Esta pasta está fora do alcance da Limpeza do WinTunex: não há botão automático para ela."); Class = "revisar"; Cleanup = ""; Nav = $nv }
            }
            break
        }
    }
    if ($null -eq $res) { $res = [pscustomobject]@{ Label = ""; Advice = ""; Class = ""; Cleanup = ""; Nav = "" } }
    if ($script:PBStorageAdviceCache.Count -gt 6000) { $script:PBStorageAdviceCache.Clear() }
    $script:PBStorageAdviceCache[$p] = $res
    return $res
}

function Get-PBStorageCandidates {
    <# Percorre o mapa e soma o que a Limpeza do WinTunex cobre (não entra em pasta já coberta). #>
    param ([Parameter(Mandatory)]$Scan, [double]$MinBytes = 20MB)
    $found = New-Object System.Collections.Generic.List[object]
    if ($null -eq $Scan.Tree) { return @() }
    $stack = New-Object System.Collections.Generic.Stack[object]
    $stack.Push($Scan.Tree)
    while ($stack.Count -gt 0) {
        $n = $stack.Pop()
        if ($n.IsOther) { continue }
        if ($n.Size -ge $MinBytes) {
            $adv = Get-PBStorageAdvice $n.Path
            if ($adv.Cleanup) { $found.Add([pscustomobject]@{ Node = $n; Advice = $adv; Bytes = [double]$n.Size }); continue }
        }
        if ($n.IsDir -and $n.Size -ge $MinBytes) { foreach ($c in $n.Children) { $stack.Push($c) } }
    }
    return @($found.ToArray() | Sort-Object Bytes -Descending)
}

function Find-PBStorageNode {
    <# Acha o nó de um caminho dentro do mapa (para navegar/atualizar). Devolve $null se não estiver guardado. #>
    param ([Parameter(Mandatory)]$Scan, [Parameter(Mandatory)][string]$Path)
    $n = $Scan.Tree
    if ($null -eq $n) { return $null }
    $target = $Path.TrimEnd('\', '/')
    while ($true) {
        if ($n.Path.TrimEnd('\', '/') -eq $target) { return $n }
        $next = $null
        foreach ($c in $n.Children) {
            if (-not $c.IsDir) { continue }
            $cp = $c.Path.TrimEnd('\', '/')
            if ($target.StartsWith($cp + "\") -or $target.StartsWith($cp + "/") -or $target -eq $cp) { $next = $c; break }
        }
        if ($null -eq $next) { return $null }
        $n = $next
    }
}

# ---------------------------------------------------------------------------------------------------------------------
# Enviar para a Lixeira (reversível), com bloqueio de locais do sistema.
# ---------------------------------------------------------------------------------------------------------------------
function Test-PBStoragePathProtected {
    <# Devolve o motivo (texto) se o caminho NÃO pode ser enviado à Lixeira; "" se pode. Só olha o texto do caminho. #>
    param ([Parameter(Mandatory)][string]$Path)
    $p = ($Path -replace '/', '\').TrimEnd('\')
    if ($p.StartsWith('\\')) { return "pasta de rede não tem Lixeira (a exclusão seria definitiva)" }
    if ($p -notmatch '^[A-Za-z]:') { return "caminho inválido" }
    if ($p -match '^[A-Za-z]:$') { return "raiz de unidade" }
    if ($p -match '^[A-Za-z]:\\(Windows|Program Files|Program Files \(x86\)|ProgramData|Recovery|Boot|EFI|PerfLogs|System Volume Information|\$Recycle\.Bin|\$WinREAgent|Config\.Msi|Documents and Settings)(\\|$)') { return "pasta do sistema ou de programas" }
    if ($p -match '\\WindowsApps(\\|$)') { return "pasta protegida do Windows" }
    if ($p -match '^[A-Za-z]:\\Users(\\[^\\]+)?$') { return "pasta de perfil de usuário (apague itens de dentro dela, não ela)" }
    if ($p -match '^[A-Za-z]:\\Users\\[^\\]+\\AppData(\\(Local|Roaming|LocalLow))?$') { return "pasta de dados de aplicativos (apague itens de dentro dela, não ela)" }
    if ($p -match '^[A-Za-z]:\\Users\\(Default|Default User|All Users)(\\|$)') { return "perfil padrão do Windows" }
    if ($p -match '\\(hiberfil|pagefile|swapfile)\.sys$') { return "arquivo do sistema (veja o ajuste de hibernação, se quiser liberar o hiberfil)" }
    if ($p -match '^[A-Za-z]:\\(bootmgr|BOOTNXT|BOOTSECT\.BAK)$') { return "arquivo de inicialização" }
    foreach ($ev in @($env:SystemRoot, $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramData)) {
        if ($ev) {
            $e = $ev.TrimEnd('\')
            if ($p.Equals($e, [System.StringComparison]::OrdinalIgnoreCase) -or $p.StartsWith($e + "\", [System.StringComparison]::OrdinalIgnoreCase)) { return "pasta do sistema ou de programas" }
        }
    }
    return ""
}

function Get-PBStorageRecycleBlock {
    # Política da empresa: id "sa_recycle" em blockedTweaks.
    $pol = Get-PBPolicy
    if ($pol.Present -and (@($pol.blockedTweaks) -contains "sa_recycle")) { return "bloqueado pela política da empresa" }
    return ""
}

function Remove-PBStorageToRecycle {
    <# Envia um arquivo ou pasta para a Lixeira. Em simulação só registra o que faria. Nunca exclui de forma definitiva. #>
    param ([Parameter(Mandatory)][string]$Path, [double]$KnownBytes = -1)

    $res = [pscustomobject]@{ Ok = $false; Message = ""; Bytes = 0.0; Simulated = $false }
    $why = Get-PBStorageRecycleBlock
    if (-not $why) { $why = Test-PBStoragePathProtected -Path $Path }
    if ($why) { $res.Message = "Não enviado à Lixeira: " + $why + "."; Write-PBLog $res.Message -Level Warn; return $res }
    if (-not (Test-Path -LiteralPath $Path)) { $res.Message = "Não encontrado: " + $Path; Write-PBLog $res.Message -Level Warn; return $res }

    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($null -eq $item) { $res.Message = "Sem acesso a " + $Path; Write-PBLog $res.Message -Level Warn; return $res }
    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { $res.Message = "Atalho/junção não é apagado por aqui: " + $Path; Write-PBLog $res.Message -Level Warn; return $res }
    $isDir = $item.PSIsContainer
    $bytes = $KnownBytes
    if ($bytes -lt 0) { if ($isDir) { $bytes = Get-PBFolderSize $Path } else { $bytes = [double]$item.Length } }
    $res.Bytes = $bytes

    if (Test-PBDryRun) {
        $res.Ok = $true; $res.Simulated = $true; $res.Message = "[simulação] iria para a Lixeira: " + $Path + " (" + (Format-PBBytes $bytes) + ")"
        Write-PBLog $res.Message -Level Sim
        Add-PBJournal -Action "storage-recycle" -Target $Path -Detail (Format-PBBytes $bytes) -Result "simulado"
        return $res
    }
    if (-not (Test-PBWindows)) { $res.Message = "A Lixeira só está disponível no Windows."; Write-PBLog $res.Message -Level Warn; return $res }
    try {
        $dt = (New-Object System.IO.DriveInfo([System.IO.Path]::GetPathRoot($item.FullName))).DriveType
        if ($dt -ne [System.IO.DriveType]::Fixed) { $res.Message = "Unidade removível ou de rede não tem Lixeira: a exclusão seria definitiva. Nada foi feito."; Write-PBLog $res.Message -Level Warn; return $res }
    }
    catch { $res.Message = "Não foi possível confirmar o tipo da unidade; nada foi feito."; Write-PBLog $res.Message -Level Warn; return $res }

    try {
        Add-Type -AssemblyName Microsoft.VisualBasic
        # AllDialogs: se o item for grande demais para a Lixeira, o Windows PERGUNTA em vez de apagar direto.
        if ($isDir) { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($item.FullName, [Microsoft.VisualBasic.FileIO.UIOption]::AllDialogs, [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin, [Microsoft.VisualBasic.FileIO.UICancelOption]::ThrowException) }
        else { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($item.FullName, [Microsoft.VisualBasic.FileIO.UIOption]::AllDialogs, [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin, [Microsoft.VisualBasic.FileIO.UICancelOption]::ThrowException) }
        $res.Ok = $true
        $res.Message = "Enviado para a Lixeira: " + $Path + " (" + (Format-PBBytes $bytes) + ")"
        Write-PBLog $res.Message -Level Ok
        Add-PBJournal -Action "storage-recycle" -Target $Path -Detail (Format-PBBytes $bytes)
    }
    catch {
        $res.Message = "Não foi possível enviar à Lixeira: " + $_.Exception.Message
        Write-PBLog $res.Message -Level Warn
        Add-PBJournal -Action "storage-recycle" -Target $Path -Detail $_.Exception.Message -Result "falhou"
    }
    return $res
}

function Remove-PBStorageItems {
    <# Envia vários itens à Lixeira (um por vez; cada um passa por todas as salvaguardas). Informa a janela dos que saíram,
       para o mapa se atualizar sem reanalisar. Items: objetos com Path e Bytes. #>
    param ([Parameter(Mandatory)]$Items)
    $list = @($Items)
    $done = New-Object System.Collections.Generic.List[string]
    $ok = 0; $bytes = 0.0; $i = 0
    foreach ($it in $list) {
        $i++
        Write-PBProgress -Percent ([int](100 * ($i - 1) / [math]::Max(1, $list.Count))) -Text ("Lixeira {0}/{1}: {2}" -f $i, $list.Count, [System.IO.Path]::GetFileName([string]$it.Path))
        $r = Remove-PBStorageToRecycle -Path ([string]$it.Path) -KnownBytes ([double]$it.Bytes)
        if ($r.Ok) { $ok++; $bytes += $r.Bytes; if (-not $r.Simulated) { $done.Add([string]$it.Path) } }
    }
    Write-PBProgress -Percent 100 -Text "Concluído"
    if ($list.Count -gt 1) { Write-PBLog ("{0} de {1} itens enviados para a Lixeira ({2}). O espaço só volta quando a Lixeira for esvaziada." -f $ok, $list.Count, (Format-PBBytes $bytes)) -Level Ok }
    if ($done.Count -gt 0) { Write-PBData -Name "storage_removed" -Object $done }
    return [pscustomobject]@{ Requested = $list.Count; Ok = $ok; Bytes = $bytes; Removed = $done.ToArray() }
}

# ---------------------------------------------------------------------------------------------------------------------
# Texto para o console
# ---------------------------------------------------------------------------------------------------------------------
function Show-PBStorageReport {
    param ([Parameter(Mandatory)]$Scan, [int]$Top = 15)
    $sum = Get-PBStorageSummary -Scan $Scan
    Write-Host ("{0}: {1} em {2:N0} arquivos / {3:N0} pastas ({4:N1} s)" -f $sum.Root, (Format-PBBytes $sum.Bytes), $sum.Files, $sum.Dirs, $sum.Seconds)
    if ($sum.DriveTotal -gt 0) { Write-Host ("Unidade: {0} total, {1} livres ({2}% usado)" -f (Format-PBBytes $sum.DriveTotal), (Format-PBBytes $sum.DriveFree), $sum.UsedPct) }
    if ($null -eq $Scan.Tree) { return }
    Write-Host ""
    Write-Host "Maiores itens (nível 1):"
    foreach ($c in @($Scan.Tree.Children | Select-Object -First $Top)) {
        $pct = 0.0; if ($Scan.Tree.Size -gt 0) { $pct = 100.0 * $c.Size / $Scan.Tree.Size }
        $adv = $null; if (-not $c.IsOther) { $adv = Get-PBStorageAdvice $c.Path }
        $tag = ""; if ($adv -and $adv.Label) { $tag = "  [" + $adv.Label + "]" }
        Write-Host ("  {0,10}  {1,5:N1}%  {2}{3}" -f (Format-PBBytes $c.Size), $pct, $c.Name, $tag)
    }
    Write-Host ""
    Write-Host ("{0} maiores arquivos:" -f [math]::Min($Top, $Scan.TopFiles.Count))
    foreach ($f in @($Scan.TopFiles | Select-Object -First $Top)) { Write-Host ("  {0,10}  {1}" -f (Format-PBBytes $f.Size), $f.Path) }
    Write-Host ""
    Write-Host "Por tipo de arquivo:"
    foreach ($ct in @(Get-PBStorageCategories -Scan $Scan)) { Write-Host ("  {0,10}  {1,5:N1}%  {2}" -f (Format-PBBytes $ct.Bytes), $ct.Pct, $ct.Name) }
    Write-Host ("Leitura: {0:N1} s, {1:N0} arquivos/s, {2} thread(s); {3}." -f $sum.Seconds, $sum.FilesPerSec, $sum.Threads, $sum.NativeNote)
    $cand = @(Get-PBStorageCandidates -Scan $Scan)
    if ($cand.Count -gt 0) {
        $tot = 0.0; foreach ($c in $cand) { $tot += $c.Bytes }
        Write-Host ""
        Write-Host ("A Limpeza do WinTunex cobre até {0}:" -f (Format-PBBytes $tot))
        foreach ($c in $cand) { Write-Host ("  {0,10}  {1}  ({2})" -f (Format-PBBytes $c.Bytes), $c.Node.Path, $c.Advice.Label) }
    }
    if ($sum.Errors -gt 0) { Write-Host ""; Write-Host ("{0:N0} item(ns) sem permissão ou em uso não foram lidos (rode como Administrador)." -f $sum.Errors) }
    if ($sum.CloudFiles -gt 0) { Write-Host ("{0:N0} arquivo(s) só na nuvem ({1}) não contam: não ocupam espaço no disco." -f $sum.CloudFiles, (Format-PBBytes $sum.CloudBytes)) }
}

Export-ModuleMember -Function *
