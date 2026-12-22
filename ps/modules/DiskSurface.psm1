# WinTunex © 2026 Richard Cabanêz. Todos os direitos reservados. Criado e de propriedade de Richard Cabanêz (uso conforme LICENCA.txt).
# Mapa de setores (varredura de superfície) e reparo guiado pelo mapa.
#   Mapa:    lê o volume inteiro (ou uma amostra) em blocos de 1 MB, sem cache do Windows, e mede o tempo de cada bloco.
#            Cada quadradinho do mapa = uma faixa do volume: Bom / Lento / Muito lento / Não leu. Só leitura: não altera nada.
#   Reparo:  (1) TRIM no SSD; (2) descobre quais arquivos ocupam as áreas ruins; (3) reescreve cada um NO MESMO LUGAR com os
#            mesmos bytes (o SSD renova as células fracas; o HD realoca setor fraco ao gravar), preservando datas e conferindo
#            o hash; (4) relê só as áreas marcadas e mostra o que melhorou; (5) se sobrou área ilegível, agenda o chkdsk /r,
#            que faz o Windows parar de usar esses setores.
#   Limites: não conserta setor fisicamente morto nem desgaste; arquivos do Windows/Arquivos de Programas ficam de fora; dado
#            que já está ilegível não volta (só backup/imagem recuperam).

$script:PBSurfaceCs = @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using Microsoft.Win32.SafeHandles;

namespace WinTunex
{
    // Varredura de superfície (somente leitura) em blocos, sem cache do Windows. Cada "célula" do mapa cobre uma faixa do volume.
    // Estados: 0 pendente, 1 bom, 2 lento, 3 muito lento, 4 não leu.
    public sealed class Surface : IDisposable
    {
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr sec, uint disp, uint flags, IntPtr tmpl);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool ReadFile(SafeFileHandle h, IntPtr buf, uint n, out uint read, IntPtr ov);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool SetFilePointerEx(SafeFileHandle h, long dist, out long newPos, uint method);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool DeviceIoControl(SafeFileHandle h, uint code, IntPtr inBuf, uint inSize, IntPtr outBuf, uint outSize, out uint ret, IntPtr ov);
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool GetDiskFreeSpace(string root, out uint spc, out uint bps, out uint free, out uint total);

        public const byte Pending = 0, Good = 1, Slow = 2, VerySlow = 3, Bad = 4;

        public string Path = "", Letter = "", Media = "", Model = "", Status = "Aguardando", Error = "";
        public bool Quick = true;
        public int QuickBlocks = 4;
        public int BlockBytes = 1048576;
        public double SlowMs = 30, VerySlowMs = 120;
        public long Length;
        public long CellBytes;
        public int Cells;
        public byte[] State;
        public byte[] Prev;
        public volatile bool Done;
        public volatile bool Aborted;
        public int CellsDone;
        public int CellsPlanned;
        public double LastMBps;
        public bool BadTruncated;
        // Gancho de teste/simulação: devolve 0 (normal), >0 (atraso em ms) ou <0 (erro de leitura) para um deslocamento.
        public Func<long, int> Fault;

        int[] cBlocks, cSlow, cVery, cBad;
        int[] order;
        int qi, bi;
        bool opened;
        double sumReadMs;
        long bytesRead;
        double medianMs;
        List<double> warm = new List<double>();
        List<long[]> bad = new List<long[]>();
        int deadStreak;

        SafeFileHandle h;
        FileStream fs;
        IntPtr raw = IntPtr.Zero, buf = IntPtr.Zero;
        byte[] mbuf;
        static bool Win { get { return Environment.OSVersion.Platform == PlatformID.Win32NT; } }

        public Surface(string path, long length, int targetCells, int blockBytes)
        {
            Path = path; Length = length; BlockBytes = blockBytes;
            if (BlockBytes < 4096) BlockBytes = 4096;
            if (targetCells < 16) targetCells = 16;
            if (Length <= 0) { Error = "tamanho do volume desconhecido"; Cells = 0; State = new byte[0]; Prev = new byte[0]; order = new int[0]; return; }
            long per = (Length + targetCells - 1) / targetCells;
            per = ((per + BlockBytes - 1) / BlockBytes) * BlockBytes;
            if (per < BlockBytes) per = BlockBytes;
            CellBytes = per;
            Cells = (int)((Length + CellBytes - 1) / CellBytes);
            State = new byte[Cells]; Prev = new byte[Cells];
            cBlocks = new int[Cells]; cSlow = new int[Cells]; cVery = new int[Cells]; cBad = new int[Cells];
            order = new int[Cells];
            for (int i = 0; i < Cells; i++) order[i] = i;
            CellsPlanned = Cells;
        }

        public static int ClusterBytes(string letter)
        {
            uint spc, bps, f, t;
            try { if (GetDiskFreeSpace(letter.TrimEnd(':') + ":\\", out spc, out bps, out f, out t)) return (int)(spc * bps); } catch { }
            return 4096;
        }

        string Open()
        {
            try
            {
                raw = Marshal.AllocHGlobal(BlockBytes + 4096);
                buf = new IntPtr((raw.ToInt64() + 4095L) & ~4095L);
                mbuf = new byte[BlockBytes];
            }
            catch (Exception ex) { return "memória insuficiente: " + ex.Message; }
            if (Win)
            {
                h = CreateFile(Path, 0x80000000u, 3u, IntPtr.Zero, 3u, 0x20000000u, IntPtr.Zero);
                if (h.IsInvalid)
                {
                    int e = Marshal.GetLastWin32Error();
                    string why = e == 5 ? "acesso negado (abra o WinTunex como Administrador)" : (e == 32 ? "o volume está bloqueado por outro programa" : "erro Win32 " + e);
                    return "não foi possível abrir " + Path + ": " + why;
                }
                IntPtr ob = Marshal.AllocHGlobal(8);
                try
                {
                    uint ret;
                    if (DeviceIoControl(h, 0x0007405C, IntPtr.Zero, 0, ob, 8, out ret, IntPtr.Zero))
                    {
                        long dev = Marshal.ReadInt64(ob);
                        if (dev > 0 && dev < Length) { Length = dev; }
                    }
                }
                finally { Marshal.FreeHGlobal(ob); }
            }
            else
            {
                try { fs = new FileStream(Path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite); if (fs.Length < Length) Length = fs.Length; }
                catch (Exception ex) { return "não foi possível abrir " + Path + ": " + ex.Message; }
            }
            return null;
        }

        public void Close()
        {
            opened = false;
            try { if (h != null) h.Dispose(); } catch { }
            try { if (fs != null) fs.Dispose(); } catch { }
            h = null; fs = null;
            if (raw != IntPtr.Zero) { try { Marshal.FreeHGlobal(raw); } catch { } raw = IntPtr.Zero; buf = IntPtr.Zero; }
        }

        public void Dispose() { Close(); }

        bool ReadAt(long off, int len, out int err)
        {
            err = 0;
            if (Fault != null)
            {
                int f = Fault(off);
                if (f < 0) { err = 23; return false; }
                if (f > 0) System.Threading.Thread.Sleep(f);
            }
            if (Win)
            {
                long np;
                if (!SetFilePointerEx(h, off, out np, 0)) { err = Marshal.GetLastWin32Error(); return false; }
                uint r;
                if (!ReadFile(h, buf, (uint)len, out r, IntPtr.Zero)) { err = Marshal.GetLastWin32Error(); return false; }
                return true;
            }
            try
            {
                fs.Seek(off, SeekOrigin.Begin);
                int got = 0;
                while (got < len) { int r = fs.Read(mbuf, got, len - got); if (r <= 0) break; got += r; }
                return true;
            }
            catch (IOException) { err = 23; return false; }
        }

        double TimedRead(long off, int len, out bool ok, out int err)
        {
            long t0 = Stopwatch.GetTimestamp();
            ok = ReadAt(off, len, out err);
            double ms = (Stopwatch.GetTimestamp() - t0) * 1000.0 / Stopwatch.Frequency;
            if (ok) { sumReadMs += ms; bytesRead += len; }
            return ms;
        }

        public double AvgMBps { get { return sumReadMs > 0 ? (bytesRead / 1048576.0) / (sumReadMs / 1000.0) : 0; } }
        public double EffSlow { get { return medianMs > 0 ? Math.Max(SlowMs, 6 * medianMs) : SlowMs; } }
        public double EffVerySlow { get { return medianMs > 0 ? Math.Max(VerySlowMs, 20 * medianMs) : VerySlowMs; } }

        int BlocksInCell(int c)
        {
            long start = (long)c * CellBytes;
            long end = Math.Min(Length, start + CellBytes);
            if (end <= start) return 0;
            return (int)((end - start + BlockBytes - 1) / BlockBytes);
        }

        public bool Step(int maxMs)
        {
            if (Done) return false;
            if (!opened)
            {
                if (Cells == 0) { Aborted = true; Done = true; Status = "Erro"; if (Error.Length == 0) Error = "volume sem tamanho"; return false; }
                string e = Open();
                if (e != null) { Error = e; Aborted = true; Done = true; Status = "Erro"; Close(); return false; }
                opened = true; Status = "Lendo";
            }
            long t0 = Stopwatch.GetTimestamp();
            while (qi < order.Length)
            {
                int c = order[qi];
                int n = BlocksInCell(c);
                int want = Quick ? Math.Min(QuickBlocks, n) : n;
                if (bi >= want)
                {
                    FinishCell(c, want); qi++; bi = 0; CellsDone++;
                    continue;
                }
                long idx = Quick ? ((2L * bi + 1) * n) / (2L * want) : bi;
                if (idx >= n) idx = n - 1;
                long off = (long)c * CellBytes + idx * BlockBytes;
                int len = (int)Math.Min((long)BlockBytes, Length - off);
                len -= len % 512;
                if (len > 0) ReadBlock(c, off, len);
                bi++;
                if (Aborted) { Done = true; Status = "Interrompido"; Close(); return false; }
                if ((Stopwatch.GetTimestamp() - t0) * 1000.0 / Stopwatch.Frequency >= maxMs) return true;
            }
            Done = true; Status = "Concluído"; Close();
            return false;
        }

        void ReadBlock(int c, long off, int len)
        {
            bool ok; int err;
            double ms = TimedRead(off, len, out ok, out err);
            cBlocks[c]++;
            if (!ok)
            {
                BadBlock(c, off, len, err);
                return;
            }
            deadStreak = 0;
            if (ms > 0) { double inst = (len / 1048576.0) / (ms / 1000.0); LastMBps = LastMBps <= 0 ? inst : 0.9 * LastMBps + 0.1 * inst; }
            if (warm.Count < 128 && ms < 1000)
            {
                warm.Add(ms);
                if (warm.Count == 128) { List<double> s = new List<double>(warm); s.Sort(); medianMs = s[64]; }
            }
            if (ms >= EffVerySlow)
            {
                bool ok2; int e2;
                double ms2 = TimedRead(off, len, out ok2, out e2);
                if (ok2 && ms2 < EffSlow) cSlow[c]++;   // travamento isolado: marca só como lento
                else if (!ok2) { BadBlock(c, off, len, e2); }
                else cVery[c]++;
            }
            else if (ms >= EffSlow) cSlow[c]++;
        }

        void BadBlock(int c, long off, int len, int err)
        {
            if (err == 21 || err == 1167 || err == 433 || err == 55)
            {
                deadStreak++;
                if (deadStreak >= 8) { Error = "o dispositivo parou de responder (erro Win32 " + err + ")"; Aborted = true; }
            }
            int piece = 4096, tried = 0, failed = 0, okp = 0;
            long p = off, end = off + len;
            while (p < end)
            {
                int l = (int)Math.Min((long)piece, end - p);
                l -= l % 512;
                if (l <= 0) break;
                bool ok; int e;
                TimedRead(p, l, out ok, out e);
                tried++;
                if (!ok) { failed++; AddBad(p, l); } else okp++;
                p += l;
                // área ruim longa e contínua: assume o resto do bloco como ilegível, sem esperar cada setor
                if (tried >= 16 && okp == 0) { if (p < end) AddBad(p, (int)(end - p)); break; }
                if (Aborted) break;
            }
            if (failed == 0) cSlow[c]++;   // falha momentânea: a releitura funcionou
            else cBad[c]++;
        }

        void AddBad(long off, int len)
        {
            lock (bad)
            {
                if (bad.Count > 0)
                {
                    long[] last = bad[bad.Count - 1];
                    if (last[0] + last[1] == off) { last[1] += len; return; }
                }
                if (bad.Count >= 20000) { BadTruncated = true; return; }
                bad.Add(new long[] { off, len });
            }
        }

        void FinishCell(int c, int want)
        {
            int thr = Math.Max(1, (int)Math.Ceiling(0.05 * want));
            byte s = Good;
            if (cBad[c] > 0) s = Bad;
            else if (cVery[c] > 0) s = VerySlow;
            else if (cSlow[c] >= thr) s = Slow;
            State[c] = s;
        }

        public long[][] BadRanges() { lock (bad) { return bad.ToArray(); } }
        public long BadBytes() { long t = 0; lock (bad) { foreach (long[] r in bad) t += r[1]; } return t; }
        public int Count(byte s) { int n = 0; for (int i = 0; i < State.Length; i++) if (State[i] == s) n++; return n; }
        public long BlocksRead { get { long t = 0; for (int i = 0; i < Cells; i++) t += cBlocks[i]; return t; } }
        public long SlowBlocks { get { long t = 0; for (int i = 0; i < Cells; i++) t += cSlow[i]; return t; } }
        public long VerySlowBlocks { get { long t = 0; for (int i = 0; i < Cells; i++) t += cVery[i]; return t; } }
        public long BadBlocks { get { long t = 0; for (int i = 0; i < Cells; i++) t += cBad[i]; return t; } }

        public int[] FlaggedCells(byte minState)
        {
            List<int> l = new List<int>();
            for (int i = 0; i < State.Length; i++) if (State[i] >= minState) l.Add(i);
            return l.ToArray();
        }

        // Prepara uma nova leitura só destas células (depois do reparo). Guarda o estado anterior em Prev.
        public void ResetFor(int[] cells)
        {
            Close();
            foreach (int c in cells)
            {
                if (c < 0 || c >= Cells) continue;
                Prev[c] = State[c]; State[c] = Pending;
                cBlocks[c] = 0; cSlow[c] = 0; cVery[c] = 0; cBad[c] = 0;
            }
            order = (int[])cells.Clone();
            qi = 0; bi = 0; CellsDone = 0; CellsPlanned = order.Length;
            Done = false; Aborted = false; Status = "Aguardando"; Error = "";
            deadStreak = 0;
        }

        // {melhoraram, iguais, pioraram} entre Prev e State, só nas células que tinham problema antes.
        public int[] Compare()
        {
            int better = 0, same = 0, worse = 0;
            for (int i = 0; i < Cells; i++)
            {
                if (Prev[i] < Slow) continue;
                if (State[i] < Prev[i]) better++; else if (State[i] == Prev[i]) same++; else worse++;
            }
            return new int[] { better, same, worse };
        }

        public string StatesString()
        {
            char[] c = new char[State.Length];
            for (int i = 0; i < c.Length; i++) c[i] = ".gsvb"[State[i] > 4 ? 0 : State[i]];
            return new string(c);
        }
    }

    public sealed class AffectedFile
    {
        public string Path;
        public long Size;
        public byte Worst;
        public int Cells;
    }

    // Descobre quais arquivos ocupam as células com problema (extensões NTFS via FSCTL_GET_RETRIEVAL_POINTERS).
    public sealed class FileMap
    {
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr sec, uint disp, uint flags, IntPtr tmpl);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool DeviceIoControl(SafeFileHandle h, uint code, IntPtr inBuf, uint inSize, IntPtr outBuf, uint outSize, out uint ret, IntPtr ov);

        public List<AffectedFile> Files = new List<AffectedFile>();
        public long Visited, Skipped, NoExtents;
        public bool Done, MaxReached;
        public string Current = "";
        public byte[] Claimed;
        public Func<string, List<long[]>> Extents;

        readonly string root;
        readonly long cluster, cellBytes;
        readonly byte[] state;
        readonly int maxFiles;
        Stack<string> dirs = new Stack<string>();
        string[] cur = new string[0];
        int ci;

        static readonly string[] Skip1 = new string[] { "windows", "program files", "program files (x86)", "$recycle.bin", "system volume information", "recovery", "$winreagent", "config.msi", "$windows.~bt", "$windows.~ws" };

        public FileMap(string rootPath, long clusterBytes, long cellBytesPerCell, byte[] cellState, int maxFilesToList)
        {
            root = rootPath; cluster = clusterBytes < 512 ? 4096 : clusterBytes; cellBytes = cellBytesPerCell; state = cellState; maxFiles = maxFilesToList;
            Claimed = new byte[cellState.Length];
            dirs.Push(root);
            Extents = QueryExtents;
        }

        public int UnclaimedFlagged(byte minState)
        {
            int n = 0;
            for (int i = 0; i < state.Length; i++) if (state[i] >= minState && Claimed[i] == 0) n++;
            return n;
        }

        static bool ProtectedDir(string rel)
        {
            string r = rel.Replace('/', '\\').Trim('\\').ToLowerInvariant();
            if (r.Length == 0) return false;
            string first = r.IndexOf('\\') >= 0 ? r.Substring(0, r.IndexOf('\\')) : r;
            foreach (string s in Skip1) if (first == s) return true;
            if (r.StartsWith("programdata\\microsoft")) return true;
            if (first.StartsWith("$")) return true;
            return false;
        }

        public bool Step(int maxMs)
        {
            if (Done) return false;
            long t0 = Stopwatch.GetTimestamp();
            while (true)
            {
                if (ci >= cur.Length)
                {
                    if (dirs.Count == 0) { Done = true; return false; }
                    string d = dirs.Pop();
                    Current = d;
                    try
                    {
                        foreach (string sub in Directory.GetDirectories(d))
                        {
                            try
                            {
                                if ((File.GetAttributes(sub) & FileAttributes.ReparsePoint) != 0) { Skipped++; continue; }
                                string rel = sub.Length >= root.Length ? sub.Substring(root.Length) : sub;
                                if (ProtectedDir(rel)) { Skipped++; continue; }
                                dirs.Push(sub);
                            }
                            catch { Skipped++; }
                        }
                        cur = Directory.GetFiles(d);
                    }
                    catch { cur = new string[0]; Skipped++; }
                    ci = 0;
                    continue;
                }
                CheckFile(cur[ci++]);
                if (Files.Count >= maxFiles) { MaxReached = true; Done = true; return false; }
                if ((Stopwatch.GetTimestamp() - t0) * 1000.0 / Stopwatch.Frequency >= maxMs) return true;
            }
        }

        void CheckFile(string path)
        {
            Visited++;
            try
            {
                FileInfo fi = new FileInfo(path);
                FileAttributes a = fi.Attributes;
                if ((a & FileAttributes.ReparsePoint) != 0) { Skipped++; return; }
                if (fi.Length == 0) return;
                List<long[]> ext = Extents(path);
                if (ext == null) { NoExtents++; return; }
                byte worst = 0; int cells = 0;
                int lastCell = -1;
                foreach (long[] e in ext)
                {
                    long b0 = e[0] * cluster, b1 = (e[0] + e[1]) * cluster - 1;
                    int c0 = (int)(b0 / cellBytes), c1 = (int)(b1 / cellBytes);
                    if (c0 < 0) c0 = 0;
                    if (c1 >= state.Length) c1 = state.Length - 1;
                    for (int c = c0; c <= c1; c++)
                    {
                        if (c < 0 || c >= state.Length) continue;
                        if (state[c] >= 2)
                        {
                            Claimed[c] = 1;
                            if (state[c] > worst) worst = state[c];
                            if (c != lastCell) { cells++; lastCell = c; }
                        }
                    }
                }
                if (worst >= 2)
                {
                    AffectedFile f = new AffectedFile(); f.Path = path; f.Size = fi.Length; f.Worst = worst; f.Cells = cells;
                    Files.Add(f);
                }
            }
            catch { Skipped++; }
        }

        static List<long[]> QueryExtents(string path)
        {
            if (Environment.OSVersion.Platform != PlatformID.Win32NT) return null;
            string p = path.StartsWith("\\\\") ? path : "\\\\?\\" + path;
            SafeFileHandle h = CreateFile(p, 0x80u, 7u, IntPtr.Zero, 3u, 0x02000000u, IntPtr.Zero);
            if (h.IsInvalid) return null;
            List<long[]> list = new List<long[]>();
            int outSize = 16 + 16 * 512;
            IntPtr inb = Marshal.AllocHGlobal(8), outb = Marshal.AllocHGlobal(outSize);
            try
            {
                long startVcn = 0;
                for (int guard = 0; guard < 100000; guard++)
                {
                    Marshal.WriteInt64(inb, startVcn);
                    uint ret;
                    bool ok = DeviceIoControl(h, 0x00090073u, inb, 8, outb, (uint)outSize, out ret, IntPtr.Zero);
                    int err = ok ? 0 : Marshal.GetLastWin32Error();
                    if (!ok && err != 234) { return err == 38 ? list : null; }
                    int count = Marshal.ReadInt32(outb, 0);
                    long vcn = Marshal.ReadInt64(outb, 8);
                    for (int i = 0; i < count; i++)
                    {
                        long next = Marshal.ReadInt64(outb, 16 + 16 * i);
                        long lcn = Marshal.ReadInt64(outb, 24 + 16 * i);
                        if (lcn != -1 && next > vcn) list.Add(new long[] { lcn, next - vcn });
                        vcn = next;
                    }
                    if (ok) break;
                    startVcn = vcn;
                }
                return list;
            }
            finally { Marshal.FreeHGlobal(inb); Marshal.FreeHGlobal(outb); h.Dispose(); }
        }
    }

    // Reescreve o arquivo no mesmo lugar com os MESMOS bytes lidos dele (atualiza as células físicas do SSD / força o HD a
    // realocar setor fraco). Nega escrita a outros processos durante a operação, preserva datas e atributos e confere o hash.
    public static class Refresher
    {
        public static bool RewriteInPlace(string path, long maxBytes, out string why)
        {
            why = "";
            try
            {
                FileInfo fi = new FileInfo(path);
                if (!fi.Exists) { why = "não existe mais"; return false; }
                FileAttributes a = fi.Attributes;
                FileAttributes bad = FileAttributes.System | FileAttributes.Encrypted | FileAttributes.Compressed | FileAttributes.SparseFile | FileAttributes.ReparsePoint | FileAttributes.Offline | FileAttributes.ReadOnly | FileAttributes.Temporary;
                if ((a & bad) != 0) { why = "atributo protegido (sistema/criptografado/compactado/somente leitura)"; return false; }
                long len = fi.Length;
                if (len == 0) { why = "vazio"; return false; }
                if (len > maxBytes) { why = "maior que o limite por arquivo"; return false; }
                DateTime cr = fi.CreationTimeUtc, lw = fi.LastWriteTimeUtc, la = fi.LastAccessTimeUtc;
                byte[] before;
                byte[] buf = new byte[1048576];
                using (FileStream fs = new FileStream(path, FileMode.Open, FileAccess.ReadWrite, FileShare.Read, 4096, FileOptions.WriteThrough))
                using (SHA256 sha = SHA256.Create())
                {
                    long pos = 0;
                    while (pos < len)
                    {
                        int want = (int)Math.Min((long)buf.Length, len - pos);
                        int got = 0;
                        fs.Position = pos;
                        while (got < want) { int r = fs.Read(buf, got, want - got); if (r <= 0) break; got += r; }
                        if (got != want) { why = "leitura incompleta no byte " + pos + " (arquivo mudou?)"; return false; }
                        sha.TransformBlock(buf, 0, got, null, 0);
                        fs.Position = pos;
                        fs.Write(buf, 0, got);
                        pos += got;
                    }
                    sha.TransformFinalBlock(new byte[0], 0, 0);
                    before = sha.Hash;
                    fs.Flush(true);
                }
                byte[] after;
                using (FileStream fs2 = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 4096, FileOptions.SequentialScan))
                using (SHA256 sha2 = SHA256.Create()) { after = sha2.ComputeHash(fs2); }
                try { File.SetAttributes(path, a); File.SetCreationTimeUtc(path, cr); File.SetLastWriteTimeUtc(path, lw); File.SetLastAccessTimeUtc(path, la); } catch { }
                if (before.Length != after.Length) { why = "verificação falhou"; return false; }
                for (int i = 0; i < before.Length; i++) if (before[i] != after[i]) { why = "VERIFICAÇÃO FALHOU: o conteúdo gravado difere do lido"; return false; }
                return true;
            }
            catch (UnauthorizedAccessException) { why = "sem permissão (em uso ou protegido)"; return false; }
            catch (IOException ex)
            {
                int hr = ex.HResult & 0xFFFF;
                if (hr == 23 || hr == 27 || hr == 1117 || hr == 121) why = "SETOR ILEGÍVEL: " + ex.Message;
                else if (hr == 32 || hr == 33) why = "em uso por outro programa";
                else why = ex.Message;
                return false;
            }
            catch (Exception ex) { why = ex.Message; return false; }
        }
    }
}
'@

function Initialize-PBSurfaceNative {
    if ("WinTunex.Surface" -as [type]) { return }
    Add-Type -TypeDefinition $script:PBSurfaceCs
}

function Get-PBSurfaceSavedPath { return (Join-Path (Get-PBDataPath) "diskmap.json") }

function Get-PBSurfaceSaved {
    $o = Read-PBJson -Path (Get-PBSurfaceSavedPath)
    $h = @{}
    if ($null -ne $o) { foreach ($p in $o.PSObject.Properties) { $h[$p.Name] = $p.Value } }
    return $h
}

function New-PBSurfaceScan {
    <# Cria o objeto de varredura (ainda não lê nada). Mode: Quick (amostra, ~1 min) ou Full (o volume inteiro). #>
    param ([Parameter(Mandatory)][string]$Letter, [ValidateSet("Quick", "Full")][string]$Mode = "Quick", [int]$Cells = 1600)

    $Letter = $Letter.TrimEnd(":").ToUpper()
    if (-not (Test-PBWindows)) { Write-PBLog "O mapa de setores só funciona no Windows." -Level Warn; return $null }
    $vol = @(Get-PBVolumes | Where-Object { $_.Letter -eq $Letter }) | Select-Object -First 1
    if ($null -eq $vol -or $vol.SizeBytes -le 0) { Write-PBLog ("Volume " + $Letter + ": não encontrado.") -Level Warn; return $null }
    try { Initialize-PBSurfaceNative } catch { Write-PBLog ("Não foi possível carregar o leitor de disco: " + $_.Exception.Message) -Level Error; return $null }
    $s = New-Object WinTunex.Surface -ArgumentList @(("\\.\" + $Letter + ":"), [int64]$vol.SizeBytes, $Cells, 1048576)
    $s.Letter = $Letter; $s.Media = [string]$vol.Media; $s.Model = [string]$vol.Model
    $s.Quick = ($Mode -eq "Quick")
    if ($vol.Media -eq "SSD") { $s.SlowMs = 30; $s.VerySlowMs = 120; $s.QuickBlocks = 4 }
    else { $s.SlowMs = 80; $s.VerySlowMs = 300; $s.QuickBlocks = 3 }
    return $s
}

function Format-PBSurfaceText {
    # Mapa em texto (console/relatório): . bom, s lento, S muito lento, X não leu, _ ainda não lido.
    param ([Parameter(Mandatory)]$Scan, [int]$Columns = 64)
    $chars = "_.sSX"
    $sb = New-Object System.Text.StringBuilder
    for ($i = 0; $i -lt $Scan.Cells; $i++) {
        [void]$sb.Append($chars[[int]$Scan.State[$i]])
        if (($i + 1) % $Columns -eq 0) { [void]$sb.AppendLine() }
    }
    return $sb.ToString()
}

function Get-PBSurfaceSummary {
    param ([Parameter(Mandatory)]$Scan)

    $good = $Scan.Count(1); $slow = $Scan.Count(2); $very = $Scan.Count(3); $badc = $Scan.Count(4); $pend = $Scan.Count(0)
    $badBytes = [int64]$Scan.BadBytes()
    $f = New-Object System.Collections.Generic.List[string]
    $a = New-Object System.Collections.Generic.List[string]
    $v = "ok"
    $isHdd = ($Scan.Media -eq "HDD")

    if ($badc -gt 0 -or $badBytes -gt 0) {
        $v = "bad"
        $f.Add(("{0} área(s) com setores ILEGÍVEIS (cerca de {1} sem leitura)." -f $badc, (Format-PBBytes $badBytes)))
        if ($isHdd) { $f.Add("Em HD, setor ilegível costuma ser o começo da falha do disco.") } else { $f.Add("Em SSD, bloco ilegível indica células com defeito que a controladora não conseguiu corrigir.") }
        $a.Add("Faça backup dos dados importantes AGORA, antes de qualquer reparo.")
        $a.Add("Use 'Reparar pelo mapa': reescreve os arquivos legíveis dessas áreas e identifica quais arquivos estão danificados. Depois, 'Agendar chkdsk /r' para o Windows parar de usar os setores ruins.")
        $a.Add("Se após o reparo a contagem de áreas ilegíveis continuar ou crescer, troque o disco.")
    }
    if ($very -gt 0) {
        if ($v -eq "ok") { $v = "warn" }
        $f.Add(("{0} área(s) MUITO LENTAS (travamentos de leitura acima de {1:N0} ms por 1 MB)." -f $very, $Scan.EffVerySlow))
    }
    if ($slow -gt 0) {
        $f.Add(("{0} área(s) lentas (acima de {1:N0} ms por 1 MB)." -f $slow, $Scan.EffSlow))
        if ($v -eq "ok" -and ($slow * 100 / [math]::Max(1, $Scan.Cells - $pend)) -ge 10) { $v = "warn" }
    }
    if (($slow + $very) -gt 0) {
        if ($isHdd) { $a.Add("HD: área lenta = setores fracos que o disco relê várias vezes. Reescrever os arquivos pode fazer o HD realocar o setor. Se crescer a cada mapa, o disco está se desgastando.") }
        else { $a.Add("SSD: área lenta costuma ser dado antigo em célula enfraquecida (a controladora corrige com releituras). Reescrever os arquivos renova as células; o TRIM cuida do espaço livre.") }
        $a.Add("Use 'Reparar pelo mapa' e depois rode o mapa de novo mais tarde para confirmar (logo após gravar, o SSD pode responder do cache e parecer melhor do que está).")
    }
    if ($v -eq "ok") { $f.Add("Nenhuma área lenta ou ilegível encontrada na parte lida.") }
    if ($Scan.Quick) { $a.Add("Esta foi uma varredura RÁPIDA (amostra de cada área). Para ter certeza, rode a varredura completa.") }
    if ($pend -gt 0) { $f.Add(("{0} área(s) não foram lidas (varredura interrompida)." -f $pend)) }
    if ($Scan.BadTruncated) { $f.Add("Muitas faixas ilegíveis: a lista foi limitada a 20.000 entradas.") }

    return [pscustomobject]@{
        Letter = [string]$Scan.Letter; Media = [string]$Scan.Media; Model = [string]$Scan.Model
        Mode = $(if ($Scan.Quick) { "rápida" } else { "completa" }); When = (Get-Date).ToString("s")
        SizeBytes = [int64]$Scan.Length; Cells = [int]$Scan.Cells; CellBytes = [int64]$Scan.CellBytes
        Good = $good; Slow = $slow; VerySlow = $very; Bad = $badc; Pending = $pend
        BlocksRead = [int64]$Scan.BlocksRead; SlowBlocks = [int64]$Scan.SlowBlocks; VerySlowBlocks = [int64]$Scan.VerySlowBlocks; BadBlocks = [int64]$Scan.BadBlocks
        BadBytes = $badBytes; AvgMBps = [math]::Round($Scan.AvgMBps, 1); Verdict = $v; Findings = @($f); Actions = @($a); Map = $Scan.StatesString()
    }
}

function Save-PBSurfaceSummary {
    param ([Parameter(Mandatory)]$Summary)
    try { $saved = Get-PBSurfaceSaved; $saved[[string]$Summary.Letter] = $Summary; Save-PBJson -Path (Get-PBSurfaceSavedPath) -Data $saved } catch { }
}

function Invoke-PBSurfaceScan {
    <# Roda a leitura (somente leitura; vale também em modo simulação). ProgressBase/Span: faixa da barra de progresso. #>
    param ([Parameter(Mandatory)]$Scan, [int]$ProgressBase = 0, [int]$ProgressSpan = 100, [string]$Phase = "Lendo", [switch]$NoSummary)

    $modo = if ($Scan.Quick) { "rápida (amostra)" } else { "completa" }
    Write-PBLog ("{0} de {1}: {2} {3}, varredura {4}. Só leitura: nada é alterado." -f $Phase, ($Scan.Letter + ":"), $Scan.Media, $Scan.Model, $modo) -Level Step
    $lastLog = -1; $lastPrg = [datetime]::MinValue
    try {
        while ($Scan.Step(150)) {
            $now = [datetime]::Now
            if (($now - $lastPrg).TotalMilliseconds -ge 400) {
                $lastPrg = $now
                $pct = $ProgressBase + [int]($ProgressSpan * $Scan.CellsDone / [math]::Max(1, $Scan.CellsPlanned))
                Write-PBProgress -Percent $pct -Text ("{0:N0} MB/s · {1} lentos · {2} sem leitura" -f $Scan.LastMBps, ($Scan.SlowBlocks + $Scan.VerySlowBlocks), $Scan.BadBlocks)
                $tick = [int](10 * $Scan.CellsDone / [math]::Max(1, $Scan.CellsPlanned))
                if ($tick -ne $lastLog) { $lastLog = $tick; Write-PBLog ("   {0}% ({1:N0} MB/s)" -f ($tick * 10), $Scan.AvgMBps) -Level Info }
            }
        }
    }
    finally { $Scan.Close() }

    if ($Scan.Error) { Write-PBLog ("Varredura interrompida: " + $Scan.Error) -Level Error }
    if ($NoSummary) { return $null }
    $sum = Get-PBSurfaceSummary -Scan $Scan
    Write-PBLog ("Resultado: {0} bom · {1} lento · {2} muito lento · {3} sem leitura (de {4} áreas); média {5} MB/s" -f $sum.Good, $sum.Slow, $sum.VerySlow, $sum.Bad, $sum.Cells, $sum.AvgMBps) -Level $(if ($sum.Verdict -eq "ok") { "Ok" } else { "Warn" })
    foreach ($x in @($sum.Findings)) { Write-PBLog ("   " + $x) -Level $(if ($sum.Verdict -eq "ok") { "Info" } else { "Warn" }) }
    foreach ($x in @($sum.Actions)) { Write-PBLog ("   → " + $x) -Level Info }
    Save-PBSurfaceSummary -Summary $sum
    Add-PBJournal -Action "disk-map" -Target ($Scan.Letter + ":") -Detail ("{0}: bom {1}, lento {2}, muito lento {3}, sem leitura {4}" -f $sum.Mode, $sum.Good, $sum.Slow, $sum.VerySlow, $sum.Bad)
    Write-PBProgress -Percent ($ProgressBase + $ProgressSpan) -Text "Concluído"
    Write-PBData -Name surfacesummary -Object $sum
    return $sum
}

function Get-PBChkdskScheduled {
    # $true se o Windows já tem "autochk /r" agendado para o volume (BootExecute).
    param ([Parameter(Mandatory)][string]$Letter)
    try {
        $be = @((Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager" -Name BootExecute -ErrorAction Stop).BootExecute)
        foreach ($l in $be) { if ([string]$l -match "autochk" -and [string]$l -match "/r" -and [string]$l -match [regex]::Escape($Letter.ToUpper() + ":")) { return $true } }
    }
    catch { }
    return $false
}

function Invoke-PBChkdskSurface {
    <#
    chkdsk /r: localiza setores ruins, marca-os para o Windows nunca mais usá-los e recupera o que for legível.
    Disco do sistema (ou -ScheduleOffline): agenda para a próxima reinicialização (responde "S" à pergunta do chkdsk).
    Outro volume sem -ScheduleOffline: roda agora; se estiver em uso, não força a desmontagem (use o agendamento).
    Dado que já está ilegível não volta: o chkdsk só impede o uso futuro do setor.
    #>
    param ([Parameter(Mandatory)][string]$Letter, [switch]$ScheduleOffline)

    $Letter = $Letter.TrimEnd(":").ToUpper(); $drive = $Letter + ":"
    $sys = ([string]$env:SystemDrive).TrimEnd(":").ToUpper()
    $cmd = Join-Path $env:SystemRoot "System32\cmd.exe"
    Write-PBLog ("chkdsk /r em " + $drive) -Level Step
    if ($Letter -eq $sys -or $ScheduleOffline) {
        Write-PBLog "Agendando o chkdsk /r para a próxima reinicialização." -Level Info
        $code = Invoke-PBNative -FilePath $cmd -Arguments ("/c echo Y| chkdsk " + $drive + " /r") -TimeoutSeconds 180
        if (Test-PBDryRun) { return }
        if (Get-PBChkdskScheduled -Letter $Letter) {
            Write-PBLog ("Agendado. Reinicie o PC e deixe a verificação de " + $drive + " terminar (pode levar de minutos a muitas horas; não desligue).") -Level Ok
            Add-PBJournal -Action "disk-chkdsk-r" -Target $drive -Detail "agendado"
        }
        else { Write-PBLog ("Não consegui confirmar o agendamento (código " + $code + "). Num Prompt de Comando como Administrador: chkdsk " + $drive + " /r") -Level Warn }
        return
    }
    Write-PBLog "Executando agora (pode levar de minutos a horas)." -Level Info
    $code = Invoke-PBNative -FilePath $cmd -Arguments ("/c echo N| chkdsk " + $drive + " /r") -TimeoutSeconds 21600
    if (Test-PBDryRun) { return }
    Add-PBJournal -Action "disk-chkdsk-r" -Target $drive -Detail ("codigo " + $code)
    if ($code -le 2) { Write-PBLog "chkdsk /r terminou. Rode o mapa de setores de novo para conferir." -Level Ok }
    else { Write-PBLog ("O chkdsk não concluiu (código " + $code + "): o volume pode estar em uso. Use 'Agendar chkdsk /r' para rodar na reinicialização.") -Level Warn }
}

function Invoke-PBSurfaceRepair {
    <#
    Reparo guiado pelo mapa. Precisa de um mapa já concluído (Invoke-PBSurfaceScan).
      1. SSD: TRIM (espaço livre lento volta ao normal).
      2. Mapeia os arquivos que ocupam as áreas lentas/ilegíveis (NTFS, sem arquivos do Windows/Arquivos de Programas).
      3. Reescreve cada arquivo no mesmo lugar com os mesmos bytes (preserva datas/atributos, confere o hash). Nega escrita a
         outros programas durante a operação; pula o que estiver em uso. Respeita -MaxGB (limite de dados reescritos).
      4. Relê só as áreas marcadas e compara.
      5. Se ainda houver área ilegível: avisa para agendar o chkdsk /r.
    Em simulação mostra os arquivos que seriam reescritos e não grava nada.
    #>
    param ([Parameter(Mandatory)]$Scan, [int]$MaxGB = 50, [int]$MaxFileMB = 4096, [string]$RootOverride = "", $ExtentsHook = $null)

    $L = [string]$Scan.Letter
    Write-PBLog ("Reparo pelo mapa de " + $L + ":") -Level Step
    if (-not $Scan.Done -or $Scan.Aborted -or $Scan.Count(0) -gt 0) { Write-PBLog "Faça primeiro uma varredura completa do mapa (a atual está incompleta)." -Level Warn; return }
    $flag = [int[]]@($Scan.FlaggedCells([byte]2))
    if ($flag.Count -eq 0) { Write-PBLog "Nada a reparar: nenhuma área lenta ou ilegível no mapa." -Level Ok; return }
    $slow0 = $Scan.Count(2) + $Scan.Count(3); $bad0 = $Scan.Count(4)
    Write-PBLog ("{0} área(s) para tratar: {1} lenta(s) e {2} ilegível(is)." -f $flag.Count, $slow0, $bad0) -Level Info
    if ($bad0 -gt 0) { Write-PBLog "Atenção: há áreas ilegíveis. Dados que o disco já não consegue ler não voltam com este reparo; mantenha backup." -Level Warn }
    $dry = Test-PBDryRun
    $vol = @(Get-PBVolumes | Where-Object { $_.Letter -eq $L }) | Select-Object -First 1
    $ntfs = ($null -ne $vol -and $vol.FileSystem -eq "NTFS")

    # 1. TRIM
    if ($Scan.Media -eq "SSD") {
        Write-PBProgress -Percent 3 -Text "TRIM"
        if ((Get-PBTrimStatus) -eq $false) { [void](Enable-PBTrim) }
        Invoke-PBDiskOptimize -Letters @($L)
    }

    $rewritten = 0; $bytesDone = [int64]0; $failed = New-Object System.Collections.Generic.List[object]; $damaged = New-Object System.Collections.Generic.List[object]
    $skippedBudget = 0; $nFiles = 0; $unclaimed = 0
    if (-not $ntfs) { Write-PBLog ("Sistema de arquivos " + $(if ($vol) { $vol.FileSystem } else { "desconhecido" }) + ": a reescrita de arquivos só existe para NTFS.") -Level Warn }
    else {
        # 2. Arquivos nas áreas ruins
        Write-PBLog "Procurando os arquivos que ocupam as áreas marcadas (pode levar alguns minutos)..." -Level Info
        $cb = [WinTunex.Surface]::ClusterBytes($L)
        $rootDir = $L + ":\"; if ($RootOverride) { $rootDir = $RootOverride }
        $map = New-Object WinTunex.FileMap -ArgumentList @($rootDir, [int64]$cb, [int64]$Scan.CellBytes, ([byte[]]$Scan.State.Clone()), 200000)
        if ($null -ne $ExtentsHook) { $map.Extents = $ExtentsHook }
        $lastP = [datetime]::MinValue
        while ($map.Step(200)) {
            if (([datetime]::Now - $lastP).TotalMilliseconds -ge 500) { $lastP = [datetime]::Now; Write-PBProgress -Percent (8 + [math]::Min(27, [int]($map.Visited / 3000))) -Text ("Procurando arquivos: " + $map.Visited + " verificados · " + $map.Files.Count + " afetados") }
        }
        $unclaimed = $map.UnclaimedFlagged([byte]2)
        $files = @($map.Files | Sort-Object @{ Expression = { $_.Worst }; Descending = $true }, @{ Expression = { $_.Size } })
        $nFiles = $files.Count
        Write-PBLog ("{0} arquivo(s) ocupam áreas marcadas ({1} verificados, {2} em pastas protegidas ou sem acesso)." -f $nFiles, $map.Visited, $map.Skipped) -Level Info
        if ($unclaimed -gt 0) { Write-PBLog ("{0} área(s) marcada(s) não pertencem a arquivo comum: espaço livre, metadados do NTFS ou arquivos do Windows." -f $unclaimed) -Level Info }
        if ($map.MaxReached) { Write-PBLog "Limite de 200.000 arquivos atingido: rode o reparo de novo depois." -Level Warn }

        # 3. Reescrita
        $budget = [int64]$MaxGB * 1GB; $maxFile = [int64]$MaxFileMB * 1MB; $i = 0
        foreach ($f in $files) {
            $i++
            if ($i % 5 -eq 0 -or $i -eq 1) { Write-PBProgress -Percent (36 + [int](44 * $i / [math]::Max(1, $nFiles))) -Text ("Reescrevendo " + $i + " de " + $nFiles) }
            if ($bytesDone + $f.Size -gt $budget) { $skippedBudget++; continue }
            if ($dry) {
                if ($i -le 25) { Write-PBLog ("SIMULAÇÃO > reescrever no mesmo lugar: " + $f.Path + " (" + (Format-PBBytes $f.Size) + ")") -Level Sim }
                continue
            }
            $why = ""
            $ok = [WinTunex.Refresher]::RewriteInPlace($f.Path, $maxFile, [ref]$why)
            if ($ok) { $rewritten++; $bytesDone += $f.Size; if ($rewritten -le 30) { Write-PBLog ("   ✓ " + $f.Path) -Level Ok } }
            elseif ($why -like "SETOR ILEGÍVEL*" -or $why -like "VERIFICAÇÃO*") { $damaged.Add([pscustomobject]@{ Path = $f.Path; Why = $why }); Write-PBLog ("   ✗ DANIFICADO: " + $f.Path + " — " + $why) -Level Error }
            else { $failed.Add([pscustomobject]@{ Path = $f.Path; Why = $why }) }
        }
        if ($dry) { Write-PBLog ("SIMULAÇÃO: " + $nFiles + " arquivo(s) seriam reescritos (limite " + $MaxGB + " GB).") -Level Sim }
        else {
            Write-PBLog ("Reescritos e conferidos: {0} arquivo(s), {1}. Pulados: {2} (em uso/protegidos). Danificados: {3}." -f $rewritten, (Format-PBBytes $bytesDone), $failed.Count, $damaged.Count) -Level $(if ($damaged.Count -gt 0) { "Warn" } else { "Ok" })
            if ($skippedBudget -gt 0) { Write-PBLog ("{0} arquivo(s) ficaram para a próxima rodada (limite de {1} GB por reparo)." -f $skippedBudget, $MaxGB) -Level Warn }
            Add-PBJournal -Action "disk-map-repair" -Target ($L + ":") -Detail ("reescritos {0}, pulados {1}, danificados {2}" -f $rewritten, $failed.Count, $damaged.Count)
        }
    }

    # Registro completo em arquivo
    $logPath = ""
    try {
        $sb = New-Object System.Text.StringBuilder
        [void]$sb.AppendLine("WinTunex - Reparo pelo mapa de setores - " + $L + ": - " + (Get-Date -Format "dd/MM/yyyy HH:mm"))
        [void]$sb.AppendLine((Get-PBBrandLine)); [void]$sb.AppendLine("")
        [void]$sb.AppendLine("Arquivos DANIFICADOS (setor ilegível; restaure do backup):")
        foreach ($x in $damaged) { [void]$sb.AppendLine("  " + $x.Path + "  [" + $x.Why + "]") }
        [void]$sb.AppendLine(""); [void]$sb.AppendLine("Arquivos pulados:")
        foreach ($x in $failed) { [void]$sb.AppendLine("  " + $x.Path + "  [" + $x.Why + "]") }
        $logPath = Join-Path (Get-PBSubPath "reports") ("WinTunex-mapa-reparo-{0}-{1}.txt" -f $L, (Get-Date -Format "yyyyMMdd-HHmmss"))
        [System.IO.File]::WriteAllText($logPath, $sb.ToString(), (New-Object System.Text.UTF8Encoding($true)))
        if ($damaged.Count -gt 0 -or $failed.Count -gt 0) { Write-PBLog ("Lista de arquivos danificados/pulados: " + $logPath) -Level Info }
    }
    catch { }

    # 4. Reverificação das áreas marcadas
    if (-not $dry -and $ntfs -and ($rewritten -gt 0 -or $Scan.Media -eq "SSD")) {
        Write-PBLog "Reverificando só as áreas marcadas..." -Level Info
        $wasQuick = $Scan.Quick
        $Scan.ResetFor($flag); $Scan.Quick = $false   # releitura completa das áreas marcadas
        [void](Invoke-PBSurfaceScan -Scan $Scan -ProgressBase 82 -ProgressSpan 16 -Phase "Reverificação" -NoSummary)
        $Scan.Quick = $wasQuick
        $cmp = $Scan.Compare()
        Write-PBLog ("Reverificação: {0} área(s) voltaram ao normal, {1} continuam iguais, {2} pioraram." -f $cmp[0], $cmp[1], $cmp[2]) -Level $(if ($cmp[1] + $cmp[2] -eq 0) { "Ok" } else { "Warn" })
        $sum = Get-PBSurfaceSummary -Scan $Scan
        Save-PBSurfaceSummary -Summary $sum
        Write-PBData -Name surfacesummary -Object $sum
        if ($Scan.Count(4) -gt 0) {
            Write-PBLog ("Ainda há " + $Scan.Count(4) + " área(s) ilegível(is). Use 'Agendar chkdsk /r' para o Windows parar de usar esses setores. Se a contagem continuar ou crescer, troque o disco.") -Level Warn
        }
        elseif (($Scan.Count(2) + $Scan.Count(3)) -gt 0) {
            if ($Scan.Media -eq "SSD") { Write-PBLog "Sobraram áreas lentas: no SSD costuma ser a controladora/cache ou células já desgastadas; confira o desgaste em 'Verificar saúde' e rode o mapa de novo mais tarde (logo após gravar, o resultado pode vir do cache do SSD)." -Level Warn }
            else { Write-PBLog "Sobraram áreas lentas: o HD pode estar com setores fracos que não realocou. Rode o mapa de novo; se crescer, troque o disco." -Level Warn }
        }
        else { Write-PBLog "Todas as áreas marcadas estão normais. Confirme rodando o mapa de novo mais tarde." -Level Ok }
    }
    elseif ($dry) { Write-PBLog "Simulação concluída: nada foi gravado." -Level Sim }
    Write-PBProgress -Percent 100 -Text "Concluído"
}

function Export-PBSurfaceReport {
    param ([Parameter(Mandatory)]$Scan, [switch]$Open)

    $sum = Get-PBSurfaceSummary -Scan $Scan
    $cls = @{ ok = "ok"; warn = "warn"; bad = "bad" }[$sum.Verdict]
    $title = switch ($sum.Verdict) { "bad" { "PRECISA DE ATENÇÃO: há áreas ilegíveis" } "warn" { "Atenção: áreas lentas encontradas" } default { "Superfície sem problemas na parte lida" } }
    $h = New-Object System.Text.StringBuilder
    [void]$h.AppendLine('<!doctype html><html lang="pt-BR"><head><meta charset="utf-8"><title>Mapa de setores - WinTunex</title>')
    [void]$h.AppendLine('<style>body{font-family:Segoe UI,Arial,sans-serif;background:#0f1218;color:#e6e9ef;padding:32px;max-width:1000px;margin:auto}h2{border-bottom:1px solid #2a3140;padding-bottom:6px;margin-top:28px}.ok{color:#4ade80}.warn{color:#fbbf24}.bad{color:#f87171}.muted{color:#8b95a7}.box{padding:14px 18px;border-radius:10px;border:1px solid #2a3140;background:#141a26;font-size:18px;font-weight:600}.map{display:grid;grid-template-columns:repeat(64,1fr);gap:2px;margin:14px 0}.map i{aspect-ratio:1;border-radius:2px;display:block}.g{background:#22c55e}.s{background:#f5b032}.v{background:#f97316}.b{background:#ef4444}.p{background:#3a2f35}.lg span{margin-right:18px}.lg i{display:inline-block;width:11px;height:11px;border-radius:2px;margin-right:5px;vertical-align:-1px}ul{margin:6px 0 6px 18px}</style></head><body>')
    [void]$h.AppendLine("<h1>WinTunex — Mapa de setores</h1><div class='muted'>$(Get-Date -Format 'dd/MM/yyyy HH:mm') · $(ConvertTo-PBHtml $env:COMPUTERNAME) · volume $(ConvertTo-PBHtml $sum.Letter): · $(ConvertTo-PBHtml $sum.Media) $(ConvertTo-PBHtml $sum.Model) · varredura $($sum.Mode)</div>")
    [void]$h.AppendLine("<h2>Conclusão</h2><div class='box $cls'>$(ConvertTo-PBHtml $title)</div><ul>")
    foreach ($x in @($sum.Findings)) { [void]$h.AppendLine("<li>$(ConvertTo-PBHtml $x)</li>") }
    [void]$h.AppendLine("</ul>")
    if (@($sum.Actions).Count -gt 0) { [void]$h.AppendLine("<b>O que fazer</b><ul>"); foreach ($x in @($sum.Actions)) { [void]$h.AppendLine("<li>$(ConvertTo-PBHtml $x)</li>") }; [void]$h.AppendLine("</ul>") }
    [void]$h.AppendLine("<h2>Mapa</h2><div class='lg'><span><i class='g'></i>Bom ($($sum.Good))</span><span><i class='s'></i>Lento ($($sum.Slow))</span><span><i class='v'></i>Muito lento ($($sum.VerySlow))</span><span><i class='b'></i>Não leu ($($sum.Bad))</span></div><div class='map'>")
    $k = @{ "." = "g"; "s" = "s"; "v" = "v"; "b" = "b"; "g" = "g" }
    foreach ($ch in $sum.Map.ToCharArray()) { $c = $k[[string]$ch]; if (-not $c) { $c = "p" }; [void]$h.Append("<i class='$c'></i>") }
    [void]$h.AppendLine("</div>")
    [void]$h.AppendLine("<p class='muted'>Cada quadrado = $(Format-PBBytes $sum.CellBytes) do volume, do início (canto superior esquerdo) ao fim. $($sum.BlocksRead) blocos de 1 MB lidos; média $($sum.AvgMBps) MB/s.</p>")
    $br = @($Scan.BadRanges())
    if ($br.Count -gt 0) {
        [void]$h.AppendLine("<h2>Faixas ilegíveis (deslocamento no volume)</h2><table style='width:100%;font-size:14px'><tr><th align=left>Início</th><th align=left>Tamanho</th></tr>")
        foreach ($r in ($br | Select-Object -First 200)) { [void]$h.AppendLine("<tr><td>" + (Format-PBBytes ([double]$r[0])) + " (0x" + ([int64]$r[0]).ToString("X") + ")</td><td>" + (Format-PBBytes ([double]$r[1])) + "</td></tr>") }
        [void]$h.AppendLine("</table>")
    }
    [void]$h.AppendLine("<p class='muted'>Limites: a varredura mede o tempo de leitura que o disco entrega ao Windows; SSD e HD remapeiam setores por dentro, então o mapa é uma indicação de saúde, não uma foto física do disco. Backup é a única proteção real.</p><p class='muted'>$(ConvertTo-PBHtml (Get-PBBrandLine))</p></body></html>")
    $path = Join-Path (Get-PBSubPath "reports") ("WinTunex-mapa-setores-{0}-{1}.html" -f $sum.Letter, (Get-Date -Format "yyyyMMdd-HHmmss"))
    [System.IO.File]::WriteAllText($path, $h.ToString(), (New-Object System.Text.UTF8Encoding($true)))
    Write-PBLog ("Relatório do mapa salvo: " + $path) -Level Ok
    if ($Open) { try { Start-Process -FilePath $path } catch { } }
    return $path
}

Export-ModuleMember -Function *
