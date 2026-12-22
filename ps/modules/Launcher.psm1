# WinTunex © 2026 Richard Cabanêz. Todos os direitos reservados. Criado e de propriedade de Richard Cabanêz (uso conforme LICENCA.txt).
# Launcher: catálogo de comandos de manutenção (reparo, rede, disco, Windows Update) que a pessoa pode rodar
# manualmente, um a um ou em sequência, vendo exatamente o que será executado e a saída ao vivo.
# Também executa um comando livre no CMD (modo avançado), sempre registrado no histórico.

function New-PBCmd {
    param ([string]$File, [string]$Arguments = "")
    return @{ File = $File; Args = $Arguments }
}

function Get-PBCommandCatalog {
    $sys = Join-Path $env:SystemRoot "System32"
    $c = New-Object System.Collections.Generic.List[object]

    function Add-Cmd($id, $cat, $name, $desc, $risk, $reboot, $minutes, $cmds) {
        $heavy = @("sfc", "dism_restore", "dism_cleanup", "chkdsk_scan", "power_report", "winget_all") -contains $id
        $c.Add([pscustomobject]@{ Id = $id; Category = $cat; Name = $name; Description = $desc; Risk = $risk; Reboot = $reboot; Minutes = $minutes; Heavy = $heavy; Commands = @($cmds) })
    }

    Add-Cmd "sfc" "Reparo do Windows" "Verificar e reparar arquivos do sistema (SFC)" "Compara os arquivos protegidos do Windows com o cache e restaura os corrompidos." "Seguro" $false 10 @(
        (New-PBCmd "$sys\sfc.exe" "/scannow"))
    Add-Cmd "dism_check" "Reparo do Windows" "DISM: checar a imagem do Windows (rápido)" "Só consulta se a imagem foi marcada como corrompida." "Seguro" $false 1 @(
        (New-PBCmd "$sys\dism.exe" "/Online /Cleanup-Image /CheckHealth"))
    Add-Cmd "dism_restore" "Reparo do Windows" "DISM: escanear e restaurar a imagem do Windows" "Baixa componentes do Windows Update para consertar a imagem. Rode antes do SFC quando ele falha." "Seguro" $false 20 @(
        (New-PBCmd "$sys\dism.exe" "/Online /Cleanup-Image /ScanHealth"),
        (New-PBCmd "$sys\dism.exe" "/Online /Cleanup-Image /RestoreHealth"))
    Add-Cmd "dism_cleanup" "Reparo do Windows" "Limpar componentes antigos (WinSxS)" "Remove versões substituídas de componentes; libera alguns GB após atualizações grandes." "Seguro" $false 10 @(
        (New-PBCmd "$sys\dism.exe" "/Online /Cleanup-Image /StartComponentCleanup"))
    Add-Cmd "chkdsk_scan" "Disco" "Verificar erros do disco do Windows (online)" "Escaneia o volume sem desmontar. Se achar erro, ele é corrigido com 'chkdsk /spotfix' no próximo boot." "Seguro" $false 10 @(
        (New-PBCmd "$sys\chkdsk.exe" "$($env:SystemDrive) /scan"))
    Add-Cmd "trim" "Disco" "Executar TRIM no SSD" "Informa ao SSD quais blocos estão livres; mantém o desempenho de escrita." "Seguro" $false 2 @(
        (New-PBCmd "$sys\WindowsPowerShell\v1.0\powershell.exe" "-NoProfile -Command Optimize-Volume -DriveLetter $($env:SystemDrive.TrimEnd(':')) -ReTrim -Verbose"))

    Add-Cmd "dns_flush" "Rede" "Limpar o cache de DNS" "Resolve sites que não abrem por DNS desatualizado." "Seguro" $false 1 @(
        (New-PBCmd "$sys\ipconfig.exe" "/flushdns"))
    Add-Cmd "ip_renew" "Rede" "Renovar o endereço IP" "Libera e renova o IP do DHCP (a conexão cai por alguns segundos)." "Seguro" $false 1 @(
        (New-PBCmd "$sys\ipconfig.exe" "/release"), (New-PBCmd "$sys\ipconfig.exe" "/renew"))
    Add-Cmd "net_reset" "Rede" "Redefinir pilha de rede (Winsock + TCP/IP)" "Corrige problemas persistentes de conexão. Remove configurações de rede personalizadas; exige reiniciar." "Moderado" $true 1 @(
        (New-PBCmd "$sys\netsh.exe" "winsock reset"), (New-PBCmd "$sys\netsh.exe" "int ip reset"), (New-PBCmd "$sys\ipconfig.exe" "/flushdns"))

    Add-Cmd "wu_reset" "Windows Update" "Redefinir componentes do Windows Update" "Para os serviços, renomeia SoftwareDistribution/catroot2 (o Windows recria) e religa. Corrige updates travados." "Moderado" $false 2 @(
        (New-PBCmd "$sys\net.exe" "stop wuauserv"), (New-PBCmd "$sys\net.exe" "stop bits"), (New-PBCmd "$sys\net.exe" "stop cryptsvc"),
        (New-PBCmd "$sys\cmd.exe" "/c ren `"$($env:SystemRoot)\SoftwareDistribution`" SoftwareDistribution.wintunex.bak"),
        (New-PBCmd "$sys\cmd.exe" "/c ren `"$($env:SystemRoot)\System32\catroot2`" catroot2.wintunex.bak"),
        (New-PBCmd "$sys\net.exe" "start cryptsvc"), (New-PBCmd "$sys\net.exe" "start bits"), (New-PBCmd "$sys\net.exe" "start wuauserv"))

    Add-Cmd "dism_analyze" "Reparo do Windows" "DISM: analisar o tamanho do WinSxS" "Só consulta quanto espaço os componentes antigos ocupam e se vale limpar. Não altera nada." "Seguro" $false 2 @(
        (New-PBCmd "$sys\dism.exe" "/Online /Cleanup-Image /AnalyzeComponentStore"))
    Add-Cmd "ping_test" "Rede" "Teste de latência (ping 1.1.1.1 x10)" "Mede latência e perda de pacotes até a Cloudflare; bom para comparar antes/depois de trocar o DNS ou o Wi-Fi." "Seguro" $false 1 @(
        (New-PBCmd "$sys\PING.EXE" "-n 10 1.1.1.1"))
    Add-Cmd "winget_list" "Atualizações" "Programas com atualização disponível (winget)" "Lista o que tem versão nova, sem instalar nada. Requer o winget (App Installer)." "Seguro" $false 1 @(
        (New-PBCmd "winget.exe" "upgrade --accept-source-agreements"))
    Add-Cmd "winget_all" "Atualizações" "Atualizar todos os programas (winget)" "Baixa e instala as versões novas dos programas instalados. Usa rede e disco; pode fechar apps em uso." "Moderado" $false 15 @(
        (New-PBCmd "winget.exe" "upgrade --all --silent --accept-source-agreements --accept-package-agreements"))
    Add-Cmd "nvidia_smi" "GPU" "NVIDIA: temperatura, consumo, clocks e VRAM (nvidia-smi)" "Lê os sensores da placa NVIDIA agora. Só consulta; precisa do driver NVIDIA instalado." "Seguro" $false 1 @(
        (New-PBCmd "nvidia-smi.exe" "--query-gpu=name,driver_version,temperature.gpu,power.draw,power.limit,clocks.gr,clocks.mem,utilization.gpu,memory.used,memory.total --format=csv"))
    Add-Cmd "icon_cache" "Interface" "Reconstruir o cache de ícones" "Corrige ícones em branco ou errados." "Seguro" $false 1 @(
        (New-PBCmd "$sys\ie4uinit.exe" "-show"))
    Add-Cmd "power_report" "Diagnóstico" "Relatório de energia (powercfg /energy)" "Observa o PC por 60 s e gera um HTML com problemas de energia e drivers." "Seguro" $false 2 @(
        (New-PBCmd "$sys\powercfg.exe" "/energy /output `"$([Environment]::GetFolderPath('Desktop'))\wintunex-energia.html`" /duration 60"))
    Add-Cmd "battery_report" "Diagnóstico" "Relatório da bateria" "Gera um HTML com ciclos e desgaste da bateria (notebooks)." "Seguro" $false 1 @(
        (New-PBCmd "$sys\powercfg.exe" "/batteryreport /output `"$([Environment]::GetFolderPath('Desktop'))\wintunex-bateria.html`""))
    Add-Cmd "sysinfo" "Diagnóstico" "Informações do sistema (systeminfo)" "Lista versão do Windows, hotfixes, hardware e rede." "Seguro" $false 1 @(
        (New-PBCmd "$sys\systeminfo.exe" ""))

    return $c.ToArray()
}

function Get-PBCommandText {
    param ([Parameter(Mandatory)]$Entry)
    return (($Entry.Commands | ForEach-Object { if ($_.Args) { "$(Split-Path -Leaf $_.File) $($_.Args)" } else { Split-Path -Leaf $_.File } }) -join "`n")
}

function Invoke-PBCommandEntry {
    param ([Parameter(Mandatory)][string]$Id)
    $e = Get-PBCommandCatalog | Where-Object { $_.Id -eq $Id } | Select-Object -First 1
    if ($null -eq $e) { Write-PBLog "Comando desconhecido: $Id" -Level Error; return $false }

    Write-PBLog "=== $($e.Name) ===" -Level Step
    Write-PBLog $e.Description -Level Info
    if ($e.Heavy) { Write-PBLog "Comando pesado: usa bastante disco/CPU por alguns minutos. Ele roda com prioridade baixa para o PC continuar utilizável; você pode cancelar a qualquer momento." -Level Info }
    elseif ($e.Minutes -gt 2) { Write-PBLog "Pode levar cerca de $($e.Minutes) min. Você pode cancelar a qualquer momento." -Level Info }

    $ok = $true
    $i = 0
    foreach ($cmd in $e.Commands) {
        $i++
        Write-PBProgress -Percent ([int](100 * ($i - 1) / $e.Commands.Count)) -Text $e.Name
        $code = Invoke-PBNative -FilePath $cmd.File -Arguments $cmd.Args
        if ($code -ne 0) {
            Write-PBLog "Código de saída $code." -Level Warn
            # SFC/DISM/chkdsk usam códigos diferentes de 0 para 'encontrou problemas'; não interrompe a sequência.
            $ok = $false
        }
    }
    Write-PBProgress -Percent 100 -Text "Concluído"
    if ($e.Reboot) { Write-PBLog "Reinicie o PC para concluir." -Level Warn }
    Add-PBJournal -Action "command" -Target $e.Id -Detail $e.Name -Result $(if ($ok) { "ok" } else { "exit!=0" })
    if ($ok) { Write-PBLog "Concluído: $($e.Name)" -Level Ok } else { Write-PBLog "Concluído com avisos: $($e.Name)" -Level Warn }
    return $ok
}

function Invoke-PBCustomCommand {
    # Executa uma linha no CMD (modo avançado). Fica registrada no histórico.
    param ([Parameter(Mandatory)][string]$CommandLine)
    $line = $CommandLine.Trim()
    if (-not $line) { return 0 }
    if (-not (Get-PBPolicy).allowCustomCommands) { Write-PBLog "Comandos personalizados estão bloqueados pela política da empresa." -Level Warn; return 1 }
    Write-PBLog "Comando personalizado (CMD): $line" -Level Step
    Add-PBJournal -Action "custom-command" -Target "cmd" -Detail $line
    return (Invoke-PBNative -FilePath (Join-Path $env:SystemRoot "System32\cmd.exe") -Arguments "/c $line" -TimeoutSeconds 600)
}

Export-ModuleMember -Function *
