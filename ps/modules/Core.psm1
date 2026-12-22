# WinTunex © 2026 Richard Cabanêz. Todos os direitos reservados. Criado e de propriedade de Richard Cabanêz.
# Uso, cópia, modificação e distribuição apenas conforme LICENCA.txt.
#
# Núcleo do WinTunex: caminhos, log (console, janela e arquivo), estado em JSON, diário de mudanças,
# execução de programas nativos com saída ao vivo e modo simulação (dry-run).
#
# Convenções:
#   - $global:PBQueue   (ConcurrentQueue) existe só dentro da janela: o log vira mensagens para a tela.
#   - $global:PBDryRun  ($true/$false): quando verdadeiro, NADA é alterado; os comandos são só mostrados.
#   - Compatível com Windows PowerShell 5.1 (sem ??, ternário, &&).

$script:PBBuild = "1.10.1"

function Get-PBBuild { return $script:PBBuild }

# Autoria. Alterar ou remover este bloco viola a licença (LICENCA.txt).
function Get-PBBrand {
    return [pscustomobject]@{
        Product = "WinTunex"; Owner = "Richard Cabanêz"; Year = "2026"; Rights = "Todos os direitos reservados"
        Line = "WinTunex © 2026 Richard Cabanêz — Todos os direitos reservados"
    }
}

function Get-PBRoot {
    # Pasta do WinTunex (a que contém "modules").
    return (Split-Path -Parent $PSScriptRoot)
}

function Get-PBDataPath {
    $base = $env:WINTUNEX_DATA
    if ([string]::IsNullOrWhiteSpace($base)) {
        $local = $env:LOCALAPPDATA
        if ([string]::IsNullOrWhiteSpace($local)) { $local = [System.IO.Path]::GetTempPath() }
        $base = Join-Path $local "WinTunex"
    }
    if (-not (Test-Path -LiteralPath $base)) { [void](New-Item -ItemType Directory -Path $base -Force) }
    return $base
}

function Get-PBSubPath {
    param ([Parameter(Mandatory)][string]$Name)
    $p = Join-Path (Get-PBDataPath) $Name
    if (-not (Test-Path -LiteralPath $p)) { [void](New-Item -ItemType Directory -Path $p -Force) }
    return $p
}

function Test-PBAdmin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $pr = New-Object Security.Principal.WindowsPrincipal($id)
        return $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    }
    catch { return $false }
}

function Test-PBWindows {
    return ($env:OS -eq "Windows_NT")
}

function Test-PBDryRun {
    # Verdadeiro quando o usuário pediu simulação OU quando a licença/política travou o app em "somente simulação".
    $l = Get-Variable -Name PBLocked -Scope Global -ErrorAction SilentlyContinue
    if ($null -ne $l -and [bool]$l.Value) { return $true }
    $v = Get-Variable -Name PBDryRun -Scope Global -ErrorAction SilentlyContinue
    return ($null -ne $v -and [bool]$v.Value)
}

function Test-PBLocked {
    $l = Get-Variable -Name PBLocked -Scope Global -ErrorAction SilentlyContinue
    return ($null -ne $l -and [bool]$l.Value)
}

function Set-PBDryRun {
    param ([bool]$Value)
    $global:PBDryRun = $Value
}

# ---------------------------------------------------------------------------
# Log
# ---------------------------------------------------------------------------

$script:PBLogPath = $null
$script:PBLogDay = ""

function Get-PBLogFile {
    # O caminho é calculado uma vez por dia (sem tocar no disco a cada linha). Logs com mais de 14 dias são apagados.
    $day = Get-Date -Format "yyyy-MM-dd"
    if ($script:PBLogDay -ne $day -or -not $script:PBLogPath) {
        $dir = Get-PBSubPath "logs"
        $script:PBLogPath = Join-Path $dir ("wintunex-{0}.log" -f $day)
        $script:PBLogDay = $day
        try {
            $old = (Get-Date).AddDays(-14)
            Get-ChildItem -LiteralPath $dir -Filter "wintunex-*.log" -File -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -lt $old } | Remove-Item -Force -ErrorAction SilentlyContinue
        }
        catch { }
    }
    return $script:PBLogPath
}

function Write-PBLogFile {
    # Grava só mensagens relevantes (etapas, comandos, avisos, erros). A saída linha a linha dos programas (começa com
    # dois espaços) fica só na tela: evita milhares de escritas pequenas em disco. Limite de 2 MB por arquivo.
    param ([string]$Level, [string]$Message)
    if ($Level -eq "Info" -and $Message.StartsWith("  ")) { return }
    try {
        $path = Get-PBLogFile
        if ((Test-Path -LiteralPath $path) -and ((New-Object System.IO.FileInfo($path)).Length -gt 2MB)) { return }
        [System.IO.File]::AppendAllText($path, ("{0} [{1}] {2}`n" -f (Get-Date -Format "s"), $Level, $Message), (New-Object System.Text.UTF8Encoding($false)))
    }
    catch { }
}

# ---------------------------------------------------------------------------
# Configurações do WinTunex (settings.json; poucas e pequenas)
# ---------------------------------------------------------------------------

function Get-PBSetting {
    param ([Parameter(Mandatory)][string]$Name, $Default = $null)
    $s = Read-PBJson -Path (Join-Path (Get-PBDataPath) "settings.json")
    if ($null -ne $s -and $null -ne $s.PSObject.Properties[$Name]) { return $s.$Name }
    return $Default
}

function Set-PBSetting {
    param ([Parameter(Mandatory)][string]$Name, $Value)
    $path = Join-Path (Get-PBDataPath) "settings.json"
    $h = [ordered]@{}
    $s = Read-PBJson -Path $path
    if ($null -ne $s) { foreach ($pr in $s.PSObject.Properties) { $h[$pr.Name] = $pr.Value } }
    $h[$Name] = $Value
    Save-PBJson -Path $path -Data $h
}

function Write-PBLog {
    # Level: Info, Ok, Warn, Error, Cmd (comando executado), Step (título de etapa), Sim (simulação)
    param (
        [Parameter(Mandatory, Position = 0)][AllowEmptyString()][string]$Message,
        [ValidateSet("Info", "Ok", "Warn", "Error", "Cmd", "Step", "Sim")][string]$Level = "Info"
    )

    $stamp = Get-Date -Format "HH:mm:ss"
    $line = "[{0}] {1}" -f $stamp, $Message

    Write-PBLogFile -Level $Level -Message $Message

    $q = Get-Variable -Name PBQueue -Scope Global -ErrorAction SilentlyContinue
    if ($null -ne $q -and $null -ne $q.Value) {
        $q.Value.Enqueue([pscustomobject]@{ Kind = "log"; Level = $Level; Text = $line })
        return
    }

    $color = switch ($Level) {
        "Ok" { "Green" } "Warn" { "Yellow" } "Error" { "Red" } "Cmd" { "Cyan" } "Step" { "White" } "Sim" { "Magenta" } default { "Gray" }
    }
    Write-Host $line -ForegroundColor $color
}

function Write-PBData {
    # Entrega um objeto à janela (outro runspace) sob um nome; fora da janela não faz nada.
    param ([Parameter(Mandatory)][string]$Name, $Object)
    $q = Get-Variable -Name PBQueue -Scope Global -ErrorAction SilentlyContinue
    if ($null -ne $q -and $null -ne $q.Value) {
        $q.Value.Enqueue([pscustomobject]@{ Kind = "data"; Name = $Name; Object = $Object })
    }
}

function Write-PBProgress {
    param ([int]$Percent, [string]$Text = "")
    $q = Get-Variable -Name PBQueue -Scope Global -ErrorAction SilentlyContinue
    if ($null -ne $q -and $null -ne $q.Value) {
        $q.Value.Enqueue([pscustomobject]@{ Kind = "progress"; Percent = $Percent; Text = $Text })
    }
}

# ---------------------------------------------------------------------------
# Estado em JSON (gravação atômica com cópia .bak, trava entre processos)
# ---------------------------------------------------------------------------

function Invoke-PBLock {
    param ([Parameter(Mandatory)][scriptblock]$ScriptBlock)
    $m = $null
    $owned = $false
    try {
        $m = New-Object System.Threading.Mutex($false, "Local\WinTunex.State")
        try { $owned = $m.WaitOne(5000) } catch [System.Threading.AbandonedMutexException] { $owned = $true }
        & $ScriptBlock
    }
    finally {
        if ($owned -and $null -ne $m) { try { $m.ReleaseMutex() } catch { } }
        if ($null -ne $m) { $m.Dispose() }
    }
}

function Read-PBJson {
    # Devolve $null se não existe ou está ilegível (tenta o .bak antes de desistir).
    param ([Parameter(Mandatory)][string]$Path)
    foreach ($candidate in @($Path, "$Path.bak")) {
        if (Test-Path -LiteralPath $candidate) {
            try {
                $raw = Get-Content -LiteralPath $candidate -Raw -Encoding UTF8 -ErrorAction Stop
                if (-not [string]::IsNullOrWhiteSpace($raw)) { return ($raw | ConvertFrom-Json -ErrorAction Stop) }
            }
            catch { Write-PBLog "Arquivo de estado ilegível: $candidate" -Level Warn }
        }
    }
    return $null
}

function Save-PBJson {
    param ([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Data)
    $json = $Data | ConvertTo-Json -Depth 12
    $tmp = "$Path.{0}.tmp" -f ([guid]::NewGuid().ToString("N").Substring(0, 8))
    [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
    if (Test-Path -LiteralPath $Path) {
        try { [System.IO.File]::Replace($tmp, $Path, "$Path.bak") }
        catch { Copy-Item -LiteralPath $tmp -Destination $Path -Force; Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
    else {
        Move-Item -LiteralPath $tmp -Destination $Path -Force
    }
}

function ConvertTo-PBArray {
    # ConvertFrom-Json devolve objeto único quando o array tem 1 item e $null quando vazio.
    param ($InputObject)
    if ($null -eq $InputObject) { return @() }
    return @($InputObject)
}

# ---------------------------------------------------------------------------
# Diário de mudanças (uma linha JSON por evento)
# ---------------------------------------------------------------------------

function Get-PBJournalPath { return (Join-Path (Get-PBDataPath) "journal.jsonl") }

function Add-PBJournal {
    param (
        [Parameter(Mandatory)][string]$Action,
        [string]$Target = "",
        [string]$Detail = "",
        [string]$Result = "ok"
    )
    $entry = [ordered]@{
        time   = (Get-Date).ToString("s")
        action = $Action
        target = $Target
        detail = $Detail
        result = $Result
        dryRun = (Test-PBDryRun)
        user   = $env:USERNAME
    }
    try {
        Invoke-PBLock { Add-Content -LiteralPath (Get-PBJournalPath) -Value ($entry | ConvertTo-Json -Compress) -Encoding UTF8 }
    }
    catch { }
}

function Get-PBJournal {
    param ([int]$Last = 200)
    $path = Get-PBJournalPath
    if (-not (Test-Path -LiteralPath $path)) { return @() }
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($line in (Get-Content -LiteralPath $path -Tail $Last -Encoding UTF8)) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try { $rows.Add(($line | ConvertFrom-Json)) } catch { }
    }
    $arr = $rows.ToArray()
    [array]::Reverse($arr)
    return $arr
}

# ---------------------------------------------------------------------------
# Programas nativos com saída ao vivo
# ---------------------------------------------------------------------------

function Set-PBLowPriority {
    # Roda o programa filho com prioridade de CPU abaixo do normal e prioridade de E/S de disco baixa, para que
    # tarefas pesadas (SFC, DISM, chkdsk) não deixem o PC lento enquanto você usa. Melhor esforço: falhar aqui é inofensivo.
    param ([Parameter(Mandatory)][System.Diagnostics.Process]$Process)
    try { $Process.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::BelowNormal } catch { }
    try {
        if (-not ("WinTunex.IoPriority" -as [type])) {
            Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
namespace WinTunex
{
    public static class IoPriority
    {
        [DllImport("ntdll.dll")] static extern int NtSetInformationProcess(IntPtr process, int infoClass, ref int info, int length);
        // ProcessIoPriority = 33; 0 = muito baixa, 1 = baixa, 2 = normal
        public static int SetLow(IntPtr handle) { int v = 1; return NtSetInformationProcess(handle, 33, ref v, 4); }
    }
}
"@
        }
        [void][WinTunex.IoPriority]::SetLow($Process.Handle)
    }
    catch { }
}

function Invoke-PBNative {
    <#
    Roda um programa, mostra a linha de comando (nível Cmd) e a saída linha a linha.
    Em simulação, só mostra o comando. Devolve o código de saída (0 em simulação).
    #>
    param (
        [Parameter(Mandatory)][string]$FilePath,
        [string]$Arguments = "",
        [int]$TimeoutSeconds = 0,
        [switch]$Quiet,
        [switch]$CloseStdin   # fecha a entrada do programa: perguntas interativas (S/N) recebem "fim" em vez de travar
    )

    $shown = if ($Arguments) { "$FilePath $Arguments" } else { $FilePath }

    if (Test-PBDryRun) {
        Write-PBLog "SIMULAÇÃO > $shown" -Level Sim
        return 0
    }

    Write-PBLog "> $shown" -Level Cmd

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    $psi.Arguments = $Arguments
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    if ($CloseStdin) { $psi.RedirectStandardInput = $true }
    try {
        $oem = [System.Text.Encoding]::GetEncoding([System.Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
        $psi.StandardOutputEncoding = $oem
        $psi.StandardErrorEncoding = $oem
    }
    catch { }

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi

    try {
        [void]$proc.Start()
    }
    catch {
        Write-PBLog "Não foi possível iniciar $FilePath : $($_.Exception.Message)" -Level Error
        return -1
    }

    if ($CloseStdin) { try { $proc.StandardInput.Close() } catch { } }
    Set-PBLowPriority -Process $proc

    $bag = Get-Variable -Name PBChildren -Scope Global -ErrorAction SilentlyContinue
    if ($null -ne $bag -and $null -ne $bag.Value) { try { $bag.Value.Add($proc.Id) } catch { } }

    # stderr em tarefa separada para não travar o buffer
    $errTask = $proc.StandardError.ReadToEndAsync()
    $started = Get-Date
    $lastPct = -100
    $lastLine = ""

    while (-not $proc.StandardOutput.EndOfStream) {
        $line = $proc.StandardOutput.ReadLine()
        if ($null -eq $line) { break }
        $clean = ($line -replace "`0", "").TrimEnd()
        # Barras de progresso (DISM, SFC, chkdsk) emitem centenas de linhas: mostra só a cada 10%.
        if ($clean -match "^\s*\[?[=\s>-]*\]?\s*(\d{1,3})([.,]\d+)?\s*%") {
            $pct = [int]$Matches[1]
            if ($pct -lt 100 -and ($pct - $lastPct) -lt 10 -and $pct -ge $lastPct) { continue }
            $lastPct = $pct
        }
        if ($clean -eq $lastLine) { continue }
        $lastLine = $clean
        if ($clean.Length -gt 0 -and -not $Quiet) { Write-PBLog "  $clean" -Level Info }
        if ($TimeoutSeconds -gt 0 -and ((Get-Date) - $started).TotalSeconds -gt $TimeoutSeconds) {
            try { $proc.Kill() } catch { }
            Write-PBLog "Tempo limite de $TimeoutSeconds s atingido; processo encerrado." -Level Warn
            break
        }
    }

    [void]$proc.WaitForExit(15000)
    $errText = ""
    try { $errText = ($errTask.Result -replace "`0", "").Trim() } catch { }
    if ($errText -and -not $Quiet) {
        foreach ($l in ($errText -split "`r?`n")) { if ($l.Trim()) { Write-PBLog "  $l" -Level Warn } }
    }

    $code = 0
    try { $code = $proc.ExitCode } catch { }
    $proc.Dispose()
    return $code
}

# ---------------------------------------------------------------------------
# Utilidades
# ---------------------------------------------------------------------------

function Format-PBBytes {
    param ([double]$Bytes)
    if ($Bytes -ge 1GB) { return ("{0:N1} GB" -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ("{0:N0} MB" -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ("{0:N0} KB" -f ($Bytes / 1KB)) }
    return ("{0:N0} B" -f $Bytes)
}

function Get-PBFolderSize {
    # Soma o tamanho dos arquivos de uma pasta ignorando o que não dá para ler.
    param ([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return 0 }
    $sum = 0
    try {
        Get-ChildItem -LiteralPath $Path -Recurse -Force -File -ErrorAction SilentlyContinue | ForEach-Object { $sum += $_.Length }
    }
    catch { }
    return [double]$sum
}

function Test-PBSystemProtectionOn {
    # Proteção do Sistema ligada? (RPSessionInterval = 1). O WinTunex NUNCA a liga: ligar reserva espaço no SSD e passa a
    # copiar blocos a cada escrita (VSS), o que consome desempenho e gera gravação.
    $v = Get-PBRegValue -Path "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore" -Name "RPSessionInterval"
    return ($v.Exists -and [int]$v.Value -ge 1)
}

function New-PBRestorePoint {
    param ([string]$Description = "WinTunex")

    if (Test-PBDryRun) { Write-PBLog "SIMULAÇÃO > criaria o ponto de restauração '$Description' (se a Proteção do Sistema estiver ligada)" -Level Sim; return $true }
    if (-not (Test-PBWindows)) { return $false }

    if (-not (Test-PBSystemProtectionOn)) {
        Write-PBLog "Proteção do Sistema está desligada: não vou ligá-la (isso reserva espaço e gera escrita no SSD). Os ajustes do WinTunex continuam 100% reversíveis pelo próprio programa." -Level Info
        return $false
    }
    try {
        Write-PBLog "Criando ponto de restauração: $Description" -Level Step
        Checkpoint-Computer -Description $Description -RestorePointType MODIFY_SETTINGS -WarningAction SilentlyContinue -ErrorAction Stop
        Write-PBLog "Ponto de restauração criado." -Level Ok
        Add-PBJournal -Action "restorepoint" -Target $Description
        return $true
    }
    catch {
        Write-PBLog "Não foi possível criar o ponto de restauração: $($_.Exception.Message)" -Level Warn
        return $false
    }
}

function Invoke-PBAutoRestorePoint {
    # Só cria se a pessoa ligou a opção (padrão: desligada), a Proteção do Sistema já estiver ligada e não tiver
    # sido criado outro nas últimas 6 horas.
    param ([string]$Description = "WinTunex")
    if (-not [bool](Get-PBSetting -Name "restorePoint" -Default $false)) { return }
    if (Test-PBDryRun) { return }
    $last = Get-PBSetting -Name "lastRestorePoint" -Default $null
    if ($last) { try { if (((Get-Date) - [datetime]$last).TotalHours -lt 6) { return } } catch { } }
    if (New-PBRestorePoint -Description $Description) { Set-PBSetting -Name "lastRestorePoint" -Value (Get-Date).ToString("s") }
}

function Get-PBSystemSummary {
    $o = [ordered]@{ Computer = $env:COMPUTERNAME; User = $env:USERNAME; OS = ""; Build = ""; CPU = ""; Cores = 0; RamGB = 0; Gpu = @(); Uptime = "" }
    if (-not (Test-PBWindows)) { return [pscustomobject]$o }
    try {
        $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
        $o.OS = $os.Caption
        $o.Build = "{0} ({1})" -f $os.Version, $os.BuildNumber
        $o.RamGB = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
        $span = (Get-Date) - $os.LastBootUpTime
        $o.Uptime = "{0}d {1}h {2}min" -f $span.Days, $span.Hours, $span.Minutes
    }
    catch { }
    try {
        $cpu = Get-CimInstance Win32_Processor -ErrorAction Stop | Select-Object -First 1
        $o.CPU = ($cpu.Name -replace "\s+", " ").Trim()
        $o.Cores = "{0} núcleos / {1} threads" -f $cpu.NumberOfCores, $cpu.NumberOfLogicalProcessors
    }
    catch { }
    try {
        $o.Gpu = @(Get-CimInstance Win32_VideoController -ErrorAction Stop | ForEach-Object { "{0} (driver {1})" -f $_.Name, $_.DriverVersion })
    }
    catch { }
    return [pscustomobject]$o
}

Export-ModuleMember -Function *
