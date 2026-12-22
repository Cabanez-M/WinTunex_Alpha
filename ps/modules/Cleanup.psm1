# WinTunex © 2026 Richard Cabanêz. Todos os direitos reservados. Criado e de propriedade de Richard Cabanêz (uso conforme LICENCA.txt).
# Limpeza segura com análise prévia. Só apaga dentro de pastas conhecidas (lista abaixo), ignora o que está em uso
# e, para pastas temporárias, o que foi modificado nas últimas 24 h.

function Get-PBCleanupTargets {
    $local = $env:LOCALAPPDATA
    $win = $env:SystemRoot
    $chrome = Join-Path $local "Google\Chrome\User Data\Default"
    $edge = Join-Path $local "Microsoft\Edge\User Data\Default"
    return @(
        [pscustomobject]@{ Id = "user_temp"; Name = "Temporários do usuário"; Risk = "Seguro"; MinAgeHours = 24; Paths = @($env:TEMP); Default = $true; Note = "Arquivos temporários de programas." }
        [pscustomobject]@{ Id = "win_temp"; Name = "Temporários do Windows"; Risk = "Seguro"; MinAgeHours = 24; Paths = @((Join-Path $win "Temp")); Default = $true; Note = "" }
        [pscustomobject]@{ Id = "wu_cache"; Name = "Cache de download do Windows Update"; Risk = "Seguro"; MinAgeHours = 0; Paths = @((Join-Path $win "SoftwareDistribution\Download")); Default = $false; Note = "Os serviços de atualização são parados e religados; o Windows baixa de novo o que precisar (gera download e escrita)." }
        [pscustomobject]@{ Id = "thumbs"; Name = "Cache de miniaturas"; Risk = "Seguro"; MinAgeHours = 0; Paths = @((Join-Path $local "Microsoft\Windows\Explorer")); Filter = "thumbcache_*.db"; Default = $false; Note = "O Explorer recria as miniaturas aos poucos (leitura e escrita em disco); só limpe se houver miniaturas erradas." }
        [pscustomobject]@{ Id = "crash"; Name = "Relatórios de erro e dumps de travamento"; Risk = "Seguro"; MinAgeHours = 0; Paths = @((Join-Path $win "Minidump"), (Join-Path $win "LiveKernelReports"), (Join-Path $local "CrashDumps"), (Join-Path $env:ProgramData "Microsoft\Windows\WER\ReportArchive"), (Join-Path $env:ProgramData "Microsoft\Windows\WER\ReportQueue")); Default = $false; Note = "Faça o diagnóstico de GPU ANTES: os minidumps ajudam a achar a causa de telas azuis." }
        [pscustomobject]@{ Id = "shader"; Name = "Cache de shaders (DirectX/AMD/NVIDIA)"; Risk = "Moderado"; MinAgeHours = 0; Paths = @((Join-Path $local "D3DSCache"), (Join-Path $local "AMD\DxCache"), (Join-Path $local "AMD\DxcCache"), (Join-Path $local "AMD\GLCache"), (Join-Path $local "NVIDIA\DXCache"), (Join-Path $local "NVIDIA\GLCache")); Default = $false; Note = "Resolve stutter/crash por shader corrompido; os jogos recompilam e abrem mais devagar na 1ª vez." }
        [pscustomobject]@{ Id = "browser"; Name = "Cache dos navegadores (Chrome, Edge)"; Risk = "Seguro"; MinAgeHours = 0; Paths = @((Join-Path $chrome "Cache"), (Join-Path $chrome "Code Cache"), (Join-Path $chrome "GPUCache"), (Join-Path $edge "Cache"), (Join-Path $edge "Code Cache"), (Join-Path $edge "GPUCache")); Default = $false; Note = "Feche os navegadores antes." }
        [pscustomobject]@{ Id = "recycle"; Name = "Lixeira"; Risk = "Moderado"; MinAgeHours = 0; Paths = @(); Special = "recycle"; Default = $false; Note = "Apaga definitivamente o que está na Lixeira." }
    )
}

function Get-PBTargetFiles {
    param ($Target)
    $files = New-Object System.Collections.Generic.List[object]
    $script:PBCleanupRecent = 0
    $cut = (Get-Date).AddHours(-1 * [double]$Target.MinAgeHours)
    foreach ($p in $Target.Paths) {
        if (-not $p -or -not (Test-Path -LiteralPath $p)) { continue }
        try {
            $args1 = @{ LiteralPath = $p; Force = $true; File = $true; ErrorAction = "SilentlyContinue" }
            if ($Target.PSObject.Properties["Filter"] -and $Target.Filter) { $args1["Filter"] = $Target.Filter } else { $args1["Recurse"] = $true }
            foreach ($f in (Get-ChildItem @args1)) { if ($f.LastWriteTime -lt $cut) { $files.Add($f) } else { $script:PBCleanupRecent++ } }
        }
        catch { }
    }
    return $files.ToArray()
}

function Get-PBCleanupAnalysis {
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($t in (Get-PBCleanupTargets)) {
        $size = 0.0; $count = 0
        if ($t.PSObject.Properties["Special"] -and $t.Special -eq "recycle") {
            try {
                $shell = New-Object -ComObject Shell.Application
                $bin = $shell.Namespace(10)
                foreach ($i in $bin.Items()) { $count++; $size += [double]$i.Size }
            }
            catch { }
        }
        else {
            foreach ($f in (Get-PBTargetFiles $t)) { $size += $f.Length; $count++ }
        }
        $out.Add([pscustomobject]@{ Target = $t; Bytes = $size; Count = $count })
    }
    return $out.ToArray()
}

function Invoke-PBCleanup {
    param ([Parameter(Mandatory)][string[]]$Ids)

    $targets = @(Get-PBCleanupTargets | Where-Object { $Ids -contains $_.Id })
    if ($targets.Count -eq 0) { Write-PBLog "Nenhum item de limpeza selecionado." -Level Warn; return 0 }

    Write-PBLog "Limpeza: $($targets.Count) item(ns)" -Level Step
    $totalFreed = 0.0
    $i = 0
    foreach ($t in $targets) {
        $i++
        Write-PBProgress -Percent ([int](100 * ($i - 1) / $targets.Count)) -Text $t.Name
        Write-PBLog "• $($t.Name)" -Level Info

        $stopped = @()
        if ($t.Id -eq "wu_cache" -and -not (Test-PBDryRun)) {
            foreach ($svc in @("wuauserv", "bits")) {
                $s = Get-Service -Name $svc -ErrorAction SilentlyContinue
                if ($null -ne $s -and $s.Status -eq "Running") { [void](Invoke-PBNative -FilePath "net.exe" -Arguments "stop $svc" -Quiet); $stopped += $svc }
            }
        }

        $freed = 0.0; $n = 0
        if ($t.PSObject.Properties["Special"] -and $t.Special -eq "recycle") {
            if (Test-PBDryRun) { Write-PBLog "SIMULAÇÃO > Clear-RecycleBin -Force" -Level Sim }
            else {
                Write-PBLog "> Clear-RecycleBin -Force" -Level Cmd
                try { Clear-RecycleBin -Force -ErrorAction Stop; $n = 1 } catch { Write-PBLog "Lixeira: $($_.Exception.Message)" -Level Warn }
            }
        }
        else {
            $files = Get-PBTargetFiles $t
            $recent = [int]$script:PBCleanupRecent
            $failed = 0
            foreach ($f in $files) {
                if (Test-PBDryRun) { $freed += $f.Length; $n++; continue }
                try { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction Stop; $freed += $f.Length; $n++ } catch { $failed++ }   # em uso/sem permissão: ignora
            }
            if (Test-PBDryRun) { Write-PBLog ("SIMULAÇÃO > removeria {0} arquivo(s), {1}" -f $n, (Format-PBBytes $freed)) -Level Sim }
            else {
                # remove pastas vazias remanescentes (sem tocar na raiz do alvo)
                foreach ($p in $t.Paths) {
                    if (-not $p -or -not (Test-Path -LiteralPath $p) -or ($t.PSObject.Properties["Filter"] -and $t.Filter)) { continue }
                    Get-ChildItem -LiteralPath $p -Recurse -Force -Directory -ErrorAction SilentlyContinue | Sort-Object { $_.FullName.Length } -Descending | ForEach-Object {
                        if (-not (Get-ChildItem -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue)) { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue }
                    }
                }
                Write-PBLog ("  {0} arquivo(s) removido(s), {1} liberados." -f $n, (Format-PBBytes $freed)) -Level Ok
                if ($recent -gt 0) { Write-PBLog ("  {0} arquivo(s) preservado(s) por terem mudado nas últimas {1} h." -f $recent, $t.MinAgeHours) -Level Info }
                if ($failed -gt 0) {
                    $hint = ""; if (-not (Test-PBAdmin)) { $hint = " Execute o WinTunex como Administrador para tentar de novo." }
                    Write-PBLog ("  {0} arquivo(s) não puderam ser removidos (em uso ou sem permissão).{1}" -f $failed, $hint) -Level Warn
                }
                if ($n -eq 0 -and $recent -eq 0 -and $failed -eq 0) { Write-PBLog "  Nada para remover neste local." -Level Info }
            }
        }
        $totalFreed += $freed

        foreach ($svc in $stopped) { [void](Invoke-PBNative -FilePath "net.exe" -Arguments "start $svc" -Quiet) }
        Add-PBJournal -Action "cleanup" -Target $t.Id -Detail (Format-PBBytes $freed)
    }
    Write-PBProgress -Percent 100 -Text "Concluído"
    $verb = if (Test-PBDryRun) { "Poderia liberar" } else { "Total liberado" }
    Write-PBLog ("{0}: {1}" -f $verb, (Format-PBBytes $totalFreed)) -Level Ok
    return $totalFreed
}

Export-ModuleMember -Function *
