# WinTunex © 2026 Richard Cabanêz. Todos os direitos reservados. Criado e de propriedade de Richard Cabanêz (uso conforme LICENCA.txt).
# Programas de inicialização: lista e liga/desliga pelo mesmo mecanismo do Gerenciador de Tarefas
# (chave StartupApproved). Nada é apagado: desativar é reversível, ativar de novo restaura.

function Get-PBStartupSources {
    return @(
        @{ Name = "Usuário (Run)"; Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"; Approved = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run"; Kind = "Registry" },
        @{ Name = "Todos os usuários (Run)"; Path = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Run"; Approved = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run"; Kind = "Registry" },
        @{ Name = "Todos os usuários (32 bits)"; Path = "HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run"; Approved = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32"; Kind = "Registry" },
        @{ Name = "Pasta Inicializar (usuário)"; Path = [Environment]::GetFolderPath("Startup"); Approved = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder"; Kind = "Folder" },
        @{ Name = "Pasta Inicializar (todos)"; Path = [Environment]::GetFolderPath("CommonStartup"); Approved = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder"; Kind = "Folder" }
    )
}

function Get-PBStartupEnabledState {
    param ([string]$ApprovedPath, [string]$ValueName)
    $v = Get-PBRegValue -Path $ApprovedPath -Name $ValueName
    if (-not $v.Exists -or -not ($v.Value -is [byte[]]) -or $v.Value.Length -lt 1) { return $true }
    return (($v.Value[0] -band 1) -eq 0)   # 02/06 = ativo; 03 = desativado
}

function Get-PBStartupItems {
    if (-not (Test-PBWindows)) { return @() }
    $items = New-Object System.Collections.Generic.List[object]
    foreach ($src in (Get-PBStartupSources)) {
        try {
            if ($src.Kind -eq "Registry") {
                if (-not (Test-Path -LiteralPath $src.Path)) { continue }
                $k = Get-Item -LiteralPath $src.Path -ErrorAction Stop
                foreach ($n in $k.GetValueNames()) {
                    if ([string]::IsNullOrEmpty($n)) { continue }
                    $items.Add([pscustomobject]@{
                            Name = $n; Command = [string]$k.GetValue($n); Source = $src.Name; Approved = $src.Approved; ValueName = $n
                            Enabled = (Get-PBStartupEnabledState -ApprovedPath $src.Approved -ValueName $n)
                        })
                }
            }
            else {
                if (-not $src.Path -or -not (Test-Path -LiteralPath $src.Path)) { continue }
                foreach ($f in (Get-ChildItem -LiteralPath $src.Path -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne "desktop.ini" })) {
                    $items.Add([pscustomobject]@{
                            Name = $f.BaseName; Command = $f.FullName; Source = $src.Name; Approved = $src.Approved; ValueName = $f.Name
                            Enabled = (Get-PBStartupEnabledState -ApprovedPath $src.Approved -ValueName $f.Name)
                        })
                }
            }
        }
        catch { }
    }
    return $items.ToArray()
}

function Set-PBStartupItem {
    param ([Parameter(Mandatory)]$Item, [Parameter(Mandatory)][bool]$Enable)

    $label = if ($Enable) { "Ativando" } else { "Desativando" }
    Write-PBLog "$label na inicialização: $($Item.Name)" -Level Step
    $bytes = New-Object byte[] 12
    if ($Enable) { $bytes[0] = 2 }
    else {
        $bytes[0] = 3
        [Array]::Copy([BitConverter]::GetBytes([DateTime]::UtcNow.ToFileTimeUtc()), 0, $bytes, 4, 8)
    }
    $hex = ($bytes | ForEach-Object { $_.ToString("X2") }) -join ""
    $text = "reg add `"$(ConvertTo-PBRegKeyText $Item.Approved)`" /v `"$($Item.ValueName)`" /t REG_BINARY /d $hex /f"
    if (Test-PBDryRun) { Write-PBLog "SIMULAÇÃO > $text" -Level Sim; return $true }
    Write-PBLog "> $text" -Level Cmd
    try {
        if (-not (Test-Path -LiteralPath $Item.Approved)) { [void](New-Item -Path $Item.Approved -Force) }
        [void](New-ItemProperty -LiteralPath $Item.Approved -Name $Item.ValueName -Value $bytes -PropertyType Binary -Force -ErrorAction Stop)
        Add-PBJournal -Action $(if ($Enable) { "startup-enable" } else { "startup-disable" }) -Target $Item.Name -Detail $Item.Command
        Write-PBLog "OK." -Level Ok
        return $true
    }
    catch {
        Write-PBLog "Falhou: $($_.Exception.Message)" -Level Error
        return $false
    }
}

Export-ModuleMember -Function *
