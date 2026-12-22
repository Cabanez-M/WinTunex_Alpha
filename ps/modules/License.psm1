# Autoria, licença, política corporativa e integridade do WinTunex.
#
# O que isto é (e o que não é):
#   - Marca/autoria: Richard Cabanêz, todos os direitos reservados (rodapé, relatórios, cabeçalhos, tela Sobre).
#   - Licença: arquivo .lic com assinatura digital RSA-3072 (SHA-256). O app só TEM a chave pública; a privada fica
#     com o emissor (tools do pacote WinTunex-Emissor). Sem licença válida, o app roda em AVALIAÇÃO e, passado o prazo,
#     fica em modo somente simulação (analisa e mostra comandos, mas não altera o sistema).
#   - Integridade: manifesto assinado com os hashes dos arquivos; detecta arquivo alterado/injetado.
#   - Política corporativa: policy.json (bloqueia ajustes/comandos livres/downloads e pode impor modo somente leitura).
#   Limite honesto: o WinTunex é um script. Quem tem o código e vontade pode remover estas verificações. Elas dissuadem
#   uso casual, dão rastreabilidade (cada cópia tem um ID) e provam autoria; a proteção real é o contrato/licença e o
#   registro de autoria (ver PUBLICAR-E-VENDER.md, no pacote do emissor).

$script:PBEvalDefaultDays = 30

# ---------------------------------------------------------------------------------------------------------------------
# Build / marca
# ---------------------------------------------------------------------------------------------------------------------
function Get-PBBuildInfo {
    # build.json (gerado pelo emissor em cada cópia): Customer, CopyId, Kind (teste|release), EvalDays, Created.
    $o = $null
    try { $o = Read-PBJson -Path (Join-Path (Get-PBRoot) "build.json") } catch { }
    $r = [ordered]@{ Customer = ""; CopyId = ""; Kind = "dev"; EvalDays = $script:PBEvalDefaultDays; Created = "" }
    if ($null -ne $o) {
        foreach ($k in @("Customer", "CopyId", "Kind", "Created")) { if ($null -ne $o.PSObject.Properties[$k]) { $r[$k] = [string]$o.$k } }
        if ($null -ne $o.PSObject.Properties["EvalDays"]) { try { $r.EvalDays = [int]$o.EvalDays } catch { } }
    }
    return [pscustomobject]$r
}

function Get-PBBrandLine {
    $b = Get-PBBrand
    $bi = Get-PBBuildInfo
    $l = $b.Line
    if ($bi.CopyId) { $l += " · cópia " + $bi.CopyId }
    return $l
}

# ---------------------------------------------------------------------------------------------------------------------
# Assinatura digital (RSA / SHA-256). Só a chave pública acompanha o app.
# ---------------------------------------------------------------------------------------------------------------------
function Get-PBPublicKey {
    $p = Join-Path $PSScriptRoot "license.pub.xml"
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    try { $x = [System.IO.File]::ReadAllText($p).Trim(); if ($x -match "<RSAKeyValue>") { return $x } } catch { }
    return $null
}

function Test-PBSignature {
    param ([byte[]]$Data, [string]$SignatureBase64, [string]$PublicKeyXml)
    $rsa = $null
    try {
        $rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider
        $rsa.FromXmlString($PublicKeyXml)
        $sig = [Convert]::FromBase64String($SignatureBase64.Trim())
        return [bool]$rsa.VerifyData($Data, "SHA256", $sig)
    }
    catch { return $false }
    finally { if ($null -ne $rsa) { $rsa.Dispose() } }
}

# ---------------------------------------------------------------------------------------------------------------------
# Licença
# ---------------------------------------------------------------------------------------------------------------------
function Get-PBLicensePaths {
    $list = @()
    if ($env:ProgramData) { $list += (Join-Path $env:ProgramData "WinTunex\license.lic") }
    $list += (Join-Path (Get-PBDataPath) "license.lic")
    $list += (Join-Path (Get-PBRoot) "license.lic")
    return $list
}

function Read-PBLicenseFile {
    # Devolve @{ Ok; Reason; Payload } para um arquivo .lic.
    param ([string]$Path)
    $pub = Get-PBPublicKey
    if ($null -eq $pub) { return @{ Ok = $false; Reason = "Este build não tem chave de licenciamento." } }
    try {
        $j = [System.IO.File]::ReadAllText($Path) | ConvertFrom-Json
        $bytes = [Convert]::FromBase64String([string]$j.payload)
        if (-not (Test-PBSignature -Data $bytes -SignatureBase64 ([string]$j.signature) -PublicKeyXml $pub)) { return @{ Ok = $false; Reason = "Assinatura inválida: o arquivo foi alterado ou não foi emitido pelo autor." } }
        $p = [System.Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json
        if ([string]$p.product -ne "WinTunex") { return @{ Ok = $false; Reason = "Licença de outro produto." } }
        return @{ Ok = $true; Reason = ""; Payload = $p }
    }
    catch { return @{ Ok = $false; Reason = "Arquivo de licença ilegível." } }
}

function Get-PBLicenseState {
    $s = [ordered]@{ Status = "dev"; Edition = "Desenvolvimento"; Licensee = ""; Seats = 0; Expires = ""; DaysLeft = $null; Id = ""; Features = @(); Message = ""; Lock = $false; Source = "" }
    $pub = Get-PBPublicKey
    $bi = Get-PBBuildInfo
    if ($null -eq $pub) {
        $s.Message = "Build de desenvolvimento/teste interno (sem chave de licenciamento)."
        return [pscustomobject]$s
    }

    $invalidReason = ""
    foreach ($path in (Get-PBLicensePaths)) {
        if (-not (Test-Path -LiteralPath $path)) { continue }
        $r = Read-PBLicenseFile -Path $path
        if (-not $r.Ok) { $invalidReason = $r.Reason; continue }
        $p = $r.Payload
        $s.Licensee = [string]$p.licensee; $s.Edition = [string]$p.edition; $s.Id = [string]$p.id; $s.Source = $path
        try { $s.Seats = [int]$p.seats } catch { }
        $s.Features = @($p.features)
        $exp = $null
        if ($p.expires) { try { $exp = [datetime]::Parse([string]$p.expires, [Globalization.CultureInfo]::InvariantCulture) } catch { } }
        if ($null -ne $exp) {
            $s.Expires = $exp.ToString("yyyy-MM-dd")
            $s.DaysLeft = [int][math]::Floor(($exp.Date - (Get-Date).Date).TotalDays)
            if ($s.DaysLeft -lt 0) { $s.Status = "license-expired"; $s.Lock = $true; $s.Message = "Licença de " + $s.Licensee + " expirou em " + $s.Expires + ". Renove para voltar a aplicar ajustes."; return [pscustomobject]$s }
        }
        $s.Status = "licensed"
        $s.Message = "Licenciado para " + $s.Licensee + $(if ($s.Expires) { " (válida até " + $s.Expires + ")" } else { " (sem expiração)" })
        return [pscustomobject]$s
    }

    # Avaliação: começa na primeira abertura; o relógio não "volta" (guardamos a maior data vista).
    $now = Get-Date
    $start = $null
    try { $v = Get-PBSetting -Name "evalStart"; if ($v) { $start = [datetime]::Parse([string]$v, [Globalization.CultureInfo]::InvariantCulture) } } catch { }
    if ($null -eq $start) { $start = $now; try { Set-PBSetting -Name "evalStart" -Value $now.ToString("s") } catch { } }
    $seen = $now
    try { $v2 = Get-PBSetting -Name "evalLastSeen"; if ($v2) { $d = [datetime]::Parse([string]$v2, [Globalization.CultureInfo]::InvariantCulture); if ($d -gt $seen) { $seen = $d } } } catch { }
    try { if ($now -ge $seen) { Set-PBSetting -Name "evalLastSeen" -Value $now.ToString("s") } } catch { }
    $days = [int]$bi.EvalDays
    $left = [int][math]::Ceiling($days - ($seen - $start).TotalDays)
    $s.Edition = "Avaliação"; $s.DaysLeft = $left; $s.Expires = $start.AddDays($days).ToString("yyyy-MM-dd")
    if ($left -gt 0) { $s.Status = "eval"; $s.Message = "Avaliação gratuita: " + $left + " dia(s) restante(s). Uso comercial exige licença." }
    else { $s.Status = "eval-expired"; $s.Lock = $true; $s.Message = "A avaliação terminou. O WinTunex continua analisando e simulando, mas só aplica ajustes com uma licença válida." }
    if ($invalidReason) { $s.Message += " (Licença encontrada, mas rejeitada: " + $invalidReason + ")" }
    return [pscustomobject]$s
}

function Initialize-PBLicense {
    # Chamar uma vez ao iniciar (janela, console, agente). Trava em "somente simulação" quando necessário.
    $s = Get-PBLicenseState
    $pol = Get-PBPolicy
    $lock = [bool]$s.Lock -or [bool]$pol.readOnly
    $global:PBLocked = $lock
    if ($lock) { $global:PBDryRun = $true }
    $script:PBLicenseCache = $s
    return $s
}

function Install-PBLicense {
    param ([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { Write-PBLog "Arquivo não encontrado: $Path" -Level Error; return $false }
    $r = Read-PBLicenseFile -Path $Path
    if (-not $r.Ok) { Write-PBLog ("Licença rejeitada: " + $r.Reason) -Level Error; return $false }
    $dest = Join-Path (Get-PBDataPath) "license.lic"
    if ($env:ProgramData -and (Test-PBAdmin)) {
        try { $pd = Join-Path $env:ProgramData "WinTunex"; if (-not (Test-Path -LiteralPath $pd)) { [void](New-Item -ItemType Directory -Path $pd -Force) }; $dest = Join-Path $pd "license.lic" } catch { }
    }
    Copy-Item -LiteralPath $Path -Destination $dest -Force
    Write-PBLog ("Licença instalada em " + $dest) -Level Ok
    Add-PBJournal -Action "license-install" -Target $dest -Detail ([string]$r.Payload.licensee)
    $st = Initialize-PBLicense
    Write-PBLog $st.Message -Level $(if ($st.Status -eq "licensed") { "Ok" } else { "Warn" })
    return $true
}

# ---------------------------------------------------------------------------------------------------------------------
# Política corporativa (policy.json)
# ---------------------------------------------------------------------------------------------------------------------
function Get-PBPolicy {
    # Locais: %ProgramData%\WinTunex\policy.json (preferido: só administrador altera) e <pasta do app>\policy.json.
    $p = [ordered]@{ Present = $false; Source = ""; readOnly = $false; blockedTweaks = @(); blockedRisk = @(); allowCustomCommands = $true; allowDownloads = $true; blockOnTamper = $false; message = "" }
    $cands = @(); if ($env:ProgramData) { $cands += (Join-Path $env:ProgramData "WinTunex\policy.json") }; $cands += (Join-Path (Get-PBRoot) "policy.json")
    foreach ($c in $cands) {
        if (-not (Test-Path -LiteralPath $c)) { continue }
        try {
            $j = [System.IO.File]::ReadAllText($c) | ConvertFrom-Json
            $p.Present = $true; $p.Source = $c
            foreach ($k in @("readOnly", "allowCustomCommands", "allowDownloads", "blockOnTamper")) { if ($null -ne $j.PSObject.Properties[$k]) { $p[$k] = [bool]$j.$k } }
            foreach ($k in @("blockedTweaks", "blockedRisk")) { if ($null -ne $j.PSObject.Properties[$k]) { $p[$k] = @($j.$k | ForEach-Object { [string]$_ }) } }
            if ($null -ne $j.PSObject.Properties["message"]) { $p.message = [string]$j.message }
            break
        }
        catch { Write-PBLog ("policy.json ilegível em " + $c + ": política ignorada.") -Level Warn }
    }
    return [pscustomobject]$p
}

function Get-PBPolicyBlockReason {
    # Texto do motivo se a política da empresa bloqueia este ajuste; vazio se liberado.
    param ($Tweak)
    $pol = Get-PBPolicy
    if (-not $pol.Present) { return "" }
    if (@($pol.blockedTweaks) -contains $Tweak.Id) { return "ajuste bloqueado pela política da empresa" }
    if (@($pol.blockedRisk) -contains $Tweak.Risk) { return ("ajustes de risco '" + $Tweak.Risk + "' bloqueados pela política da empresa") }
    return ""
}

# ---------------------------------------------------------------------------------------------------------------------
# Integridade (manifest.json + manifest.sig)
# ---------------------------------------------------------------------------------------------------------------------
function Test-PBIntegrity {
    <#
    Status: ok | modified | unsigned (sem manifesto: build de teste) | badsig (manifesto adulterado) | nokey
    Detecta arquivo alterado, ausente ou .ps1/.psm1 extra injetado. Não impede nada sozinho (ver policy blockOnTamper).
    #>
    $root = Get-PBRoot
    $r = [ordered]@{ Status = "unsigned"; Modified = @(); Missing = @(); Extra = @(); Checked = 0; Message = "" }
    $mf = Join-Path $root "manifest.json"; $sg = Join-Path $root "manifest.sig"
    $pub = Get-PBPublicKey
    if ($null -eq $pub) { $r.Status = "nokey"; $r.Message = "Build sem chave: integridade não verificada (desenvolvimento)."; return [pscustomobject]$r }
    if (-not (Test-Path -LiteralPath $mf) -or -not (Test-Path -LiteralPath $sg)) { $r.Message = "Cópia sem manifesto assinado (build de teste)."; return [pscustomobject]$r }
    $bytes = [System.IO.File]::ReadAllBytes($mf)
    if (-not (Test-PBSignature -Data $bytes -SignatureBase64 ([System.IO.File]::ReadAllText($sg)) -PublicKeyXml $pub)) {
        $r.Status = "badsig"; $r.Message = "O manifesto de integridade foi alterado ou não foi emitido pelo autor."; return [pscustomobject]$r
    }
    $m = [System.Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json
    $known = @{}
    foreach ($pr in $m.files.PSObject.Properties) {
        $known[$pr.Name.ToLower()] = $true
        $full = Join-Path $root ($pr.Name -replace "/", [string][System.IO.Path]::DirectorySeparatorChar)
        $r.Checked++
        if (-not (Test-Path -LiteralPath $full)) { $r.Missing += $pr.Name; continue }
        $h = (Get-FileHash -LiteralPath $full -Algorithm SHA256).Hash
        if ($h -ne [string]$pr.Value) { $r.Modified += $pr.Name }
    }
    foreach ($f in (Get-ChildItem -LiteralPath $root -Recurse -File -Include *.ps1, *.psm1, *.psd1, *.cmd, *.xaml -ErrorAction SilentlyContinue)) {
        $rel = ($f.FullName.Substring($root.Length).TrimStart("\", "/") -replace "\\", "/")
        if (-not $known.ContainsKey($rel.ToLower())) { $r.Extra += $rel }
    }
    if (@($r.Modified).Count -gt 0 -or @($r.Missing).Count -gt 0 -or @($r.Extra).Count -gt 0) {
        $r.Status = "modified"; $r.Message = ("Arquivos alterados: {0}, ausentes: {1}, extras: {2}." -f @($r.Modified).Count, @($r.Missing).Count, @($r.Extra).Count)
    }
    else { $r.Status = "ok"; $r.Message = ("Integridade confirmada ({0} arquivos assinados pelo autor)." -f $r.Checked) }
    return [pscustomobject]$r
}

function Test-PBMicrosoftSigned {
    # Confirma que um executável baixado (ex.: RAMMap) tem assinatura Authenticode válida da Microsoft.
    param ([Parameter(Mandatory)][string]$Path)
    try {
        $sig = Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop
        if ($sig.Status -ne "Valid") { return $false }
        return ([string]$sig.SignerCertificate.Subject -match "O=Microsoft Corporation")
    }
    catch { return $false }
}

Export-ModuleMember -Function *
