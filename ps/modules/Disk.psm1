# WinTunex © 2026 Richard Cabanêz. Todos os direitos reservados. Criado e de propriedade de Richard Cabanêz (uso conforme LICENCA.txt).
# Discos: identifica SSD/HDD por volume e otimiza do jeito certo para cada tipo.
#   SSD/NVMe: "otimizar" = TRIM (retrim). O SSD NÃO é desfragmentado: reorganizar arquivos só gasta ciclos de escrita
#             e não ajuda, porque o acesso aleatório é igualmente rápido em qualquer posição.
#   HDD:      desfragmentação tradicional (defrag /O), que realmente reduz o tempo de busca.
# Usa o defrag.exe do próprio Windows (o mesmo "Otimizar Unidades"), com prioridade baixa por padrão.

function Get-PBVolumes {
    if (-not (Test-PBWindows)) { return @() }
    $phys = @{}
    try { foreach ($pd in (Get-PhysicalDisk -ErrorAction Stop)) { $phys[[string]$pd.DeviceId] = $pd } } catch { }
    $list = @()
    try {
        foreach ($v in (Get-Volume -ErrorAction Stop | Where-Object { $_.DriveType -eq "Fixed" -and $_.DriveLetter })) {
            $media = "Desconhecido"; $bus = ""; $model = ""; $dn = -1
            try {
                $part = Get-Partition -DriveLetter $v.DriveLetter -ErrorAction Stop | Select-Object -First 1
                $dn = [int]$part.DiskNumber
                $pd = $phys[[string]$part.DiskNumber]
                if ($null -ne $pd) {
                    $model = [string]$pd.FriendlyName; $bus = [string]$pd.BusType; $media = [string]$pd.MediaType
                    if ($bus -eq "NVMe") { $media = "SSD" }
                }
            }
            catch { }
            if ($media -notin @("SSD", "HDD")) { $media = "Desconhecido" }
            $list += [pscustomobject]@{
                Letter = [string]$v.DriveLetter; Label = [string]$v.FileSystemLabel; FileSystem = [string]$v.FileSystem
                Media = $media; Bus = $bus; Model = $model; SizeBytes = [double]$v.Size; FreeBytes = [double]$v.SizeRemaining; DiskNumber = $dn
            }
        }
    }
    catch { }
    return $list
}

function Get-PBTrimStatus {
    # $true = TRIM ativo; $false = desativado; $null = não foi possível ler.
    if (-not (Test-PBWindows)) { return $null }
    try {
        $out = (& fsutil.exe behavior query DisableDeleteNotify 2>&1 | Out-String)
        if ($out -match "NTFS\s+DisableDeleteNotify\s*=\s*(\d)") { return ($Matches[1] -eq "0") }
        if ($out -match "DisableDeleteNotify\s*=\s*(\d)") { return ($Matches[1] -eq "0") }
    }
    catch { }
    return $null
}

function Enable-PBTrim {
    Write-PBLog "Ativar o TRIM do Windows" -Level Step
    if ((Get-PBTrimStatus) -eq $true) { Write-PBLog "O TRIM já está ativo." -Level Ok; return $true }
    $code = Invoke-PBNative -FilePath (Join-Path $env:SystemRoot "System32\fsutil.exe") -Arguments "behavior set DisableDeleteNotify 0" -Quiet
    Add-PBJournal -Action "trim" -Target "enable" -Detail ("codigo " + $code)
    return ($code -eq 0)
}

function Invoke-PBDiskOptimize {
    param ([string[]]$Letters = @())

    Write-PBLog "Otimização de discos" -Level Step
    $vols = @(Get-PBVolumes)
    if ($Letters.Count -gt 0) { $vols = @($vols | Where-Object { $Letters -contains $_.Letter }) }
    if ($vols.Count -eq 0) { Write-PBLog "Nenhum volume encontrado para otimizar." -Level Warn; return }

    $trim = Get-PBTrimStatus
    if ($trim -eq $false) { Write-PBLog "O TRIM está DESATIVADO no Windows. Ative-o na página Discos antes de otimizar o SSD." -Level Warn }

    $defrag = Join-Path $env:SystemRoot "System32\defrag.exe"
    $i = 0
    foreach ($v in $vols) {
        $i++
        Write-PBProgress -Percent ([int](100 * ($i - 1) / $vols.Count)) -Text ("Unidade " + $v.Letter + ":")
        $drive = $v.Letter + ":"
        if ($v.Media -eq "SSD") {
            Write-PBLog ("{0} é SSD ({1}): enviando TRIM (retrim). Não desfragmenta, para não gastar ciclos de escrita." -f $drive, $v.Model) -Level Info
            $args1 = "$drive /L /U /V"
        }
        elseif ($v.Media -eq "HDD") {
            Write-PBLog ("{0} é HDD ({1}): desfragmentando (pode levar de minutos a horas; roda com prioridade baixa)." -f $drive, $v.Model) -Level Info
            $args1 = "$drive /O /U /V"
        }
        else {
            Write-PBLog ("{0}: tipo de disco não identificado; o Windows escolhe a operação certa (/O)." -f $drive) -Level Info
            $args1 = "$drive /O /U /V"
        }
        $code = Invoke-PBNative -FilePath $defrag -Arguments $args1 -TimeoutSeconds 14400
        if ($code -eq 0) { Write-PBLog "$drive otimizado." -Level Ok }
        else { Write-PBLog "$drive o defrag terminou com código $code (volume em uso, sem suporte ou sem privilégio)." -Level Warn }
        Add-PBJournal -Action "disk-optimize" -Target $drive -Detail ($v.Media + " codigo " + $code)
    }
    Write-PBProgress -Percent 100 -Text "Concluído"
}

Export-ModuleMember -Function *
