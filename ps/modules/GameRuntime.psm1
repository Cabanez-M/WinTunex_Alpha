# WinTunex © 2026 Richard Cabanêz. Todos os direitos reservados. Criado e de propriedade de Richard Cabanêz (uso conforme LICENCA.txt).
# Gaming Runtime (1.6): launchers (Discord/Steam/Epic) mais leves, caches, exclusões do Defender (opt-in),
# vigia de standby em jogo (opt-in), proteção de CPUs X3D dual-CCD, conselho de limite de FPS e checagem de prontidão.
# Tudo respeita simulação, política da empresa e é reversível; nada é apagado fora de pastas de cache conhecidas.

$script:GRLastPurge = [datetime]::MinValue
$script:GRGameRoots = $null
$script:GRGameRootsTime = [datetime]::MinValue

# ---------------------------------------------------------------------------------------------------------------------
# Estado (para reverter exatamente o que o WinTunex fez aqui)
# ---------------------------------------------------------------------------------------------------------------------
function Get-PBGRStatePath { return (Join-Path (Get-PBDataPath) "gameruntime.json") }

function Get-PBGRState {
    # Estado simples e tipado (não depende de ConvertTo-PBHashtable, que embrulha strings em PowerShell 7).
    $s = @{ shortcuts = @(); defender = @(); epic = @{} }
    try {
        $j = Read-PBJson -Path (Get-PBGRStatePath)
        if ($null -ne $j) {
            if ($null -ne $j.PSObject.Properties["shortcuts"]) { $s["shortcuts"] = @($j.shortcuts | ForEach-Object { [string]$_ }) }
            if ($null -ne $j.PSObject.Properties["defender"]) { $s["defender"] = @($j.defender | ForEach-Object { [string]$_ }) }
            if ($null -ne $j.PSObject.Properties["epic"] -and $null -ne $j.epic -and $null -ne $j.epic.PSObject.Properties["existed"]) { $s["epic"] = @{ existed = [bool]$j.epic.existed } }
        }
    }
    catch { }
    return $s
}

function Save-PBGRState {
    param ($State)
    Save-PBJson -Path (Get-PBGRStatePath) -Data $State
}

function Get-PBGameOpBlock {
    # Política da empresa para operações do Gaming Runtime (ids "gr_*" em blockedTweaks; risco via blockedRisk).
    param ([string]$Op, [string]$Risk = "Seguro")
    $pol = Get-PBPolicy
    if (-not $pol.Present) { return "" }
    if (@($pol.blockedTweaks) -contains $Op) { return "bloqueado pela política da empresa" }
    if (@($pol.blockedRisk) -contains $Risk) { return ("ações de risco '" + $Risk + "' bloqueadas pela política da empresa") }
    return ""
}

# ---------------------------------------------------------------------------------------------------------------------
# CPU / X3D
# ---------------------------------------------------------------------------------------------------------------------
function Get-PBCpuTopology {
    $o = [ordered]@{ Name = ""; Cores = 0; Logical = 0; IsX3D = $false; IsDualCcdX3D = $false }
    if (-not (Test-PBWindows)) { return [pscustomobject]$o }
    try {
        $c = @(Get-CimInstance Win32_Processor -ErrorAction Stop | Select-Object -First 1)[0]
        $o.Name = ([string]$c.Name).Trim(); $o.Cores = [int]$c.NumberOfCores; $o.Logical = [int]$c.NumberOfLogicalProcessors
    }
    catch { }
    $o.IsX3D = ($o.Name -match "X3D")
    # Ryzen 9 X3D (7900X3D/7950X3D/9900X3D/9950X3D) têm dois CCDs e dependem do driver 3D V-Cache (amd3dvcacheSvc).
    $o.IsDualCcdX3D = ($o.Name -match "Ryzen\s+9\s+\d{4}X3D")
    return [pscustomobject]$o
}

function Get-PBTweakHardwareBlock {
    # Texto do motivo se o HARDWARE desaconselha o ajuste; vazio se liberado. Chamado por Invoke-PBTweakApply.
    # Ryzen 9 X3D: o driver 3D V-Cache decide em qual CCD o jogo roda usando o Xbox Game Bar e o estacionamento de núcleos.
    param ($Tweak)
    if (@("game_dvr_off", "cpu_parking_off") -notcontains $Tweak.Id) { return "" }
    $cpu = Get-PBCpuTopology
    if (-not $cpu.IsDualCcdX3D) { return "" }
    if ($Tweak.Id -eq "game_dvr_off") { return "a CPU $($cpu.Name) (X3D com dois CCDs) usa o Xbox Game Bar para o driver 3D V-Cache escolher o CCD do jogo; desligar a captura pode quebrar isso" }
    return "na CPU $($cpu.Name) (X3D com dois CCDs) o estacionamento de núcleos é o que mantém o jogo no CCD com cache 3D; desligá-lo pode reduzir o FPS"
}

# ---------------------------------------------------------------------------------------------------------------------
# Launchers
# ---------------------------------------------------------------------------------------------------------------------
function Get-PBSteamPath {
    $p = ""
    try {
        $v = Get-PBRegValue -Path "HKCU:\Software\Valve\Steam" -Name "SteamPath"
        if ($v.Exists -and $v.Value) { $p = [string]$v.Value; if ([System.IO.Path]::DirectorySeparatorChar -eq "\") { $p = $p -replace "/", "\" } }
    }
    catch { }
    return $p
}

function Get-PBLauncherDefs {
    $steam = Get-PBSteamPath
    $local = [Environment]::GetFolderPath("LocalApplicationData")
    $roam = [Environment]::GetFolderPath("ApplicationData")
    $caches = @{}
    $dis = New-Object System.Collections.Generic.List[string]
    foreach ($n in @("Cache", "Code Cache", "GPUCache", "DawnCache", "blob_storage")) { if ($roam) { $dis.Add((Join-Path (Join-Path $roam "discord") $n)) } }
    $st = New-Object System.Collections.Generic.List[string]
    if ($local) { $st.Add((Join-Path (Join-Path $local "Steam") "htmlcache")) }
    if ($steam) { $st.Add((Join-Path (Join-Path $steam "appcache") "httpcache")) }
    $ep = New-Object System.Collections.Generic.List[string]
    if ($local) {
        $saved = Join-Path (Join-Path $local "EpicGamesLauncher") "Saved"
        $ep.Add((Join-Path $saved "Logs"))
        if (Test-Path -LiteralPath $saved) {
            foreach ($d in @(Get-ChildItem -LiteralPath $saved -Directory -Filter "webcache*" -ErrorAction SilentlyContinue)) { $ep.Add($d.FullName) }
        }
    }
    return @(
        [pscustomobject]@{ Id = "discord"; Name = "Discord"; Procs = @("Discord", "DiscordPTB", "DiscordCanary"); Caches = @($dis); Roots = @($(if ($roam) { Join-Path $roam "discord" })); Root = $(if ($roam) { Join-Path $roam "discord" } else { "" })
            Installed = ($local -and (Test-Path -LiteralPath (Join-Path (Join-Path $local "Discord") "Update.exe"))) }
        [pscustomobject]@{ Id = "steam"; Name = "Steam"; Procs = @("steam", "steamwebhelper"); Caches = @($st); Roots = @($steam, $(if ($local) { Join-Path $local "Steam" })); Root = $steam
            Installed = [bool]($steam -and (Test-Path -LiteralPath (Join-Path $steam "steam.exe"))) }
        [pscustomobject]@{ Id = "epic"; Name = "Epic Games Launcher"; Procs = @("EpicGamesLauncher", "EpicWebHelper"); Caches = @($ep); Roots = @($(if ($local) { Join-Path (Join-Path $local "EpicGamesLauncher") "Saved" })); Root = $(if ($local) { Join-Path (Join-Path $local "EpicGamesLauncher") "Saved" } else { "" })
            Installed = [bool]($local -and (Test-Path -LiteralPath (Join-Path $local "EpicGamesLauncher"))) }
    )
}

function Get-PBLauncherReport {
    $out = @()
    foreach ($d in (Get-PBLauncherDefs)) {
        $ram = 0.0; $running = $false
        foreach ($p in @(Get-Process -Name $d.Procs -ErrorAction SilentlyContinue)) { $running = $true; try { $ram += [double]$p.WorkingSet64 } catch { } }
        $cache = 0.0
        foreach ($c in $d.Caches) { if (Test-Path -LiteralPath $c) { try { $cache += [double](Get-PBFolderSize $c) } catch { } } }
        $out += [pscustomobject]@{ Id = $d.Id; Name = $d.Name; Installed = [bool]$d.Installed; Running = $running; RamBytes = $ram; CacheBytes = $cache }
    }
    return $out
}

function Test-PBSafeCachePath {
    # Só apaga dentro da raiz conhecida do launcher, nunca a raiz em si e nunca através de junção/link simbólico.
    param ([string]$Path, [string]$Root)
    if (-not $Path -or -not $Root) { return $false }
    try {
        $sep = [string][System.IO.Path]::DirectorySeparatorChar
        $full = [System.IO.Path]::GetFullPath($Path).TrimEnd("\", "/")
        $rootFull = [System.IO.Path]::GetFullPath($Root).TrimEnd("\", "/")
        if ($full.Length -le $rootFull.Length + 1) { return $false }
        if (-not $full.StartsWith($rootFull + $sep, [System.StringComparison]::OrdinalIgnoreCase)) { return $false }
        $it = Get-Item -LiteralPath $full -Force -ErrorAction Stop
        if ($it.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { return $false }
        return $true
    }
    catch { return $false }
}

function Stop-PBLauncher {
    param ($Def)
    $procs = @(Get-Process -Name $Def.Procs -ErrorAction SilentlyContinue)
    if ($procs.Count -eq 0) { return $true }
    if (Test-PBDryRun) { Write-PBLog ("SIMULAÇÃO > fecharia {0} ({1} processo(s))" -f $Def.Name, $procs.Count) -Level Sim; return $true }
    Write-PBLog ("Fechando {0}..." -f $Def.Name) -Level Info
    if ($Def.Id -eq "steam" -and $Def.Root -and (Test-Path -LiteralPath (Join-Path $Def.Root "steam.exe"))) {
        try { [void](Start-Process -FilePath (Join-Path $Def.Root "steam.exe") -ArgumentList "-shutdown" -PassThru) } catch { }
        Start-Sleep -Seconds 6
    }
    else { foreach ($p in $procs) { try { [void]$p.CloseMainWindow() } catch { } }; Start-Sleep -Seconds 3 }
    foreach ($p in @(Get-Process -Name $Def.Procs -ErrorAction SilentlyContinue)) { try { Stop-Process -Id $p.Id -Force -ErrorAction Stop } catch { } }
    Start-Sleep -Milliseconds 500
    return (@(Get-Process -Name $Def.Procs -ErrorAction SilentlyContinue).Count -eq 0)
}

function Invoke-PBLauncherCachePurge {
    <#
    Apaga SÓ caches regeneráveis (web/GPU/log) do Discord, Steam e Epic. Não toca em login, jogos, configurações nem saves.
    Launcher aberto é pulado, a menos que -CloseRunning (a interface pede confirmação antes). Devolve bytes liberados.
    #>
    param ([string[]]$Ids = @("discord", "steam", "epic"), [switch]$CloseRunning)

    Write-PBLog "Limpeza de cache dos launchers" -Level Step
    $why = Get-PBGameOpBlock -Op "gr_launcher_cache"
    if ($why) { Write-PBLog ("Bloqueado: " + $why + ".") -Level Warn; return 0 }

    $total = 0.0
    foreach ($d in (Get-PBLauncherDefs)) {
        if ($Ids -notcontains $d.Id) { continue }
        if (-not $d.Installed) { Write-PBLog ("{0}: não instalado." -f $d.Name) -Level Info; continue }
        $running = @(Get-Process -Name $d.Procs -ErrorAction SilentlyContinue).Count -gt 0
        if ($running -and -not $CloseRunning) { Write-PBLog ("{0}: está aberto; feche-o (ou autorize fechar) para limpar o cache." -f $d.Name) -Level Warn; continue }
        if ($running) { if (-not (Stop-PBLauncher -Def $d)) { Write-PBLog ("{0}: não consegui fechar; cache mantido." -f $d.Name) -Level Warn; continue } }

        $freed = 0.0
        foreach ($c in $d.Caches) {
            if (-not (Test-Path -LiteralPath $c)) { continue }
            $safe = $false
            foreach ($rt in @($d.Roots)) { if ($rt -and (Test-PBSafeCachePath -Path $c -Root $rt)) { $safe = $true; break } }
            if (-not $safe) { Write-PBLog ("Ignorado (fora da raiz segura): {0}" -f $c) -Level Warn; continue }
            $size = 0.0; try { $size = [double](Get-PBFolderSize $c) } catch { }
            if (Test-PBDryRun) { Write-PBLog ("SIMULAÇÃO > limparia {0} ({1})" -f $c, (Format-PBBytes $size)) -Level Sim; continue }
            Write-PBLog ("> limpando {0}" -f $c) -Level Cmd
            foreach ($child in @(Get-ChildItem -LiteralPath $c -Force -ErrorAction SilentlyContinue)) {
                try { Remove-Item -LiteralPath $child.FullName -Recurse -Force -ErrorAction Stop }
                catch { Write-PBLog ("  não removido (em uso): {0}" -f $child.Name) -Level Info }
            }
            $left = 0.0; try { $left = [double](Get-PBFolderSize $c) } catch { }
            $freed += [math]::Max(0, $size - $left)
        }
        $total += $freed
        if (-not (Test-PBDryRun)) { Write-PBLog ("{0}: {1} liberados. O cache é refeito sozinho no próximo uso." -f $d.Name, (Format-PBBytes $freed)) -Level Ok }
    }
    if (-not (Test-PBDryRun)) { Add-PBJournal -Action "gameruntime" -Target "cache" -Detail ("liberou " + (Format-PBBytes $total)) }
    return $total
}

# ---- Atalhos "leves" (os originais não são alterados: desfazer = apagar o atalho) ----------------------------------

function Get-PBLightShortcutSpecs {
    $local = [Environment]::GetFolderPath("LocalApplicationData")
    $specs = @()
    $steam = Get-PBSteamPath
    if ($steam -and (Test-Path -LiteralPath (Join-Path $steam "steam.exe"))) {
        # -no-browser fica de fora: tira a loja, a biblioteca web e o overlay.
        $specs += [pscustomobject]@{ Id = "steam"; Name = "Steam (leve) - WinTunex"; Target = (Join-Path $steam "steam.exe"); Args = "-silent -cef-disable-gpu -cef-disable-gpu-compositing" }
    }
    $upd = ""
    if ($local) { $upd = Join-Path (Join-Path $local "Discord") "Update.exe" }
    if ($upd -and (Test-Path -LiteralPath $upd)) {
        # Heap do V8 em 512 MB (a especificação sugeria 256 MB, que pode derrubar o Discord em servidores grandes).
        $specs += [pscustomobject]@{ Id = "discord"; Name = "Discord (leve) - WinTunex"; Target = $upd
            Args = '--processStart Discord.exe --process-start-args "--disable-gpu --disable-gpu-compositing --disable-smooth-scrolling --js-flags=--max-old-space-size=512"' }
    }
    return $specs
}

function Set-PBLightShortcuts {
    param ([bool]$Enable = $true)
    $why = Get-PBGameOpBlock -Op "gr_launcher_light"
    if ($why) { Write-PBLog ("Bloqueado: " + $why + ".") -Level Warn; return $false }
    $desk = [Environment]::GetFolderPath("Desktop")
    $state = Get-PBGRState
    $ok = $true

    if ($Enable) {
        Write-PBLog "Criando atalhos leves (os atalhos e a instalação originais não são alterados)" -Level Step
        $specs = @(Get-PBLightShortcutSpecs)
        if ($specs.Count -eq 0) { Write-PBLog "Nem Steam nem Discord foram encontrados." -Level Info; return $true }
        foreach ($s in $specs) {
            $lnk = Join-Path $desk ($s.Name + ".lnk")
            if (Test-PBDryRun) { Write-PBLog ("SIMULAÇÃO > criaria {0}: {1} {2}" -f $lnk, $s.Target, $s.Args) -Level Sim; continue }
            try {
                $sh = New-Object -ComObject WScript.Shell
                $l = $sh.CreateShortcut($lnk)
                $l.TargetPath = $s.Target; $l.Arguments = $s.Args; $l.WorkingDirectory = (Split-Path -Parent $s.Target); $l.IconLocation = $s.Target
                $l.Description = "WinTunex: inicia com menos GPU/RAM"
                $l.Save()
                if (@($state.shortcuts) -notcontains $lnk) { $state.shortcuts = @($state.shortcuts) + $lnk }
                Write-PBLog ("Atalho criado: {0}" -f $lnk) -Level Ok
            }
            catch { $ok = $false; Write-PBLog ("Falhou ao criar {0}: {1}" -f $lnk, $_.Exception.Message) -Level Error }
        }
        if (-not (Test-PBDryRun)) { Save-PBGRState $state; Add-PBJournal -Action "gameruntime" -Target "shortcuts" -Detail "criou atalhos leves" }
        return $ok
    }

    Write-PBLog "Removendo atalhos leves criados pelo WinTunex" -Level Step
    foreach ($lnk in @($state.shortcuts)) {
        if (Test-PBDryRun) { Write-PBLog ("SIMULAÇÃO > apagaria {0}" -f $lnk) -Level Sim; continue }
        try { if (Test-Path -LiteralPath $lnk) { Remove-Item -LiteralPath $lnk -Force -ErrorAction Stop } }
        catch { $ok = $false; Write-PBLog ("Falhou ao apagar {0}: {1}" -f $lnk, $_.Exception.Message) -Level Error }
    }
    if (-not (Test-PBDryRun) -and $ok) { $state.shortcuts = @(); Save-PBGRState $state; Add-PBJournal -Action "gameruntime" -Target "shortcuts" -Detail "removeu atalhos leves" }
    return $ok
}

# ---- Epic: bloco gerenciado no Engine.ini ---------------------------------------------------------------------------

function Get-PBEpicEnginePath {
    $local = [Environment]::GetFolderPath("LocalApplicationData")
    return (Join-Path (Join-Path (Join-Path (Join-Path (Join-Path $local "EpicGamesLauncher") "Saved") "Config") "Windows") "Engine.ini")
}

function Remove-PBEpicBlock {
    param ([string]$Text)
    return ([regex]::Replace($Text, "(?s)\r?\n?; >>> WinTunex.*?; <<< WinTunex <<<[ \t]*\r?\n?", "`r`n"))
}

function Set-PBEpicLight {
    # Limita o FPS da interface do Epic Launcher (Engine.ini do launcher). Bloco delimitado: desfazer remove só ele.
    param ([bool]$Enable = $true)
    $why = Get-PBGameOpBlock -Op "gr_epic_light"
    if ($why) { Write-PBLog ("Bloqueado: " + $why + ".") -Level Warn; return $false }
    $path = Get-PBEpicEnginePath
    $state = Get-PBGRState
    $dry = Test-PBDryRun

    if ($Enable) {
        $epicRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $path)))
        if (-not (Test-Path -LiteralPath $epicRoot)) { Write-PBLog "Epic Games Launcher não encontrado." -Level Info; return $true }
        Write-PBLog "Epic Games Launcher: limitando o FPS da interface (Engine.ini)" -Level Step
        $block = (@("; >>> WinTunex (gaming runtime) >>>", "[/Script/Engine.Engine]", "bSmoothFrameRate=True",
                "SmoothedFrameRateRange=(LowerBound=(Type=Inclusive,Value=5),UpperBound=(Type=Exclusive,Value=15))",
                "[SystemSettings]", "r.VSync=0", "t.MaxFPS=15", "; <<< WinTunex <<<") -join "`r`n")
        if ($dry) { Write-PBLog ("SIMULAÇÃO > acrescentaria ao {0}:`n{1}" -f $path, $block) -Level Sim; return $true }
        try {
            $existed = Test-Path -LiteralPath $path
            $cur = ""
            if ($existed) { $cur = [System.IO.File]::ReadAllText($path) }
            if (-not $state.epic.Contains("existed")) {
                $state.epic["existed"] = $existed
                if ($existed) {
                    $bk = Join-Path (Get-PBSubPath "gameruntime") "Engine.ini.original"
                    Copy-Item -LiteralPath $path -Destination $bk -Force
                    Write-PBLog ("Cópia do Engine.ini original: {0}" -f $bk) -Level Info
                }
            }
            $new = (Remove-PBEpicBlock $cur).TrimEnd() + "`r`n`r`n" + $block + "`r`n"
            $dir = Split-Path -Parent $path
            if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
            [System.IO.File]::WriteAllText($path, $new, (New-Object System.Text.UTF8Encoding($false)))
            Save-PBGRState $state
            Add-PBJournal -Action "gameruntime" -Target "epic" -Detail "limitou FPS do launcher"
            Write-PBLog "Pronto. Vale na próxima abertura do Epic Games Launcher. A interface fica menos fluida (15 FPS) de propósito." -Level Ok
            return $true
        }
        catch { Write-PBLog ("Falhou: {0}" -f $_.Exception.Message) -Level Error; return $false }
    }

    Write-PBLog "Epic Games Launcher: removendo o limite de FPS do WinTunex" -Level Step
    if (-not (Test-Path -LiteralPath $path)) { return $true }
    if ($dry) { Write-PBLog ("SIMULAÇÃO > removeria o bloco do WinTunex em {0}" -f $path) -Level Sim; return $true }
    try {
        $cur = [System.IO.File]::ReadAllText($path)
        $new = (Remove-PBEpicBlock $cur).Trim()
        if (-not $new -and $state.epic.Contains("existed") -and -not $state.epic["existed"]) { Remove-Item -LiteralPath $path -Force }
        else { [System.IO.File]::WriteAllText($path, $new + "`r`n", (New-Object System.Text.UTF8Encoding($false))) }
        $state.epic = @{}
        Save-PBGRState $state
        Add-PBJournal -Action "gameruntime" -Target "epic" -Detail "removeu limite de FPS do launcher"
        return $true
    }
    catch { Write-PBLog ("Falhou: {0}" -f $_.Exception.Message) -Level Error; return $false }
}

# ---------------------------------------------------------------------------------------------------------------------
# Pastas de jogos e exclusões do Defender (opt-in)
# ---------------------------------------------------------------------------------------------------------------------
function Get-PBGameFolders {
    # Pastas de instalação de jogos: bibliotecas do Steam (libraryfolders.vdf) e manifestos do Epic.
    $dirs = New-Object System.Collections.Generic.List[string]
    $steam = Get-PBSteamPath
    if ($steam) {
        $vdf = Join-Path (Join-Path $steam "steamapps") "libraryfolders.vdf"
        $libs = @($steam)
        if (Test-Path -LiteralPath $vdf) {
            try {
                foreach ($m in [regex]::Matches([System.IO.File]::ReadAllText($vdf), '"path"\s+"([^"]+)"')) { $libs += ($m.Groups[1].Value -replace "\\\\", "\") }
            }
            catch { }
        }
        foreach ($l in ($libs | Select-Object -Unique)) {
            $c = Join-Path (Join-Path $l "steamapps") "common"
            if (Test-Path -LiteralPath $c) { $dirs.Add($c) }
        }
    }
    $man = ""
    if ($env:ProgramData) { $man = Join-Path $env:ProgramData "Epic\EpicGamesLauncher\Data\Manifests" }
    if ($man -and (Test-Path -LiteralPath $man)) {
        foreach ($f in @(Get-ChildItem -LiteralPath $man -Filter "*.item" -ErrorAction SilentlyContinue)) {
            try {
                $j = Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
                if ($j.InstallLocation -and (Test-Path -LiteralPath $j.InstallLocation) -and -not $dirs.Contains([string]$j.InstallLocation)) { $dirs.Add([string]$j.InstallLocation) }
            }
            catch { }
        }
    }
    return @($dirs)
}

function Set-PBDefenderGameExclusions {
    <#
    Exclui do Defender SÓ as pastas de jogos detectadas (nunca a unidade inteira, %TEMP% ou Downloads). Reduz a varredura em
    tempo real durante carregamento/shaders, mas abre um ponto cego: mods e cracks baixados nessas pastas não são varridos.
    Desfazer remove somente as exclusões que o WinTunex adicionou.
    #>
    param ([bool]$Enable = $true)
    $why = Get-PBGameOpBlock -Op "gr_defender" -Risk "Moderado"
    if ($why) { Write-PBLog ("Bloqueado: " + $why + ".") -Level Warn; return $false }
    $state = Get-PBGRState
    $dry = Test-PBDryRun

    if ($Enable) {
        Write-PBLog "Exclusões do Defender para pastas de jogos" -Level Step
        $folders = @(Get-PBGameFolders)
        if ($folders.Count -eq 0) { Write-PBLog "Nenhuma pasta de jogos do Steam/Epic encontrada." -Level Info; return $true }
        $have = @()
        if (-not $dry -and (Test-PBWindows)) { try { $have = @((Get-MpPreference -ErrorAction Stop).ExclusionPath) } catch { Write-PBLog "Defender indisponível (outro antivírus ativo ou sem permissão): nada feito." -Level Warn; return $false } }
        $ok = $true
        foreach ($f in $folders) {
            if ($have -contains $f) { Write-PBLog ("Já excluída: {0}" -f $f) -Level Info; continue }
            if ($dry) { Write-PBLog ("SIMULAÇÃO > Add-MpPreference -ExclusionPath `"{0}`"" -f $f) -Level Sim; continue }
            Write-PBLog ("> Add-MpPreference -ExclusionPath `"{0}`"" -f $f) -Level Cmd
            try { Add-MpPreference -ExclusionPath $f -ErrorAction Stop; if (@($state.defender) -notcontains $f) { $state.defender = @($state.defender) + $f } }
            catch { $ok = $false; Write-PBLog ("Falhou: {0}" -f $_.Exception.Message) -Level Error }
        }
        if (-not $dry) { Save-PBGRState $state; Add-PBJournal -Action "gameruntime" -Target "defender" -Detail ("{0} exclusão(ões)" -f @($state.defender).Count) -Result $(if ($ok) { "ok" } else { "partial" }) }
        return $ok
    }

    Write-PBLog "Removendo as exclusões do Defender que o WinTunex adicionou" -Level Step
    $ok = $true
    foreach ($f in @($state.defender)) {
        if ($dry) { Write-PBLog ("SIMULAÇÃO > Remove-MpPreference -ExclusionPath `"{0}`"" -f $f) -Level Sim; continue }
        Write-PBLog ("> Remove-MpPreference -ExclusionPath `"{0}`"" -f $f) -Level Cmd
        try { Remove-MpPreference -ExclusionPath $f -ErrorAction Stop } catch { $ok = $false; Write-PBLog ("Falhou: {0}" -f $_.Exception.Message) -Level Error }
    }
    if (-not $dry -and $ok) { $state.defender = @(); Save-PBGRState $state; Add-PBJournal -Action "gameruntime" -Target "defender" -Detail "removeu exclusões" }
    return $ok
}

# ---------------------------------------------------------------------------------------------------------------------
# Vigia de standby durante jogo (opt-in; usado pelo agente da bandeja)
# ---------------------------------------------------------------------------------------------------------------------
function Get-PBRunningGame {
    # Nome de um processo cujo executável está numa pasta de jogos conhecida (cache de 10 min das pastas).
    if ($null -eq $script:GRGameRoots -or ((Get-Date) - $script:GRGameRootsTime).TotalMinutes -gt 10) {
        $script:GRGameRoots = @(Get-PBGameFolders); $script:GRGameRootsTime = Get-Date
    }
    if ($script:GRGameRoots.Count -eq 0) { return $null }
    foreach ($p in @(Get-Process -ErrorAction SilentlyContinue)) {
        $path = $null
        try { $path = $p.Path } catch { }
        if (-not $path) { continue }
        foreach ($r in $script:GRGameRoots) { if ($path.StartsWith($r + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)) { return $p.ProcessName } }
    }
    return $null
}

function Invoke-PBStandbyWatchTick {
    <#
    Esvazia a lista standby (NtSetSystemInformation, igual ao ISLC) quando TODAS as condições valem:
    opção ligada, RAM total <= 16 GB, RAM livre < 2 GB, standby >= 1 GB, um jogo em execução e 5 min desde a última vez.
    Devolve texto (para aviso na bandeja) ou $null.
    #>
    if (-not [bool](Get-PBSetting -Name "gameStandbyWatch" -Default $false)) { return $null }
    if (Get-PBGameOpBlock -Op "gr_standby_watch") { return $null }
    if (((Get-Date) - $script:GRLastPurge).TotalMinutes -lt 5) { return $null }
    $m = Get-PBMemoryInfo
    if ($m.TotalBytes -le 0 -or $m.TotalBytes -gt 17GB) { return $null }
    if ($m.FreeBytes -ge 2GB -or $m.StandbyBytes -lt 1GB) { return $null }
    $game = Get-PBRunningGame
    if (-not $game) { return $null }
    $script:GRLastPurge = Get-Date
    $g = [double](Invoke-PBMemoryCleanup -Level Full -Force)
    Add-PBJournal -Action "gameruntime" -Target "standby" -Detail ("durante {0}: ganho {1}" -f $game, (Format-PBBytes $g))
    return ("Cache standby esvaziado durante {0}: {1} de RAM livre a mais." -f $game, (Format-PBBytes $g))
}

# ---------------------------------------------------------------------------------------------------------------------
# Conselhos e checagens
# ---------------------------------------------------------------------------------------------------------------------
function Get-PBFrameCapAdvice {
    # Limite de FPS recomendado: taxa do monitor menos 3 (regra da especificação v2), para o VRR/G-Sync/FreeSync não estourar.
    param ([int]$RefreshHz = 0)
    if ($RefreshHz -le 0 -and (Test-PBWindows)) {
        try { foreach ($g in @(Get-CimInstance Win32_VideoController -ErrorAction Stop)) { if ([int]$g.CurrentRefreshRate -gt $RefreshHz) { $RefreshHz = [int]$g.CurrentRefreshRate } } } catch { }
    }
    if ($RefreshHz -lt 50) { return [pscustomobject]@{ RefreshHz = $RefreshHz; CapFps = 0; Text = "Taxa de atualização não detectada." } }
    $cap = $RefreshHz - 3
    return [pscustomobject]@{ RefreshHz = $RefreshHz; CapFps = $cap; Text = ("Monitor a {0} Hz: limite de {1} FPS (RTSS ou Painel NVIDIA/Adrenalin) com G-Sync/FreeSync + V-Sync ligado no painel." -f $RefreshHz, $cap) }
}

function Get-PBVbsPreflight {
    # Situação do VBS/HVCI e o que quebraria ao desligar. Só leitura.
    $o = [ordered]@{ Running = $false; HvciRunning = $false; Locked = $false; PolicyForced = $false; VirtUsers = @(); Warnings = @() }
    if (-not (Test-PBWindows)) { return [pscustomobject]$o }
    try {
        $dg = Get-CimInstance -Namespace "root\Microsoft\Windows\DeviceGuard" -ClassName Win32_DeviceGuard -ErrorAction Stop
        $o.Running = ([int]$dg.VirtualizationBasedSecurityStatus -eq 2)
        $o.HvciRunning = (@($dg.SecurityServicesRunning) -contains 2)
    }
    catch { }
    $lk = Get-PBRegValue -Path "HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity" -Name "Locked"
    if ($lk.Exists -and [int]$lk.Value -eq 1) { $o.Locked = $true; $o.Warnings += "A Integridade de Memória está TRAVADA pela UEFI: o registro sozinho não desliga (é preciso desativar no firmware)." }
    $pf = Get-PBRegValue -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeviceGuard" -Name "EnableVirtualizationBasedSecurity"
    if ($pf.Exists -and [int]$pf.Value -eq 1) { $o.PolicyForced = $true; $o.Warnings += "Uma política (GPO/Intune) força o VBS ligado: ele volta no próximo ciclo de política." }
    $users = @()
    foreach ($svc in @(@("vmms", "Hyper-V"), @("vmcompute", "Hyper-V/WSL2/Sandbox"), @("WSLService", "WSL"), @("com.docker.service", "Docker Desktop"))) {
        if (Get-Service -Name $svc[0] -ErrorAction SilentlyContinue) { $users += $svc[1] }
    }
    $lx = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss"
    if (Test-Path -LiteralPath $lx) { if (@(Get-ChildItem -LiteralPath $lx -ErrorAction SilentlyContinue).Count -gt 0) { $users += "distribuições WSL instaladas" } }
    $o.VirtUsers = @($users | Select-Object -Unique)
    if ($o.VirtUsers.Count -gt 0) { $o.Warnings += ("Você tem recursos que dependem do hipervisor: " + ($o.VirtUsers -join ", ") + ". Desligar o hipervisor quebra todos.") }
    return [pscustomobject]$o
}

function New-PBGameCheck {
    param ([string]$Id, [string]$Title, [string]$Status, [string]$Detail)
    return [pscustomobject]@{ Id = $Id; Title = $Title; Status = $Status; Detail = $Detail }
}

function Get-PBGameChecks {
    # Checklist de prontidão para jogos. Status: ok | warn | info.
    $r = New-Object System.Collections.Generic.List[object]
    if (-not (Test-PBWindows)) { return @() }
    try {
        $cpu = Get-PBCpuTopology
        if ($cpu.IsDualCcdX3D) { $r.Add((New-PBGameCheck "cpu" "CPU" "info" ("{0}: X3D com dois CCDs. O WinTunex preserva o Xbox Game Bar e o estacionamento de núcleos (o driver 3D V-Cache depende deles); instale o driver de chipset AMD atual." -f $cpu.Name))) }
        else { $r.Add((New-PBGameCheck "cpu" "CPU" "ok" ("{0} ({1} núcleos / {2} threads)" -f $cpu.Name, $cpu.Cores, $cpu.Logical))) }
    }
    catch { }
    try {
        $m = Get-PBMemoryInfo
        $gb = [math]::Round($m.TotalBytes / 1GB, 1)
        $d = ("{0} GB, livre {1}, standby {2}." -f $gb, (Format-PBBytes $m.FreeBytes), (Format-PBBytes $m.StandbyBytes))
        if ($m.TotalBytes -gt 0 -and $m.TotalBytes -le 17GB) { $r.Add((New-PBGameCheck "ram" "Memória RAM" "info" ($d + " Com até 16 GB, o vigia de standby em jogo (opcional) pode ajudar se houver engasgos com a RAM livre baixa."))) }
        elseif ($gb -lt 8) { $r.Add((New-PBGameCheck "ram" "Memória RAM" "warn" ($d + " Menos de 8 GB limita jogos modernos."))) }
        else { $r.Add((New-PBGameCheck "ram" "Memória RAM" "ok" $d)) }
    }
    catch { }
    try {
        $pf = @(Get-CimInstance Win32_PageFileUsage -ErrorAction Stop)
        $auto = $false; try { $auto = [bool](Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).AutomaticManagedPagefile } catch { }
        if ($pf.Count -eq 0 -and -not $auto) { $r.Add((New-PBGameCheck "pagefile" "Arquivo de paginação" "warn" "Não há arquivo de paginação. Jogos podem fechar por falta de memória e o Windows não gera dumps. Reative a gestão automática (Propriedades do Sistema > Desempenho > Avançado > Memória virtual). O WinTunex nunca desativa o pagefile.")) }
        else { $r.Add((New-PBGameCheck "pagefile" "Arquivo de paginação" "ok" $(if ($auto) { "Gerenciado pelo Windows." } else { "Configurado manualmente ({0} arquivo(s))." -f $pf.Count }))) }
    }
    catch { }
    try {
        $v = Get-PBVbsPreflight
        if ($v.Running) { $r.Add((New-PBGameCheck "vbs" "VBS / Integridade de Memória" "info" "Ativo. Em jogos limitados por CPU pode custar alguns % de FPS, mas protege contra drivers maliciosos. O ajuste 'Desligar VBS/HVCI' é opt-in (risco Avançado) e só vale se você medir ganho.")) }
        else { $r.Add((New-PBGameCheck "vbs" "VBS / Integridade de Memória" "ok" "Desligado.")) }
    }
    catch { }
    try {
        $names = (@(Get-PBGpuInfo | ForEach-Object { $_.Name }) -join "; ")
        $hags = Get-PBHagsState
        if ($names -match "RTX\s*[45]0\d\d|RX\s*[79]\d{3}") { $r.Add((New-PBGameCheck "hags" "Agendamento de GPU (HAGS)" "info" ("{0}. Em {1} mantenha o HAGS ligado (ajuste 'hags_on'); ele habilita o Frame Generation." -f $hags, $names))) }
        elseif ($names) { $r.Add((New-PBGameCheck "hags" "Agendamento de GPU (HAGS)" "info" ("{0}. Em GPUs mais antigas (ex.: RX 5000/6000, GTX) teste ligado e desligado; o perfil 'Games estável' desliga." -f $hags))) }
    }
    catch { }
    try {
        foreach ($n in @("useplatformclock", "useplatformtick", "disabledynamictick", "testsigning", "nointegritychecks")) {
            $b = Get-PBBcdValue -Name $n
            if ($b.Exists -and $b.Value -in @("yes", "true", "on", "enhanced")) {
                $r.Add((New-PBGameCheck ("bcd-" + $n) ("BCD: " + $n) "warn" ("'{0}' está ligado. Causa stutter/instabilidade e anti-cheats (Vanguard, EAC, BattlEye) recusam. Remova com: bcdedit /deletevalue {0}  (reinicie)." -f $n)))
            }
        }
    }
    catch { }
    try {
        foreach ($l in @(Get-PBLauncherReport)) {
            if (-not $l.Installed) { continue }
            $mb = [int]($l.RamBytes / 1MB)
            $st = "ok"; if ($mb -gt 800) { $st = "warn" }
            $r.Add((New-PBGameCheck ("launcher-" + $l.Id) $l.Name $st ("{0}, cache {1}{2}" -f $(if ($l.Running) { "aberto usando $mb MB de RAM" } else { "fechado" }), (Format-PBBytes $l.CacheBytes), $(if ($st -eq "warn") { ". Considere o atalho leve ou limpar o cache." } else { "." }))))
        }
    }
    catch { }
    try { $cap = Get-PBFrameCapAdvice; if ($cap.CapFps -gt 0) { $r.Add((New-PBGameCheck "cap" "Limite de FPS" "info" $cap.Text)) } } catch { }
    try {
        if (@(Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue).Count -gt 0) { $r.Add((New-PBGameCheck "laptop" "Notebook" "info" "Detectado bateria: planos 'Alto desempenho/Máximo' e núcleos sempre ativos só valem na tomada e aquecem mais.")) }
    }
    catch { }
    return $r.ToArray()
}

function Get-PBGameValidationChecklist {
    return @(
        "GPU-Z: confirme 'Resizable BAR: Enabled' e barramento PCIe x16 funcionando em x16 (rode o teste de render do próprio GPU-Z, pois o link reduz em repouso).",
        "BIOS (manual): XMP/EXPO ligado e estável (MemTest86), Resizable BAR/Above 4G Decoding, CPPC/preferred cores. O WinTunex não mexe na BIOS.",
        "LatencyMon: meça por 10+ min jogando/em repouso; DPC abaixo de ~500 µs é saudável. Acima disso, procure o driver apontado (rede, áudio, USB).",
        "CapFrameX/PresentMon: grave pelo menos 180 s do mesmo trecho do jogo antes e depois, compare média, 1% low e 0,1% low (não só a média).",
        "Driver de vídeo: DDU em modo seguro + instalação limpa (NVCleanstall para NVIDIA) é manual e fora do WinTunex.",
        "Limite de FPS: use o valor sugerido pelo WinTunex (taxa do monitor menos 3 ou 4) com VRR ligado."
    )
}

# ---------------------------------------------------------------------------------------------------------------------
# Orquestração
# ---------------------------------------------------------------------------------------------------------------------
function Invoke-PBGamingPrep {
    <#
    "Preparar para jogar": aplica o perfil Games (reversível), limpa o cache dos launchers FECHADOS (ou fecha-os com
    -CloseLaunchers) e mostra o checklist. NÃO liga VBS off, exclusões do Defender nem vigia de standby: são opt-in separados.
    #>
    param ([switch]$CloseLaunchers, [switch]$SkipCaches)

    Write-PBLog "=== Gaming Runtime: preparar para jogar ===" -Level Step
    Write-PBProgress -Percent 5 -Text "Perfil Games"
    [void](Invoke-PBProfileApply -Id "games")
    if (-not $SkipCaches) {
        Write-PBProgress -Percent 60 -Text "Cache dos launchers"
        [void](Invoke-PBLauncherCachePurge -CloseRunning:$CloseLaunchers)
    }
    Write-PBProgress -Percent 85 -Text "Checklist"
    foreach ($c in @(Get-PBGameChecks)) {
        $lvl = "Info"; if ($c.Status -eq "warn") { $lvl = "Warn" } elseif ($c.Status -eq "ok") { $lvl = "Ok" }
        Write-PBLog ("{0}: {1}" -f $c.Title, $c.Detail) -Level $lvl
    }
    Write-PBLog "Para validar de verdade (antes/depois):" -Level Info
    foreach ($l in (Get-PBGameValidationChecklist)) { Write-PBLog ("  - " + $l) -Level Info }
    Write-PBProgress -Percent 100 -Text "Concluído"
    Add-PBJournal -Action "gameruntime" -Target "prep" -Detail "preparar para jogar"
    return $true
}

# ---------------------------------------------------------------------------------------------------------------------
# Painel de jogo: modos de limite de FPS e níveis de CPU (usado pela página Gaming Runtime)
# ---------------------------------------------------------------------------------------------------------------------
function Get-PBFpsModePlan {
    # Três modos da especificação v2, calculados a partir da taxa de atualização detectada. Só leitura.
    param ([int]$RefreshHz = 0)
    $adv = Get-PBFrameCapAdvice -RefreshHz $RefreshHz
    $hz = [int]$adv.RefreshHz
    $known = ($hz -ge 50)
    $r = New-Object System.Collections.Generic.List[object]
    $hzTag = "Hz não detectado"; if ($known) { $hzTag = ("{0} Hz detectado" -f $hz) }
    $exact = 0; if ($known) { $exact = $hz }
    $vrrGame = 0; $vrrDrv = 0
    if ($known) { $vrrGame = [int][math]::Round($hz * 1.35); $vrrDrv = $hz - 3 }
    $r.Add([pscustomobject]@{ Id = "exact"; Name = "Monitor Exact"; Tag = $hzTag; InGame = $exact; Driver = $exact
            Sub = $(if ($known) { "Alvo: $exact FPS (nativo)" } else { "Alvo: depende do monitor" })
            Desc = "Limite igual à taxa do monitor. Reduz picos e a carga/temperatura da GPU." })
    $r.Add([pscustomobject]@{ Id = "vrr"; Name = "Monitor VRR Hybrid"; Tag = "RECOMENDADO"; InGame = $vrrGame; Driver = $vrrDrv
            Sub = $(if ($known) { "Alvo: $vrrGame FPS no jogo / $vrrDrv FPS no driver" } else { "Alvo: depende do monitor" })
            Desc = "Limite do jogo 35% acima do monitor e limite do driver em taxa-3, para ficar dentro da faixa do G-Sync/FreeSync." })
    $r.Add([pscustomobject]@{ Id = "uncapped"; Name = "Uncapped"; Tag = "Reflex / Anti-Lag"; InGame = 0; Driver = 0
            Sub = "Alvo: sem limite (0)"
            Desc = "FPS máximo bruto. Menor latência em cenas leves; risco de quedas no 1% low em combate. Ative NVIDIA Reflex / AMD Anti-Lag no jogo." })
    return $r.ToArray()
}

function Get-PBFortniteConfigPath {
    $base = $env:LOCALAPPDATA
    if (-not $base) { return $null }
    return (Join-Path (Join-Path (Join-Path (Join-Path $base "FortniteGame") "Saved") "Config") "WindowsClient\GameUserSettings.ini")
}

function Set-PBFpsMode {
    <#
    Grava o modo de FPS escolhido. Efeito real e reversível: (1) preferência do painel; (2) se o Fortnite estiver instalado
    e FECHADO, ajusta só a linha FrameRateLimit do GameUserSettings.ini (cópia do original + valor original guardado).
    Sem bloqueio de leitura do arquivo, sem mexer em qualidade gráfica. O limite do DRIVER é mostrado para você definir no painel da GPU.
    #>
    param ([Parameter(Mandatory)][ValidateSet("exact", "vrr", "uncapped")][string]$Mode, [int]$RefreshHz = 0, [switch]$Restore)
    $why = Get-PBGameOpBlock -Op "gr_fps_cap"
    if ($why) { Write-PBLog ("Bloqueado: " + $why + ".") -Level Warn; return $false }
    $dry = Test-PBDryRun
    $path = Get-PBFortniteConfigPath
    $store = $null
    if ($path) { $store = Join-Path (Get-PBSubPath "gameruntime") "fortnite-framecap.orig" }

    if ($Restore) {
        Write-PBLog "Fortnite: devolvendo o FrameRateLimit original" -Level Step
        if (-not $path -or -not $store -or -not (Test-Path -LiteralPath $store) -or -not (Test-Path -LiteralPath $path)) { Write-PBLog "Nada a restaurar." -Level Info; return $true }
        if (@(Get-Process -Name "FortniteClient-Win64-Shipping" -ErrorAction SilentlyContinue).Count -gt 0) { Write-PBLog "Feche o Fortnite antes (ele regrava o arquivo ao sair)." -Level Warn; return $false }
        if ($dry) { Write-PBLog "SIMULAÇÃO > restauraria o FrameRateLimit original" -Level Sim; return $true }
        try {
            $orig = ([System.IO.File]::ReadAllText($store)).Trim()
            $cur = [System.IO.File]::ReadAllText($path)
            if ($orig -eq "<none>") { $new = [regex]::Replace($cur, '(?m)^FrameRateLimit=[^\r\n]*\r?\n?', '') }
            else { $new = [regex]::Replace($cur, '(?m)^FrameRateLimit=[^\r\n]*', ('FrameRateLimit=' + $orig)) }
            [System.IO.File]::WriteAllText($path, $new, (New-Object System.Text.UTF8Encoding($false)))
            Remove-Item -LiteralPath $store -Force
            Add-PBJournal -Action "gameruntime" -Target "fortnite-fps" -Detail "restaurou FrameRateLimit"
            Write-PBLog "FrameRateLimit original restaurado." -Level Ok
            return $true
        }
        catch { Write-PBLog ("Falhou: {0}" -f $_.Exception.Message) -Level Error; return $false }
    }

    $plan = @(Get-PBFpsModePlan -RefreshHz $RefreshHz | Where-Object { $_.Id -eq $Mode })[0]
    Write-PBLog ("Modo de FPS: {0} ({1})" -f $plan.Name, $plan.Sub) -Level Step
    if (-not $dry) { try { Set-PBSetting -Name "fpsMode" -Value $Mode } catch { } }
    if ($plan.Driver -gt 0) { Write-PBLog ("No painel da GPU (NVIDIA: Max Frame Rate / AMD: Frame Rate Target Control) defina {0} FPS e mantenha G-Sync/FreeSync + V-Sync ligados." -f $plan.Driver) -Level Info }
    else { Write-PBLog "Sem limite: ative NVIDIA Reflex / AMD Anti-Lag dentro do jogo." -Level Info }

    if (-not $path -or -not (Test-Path -LiteralPath $path)) { Write-PBLog "Fortnite não encontrado: apenas o modo foi registrado. O limite do jogo você define nas opções do próprio jogo." -Level Info; return $true }
    if (@(Get-Process -Name "FortniteClient-Win64-Shipping" -ErrorAction SilentlyContinue).Count -gt 0) { Write-PBLog "Fortnite está aberto: feche e aplique de novo (ele regrava o arquivo ao sair)." -Level Warn; return $true }
    $line = "FrameRateLimit=" + ([string]$plan.InGame) + ".000000"
    if ($dry) { Write-PBLog ("SIMULAÇÃO > definiria {0} em {1}" -f $line, $path) -Level Sim; return $true }
    try {
        $cur = [System.IO.File]::ReadAllText($path)
        if (-not (Test-Path -LiteralPath $store)) {
            $m = [regex]::Match($cur, '(?m)^FrameRateLimit=([^\r\n]*)')
            $orig = "<none>"; if ($m.Success) { $orig = $m.Groups[1].Value.Trim() }
            [System.IO.File]::WriteAllText($store, $orig, (New-Object System.Text.UTF8Encoding($false)))
            Copy-Item -LiteralPath $path -Destination (Join-Path (Get-PBSubPath "gameruntime") "GameUserSettings.ini.original") -Force
            Write-PBLog "Cópia do GameUserSettings.ini original guardada." -Level Info
        }
        if ([regex]::IsMatch($cur, '(?m)^FrameRateLimit=')) { $new = [regex]::Replace($cur, '(?m)^FrameRateLimit=[^\r\n]*', $line) }
        else {
            $hdr = '[/Script/FortniteGame.FortniteGameUserSettings]'
            if ($cur.Contains($hdr)) { $new = $cur.Replace($hdr, $hdr + "`r`n" + $line) }
            else { Write-PBLog "Seção esperada não encontrada no arquivo; nada alterado." -Level Warn; return $true }
        }
        [System.IO.File]::WriteAllText($path, $new, (New-Object System.Text.UTF8Encoding($false)))
        Add-PBJournal -Action "gameruntime" -Target "fortnite-fps" -Detail $line
        Write-PBLog ("Fortnite: {0} gravado." -f $line) -Level Ok
        return $true
    }
    catch { Write-PBLog ("Falhou: {0}" -f $_.Exception.Message) -Level Error; return $false }
}

function Get-PBCpuLevelPlan {
    # Quatro níveis da especificação v2. Só o 1 é controlável por PowerShell (plano de energia); 2-4 mexem em tensão/limites
    # (PBO, Curve Optimizer, Vcore, LLC, PL1/PL2) que só o fabricante/BIOS controlam, e não dá para validar a estabilidade aqui.
    $cpu = Get-PBCpuTopology
    $why = "Exige ferramenta do fabricante (Ryzen Master, Intel XTU) ou BIOS. O WinTunex não controla tensão nem limites de potência."
    $r = New-Object System.Collections.Generic.List[object]
    $r.Add([pscustomobject]@{ Level = 1; Name = "Level 1 Safe"; Tag = "SAFE"; Risk = "safe"; Available = $true; Reason = ""
            Sub = "Núcleos sempre ativos + boost agressivo (tomada)"; Desc = "Risco baixo, reversível. Ajusta o plano de energia ativo."
            Note = $(if ($cpu.IsDualCcdX3D) { "Ryzen 9 X3D de dois CCDs: o estacionamento de núcleos é mantido (driver 3D V-Cache); só o boost é ajustado." } else { "" }) })
    $r.Add([pscustomobject]@{ Level = 2; Name = "Level 2 Stable"; Tag = "BLOQUEADO"; Risk = "stable"; Available = $false; Reason = $why
            Sub = "Undervolt + boost sustentado (Curve Optimizer -15)"; Desc = $why; Note = "" })
    $r.Add([pscustomobject]@{ Level = 3; Name = "Level 3 FPS Max"; Tag = "BLOQUEADO"; Risk = "max"; Available = $false; Reason = $why
            Sub = "PBO +200 MHz / C-States desligados"; Desc = $why; Note = "" })
    $r.Add([pscustomobject]@{ Level = 4; Name = "Level 4 Extreme Risk"; Tag = "NÃO IMPLEMENTADO"; Risk = "extreme"; Available = $false; Reason = $why
            Sub = "PL1/PL2 sem limite, Vcore elevado, LLC máximo"; Desc = "Pode danificar o hardware e perder a garantia. Não oferecido: sem telemetria de temperatura confiável aqui nem guarda de boot validada."; Note = "" })
    return $r.ToArray()
}

function Get-PBCpuLevelState {
    # 1 se o Level 1 está aplicado (os dois ajustes ativos); 0 caso contrário.
    $ok = $true
    foreach ($id in @("cpu_parking_off", "cpu_boost_aggressive")) {
        $tw = Get-PBTweakById $id
        if ($null -eq $tw) { $ok = $false; continue }
        $st = "Off"; try { $st = Get-PBTweakState -Tweak $tw } catch { }
        if ($st -ne "Applied") {
            if ($id -eq "cpu_parking_off" -and (Get-PBCpuTopology).IsDualCcdX3D) { continue }
            $ok = $false
        }
    }
    if ($ok) { return 1 }
    return 0
}

function Set-PBCpuLevel {
    param ([ValidateSet(0, 1)][int]$Level = 1)
    $why = Get-PBGameOpBlock -Op "gr_cpu_level1"
    if ($why) { Write-PBLog ("Bloqueado: " + $why + ".") -Level Warn; return $false }
    $ok = $true
    foreach ($id in @("cpu_parking_off", "cpu_boost_aggressive")) {
        if ($Level -eq 1) { if (-not (Invoke-PBTweakApply -Id $id)) { $ok = $false } }
        else { if (-not (Invoke-PBTweakRevert -Id $id)) { $ok = $false } }
    }
    return $ok
}

Export-ModuleMember -Function *
