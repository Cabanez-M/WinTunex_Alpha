# WinTunex © 2026 Richard Cabanêz. Todos os direitos reservados. Criado e de propriedade de Richard Cabanêz (uso conforme LICENCA.txt).
# Relatórios HTML/JSON (para guardar, comparar ou enviar a quem dá suporte).

function ConvertTo-PBHtml {
    param ($Text)
    return [System.Net.WebUtility]::HtmlEncode([string]$Text)
}

function New-PBReport {
    param ([string]$Directory = "", [switch]$Open, [switch]$SkipStability)

    if (-not $Directory) { $Directory = Get-PBSubPath "reports" }
    if (-not (Test-Path -LiteralPath $Directory)) { [void](New-Item -ItemType Directory -Path $Directory -Force) }
    $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
    $htmlPath = Join-Path $Directory "wintunex-$stamp.html"
    $jsonPath = Join-Path $Directory "wintunex-$stamp.json"

    Write-PBLog "Gerando relatório..." -Level Step
    $sys = Get-PBSystemSummary
    $checks = @(Get-PBHealthChecks -Fast:$SkipStability)
    $score = Get-PBHealthScore $checks
    $gpus = @(Get-PBGpuInfo)
    $stab = $null
    if (-not $SkipStability) { $stab = Get-PBStabilityReport -Days 30 }
    $mem = Get-PBMemoryInfo
    $startup = @(Get-PBStartupItems)
    $store = Get-PBBackupStore
    $applied = @(Get-PBTweakCatalog | Where-Object { $store.Contains($_.Id) })
    $journal = @(Get-PBJournal -Last 40)

    $h = New-Object System.Text.StringBuilder
    [void]$h.AppendLine('<!doctype html><html lang="pt-BR"><head><meta charset="utf-8"><title>Relatório WinTunex</title>')
    [void]$h.AppendLine('<style>body{font-family:Segoe UI,Arial,sans-serif;background:#0f1218;color:#e6e9ef;margin:0;padding:32px;max-width:980px;margin:auto}h1{margin:0 0 4px}h2{margin-top:32px;border-bottom:1px solid #2a3140;padding-bottom:6px}table{border-collapse:collapse;width:100%;font-size:14px}td,th{padding:6px 10px;border-bottom:1px solid #222a38;text-align:left;vertical-align:top}.ok{color:#4ade80}.warn{color:#fbbf24}.bad{color:#f87171}.info{color:#93c5fd}.score{font-size:44px;font-weight:700}.muted{color:#8b95a7}code{background:#1a2030;padding:1px 5px;border-radius:4px}</style></head><body>')
    [void]$h.AppendLine("<h1>WinTunex — Relatório</h1><div class='muted'>$(Get-Date -Format 'dd/MM/yyyy HH:mm') · $(ConvertTo-PBHtml $sys.Computer) · build $(Get-PBBuild)</div>")
    [void]$h.AppendLine("<h2>Nota de saúde</h2><div class='score'>$($score.Score)/100 <span class='muted' style='font-size:18px'>$($score.Grade)</span></div>")
    [void]$h.AppendLine("<p class='muted'>Nota = 100 menos os pontos descontados ($($score.Lost)), cada um vindo de uma medição deste PC. Avalia saúde e manutenção do Windows; não mede FPS. Itens medidos: $($score.Measured).</p>")
    if (@($score.Breakdown).Count -gt 0) {
        [void]$h.AppendLine("<table><tr><th>Pontos</th><th>Item</th><th>Motivo medido</th></tr>")
        foreach ($b in @($score.Breakdown)) { [void]$h.AppendLine("<tr><td>-$($b.Lost)</td><td>$(ConvertTo-PBHtml $b.Name)</td><td>$(ConvertTo-PBHtml $b.Detail)</td></tr>") }
        [void]$h.AppendLine("</table>")
    }
    if (@($score.Unmeasured).Count -gt 0) { [void]$h.AppendLine("<p class='muted'>Não medidos (não contam na nota): $(ConvertTo-PBHtml (@($score.Unmeasured) -join ', '))</p>") }

    [void]$h.AppendLine("<h2>Sistema</h2><table>")
    foreach ($row in @(@("Windows", "$($sys.OS) — $($sys.Build)"), @("Processador", "$($sys.CPU) — $($sys.Cores)"), @("Memória", "$($sys.RamGB) GB (em uso $($mem.UsedPercent)%)"), @("Ligado há", $sys.Uptime))) {
        [void]$h.AppendLine("<tr><th>$(ConvertTo-PBHtml $row[0])</th><td>$(ConvertTo-PBHtml $row[1])</td></tr>")
    }
    foreach ($g in $gpus) { [void]$h.AppendLine("<tr><th>GPU</th><td>$(ConvertTo-PBHtml $g.Name) — driver $(ConvertTo-PBHtml $g.DriverVersion) ($(ConvertTo-PBHtml $g.DriverDate)) — $(ConvertTo-PBHtml $g.Resolution)</td></tr>") }
    [void]$h.AppendLine("<tr><th>HAGS</th><td>$(ConvertTo-PBHtml (Get-PBHagsState))</td></tr></table>")

    [void]$h.AppendLine("<h2>Verificações</h2><table>")
    foreach ($x in $checks) { [void]$h.AppendLine("<tr><td class='$($x.Status)'>●</td><th>$(ConvertTo-PBHtml $x.Name)</th><td>$(ConvertTo-PBHtml $x.Detail)</td></tr>") }
    [void]$h.AppendLine("</table>")

    if ($null -ne $stab) {
        [void]$h.AppendLine("<h2>Estabilidade (30 dias)</h2><ul>")
        foreach ($f in $stab.Findings) { [void]$h.AppendLine("<li>$(ConvertTo-PBHtml $f)</li>") }
        [void]$h.AppendLine("</ul><table><tr><th>Quando</th><th>Tipo</th><th>ID</th><th>Mensagem</th></tr>")
        foreach ($e in ($stab.Events | Select-Object -First 25)) { [void]$h.AppendLine("<tr><td>$($e.Time.ToString('dd/MM HH:mm'))</td><td>$(ConvertTo-PBHtml $e.Kind)</td><td>$($e.Id)</td><td>$(ConvertTo-PBHtml $e.Message)</td></tr>") }
        [void]$h.AppendLine("</table>")
    }

    [void]$h.AppendLine("<h2>Ajustes aplicados pelo WinTunex</h2>")
    if ($applied.Count -eq 0) { [void]$h.AppendLine("<p class='muted'>Nenhum. O Windows está com os padrões.</p>") }
    else { [void]$h.AppendLine("<table>"); foreach ($t in $applied) { [void]$h.AppendLine("<tr><th>$(ConvertTo-PBHtml $t.Name)</th><td>$(ConvertTo-PBHtml $t.Category) · $(ConvertTo-PBHtml $t.Risk)</td><td class='muted'>desde $(ConvertTo-PBHtml $store[$t.Id].time)</td></tr>") }; [void]$h.AppendLine("</table>") }

    [void]$h.AppendLine("<h2>Inicialização</h2><table>")
    foreach ($s in $startup) { $cls = if ($s.Enabled) { "ok" } else { "muted" }; $lbl = if ($s.Enabled) { "ativo" } else { "desativado" }; [void]$h.AppendLine("<tr><td class='$cls'>$lbl</td><th>$(ConvertTo-PBHtml $s.Name)</th><td class='muted'><code>$(ConvertTo-PBHtml $s.Command)</code></td></tr>") }
    [void]$h.AppendLine("</table><h2>Últimas ações</h2><table>")
    foreach ($j in $journal) { [void]$h.AppendLine("<tr><td>$(ConvertTo-PBHtml $j.time)</td><th>$(ConvertTo-PBHtml $j.action)</th><td>$(ConvertTo-PBHtml $j.target) $(ConvertTo-PBHtml $j.detail)</td></tr>") }
    [void]$h.AppendLine("</table><p class='muted' style='margin-top:28px'>$(ConvertTo-PBHtml (Get-PBBrandLine))</p></body></html>")

    [System.IO.File]::WriteAllText($htmlPath, $h.ToString(), (New-Object System.Text.UTF8Encoding($true)))

    $data = [ordered]@{
        build = (Get-PBBuild); generated = (Get-Date).ToString("s"); system = $sys; score = $score; checks = $checks
        gpus = $gpus; hags = (Get-PBHagsState); stability = $stab; appliedTweaks = @($applied | ForEach-Object { $_.Id }); startup = $startup
    }
    Save-PBJson -Path $jsonPath -Data $data
    Write-PBLog "Relatório salvo: $htmlPath" -Level Ok
    Add-PBJournal -Action "report" -Target $htmlPath
    if ($Open -and -not (Test-PBDryRun)) { try { Start-Process $htmlPath } catch { } }
    return $htmlPath
}

function Export-PBSupportBundle {
    <#
    Gera um .zip para enviar a quem está dando suporte/teste: sistema, GPU reconhecida, discos, diário de ações e logs.
    Nome de usuário e do computador são trocados por marcadores. Nada é enviado: o arquivo só é criado na pasta de relatórios.
    #>
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("wintunex-suporte-" + [guid]::NewGuid().ToString("N").Substring(0, 8))
    [void](New-Item -ItemType Directory -Path $tmp -Force)
    $user = [string]$env:USERNAME; $pc = [string]$env:COMPUTERNAME
    $scrub = {
        param ([string]$s)
        if ($null -eq $s) { return "" }
        if ($user.Length -gt 1) { $s = $s -replace [regex]::Escape($user), "<usuario>" }
        if ($pc.Length -gt 1) { $s = $s -replace [regex]::Escape($pc), "<computador>" }
        return $s
    }
    try {
        Write-PBLog "Gerando pacote de suporte" -Level Step
        $sum = Get-PBSystemSummary
        $licT = ""; $intT = ""; try { $licT = (Get-PBLicenseState).Message; $intT = (Test-PBIntegrity).Message } catch { }
        $lines = @((Get-PBBrandLine), "WinTunex build " + (Get-PBBuild), ("Gerado em " + (Get-Date -Format "yyyy-MM-dd HH:mm")), "Administrador: " + (Test-PBAdmin), "PowerShell: " + $PSVersionTable.PSVersion, "")
        $lines += "Licença: " + $licT
        $lines += "Integridade: " + $intT
        $lines += "Sistema: " + $sum.OS + " " + $sum.Build
        $lines += "CPU: " + $sum.CPU + " | " + $sum.Cores
        $lines += "RAM: " + $sum.RamGB + " GB | Uptime: " + $sum.Uptime
        try {
            foreach ($g in @(Get-PBGpuInfo)) {
                $a = Get-PBGpuAdvice -Gpu $g
                $lines += ("GPU: {0} | driver {1} | reconhecida: {2} | família: {3}" -f $g.Name, $g.DriverVersion, $a.Known, $a.FamilyName)
            }
        }
        catch { $lines += "GPU: erro ao ler (" + $_.Exception.Message + ")" }
        try {
            foreach ($v in @(Get-PBVolumes)) { $lines += ("Disco {0}: {1} | {2} | {3} {4}" -f $v.Letter, $v.Media, $v.FileSystem, $v.Bus, $v.Model) }
            $lines += "TRIM ativo: " + (Get-PBTrimStatus)
        }
        catch { }
        try { $m = Get-PBMemoryInfo; $lines += ("Memória: {0}% em uso, livre {1}, standby {2}" -f $m.UsedPercent, (Format-PBBytes $m.FreeBytes), (Format-PBBytes $m.StandbyBytes)) } catch { }
        [System.IO.File]::WriteAllText((Join-Path $tmp "sistema.txt"), (& $scrub ($lines -join "`r`n")), (New-Object System.Text.UTF8Encoding($true)))

        $data = Get-PBDataPath
        foreach ($f in @("journal.json", "settings.json")) {
            $src = Join-Path $data $f
            if (Test-Path -LiteralPath $src) { [System.IO.File]::WriteAllText((Join-Path $tmp $f), (& $scrub ([System.IO.File]::ReadAllText($src))), (New-Object System.Text.UTF8Encoding($true))) }
        }
        $logDir = Join-Path $data "logs"
        if (Test-Path -LiteralPath $logDir) {
            $dest = Join-Path $tmp "logs"; [void](New-Item -ItemType Directory -Path $dest -Force)
            foreach ($lf in (Get-ChildItem -LiteralPath $logDir -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 5)) {
                [System.IO.File]::WriteAllText((Join-Path $dest $lf.Name), (& $scrub ([System.IO.File]::ReadAllText($lf.FullName))), (New-Object System.Text.UTF8Encoding($true)))
            }
        }
        $out = Join-Path (Get-PBSubPath "reports") ("WinTunex-suporte-{0}.zip" -f (Get-Date -Format "yyyyMMdd-HHmm"))
        if (Test-Path -LiteralPath $out) { Remove-Item -LiteralPath $out -Force }
        Compress-Archive -Path (Join-Path $tmp "*") -DestinationPath $out -Force
        Write-PBLog ("Pacote criado: " + $out) -Level Ok
        Write-PBLog "Ele não contém senhas nem arquivos pessoais; usuário e nome do PC foram ocultados. Envie este .zip a quem pediu." -Level Info
        Add-PBJournal -Action "support-bundle" -Target $out
        return $out
    }
    finally { try { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue } catch { } }
}

Export-ModuleMember -Function *
