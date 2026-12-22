# WinTunex © 2026 Richard Cabanêz. Todos os direitos reservados. Criado e de propriedade de Richard Cabanêz (uso conforme LICENCA.txt).
#requires -Version 5.1
<#
.SYNOPSIS
    WinTunex - janela (WPF). Abra pelo WinTunex.cmd.
.DESCRIPTION
    As páginas são montadas em código; cada botão carrega em .Tag um hashtable (Cmd, Id, ...) e todos chamam
    Invoke-GuiCommand. As ações rodam em outro runspace (a janela não trava); o log, o progresso e os resultados
    voltam por uma fila lida por um DispatcherTimer. Modo simulação: nada é gravado, só mostrado.
#>
[CmdletBinding()]
param (
    [string]$Page = "home"
)

$ErrorActionPreference = "Continue"
$script:Root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)

function Show-StartupMessage {
    param ([string]$Text, [string]$Icon = "Error")
    try { Add-Type -AssemblyName PresentationFramework; [void][System.Windows.MessageBox]::Show($Text, "WinTunex", "OK", $Icon) }
    catch { Write-Host $Text }
}

# --- Módulos ---------------------------------------------------------------------------------------------------
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

$script:ModuleNames = @()
try {
    $script:ModuleNames = @((Import-PowerShellDataFile -LiteralPath (Join-Path $script:Root "modules\Modules.psd1")).Common)
    foreach ($m in $script:ModuleNames) {
        $p = Join-Path $script:Root "modules\$m.psm1"
        if (-not (Test-Path -LiteralPath $p)) { throw "Falta o arquivo modules\$m.psm1. Extraia a pasta inteira do WinTunex." }
        Import-Module $p -Force -DisableNameChecking -Global -ErrorAction Stop
    }
}
catch { Show-StartupMessage "Falha ao carregar os módulos do WinTunex:`n$($_.Exception.Message)"; exit 1 }

# --- Janela ----------------------------------------------------------------------------------------------------
function Import-GuiXaml {
    param ([string]$File)
    [xml]$x = Get-Content -LiteralPath (Join-Path $script:Root ("gui\" + $File)) -Raw -Encoding UTF8
    return [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $x))
}

# Tema novo; se algo nele não carregar nesta versão do Windows, abre com o visual básico em vez de falhar.
$script:ThemeError = ""
try { $script:Window = Import-GuiXaml "MainWindow.xaml" }
catch {
    $script:ThemeError = $_.Exception.Message
    try { $script:Window = Import-GuiXaml "MainWindow.basic.xaml" }
    catch { Show-StartupMessage "Falha ao montar a janela:`n$($_.Exception.Message)"; exit 1 }
}

$script:Ui = @{}
foreach ($n in @("Sidebar", "AdminBadge", "BuildText", "PageTitle", "PageSubtitle", "DryRunToggle", "PageHost", "ProgressBar", "StatusText", "BtnCancel", "BtnCopyLog", "BtnClearLog", "LogBox", "AnimToggle", "GlowLayer", "BtnQuickOptimize", "CopyrightText", "ThemeFuturist", "ThemeClean", "NeonLine", "Toast", "ToastText", "Watermark")) {
    $script:Ui[$n] = $script:Window.FindName($n)
}
$script:Ui.AdminBadge.Text = "Administrador: sim"
$script:Ui.BuildText.Text = "Build " + (Get-PBBuild)

# --- Licença, política e integridade (ver License.psm1) --------------------------------------------------------
$script:License = $null; $script:Integrity = $null
function Update-GuiLicense {
    $script:License = Initialize-PBLicense
    $pol = Get-PBPolicy
    try { $script:Integrity = Test-PBIntegrity } catch { $script:Integrity = $null }
    if ($null -ne $script:Integrity -and $script:Integrity.Status -in @("modified", "badsig") -and $pol.blockOnTamper) { $global:PBLocked = $true; $global:PBDryRun = $true }
    if ($null -ne $script:Ui.CopyrightText) { $script:Ui.CopyrightText.Text = (Get-PBBrandLine) }
    if ($null -ne $script:Ui.Watermark) { $script:Ui.Watermark.Text = (Get-PBBrand).Line }
    $locked = Test-PBLocked
    $script:Ui.DryRunToggle.IsEnabled = (-not $locked)
    if ($locked) { $script:Ui.DryRunToggle.IsChecked = $true }
}
Update-GuiLicense
$iconPath = Join-Path $script:Root "assets\WinTunex.ico"
if (Test-Path -LiteralPath $iconPath) { try { $script:Window.Icon = [Windows.Media.Imaging.BitmapFrame]::Create((New-Object Uri($iconPath))) } catch { } }

# --- Animações: leves, de uma só vez, e desligadas sozinhas quando não compensam --------------------------------
# Padrão: ligadas se o Windows tem "efeitos de animação" ligados e a placa de vídeo tem aceleração (render tier >= 1).
# Só animam Opacity/posição (compostas na GPU) por menos de 1 s ao trocar de página; nada fica animando parado.
$script:RenderTier = 2
try { $script:RenderTier = [int]([Windows.Media.RenderCapability]::Tier -shr 16) } catch { }

function Get-GuiAnimDefault {
    $saved = $null
    try { $saved = Get-PBSetting -Name "animations" -Default $null } catch { }
    if ($null -ne $saved) { return [bool]$saved }
    $ok = ($script:RenderTier -ge 1)
    try { if (-not [Windows.SystemParameters]::ClientAreaAnimation) { $ok = $false } } catch { }
    return $ok
}
$script:AnimOn = Get-GuiAnimDefault

# --- Pincéis e construtores de interface -------------------------------------------------------------------
function New-Brush {
    param ([string]$Hex)
    $b = New-Object Windows.Media.SolidColorBrush ([Windows.Media.ColorConverter]::ConvertFromString($Hex))
    $b.Freeze()
    return $b
}

$script:B = @{}
$pal = @{
    Text = "#F8FAFC"; Muted = "#94A3B8"; Accent = "#38BDF8"; Good = "#10B981"; Warn = "#F59E0B"; Bad = "#EF4444"
    Border = "#1A1A1A"; Cyan = "#7DD3FC"; Magenta = "#E879F9"; White = "#FFFFFF"; Gray = "#CBD5E1"; Violet = "#60A5FA"; Track = "#141414"
}
foreach ($k in $pal.Keys) { $script:B[$k] = (New-Brush $pal[$k]) }

# Fundos translúcidos (pílulas e preenchimento dos gráficos)
$script:BS = @{}
$soft = @{ Good = "#2610B981"; Warn = "#26F59E0B"; Bad = "#26EF4444"; Accent = "#2638BDF8"; Muted = "#2294A3B8"; Violet = "#2660A5FA" }
foreach ($k in $soft.Keys) { $script:BS[$k] = (New-Brush $soft[$k]) }

# Cartão: degradê vertical bem sutil (pincel único, congelado)
$cg1 = [Windows.Media.ColorConverter]::ConvertFromString("#0B0B0B")
$cg2 = [Windows.Media.ColorConverter]::ConvertFromString("#080808")
$script:B.Card = New-Object Windows.Media.LinearGradientBrush $cg1, $cg2, 90.0
$script:B.Card.Freeze()

# --- Tema: Futurístico (brilhos, linha neon, animações curtas) ou Clean (sem brilhos; mais leve) ---------------
$script:Theme = "futuristic"
function Set-GuiTheme {
    param ([string]$Name, [switch]$NoSave)
    if ($Name -ne "clean") { $Name = "futuristic" }
    $script:Theme = $Name
    $clean = ($Name -eq "clean")
    $c1 = "#0B0B0B"; $c2 = "#080808"; $bd = "#1A1A1A"
    if ($clean) { $c1 = "#0F0F0F"; $c2 = "#0C0C0C"; $bd = "#1F1F1F" }
    $script:B.Border = New-Brush $bd
    $col1 = [Windows.Media.ColorConverter]::ConvertFromString($c1)
    $col2 = [Windows.Media.ColorConverter]::ConvertFromString($c2)
    $g = New-Object Windows.Media.LinearGradientBrush $col1, $col2, 90.0
    $g.Freeze()
    $script:B.Card = $g
    # Recursos da janela (pincéis do XAML): alterados no lugar; se estiverem congelados nesta versão do Windows, só o visual dos cartões muda.
    try { $script:Window.Resources["BorderBrushX"].Color = [Windows.Media.Color][Windows.Media.ColorConverter]::ConvertFromString($bd) } catch { }
    try {
        $gr = $script:Window.Resources["GradBrush"]
        $end = "#3B82F6"; if ($clean) { $end = "#38BDF8" }
        $gr.GradientStops[1].Color = [Windows.Media.Color][Windows.Media.ColorConverter]::ConvertFromString($end)
    } catch { }
    $vis = "Visible"; if ($clean) { $vis = "Collapsed" }
    if ($null -ne $script:Ui.NeonLine) { $script:Ui.NeonLine.Visibility = $vis }
    if ($null -ne $script:Ui.GlowLayer) { if ($clean -or $script:RenderTier -lt 1) { $script:Ui.GlowLayer.Visibility = "Collapsed" } else { $script:Ui.GlowLayer.Visibility = "Visible" } }
    if ($null -ne $script:Ui.ThemeFuturist) { $script:Ui.ThemeFuturist.IsChecked = (-not $clean) }
    if ($null -ne $script:Ui.ThemeClean) { $script:Ui.ThemeClean.IsChecked = $clean }
    if (-not $NoSave) {
        try { Set-PBSetting -Name "uiTheme" -Value $Name } catch { }
        # Clean = sem animações; Futurístico = animações curtas (se a placa de vídeo aguentar)
        $script:AnimOn = ((-not $clean) -and ($script:RenderTier -ge 1))
        if ($null -ne $script:Ui.AnimToggle) { $script:Ui.AnimToggle.IsChecked = $script:AnimOn }
        try { Set-PBSetting -Name "animations" -Value $script:AnimOn } catch { }
    }
}

function Show-GuiToast {
    param ([string]$Text, [int]$Seconds = 4)
    if ($null -eq $script:Ui.Toast) { return }
    $script:Ui.ToastText.Text = $Text
    $script:Ui.Toast.Visibility = "Visible"
    if ($null -eq $script:ToastTimer) {
        $script:ToastTimer = New-Object Windows.Threading.DispatcherTimer
        $script:ToastTimer.Add_Tick({ $script:ToastTimer.Stop(); $script:Ui.Toast.Visibility = "Collapsed" })
    }
    $script:ToastTimer.Stop()
    $script:ToastTimer.Interval = [timespan]::FromSeconds($Seconds)
    $script:ToastTimer.Start()
}

function New-UiText {
    param ([string]$Text, [string]$Kind = "Body", [string]$Color = "Text", [bool]$Wrap = $true)
    $t = New-Object Windows.Controls.TextBlock
    $t.Text = $Text
    $t.Foreground = $script:B[$Color]
    if ($Wrap) { $t.TextWrapping = "Wrap" }
    switch ($Kind) {
        "Title" { $t.FontSize = 18; $t.FontWeight = "SemiBold" }
        "H2" { $t.FontSize = 14; $t.FontWeight = "SemiBold"; $t.Margin = New-Object Windows.Thickness(0, 16, 0, 9); $t.Foreground = $script:B.Gray }
        "Big" { $t.FontSize = 32; $t.FontWeight = "Bold" }
        "Small" { $t.FontSize = 12 }
        "Mono" { $t.FontFamily = New-Object Windows.Media.FontFamily("Cascadia Mono, Consolas"); $t.FontSize = 12 }
        "Bold" { $t.FontWeight = "SemiBold" }
        default { }
    }
    return $t
}

function New-UiCard {
    param ([double]$Width = 0)
    $b = New-Object Windows.Controls.Border
    $b.Background = $script:B.Card
    $b.BorderBrush = $script:B.Border
    $b.BorderThickness = New-Object Windows.Thickness(1)
    $b.CornerRadius = New-Object Windows.CornerRadius(12)
    $b.Padding = New-Object Windows.Thickness(18)
    $b.Margin = New-Object Windows.Thickness(0, 0, 14, 14)
    if ($Width -gt 0) { $b.Width = $Width }
    $s = New-Object Windows.Controls.StackPanel
    $b.Child = $s
    return [pscustomobject]@{ Border = $b; Stack = $s }
}

function Add-Child {
    param ($Parent, $Child)
    if ($Parent -is [Windows.Controls.Border]) { $Parent.Child = $Child } else { [void]$Parent.Children.Add($Child) }
}

function New-UiPanel {
    param ([string]$Orientation = "Vertical", [bool]$Wrap = $false)
    if ($Wrap) { $p = New-Object Windows.Controls.WrapPanel } else { $p = New-Object Windows.Controls.StackPanel }
    $p.Orientation = $Orientation
    return $p
}

function New-UiButton {
    param ([string]$Text, [string]$Cmd, [string]$Id = "", [string]$Style = "BtnPrimary", $Extra = $null)
    $b = New-Object Windows.Controls.Button
    $b.Content = $Text
    $b.Style = $script:Window.FindResource($Style)
    $b.Margin = New-Object Windows.Thickness(0, 0, 8, 0)
    $b.Tag = @{ Cmd = $Cmd; Id = $Id; Extra = $Extra }
    $b.Add_Click({ param($s, $e) Invoke-GuiCommand $s.Tag })
    return $b
}

function New-UiGrid {
    param ([string[]]$Widths)
    $g = New-Object Windows.Controls.Grid
    foreach ($w in $Widths) {
        $cd = New-Object Windows.Controls.ColumnDefinition
        if ($w -eq "*") { $cd.Width = New-Object Windows.GridLength(1, [Windows.GridUnitType]::Star) }
        elseif ($w -eq "auto") { $cd.Width = [Windows.GridLength]::Auto }
        else { $cd.Width = New-Object Windows.GridLength([double]$w) }
        [void]$g.ColumnDefinitions.Add($cd)
    }
    return $g
}

function Set-GridCell {
    param ($Grid, $Element, [int]$Column)
    [Windows.Controls.Grid]::SetColumn($Element, $Column)
    [void]$Grid.Children.Add($Element)
}

function Get-StatusBrushName {
    param ([string]$Status)
    switch ($Status) { "ok" { "Good" } "warn" { "Warn" } "bad" { "Bad" } default { "Accent" } }
}

function New-UiPill {
    # Etiqueta arredondada com fundo translúcido (estado dos ajustes, perfis...)
    param ([string]$Text, [string]$Color = "Muted")
    $b = New-Object Windows.Controls.Border
    $b.CornerRadius = New-Object Windows.CornerRadius(10)
    $b.Padding = New-Object Windows.Thickness(10, 3, 10, 3)
    $b.Background = $script:BS[$Color]
    $b.HorizontalAlignment = "Left"; $b.VerticalAlignment = "Center"
    $t = New-UiText $Text "Small" $Color $false
    $t.FontWeight = "SemiBold"
    $b.Child = $t
    return $b
}

function New-UiBar {
    # Barra de progresso fina (uso de RAM/disco...)
    param ([double]$Value, [string]$Color = "Accent", [double]$Height = 5)
    $p = New-Object Windows.Controls.ProgressBar
    $p.Minimum = 0; $p.Maximum = 100
    $p.Value = [math]::Max(0, [math]::Min(100, $Value))
    $p.Height = $Height
    $p.Foreground = $script:B[$Color]
    $p.Margin = New-Object Windows.Thickness(0, 10, 0, 2)
    return $p
}

function Test-GuiAnimating {
    if (-not $script:AnimOn) { return $false }
    if ($script:Window.WindowState -eq [Windows.WindowState]::Minimized) { return $false }
    return $true
}

function New-UiRing {
    # Medidor circular. O arco é uma Ellipse com StrokeDashArray; só o StrokeDashOffset (uma propriedade) é animado,
    # uma única vez e por menos de 1 s. Sem geometria recalculada a cada quadro.
    param ([double]$Percent = 0, [double]$Size = 140, [double]$Thickness = 12, [string]$Color = "Accent", [string]$Center = "", [string]$Caption = "")
    $pct = [math]::Max(0, [math]::Min(100, $Percent))
    $d = $Size - $Thickness
    $units = ([math]::PI * $d) / $Thickness
    $dash = New-Object Windows.Media.DoubleCollection
    [void]$dash.Add($units); [void]$dash.Add($units)

    $g = New-Object Windows.Controls.Grid
    $g.Width = $Size; $g.Height = $Size; $g.HorizontalAlignment = "Left"

    $track = New-Object Windows.Shapes.Ellipse
    $track.Width = $d; $track.Height = $d; $track.Stroke = $script:B.Track; $track.StrokeThickness = $Thickness
    [void]$g.Children.Add($track)

    $arc = New-Object Windows.Shapes.Ellipse
    $arc.Width = $d; $arc.Height = $d; $arc.Stroke = $script:B[$Color]; $arc.StrokeThickness = $Thickness
    $arc.StrokeDashArray = $dash
    $arc.RenderTransformOrigin = New-Object Windows.Point(0.5, 0.5)
    $rot = New-Object Windows.Media.RotateTransform
    $rot.Angle = -90
    $arc.RenderTransform = $rot
    $final = $units * (1 - $pct / 100)
    $arc.StrokeDashOffset = $final
    [void]$g.Children.Add($arc)

    $sp = New-Object Windows.Controls.StackPanel
    $sp.VerticalAlignment = "Center"; $sp.HorizontalAlignment = "Center"
    $big = New-UiText $Center "Big" $Color $false
    $big.HorizontalAlignment = "Center"; $big.FontSize = [math]::Round($Size * 0.26)
    [void]$sp.Children.Add($big)
    if ($Caption) {
        $cap = New-UiText $Caption "Small" "Muted" $false
        $cap.HorizontalAlignment = "Center"
        [void]$sp.Children.Add($cap)
    }
    [void]$g.Children.Add($sp)

    if ($pct -gt 0 -and (Test-GuiAnimating)) {
        $dur = New-Object Windows.Duration ([timespan]::FromMilliseconds(850))
        $anim = New-Object Windows.Media.Animation.DoubleAnimation -ArgumentList $units, $final, $dur
        $anim.EasingFunction = New-Object Windows.Media.Animation.CubicEase
        $anim.FillBehavior = [Windows.Media.Animation.FillBehavior]::Stop   # valor final já está na propriedade: solta o relógio
        $arc.BeginAnimation([Windows.Shapes.Shape]::StrokeDashOffsetProperty, $anim)
    }
    return $g
}

# Entrada escalonada dos primeiros elementos de uma página (Opacity + deslocamento). Termina e solta os relógios.
$script:EntranceItems = @()
$script:EntranceTimer = $null

function Complete-GuiEntrance {
    if ($null -ne $script:EntranceTimer) { $script:EntranceTimer.Stop() }
    foreach ($el in $script:EntranceItems) {
        try {
            $el.BeginAnimation([Windows.UIElement]::OpacityProperty, $null)
            $el.Opacity = 1
            $el.RenderTransform = [Windows.Media.Transform]::Identity
        }
        catch { }
    }
    $script:EntranceItems = @()
}

function Start-GuiEntrance {
    param ($Panel, [int]$Max = 14)
    Complete-GuiEntrance
    if ($Panel -isnot [Windows.Controls.Panel]) { return }
    if (-not (Test-GuiAnimating)) { return }
    $items = @()
    $i = 0
    $dur = New-Object Windows.Duration ([timespan]::FromMilliseconds(260))
    foreach ($el in $Panel.Children) {
        if ($i -ge $Max) { break }
        if ($el -isnot [Windows.FrameworkElement]) { continue }
        $tt = New-Object Windows.Media.TranslateTransform
        $tt.Y = 14
        $el.RenderTransform = $tt
        $el.Opacity = 0
        $begin = [timespan]::FromMilliseconds($i * 36)
        $a1 = New-Object Windows.Media.Animation.DoubleAnimation -ArgumentList 0.0, 1.0, $dur
        $a1.BeginTime = $begin; $a1.EasingFunction = New-Object Windows.Media.Animation.CubicEase
        $a2 = New-Object Windows.Media.Animation.DoubleAnimation -ArgumentList 14.0, 0.0, $dur
        $a2.BeginTime = $begin; $a2.EasingFunction = New-Object Windows.Media.Animation.CubicEase
        $el.BeginAnimation([Windows.UIElement]::OpacityProperty, $a1)
        $tt.BeginAnimation([Windows.Media.TranslateTransform]::YProperty, $a2)
        $items += $el
        $i++
    }
    if ($items.Count -eq 0) { return }
    $script:EntranceItems = $items
    if ($null -eq $script:EntranceTimer) {
        $script:EntranceTimer = New-Object Windows.Threading.DispatcherTimer
        $script:EntranceTimer.Add_Tick({ Complete-GuiEntrance })
    }
    $script:EntranceTimer.Interval = [timespan]::FromMilliseconds(($i - 1) * 36 + 340)
    $script:EntranceTimer.Start()
}

# --- Registro de execução --------------------------------------------------------------------------------------
function Add-GuiLog {
    param ([string]$Text, [string]$Level = "Info", [switch]$NoScroll)
    $color = switch ($Level) { "Ok" { "Good" } "Warn" { "Warn" } "Error" { "Bad" } "Cmd" { "Cyan" } "Step" { "White" } "Sim" { "Magenta" } default { "Gray" } }
    $doc = $script:Ui.LogBox.Document
    $p = New-Object Windows.Documents.Paragraph
    $r = New-Object Windows.Documents.Run($Text)
    $r.Foreground = $script:B[$color]
    if ($Level -eq "Step") { $r.FontWeight = "Bold" }
    [void]$p.Inlines.Add($r)
    [void]$doc.Blocks.Add($p)
    while ($doc.Blocks.Count -gt 700) { $doc.Blocks.Remove($doc.Blocks.FirstBlock) }
    if (-not $NoScroll) { $script:Ui.LogBox.ScrollToEnd() }
}

# --- Execução de ações em um runspace reutilizado ---------------------------------------------------------------
# Um único runspace de trabalho: os módulos são importados na primeira ação e reaproveitados nas seguintes (importar
# 13 módulos a cada clique custava leitura de disco e CPU). Ele é descartado após 3 min parado, para devolver a RAM,
# e também depois de um cancelamento. O timer que lê a fila só existe enquanto há uma ação em andamento.
$script:Run = $null
$script:Worker = $null
$script:Cache = @{}
$script:CurrentPage = ""

function Get-GuiWorker {
    if ($null -ne $script:Worker -and [string]$script:Worker.RS.RunspaceStateInfo.State -ne "Opened") { Remove-GuiWorker }
    if ($null -eq $script:Worker) {
        $rs = [runspacefactory]::CreateRunspace()
        $rs.ApartmentState = "MTA"
        $rs.ThreadOptions = "ReuseThread"
        $rs.Open()
        $script:Worker = @{ RS = $rs; Last = (Get-Date) }
    }
    return $script:Worker
}

function Remove-GuiWorker {
    param ([switch]$Async)
    $w = $script:Worker
    $script:Worker = $null
    if ($null -eq $w) { return }
    try { if ($Async) { $w.RS.CloseAsync() } else { $w.RS.Dispose() } } catch { }
}

function Step-GuiIdle {
    if ($null -ne $script:Run) { return }
    if ($null -eq $script:Worker) { $script:IdleTimer.Stop(); return }
    if (((Get-Date) - $script:Worker.Last).TotalMinutes -ge 3) {
        Remove-GuiWorker
        $script:IdleTimer.Stop()
        [GC]::Collect()
    }
}

function Start-GuiAction {
    param ([string]$Title, [string]$Script, [hashtable]$Data = @{})

    if ($null -ne $script:Run) {
        [void][Windows.MessageBox]::Show("Aguarde a ação atual terminar (ou clique em Cancelar).", "WinTunex", "OK", "Information")
        return
    }

    $queue = New-Object "System.Collections.Concurrent.ConcurrentQueue[object]"
    $children = New-Object "System.Collections.Concurrent.ConcurrentBag[int]"
    $dry = [bool]$script:Ui.DryRunToggle.IsChecked

    $w = Get-GuiWorker
    $ps = [powershell]::Create()
    $ps.Runspace = $w.RS
    [void]$ps.AddScript({
            param ($Root, $Mods, $Text, $A, $Queue, $Children, $Dry)
            $global:PBQueue = $Queue
            $global:PBChildren = $Children
            $global:PBDryRun = $Dry
            $ErrorActionPreference = "Continue"
            try { [System.Threading.Thread]::CurrentThread.Priority = [System.Threading.ThreadPriority]::BelowNormal } catch { }
            $ok = $true
            try {
                if (-not (Get-Variable -Name PBModulesLoaded -Scope Global -ErrorAction SilentlyContinue)) {
                    foreach ($m in $Mods) { Import-Module (Join-Path $Root "modules\$m.psm1") -Force -DisableNameChecking -Global }
                    $global:PBModulesLoaded = $true
                }
                $sb = [scriptblock]::Create($Text)
                & $sb $A | Out-Null
            }
            catch {
                $ok = $false
                Write-PBLog ("Erro: " + $_.Exception.Message) -Level Error
            }
            $Queue.Enqueue([pscustomobject]@{ Kind = "done"; Ok = $ok })
        }).AddArgument($script:Root).AddArgument($script:ModuleNames).AddArgument($Script).AddArgument($Data).AddArgument($queue).AddArgument($children).AddArgument($dry)

    $script:Run = @{ PS = $ps; Queue = $queue; Children = $children; Title = $Title; Handle = $null; Started = Get-Date }
    $script:Ui.StatusText.Text = $Title
    $script:Ui.ProgressBar.IsIndeterminate = $true
    $script:Ui.BtnCancel.IsEnabled = $true
    Add-GuiLog ("────────  " + $Title + $(if ($dry) { "  [SIMULAÇÃO]" } else { "" }) + "  ────────") "Step"
    $script:QueueTimer.Start()
    $script:Run.Handle = $ps.BeginInvoke()
}

function Stop-GuiAction {
    if ($null -eq $script:Run) { return }
    $r = $script:Run
    try { [void]$r.PS.BeginStop($null, $null) } catch { }
    foreach ($childPid in $r.Children.ToArray()) { try { & taskkill.exe /PID $childPid /T /F 2>$null | Out-Null } catch { } }
    Add-GuiLog "Ação cancelada." "Warn"
    try { $st = $script:Cache["storage"]; if ($null -ne $st -and -not $st.Finished) { $st.Cancelled = $true } } catch { }
    Complete-GuiAction -Ok $false -Cancelled $true
}

function Complete-GuiAction {
    param ([bool]$Ok, [bool]$Cancelled = $false)
    $r = $script:Run
    $script:Run = $null
    $script:QueueTimer.Stop()
    $script:Ui.ProgressBar.IsIndeterminate = $false
    $script:Ui.ProgressBar.Value = 0
    $script:Ui.BtnCancel.IsEnabled = $false
    $secs = [int]((Get-Date) - $r.Started).TotalSeconds
    if ($Cancelled) { $script:Ui.StatusText.Text = "Cancelado" }
    elseif ($Ok) { $script:Ui.StatusText.Text = "Pronto ($secs s)" }
    else { $script:Ui.StatusText.Text = "Terminou com erro" }
    try { if (-not $Cancelled) { [void]$r.PS.EndInvoke($r.Handle) } } catch { }
    try { $r.PS.Dispose() } catch { }
    if ($Cancelled) { Remove-GuiWorker -Async }
    elseif ($null -ne $script:Worker) {
        $script:Worker.Last = Get-Date
        if (-not $script:IdleTimer.IsEnabled) { $script:IdleTimer.Start() }
    }
    Refresh-GuiPage
}

function Receive-GuiQueue {
    if ($null -eq $script:Run) { return }
    $item = $null
    $n = 0
    $logged = $false
    $finished = $null
    while ($n -lt 300 -and $script:Run.Queue.TryDequeue([ref]$item)) {
        $n++
        switch ($item.Kind) {
            "log" { Add-GuiLog $item.Text $item.Level -NoScroll; $logged = $true }
            "progress" {
                $script:Ui.ProgressBar.IsIndeterminate = $false
                $script:Ui.ProgressBar.Value = [double]$item.Percent
                if ($item.Text) { $script:Ui.StatusText.Text = $script:Run.Title + " — " + $item.Text }
            }
            "data" { $script:Cache[$item.Name] = $item.Object }
            "done" { $finished = $item }
        }
    }
    if ($logged) { $script:Ui.LogBox.ScrollToEnd() }
    if ($null -ne $finished) { Complete-GuiAction -Ok $finished.Ok }
}

$script:QueueTimer = New-Object Windows.Threading.DispatcherTimer
$script:QueueTimer.Interval = [timespan]::FromMilliseconds(120)
$script:QueueTimer.Add_Tick({ Receive-GuiQueue })
$script:IdleTimer = New-Object Windows.Threading.DispatcherTimer
$script:IdleTimer.Interval = [timespan]::FromSeconds(60)
$script:IdleTimer.Add_Tick({ Step-GuiIdle })

# Mapa de setores: o leitor (objeto WinTunex.Surface) roda no processo de trabalho e a janela só repinta os quadrados que mudaram.
$script:SurfBrush = @((New-Brush "#4A3B44"), (New-Brush "#10B981"), (New-Brush "#F59E0B"), (New-Brush "#F97316"), (New-Brush "#EF4444"))
$script:SurfUi = $null
$script:SurfTimer = New-Object Windows.Threading.DispatcherTimer
$script:SurfTimer.Interval = [timespan]::FromMilliseconds(300)
$script:SurfTimer.Add_Tick({ Update-GuiSurface })

function Update-GuiSurface {
    $u = $script:SurfUi; $s = $script:Cache["surface"]
    if ($null -ne $u -and $null -ne $s) {
        $st = $s.State
        for ($i = 0; $i -lt $u.Last.Length; $i++) {
            $v = [int]$st[$i]
            if ($u.Last[$i] -ne $v) { $u.Last[$i] = $v; $u.Cells[$i].Background = $script:SurfBrush[$v] }
        }
        $u.Info.Text = ("{0:N0} MB/s   ·   {1:N0} lidos   ·   {2:N0} lentos   ·   {3:N0} muito lentos   ·   {4:N0} sem leitura" -f $s.LastMBps, $s.BlocksRead, $s.SlowBlocks, $s.VerySlowBlocks, $s.BadBlocks)
        if ($s.Error) { $u.Status.Text = "Erro: " + $s.Error }
        elseif ($s.Done) { $u.Status.Text = "Concluído · média " + [math]::Round($s.AvgMBps) + " MB/s" }
        else { $u.Status.Text = "Lendo... " + [int](100 * $s.CellsDone / [math]::Max(1, $s.CellsPlanned)) + "% (somente leitura)" }
    }
    if ($null -eq $script:Run) { $script:SurfTimer.Stop() }
}

function Add-GuiSurfaceCard {
    param ($Root)
    $script:SurfUi = $null
    $s = $script:Cache["surface"]
    if ($null -eq $s) { return }
    $card = New-UiCard; $card.Border.Margin = New-Object Windows.Thickness(0, 6, 0, 12)
    $mode = "completo"; if ($s.Quick) { $mode = "rápido" }
    Add-Child $card.Stack (New-UiText ("Mapa de setores " + $mode + " · " + $s.Letter + ":  " + $s.Model + " (" + $s.Media + ")") "Bold")
    $status = New-UiText "" "Small" "Muted"; Add-Child $card.Stack $status
    $ug = New-Object Windows.Controls.Primitives.UniformGrid
    $ug.Columns = 64; $ug.Margin = New-Object Windows.Thickness(0, 10, 0, 6)
    $cells = New-Object System.Collections.Generic.List[object]
    $last = New-Object int[] $s.Cells
    for ($i = 0; $i -lt $s.Cells; $i++) {
        $b = New-Object Windows.Controls.Border
        $b.Height = 8; $b.Margin = New-Object Windows.Thickness(1); $b.CornerRadius = New-Object Windows.CornerRadius(1.5)
        $v = [int]$s.State[$i]; $last[$i] = $v; $b.Background = $script:SurfBrush[$v]
        [void]$ug.Children.Add($b); $cells.Add($b)
    }
    $ug.Add_MouseMove({
            param ($sender, $e)
            $u = $script:SurfUi; $sc = $script:Cache["surface"]
            if ($null -eq $u -or $null -eq $sc -or $sender.ActualWidth -le 0 -or $sender.ActualHeight -le 0) { return }
            $p = $e.GetPosition($sender)
            $rows = [math]::Ceiling($sc.Cells / 64.0)
            $idx = [int][math]::Floor($p.Y * $rows / $sender.ActualHeight) * 64 + [int][math]::Floor($p.X * 64 / $sender.ActualWidth)
            if ($idx -ge 0 -and $idx -lt $sc.Cells) {
                $nm = @("ainda não lida", "boa", "lenta", "muito lenta", "NÃO LEU")[[int]$sc.State[$idx]]
                $u.Hover.Text = ("Área {0}: de {1} a {2} do volume · {3}" -f $idx, (Format-PBBytes ([double]($idx * $sc.CellBytes))), (Format-PBBytes ([double]([math]::Min($sc.Length, ($idx + 1) * $sc.CellBytes)))), $nm)
            }
        })
    Add-Child $card.Stack $ug
    $info = New-UiText "" "Small" "Gray"; Add-Child $card.Stack $info
    $hover = New-UiText "Passe o mouse sobre um quadrado para ver a faixa do volume." "Small" "Muted"; $hover.Margin = New-Object Windows.Thickness(0, 2, 0, 0); Add-Child $card.Stack $hover
    $lg = New-UiPanel "Horizontal" $true; $lg.Margin = New-Object Windows.Thickness(0, 8, 0, 0)
    $names = @("", "Bom", "Lento", "Muito lento", "Não leu")
    foreach ($k in 1..4) {
        $sq = New-Object Windows.Controls.Border; $sq.Width = 11; $sq.Height = 11; $sq.CornerRadius = New-Object Windows.CornerRadius(2); $sq.Background = $script:SurfBrush[$k]; $sq.Margin = New-Object Windows.Thickness(0, 0, 5, 0); $sq.VerticalAlignment = "Center"
        $tx = New-UiText $names[$k] "Small" "Muted" $false; $tx.Margin = New-Object Windows.Thickness(0, 0, 16, 0)
        $one = New-UiPanel "Horizontal"; Add-Child $one $sq; Add-Child $one $tx; Add-Child $lg $one
    }
    Add-Child $card.Stack $lg
    $script:SurfUi = @{ Cells = $cells; Last = $last; Info = $info; Status = $status; Hover = $hover }

    if ($s.Done -and $null -eq $script:Run) {
        $nBad = $s.Count(4); $nFlag = $s.Count(2) + $s.Count(3) + $nBad
        $bp = New-UiPanel "Horizontal" $true; $bp.Margin = New-Object Windows.Thickness(0, 12, 0, 0)
        if ($nFlag -gt 0) { $rb = New-UiButton "🔧  Reparar pelo mapa" "surface-repair" $s.Letter; $rb.Margin = New-Object Windows.Thickness(0, 0, 8, 6); Add-Child $bp $rb }
        if ($nBad -gt 0) { $cb = New-UiButton "Agendar chkdsk /r" "surface-chkdsk" $s.Letter "BtnGhost"; $cb.Margin = New-Object Windows.Thickness(0, 0, 8, 6); Add-Child $bp $cb }
        $pb = New-UiButton "📄  Relatório do mapa" "surface-report" $s.Letter "BtnGhost"; $pb.Margin = New-Object Windows.Thickness(0, 0, 8, 6); Add-Child $bp $pb
        $xb = New-UiButton "Fechar mapa" "surface-close" $s.Letter "BtnGhost"; $xb.Margin = New-Object Windows.Thickness(0, 0, 8, 6); Add-Child $bp $xb
        Add-Child $card.Stack $bp
        if ($nFlag -eq 0) { $ok = New-UiText "Nenhuma área lenta ou ilegível na parte lida." "Small" "Good"; $ok.Margin = New-Object Windows.Thickness(0, 4, 0, 0); Add-Child $card.Stack $ok }
    }
    Add-Child $Root $card.Border
    Update-GuiSurface
}

# --- Comandos dos botões ---------------------------------------------------------------------------------------
function Invoke-GuiCommand {
    param ($Tag)
    $id = $Tag.Id
    $x = $Tag.Extra
    switch ($Tag.Cmd) {
        "nav" { Select-GuiPage $id }
        "tweak-filter" { $script:TweakFilter = $id; Show-GuiPage "tweaks" -NoAnim }
        "optimize" { Start-GuiAction "Otimizar agora" 'param($A) [void](Invoke-PBSmartOptimize)' @{} }
        "optimize-base" {
            $n = @(Get-PBBaselineTweakIds).Count
            $a = [Windows.MessageBox]::Show("Além da limpeza segura, o WinTunex vai aplicar até $n ajustes básicos de risco Seguro (Modo de Jogo, sem captura em segundo plano, sem anúncios, etc.). Todos guardam o valor original e podem ser desfeitos em Histórico.`n`nContinuar?", "WinTunex", "YesNo", "Question")
            if ($a -eq "Yes") { Start-GuiAction "Otimizar + ajustes básicos" 'param($A) [void](Invoke-PBSmartOptimize -ApplyBaseline)' @{} }
        }
        "profile" {
            $p = Get-PBProfileById $id
            if ($null -eq $p) { return }
            Start-GuiAction ("Perfil: " + $p.Name) 'param($A) [void](Invoke-PBProfileApply -Id $A.Id)' @{ Id = $id }
        }
        "tweak-apply" {
            $t = Get-PBTweakById $id
            Start-GuiAction ("Aplicar: " + $t.Name) 'param($A) Invoke-PBAutoRestorePoint -Description "WinTunex: ajuste"; [void](Invoke-PBTweakApply -Id $A.Id)' @{ Id = $id }
        }
        "tweak-revert" { $t = Get-PBTweakById $id; Start-GuiAction ("Desfazer: " + $t.Name) 'param($A) Invoke-PBTweakRevert -Id $A.Id' @{ Id = $id } }
        "revert-all" {
            $a = [Windows.MessageBox]::Show("Desfazer TODOS os ajustes aplicados pelo WinTunex e devolver os valores originais?", "WinTunex", "YesNo", "Question")
            if ($a -eq "Yes") { Start-GuiAction "Desfazer tudo" 'param($A) Invoke-PBRevertAll' @{} }
        }
        "export-backup" { Start-GuiAction "Exportar backup dos ajustes" 'param($A) Export-PBBackups' @{} }
        "restore-point" { Start-GuiAction "Criar ponto de restauração" 'param($A) New-PBRestorePoint -Description "WinTunex: manual"' @{} }
        "mem-light" { Start-GuiAction "Liberar cache de RAM (leve)" 'param($A) [void](Invoke-PBMemoryCleanup -Level Light -Force)' @{} }
        "mem-full" { Start-GuiAction "Liberar cache de RAM (standby completo)" 'param($A) [void](Invoke-PBMemoryCleanup -Level Full -Force)' @{} }
        "ram-clean" {
            $ids = @(); if ($null -ne $script:RamChecks) { foreach ($k in @("ws", "sws", "mod", "stb", "stb0")) { if ($script:RamChecks[$k].IsChecked) { $ids += $k } } }
            if ($ids.Count -eq 0) { [void][Windows.MessageBox]::Show("Marque pelo menos uma operação.", "WinTunex"); return }
            Start-GuiAction "Limpar RAM (igual ao RAMMap)" 'param($A) [void](Invoke-PBRamClean -Steps $A.Ids)' @{ Ids = $ids }
        }
        "ram-clean-all" { Start-GuiAction "Limpar RAM (igual ao RAMMap)" 'param($A) [void](Invoke-PBRamClean)' @{} }
        "rammap" {
            $ids = @("ws", "sws", "mod", "stb", "stb0"); if ($null -ne $script:RamChecks) { $ids = @(); foreach ($k in @("ws", "sws", "mod", "stb", "stb0")) { if ($script:RamChecks[$k].IsChecked) { $ids += $k } } }
            if ($ids.Count -eq 0) { [void][Windows.MessageBox]::Show("Marque pelo menos uma operação.", "WinTunex"); return }
            Start-GuiAction "Limpar RAM com o RAMMap oficial" 'param($A) Invoke-PBRamMapCleanup -Steps $A.Ids' @{ Ids = $ids }
        }
        "disk-scan" { Start-GuiAction "Analisar discos" 'param($A) Write-PBLog "Identificando SSD/HDD de cada volume..." -Level Info; $v = @(Get-PBVolumes); foreach ($x in $v) { Write-PBLog ("{0}: {1} ({2})" -f $x.Letter, $x.Media, $x.Model) -Level Info }; Write-PBData -Name disks -Object @{ Volumes = $v; Trim = (Get-PBTrimStatus) }' @{} }
        "disk-optimize" {
            $mt = "?"; $vols = $script:Cache["disks"]
            if ($null -ne $vols) { foreach ($v in @($vols.Volumes)) { if ($v.Letter -eq $id) { $mt = $v.Media } } }
            if ($mt -eq "HDD") {
                $a = [Windows.MessageBox]::Show("Desfragmentar o HDD " + $id + ": pode levar de minutos a horas e usa bastante o disco (prioridade baixa). Continuar?", "WinTunex", "YesNo", "Question")
                if ($a -ne "Yes") { return }
            }
            Start-GuiAction ("Otimizar " + $id + ":") 'param($A) Invoke-PBDiskOptimize -Letters @($A.Id)' @{ Id = $id }
        }
        "dh-scan" { Start-GuiAction "Saúde e temperatura dos discos" 'param($A) Write-PBLog "Lendo saúde, temperatura e eventos dos discos (alguns segundos)..." -Level Step; $v = @(Get-PBVolumes); $h = @(Get-PBDiskHealth -Days 30); foreach ($d in $h) { $lbl = "sem dados"; if ($d.Status -eq "ok") { $lbl = "saudável" } elseif ($d.Status -eq "warn") { $lbl = "ATENÇÃO" } elseif ($d.Status -eq "bad") { $lbl = "CRÍTICO" }; $lv = "Info"; if ($d.Status -eq "bad") { $lv = "Error" } elseif ($d.Status -eq "warn") { $lv = "Warn" }; Write-PBLog ("{0}: {1}" -f $d.Name, $lbl) -Level $lv; foreach ($f in $d.Findings) { Write-PBLog ("   " + $f) -Level Info } }; Write-PBData -Name disks -Object @{ Volumes = $v; Trim = (Get-PBTrimStatus) }; Write-PBData -Name diskhealth -Object $h' @{} }
        "disk-report" { Start-GuiAction "Relatório de armazenamento" 'param($A) [void](Export-PBDiskReport -Open -Health $A.Health)' @{ Health = $script:Cache["diskhealth"] } }
        "disk-bench" {
            $a = [Windows.MessageBox]::Show("Teste de velocidade de " + $id + ":`n`nGrava um arquivo temporário (1 GB em SSD, 256 MB em HDD) na pasta WinTunex-bench do volume, lê de volta sem cache e apaga tudo. Leva cerca de 30 s e o desgaste do SSD é desprezível.`n`nNão rode durante um jogo ou outra tarefa pesada de disco. Continuar?", "WinTunex", "YesNo", "Question")
            if ($a -ne "Yes") { return }
            Start-GuiAction ("Teste de velocidade de " + $id + ":") 'param($A) [void](Invoke-PBDiskBenchmark -Letter $A.Id)' @{ Id = $id }
        }
        "disk-repair" {
            $sysL = ([string]$env:SystemDrive).TrimEnd(":").ToUpper()
            $msg = "Reparar " + $id + ":`n`n1) Verifica o sistema de arquivos sem alterar nada (chkdsk /scan)`n2) Corrige o que encontrar (chkdsk /spotfix)"
            if ($id -eq $sysL) { $msg += "`n   Em " + $id + ": (disco do Windows) a correção completa é agendada para a próxima reinicialização." } else { $msg += "`n   Se restar erro, a verificação completa é agendada para a próxima reinicialização." }
            $msg += "`n3) SSD: envia TRIM e ativa o TRIM do Windows se estiver desligado`n4) Reavalia a saúde do disco`n`nO que o reparo NÃO faz: não recupera desgaste de SSD nem setores físicos ruins (só trocando o disco). Para áreas lentas ou ilegíveis use o 'Mapa de setores' (e depois 'Reparar pelo mapa'). Se a saúde estiver crítica, faça backup antes.`n`nContinuar?"
            $a = [Windows.MessageBox]::Show($msg, "WinTunex", "YesNo", "Warning")
            if ($a -ne "Yes") { return }
            Start-GuiAction ("Reparar " + $id + ":") 'param($A) Invoke-PBDiskRepair -Letter $A.Id -ScheduleOffline' @{ Id = $id }
        }
        "surface-scan" {
            if ($null -ne $script:Run) { [void][Windows.MessageBox]::Show("Aguarde a ação atual terminar (ou clique em Cancelar).", "WinTunex", "OK", "Information"); return }
            $a = [Windows.MessageBox]::Show("Mapa de setores de " + $id + ":`n`nSIM = varredura RÁPIDA (amostra de cada área; poucos minutos)`nNÃO = varredura COMPLETA (lê o volume inteiro; estimativa: ~1 min a cada 20 GB em SSD SATA e a cada 6 GB em HD)`n`nSó leitura: nada é alterado. Não rode durante um jogo ou outra tarefa pesada de disco.", "WinTunex", "YesNoCancel", "Question")
            if ($a -eq "Cancel") { return }
            $mode = "Quick"; if ($a -eq "No") { $mode = "Full" }
            $scan = $null
            try { $scan = New-PBSurfaceScan -Letter $id -Mode $mode } catch { }
            if ($null -eq $scan) { [void][Windows.MessageBox]::Show("Não foi possível preparar a leitura de " + $id + ": (execute como Administrador e confirme que é um volume local).", "WinTunex", "OK", "Warning"); return }
            $script:Cache["surface"] = $scan
            Refresh-GuiPage
            $script:SurfTimer.Start()
            Start-GuiAction ("Mapa de setores de " + $id + ":") 'param($A) [void](Invoke-PBSurfaceScan -Scan $A.Scan)' @{ Scan = $scan }
        }
        "surface-repair" {
            $s = $script:Cache["surface"]
            if ($null -eq $s -or -not $s.Done) { return }
            $nSlow = $s.Count(2) + $s.Count(3); $nBad = $s.Count(4)
            $msg = "Reparar " + $s.Letter + ": pelo mapa`n`nÁreas lentas: " + $nSlow + "   ·   ilegíveis: " + $nBad + "`n`n1) SSD: envia TRIM`n2) Localiza os arquivos que ocupam essas áreas (não mexe em Windows nem Arquivos de Programas)`n3) Reescreve cada arquivo NO MESMO LUGAR com os mesmos bytes (o SSD renova as células fracas; o HD realoca setor fraco). Preserva datas, confere o hash e pula o que estiver em uso. Até 50 GB por vez.`n4) Relê só as áreas marcadas e mostra o que melhorou`n`nNÃO faz: não recupera dado que já está ilegível nem conserta setor fisicamente morto ou desgaste.`n`nIsto GRAVA no disco: mantenha o PC na tomada e faça backup do que importa. Com 'Modo simulação' ligado, só mostra o que faria.`n`nContinuar?"
            $a = [Windows.MessageBox]::Show($msg, "WinTunex", "YesNo", "Warning")
            if ($a -ne "Yes") { return }
            $script:SurfTimer.Start()
            Start-GuiAction ("Reparar " + $s.Letter + ": pelo mapa") 'param($A) Invoke-PBSurfaceRepair -Scan $A.Scan -MaxGB 50' @{ Scan = $s }
        }
        "surface-chkdsk" {
            $a = [Windows.MessageBox]::Show("Agendar o chkdsk /r de " + $id + ":`n`nNa próxima reinicialização o Windows verifica o volume inteiro, marca os setores ruins para nunca mais usá-los e recupera o que for legível. Pode levar de minutos a muitas horas; não desligue o PC durante a verificação.`n`nDado que já está ilegível NÃO volta: faça backup antes.`n`nContinuar?", "WinTunex", "YesNo", "Warning")
            if ($a -ne "Yes") { return }
            Start-GuiAction ("Agendar chkdsk /r em " + $id + ":") 'param($A) Invoke-PBChkdskSurface -Letter $A.Id -ScheduleOffline' @{ Id = $id }
        }
        "surface-report" {
            $s = $script:Cache["surface"]
            if ($null -eq $s) { return }
            Start-GuiAction "Relatório do mapa de setores" 'param($A) [void](Export-PBSurfaceReport -Scan $A.Scan -Open)' @{ Scan = $s }
        }
        "surface-close" {
            if ($null -ne $script:Run) { return }
            [void]$script:Cache.Remove("surface"); $script:SurfUi = $null
            Refresh-GuiPage
        }
        "disk-optimize-all" { Start-GuiAction "Otimizar todos os discos" 'param($A) Invoke-PBDiskOptimize' @{} }
        "trim-enable" { Start-GuiAction "Ativar o TRIM" 'param($A) [void](Enable-PBTrim); Write-PBData -Name disks -Object @{ Volumes = @(Get-PBVolumes); Trim = (Get-PBTrimStatus) }' @{} }
        "gpu-recommended" { Start-GuiAction "Ajustes recomendados para a GPU" 'param($A) Invoke-PBGpuRecommended -Name $A.Name' @{ Name = [string]$id } }
        "support-bundle" { Start-GuiAction "Gerar pacote de suporte" 'param($A) [void](Export-PBSupportBundle)' @{} }
        "health" { Start-GuiAction "Verificar a saúde do PC" 'param($A) $c = Invoke-PBHealthCheck; Write-PBData -Name health -Object $c' @{} }
        "stability" { Start-GuiAction "Diagnóstico de estabilidade da GPU" 'param($A) Write-PBLog "Lendo os eventos do Windows (pode levar alguns segundos)..." -Level Info; $r = Get-PBStabilityReport -Days $A.Days; $g = @(Get-PBGpuInfo); $rec = Get-PBGpuRecommendations -Gpus $g -Report $r; foreach ($f in $r.Findings) { Write-PBLog $f -Level Info }; Write-PBData -Name stability -Object @{ Report = $r; Gpus = $g; Rec = $rec }' @{ Days = 30 } }
        "cleanup-analyze" { Start-GuiAction "Analisar espaço recuperável" 'param($A) Write-PBLog "Calculando tamanhos (pode levar um pouco)..." -Level Info; $r = Get-PBCleanupAnalysis; foreach ($i in $r) { Write-PBLog ("{0}: {1} em {2} arquivo(s)" -f $i.Target.Name, (Format-PBBytes $i.Bytes), $i.Count) -Level Info }; Write-PBData -Name cleanup -Object $r' @{} }
        "storage-scan" {
            if ($null -ne $script:Run) { [void][Windows.MessageBox]::Show("Aguarde a ação atual terminar (ou clique em Cancelar).", "WinTunex", "OK", "Information"); return }
            $script:Cache.Remove("storage"); $script:Cache.Remove("storage_removed")
            $script:StorageNav = @($id); $script:StorageDirty = $false; $script:StorageEdited = $false; $script:StorageSel = @{}; $script:StorageStarting = $true
            Start-GuiAction ("Analisar espaço em " + $id) 'param($A) $s = New-PBStorageScan -Path $A.Path; if ($null -eq $s) { Write-PBLog "Não foi possível abrir essa pasta." -Level Error; return }; Write-PBData -Name "storage" -Object $s; [void](Invoke-PBStorageScan -Scan $s)' @{ Path = $id }
            Refresh-GuiPage
        }
        "storage-pick" {
            if ($null -ne $script:Run) { [void][Windows.MessageBox]::Show("Aguarde a ação atual terminar (ou clique em Cancelar).", "WinTunex", "OK", "Information"); return }
            $picked = ""
            try {
                Add-Type -AssemblyName System.Windows.Forms
                $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
                $dlg.Description = "Escolha a pasta que deseja analisar (o WinTunex só lê)."
                if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $picked = $dlg.SelectedPath }
            }
            catch { Add-GuiLog ("Seletor de pasta: " + $_.Exception.Message) "Error" }
            if ($picked) { Invoke-GuiCommand @{ Cmd = "storage-scan"; Id = $picked; Extra = $null } }
        }
        "storage-open" {
            $nd = $x
            if ($null -eq $nd -or $nd.IsOther) { return }
            if ($nd.IsDir) {
                if (@($nd.Children).Count -gt 0) { $script:StorageNav = @($script:StorageNav) + @($nd.Path); Refresh-GuiPage }
                elseif ($nd.Truncated) {
                    $a = [Windows.MessageBox]::Show("O mapa não guardou o conteúdo de:`n" + $nd.Path + "`n`nAnalisar só esta pasta agora? (a análise atual será substituída)", "WinTunex", "YesNo", "Question")
                    if ($a -eq "Yes") { Invoke-GuiCommand @{ Cmd = "storage-scan"; Id = $nd.Path; Extra = $null } }
                }
            }
            else { Invoke-GuiCommand @{ Cmd = "storage-explorer"; Id = $nd.Path; Extra = $false } }
        }
        "storage-up" { if (@($script:StorageNav).Count -gt 1) { $script:StorageNav = @($script:StorageNav | Select-Object -First (@($script:StorageNav).Count - 1)); Refresh-GuiPage } }
        "storage-crumb" { $script:StorageNav = @($script:StorageNav | Select-Object -First ([int]$id + 1)); Refresh-GuiPage }
        "storage-explorer" {
            try {
                if ([bool]$x) { Start-Process explorer.exe ("`"" + $id + "`"") }
                else { Start-Process explorer.exe ("/select,`"" + $id + "`"") }
            }
            catch { Add-GuiLog ("Não foi possível abrir o Explorer: " + $_.Exception.Message) "Error" }
        }
        "storage-recycle" {
            if ($null -ne $script:Run) { [void][Windows.MessageBox]::Show("Aguarde a ação atual terminar (ou clique em Cancelar).", "WinTunex", "OK", "Information"); return }
            $nd = $x
            $why = Test-PBStoragePathProtected -Path $id
            if ($why) { [void][Windows.MessageBox]::Show("Este item não pode ser enviado à Lixeira: " + $why + ".", "WinTunex", "OK", "Warning"); return }
            $msg = "Enviar para a Lixeira:`n`n" + $id + "`n" + (Format-PBBytes $nd.Size)
            if ($nd.IsDir) { $msg += "  ·  " + ("{0:N0}" -f $nd.Files) + " arquivos" }
            $msg += "`n`nNada é apagado de forma definitiva: dá para restaurar pela Lixeira do Windows enquanto ela não for esvaziada. O espaço só é liberado de fato quando a Lixeira for esvaziada."
            if ($script:Ui.DryRunToggle.IsChecked) { $msg += "`n`n(Modo simulação ligado: nada será movido.)" }
            $a = [Windows.MessageBox]::Show($msg, "WinTunex", "YesNo", "Question")
            if ($a -ne "Yes") { return }
            Start-GuiAction "Enviar para a Lixeira" 'param($A) [void](Remove-PBStorageItems -Items $A.Items)' @{ Items = @([pscustomobject]@{ Path = [string]$id; Bytes = [double]$nd.Size }) }
        }
        "storage-sel-clear" { $script:StorageSel = @{}; Refresh-GuiPage }
        "storage-recycle-sel" {
            if ($null -ne $script:Run) { [void][Windows.MessageBox]::Show("Aguarde a ação atual terminar (ou clique em Cancelar).", "WinTunex", "OK", "Information"); return }
            $paths = @($script:StorageSel.Keys | Sort-Object)
            $pick = @(); $prev = ""
            foreach ($pp in $paths) {
                if ($prev -and ($pp.StartsWith($prev + "\") -or $pp.StartsWith($prev + "/"))) { continue }
                if (Test-PBStoragePathProtected -Path $pp) { continue }
                $prev = $pp; $pick += $script:StorageSel[$pp]
            }
            if ($pick.Count -eq 0) { return }
            $sumB = 0.0; foreach ($pi in $pick) { $sumB += $pi.Bytes }
            $msg = "Enviar " + $pick.Count + " item(ns) (" + (Format-PBBytes $sumB) + ") para a Lixeira?`n"
            foreach ($pi in ($pick | Select-Object -First 8)) { $msg += "`n  • " + $pi.Name + "  (" + (Format-PBBytes $pi.Bytes) + ")" }
            if ($pick.Count -gt 8) { $msg += "`n  … e mais " + ($pick.Count - 8) }
            $msg += "`n`nNada é apagado de forma definitiva: dá para restaurar pela Lixeira do Windows. O espaço só volta quando a Lixeira for esvaziada. O Windows pode mostrar uma janela de progresso por item."
            if ($script:Ui.DryRunToggle.IsChecked) { $msg += "`n`n(Modo simulação ligado: nada será movido.)" }
            $a = [Windows.MessageBox]::Show($msg, "WinTunex", "YesNo", "Question")
            if ($a -ne "Yes") { return }
            $script:StorageSel = @{}
            Start-GuiAction ("Enviar " + $pick.Count + " itens para a Lixeira") 'param($A) [void](Remove-PBStorageItems -Items $A.Items)' @{ Items = @($pick) }
        }
        "storage-clean" {
            if ($null -ne $script:Run) { [void][Windows.MessageBox]::Show("Aguarde a ação atual terminar (ou clique em Cancelar).", "WinTunex", "OK", "Information"); return }
            $t = @(Get-PBCleanupTargets | Where-Object { $_.Id -eq $id }) | Select-Object -First 1
            if ($null -eq $t) { return }
            $msg = "Limpar: " + $t.Name + "`n`n" + $t.Note
            if ($t.MinAgeHours -gt 0) { $msg += "`nArquivos modificados nas últimas " + $t.MinAgeHours + " h são preservados." }
            $msg += "`n`nContinuar?"
            $a = [Windows.MessageBox]::Show($msg, "WinTunex", "YesNo", "Question")
            if ($a -ne "Yes") { return }
            $script:Cache.Remove("cleanup")
            Start-GuiAction ("Limpeza: " + $t.Name) 'param($A) $fr = 0.0; foreach ($v in @(Invoke-PBCleanup -Ids $A.Ids)) { if ($v -is [double]) { $fr = $v } }; if (-not (Test-PBDryRun)) { Write-PBData -Name "storage_cleaned" -Object $fr }' @{ Ids = @($id) }
        }
        "cleanup-run" {
            $ids = @(); foreach ($k in $script:CleanChecks.Keys) { if ($script:CleanChecks[$k].IsChecked) { $ids += $k } }
            if ($ids.Count -eq 0) { [void][Windows.MessageBox]::Show("Marque pelo menos um item.", "WinTunex"); return }
            $script:Cache.Remove("cleanup")
            Start-GuiAction "Limpeza" 'param($A) [void](Invoke-PBCleanup -Ids $A.Ids)' @{ Ids = $ids }
        }
        "startup-toggle" {
            $enable = -not [bool]$x.Enabled
            Start-GuiAction ($(if ($enable) { "Ativar" } else { "Desativar" }) + " na inicialização: " + $x.Name) 'param($A) [void](Set-PBStartupItem -Item $A.Item -Enable $A.Enable)' @{ Item = $x; Enable = $enable }
        }
        "cmd-run" {
            $e = Get-PBCommandCatalog | Where-Object { $_.Id -eq $id } | Select-Object -First 1
            if ($e.Heavy) {
                $a = [Windows.MessageBox]::Show("'" + $e.Name + "' usa bastante disco e CPU por alguns minutos (roda com prioridade baixa, mas o PC pode ficar mais lento enquanto isso).`n`nExecutar agora?", "WinTunex", "YesNo", "Question")
                if ($a -ne "Yes") { return }
            }
            Start-GuiAction $e.Name 'param($A) [void](Invoke-PBCommandEntry -Id $A.Id)' @{ Id = $id }
        }
        "cmd-seq" {
            $ids = @(); foreach ($k in $script:CmdChecks.Keys) { if ($script:CmdChecks[$k].IsChecked) { $ids += $k } }
            if ($ids.Count -eq 0) { [void][Windows.MessageBox]::Show("Marque pelo menos um comando.", "WinTunex"); return }
            Start-GuiAction ("Sequência de " + $ids.Count + " comando(s)") 'param($A) foreach ($i in $A.Ids) { [void](Invoke-PBCommandEntry -Id $i) }' @{ Ids = $ids }
        }
        "cmd-custom" {
            $line = $script:CustomBox.Text.Trim()
            if (-not $line) { return }
            $a = [Windows.MessageBox]::Show("Executar no CMD, como Administrador:`n`n$line`n`nComandos livres podem alterar o sistema. Continuar?", "WinTunex", "YesNo", "Warning")
            if ($a -eq "Yes") { Start-GuiAction "Comando personalizado" 'param($A) [void](Invoke-PBCustomCommand -CommandLine $A.Line)' @{ Line = $line } }
        }
        "gr-pick" {
            if ($id -eq "fps") { $script:GameSel.Fps = [string]$x } else { $script:GameSel.Cpu = [int]$x }
            Refresh-GuiPage
        }
        "gr-locked" { [void][Windows.MessageBox]::Show([string]$x, "WinTunex", "OK", "Information") }
        "gr-apply" {
            $gs = $script:GameSel
            $cpuNow = 0; if ($null -ne $gs.CpuApplied) { $cpuNow = [int]$gs.CpuApplied }
            $want = [int]$gs.Cpu; if ($null -eq $gs.Cpu) { $want = $cpuNow }
            $tg = @{}
            foreach ($k in @("shortcuts", "epic", "cache")) { $tg[$k] = [bool](Get-PBSetting -Name ("gameT_" + $k) -Default $($k -ne "epic")) }
            $close = $false
            if ($tg.cache) {
                $open = @(Get-PBLauncherReport | Where-Object { $_.Running })
                if ($open.Count -gt 0) {
                    $a = [Windows.MessageBox]::Show(("Abertos agora: " + (($open | ForEach-Object { $_.Name }) -join ", ") + ".`n`nSIM = fechar para limpar o cache deles (salve o que estiver fazendo)`nNÃO = aplicar sem limpar o cache desses`nCANCELAR = não fazer nada"), "WinTunex", "YesNoCancel", "Question")
                    if ($a -eq "Cancel") { return }
                    $close = ($a -eq "Yes")
                }
            }
            $script:GameSel.CpuApplied = $null
            Show-GuiToast ("Aplicando: modo " + $gs.Fps + $(if ($want -eq 1) { " + CPU Level 1" } else { "" }))
            Start-GuiAction "Aplicar perfil de jogo" 'param($A)
                Write-PBProgress -Percent 5 -Text "Modo de FPS"
                [void](Set-PBFpsMode -Mode $A.Fps -RefreshHz $A.Hz)
                Write-PBProgress -Percent 30 -Text "CPU"
                if ($A.Cpu -eq 1) { [void](Set-PBCpuLevel -Level 1) } elseif ($A.CpuNow -eq 1) { [void](Set-PBCpuLevel -Level 0) }
                Write-PBProgress -Percent 50 -Text "Launchers"
                if ($A.Shortcuts) { [void](Set-PBLightShortcuts -Enable $true) }
                if ($A.Epic) { [void](Set-PBEpicLight -Enable $true) }
                if ($A.Cache) { [void](Invoke-PBLauncherCachePurge -CloseRunning:([bool]$A.Close)) }
                Write-PBProgress -Percent 100 -Text "Concluído"' @{ Fps = [string]$gs.Fps; Hz = [int]$gs.Hz; Cpu = $want; CpuNow = $cpuNow; Shortcuts = [bool]$tg.shortcuts; Epic = [bool]$tg.epic; Cache = [bool]$tg.cache; Close = $close }
        }
        "gr-undo" {
            $script:GameSel.CpuApplied = $null
            Start-GuiAction "Desfazer perfil de jogo" 'param($A)
                [void](Set-PBFpsMode -Mode "vrr" -Restore)
                [void](Set-PBCpuLevel -Level 0)
                [void](Set-PBLightShortcuts -Enable $false)
                [void](Set-PBEpicLight -Enable $false)' @{}
        }
        "gr-checks" { Start-GuiAction "Verificar prontidão para jogos" 'param($A) $c = @(Get-PBGameChecks); foreach ($x in $c) { $lv = "Info"; if ($x.Status -eq "warn") { $lv = "Warn" } elseif ($x.Status -eq "ok") { $lv = "Ok" }; Write-PBLog ($x.Title + ": " + $x.Detail) -Level $lv }; Write-PBData -Name gamechecks -Object $c' @{} }
        { $_ -in @("gr-prep", "gr-cache") } {
            $open = @(Get-PBLauncherReport | Where-Object { $_.Running })
            $close = $false
            if ($open.Count -gt 0) {
                $a = [Windows.MessageBox]::Show(("Abertos agora: " + (($open | ForEach-Object { $_.Name }) -join ", ") + ".`n`nSIM = fechar esses programas para limpar o cache deles (salve o que estiver fazendo; o Steam é encerrado pelo comando oficial)`nNÃO = não fechar: o cache deles fica como está`nCANCELAR = não fazer nada"), "WinTunex", "YesNoCancel", "Question")
                if ($a -eq "Cancel") { return }
                $close = ($a -eq "Yes")
            }
            if ($Tag.Cmd -eq "gr-prep") { Start-GuiAction "Preparar para jogar" 'param($A) [void](Invoke-PBGamingPrep -CloseLaunchers:([bool]$A.Close))' @{ Close = $close } }
            else { Start-GuiAction "Limpar cache dos launchers" 'param($A) [void](Invoke-PBLauncherCachePurge -CloseRunning:([bool]$A.Close))' @{ Close = $close } }
        }
        "gr-shortcuts" { Start-GuiAction ($(if ($x) { "Criar" } else { "Remover" }) + " atalhos leves") 'param($A) [void](Set-PBLightShortcuts -Enable $A.On)' @{ On = [bool]$x } }
        "gr-epic" { Start-GuiAction ($(if ($x) { "Limitar" } else { "Liberar" }) + " FPS do Epic Launcher") 'param($A) [void](Set-PBEpicLight -Enable $A.On)' @{ On = [bool]$x } }
        "gr-defender" {
            if ($x) {
                $f = @(Get-PBGameFolders)
                $a = [Windows.MessageBox]::Show(("Excluir do Microsoft Defender ESTAS pastas de jogos (" + $f.Count + "):`n`n" + (($f | Select-Object -First 8) -join "`n") + "`n`nO ganho é pequeno (menos varredura ao carregar jogos). O custo: mods, trainers e cracks baixados nessas pastas deixam de ser varridos. Só use se você baixa jogos de fontes confiáveis. Desfazer remove somente o que o WinTunex adicionou.`n`nContinuar?"), "WinTunex", "YesNo", "Warning")
                if ($a -ne "Yes") { return }
            }
            Start-GuiAction ($(if ($x) { "Excluir pastas de jogos do Defender" } else { "Remover exclusões do Defender" })) 'param($A) [void](Set-PBDefenderGameExclusions -Enable $A.On)' @{ On = [bool]$x }
        }
        "gr-vbs" {
            if ($x) {
                $v = Get-PBVbsPreflight
                $m = "DESLIGAR VBS / Integridade de Memória / hipervisor`n`nIsto REDUZ A SEGURANÇA do Windows (protege contra drivers maliciosos). O ganho só aparece em jogos limitados por CPU e varia de poucos % a cerca de 10%.`n"
                if ($v.Warnings.Count -gt 0) { $m += "`nATENÇÃO:`n- " + ($v.Warnings -join "`n- ") + "`n" }
                $m += "`nQuebra WSL2, Hyper-V, Windows Sandbox, Docker/WSA e emuladores baseados em Hyper-V. Alguns anti-cheats podem exigir a proteção ligada. Reinício obrigatório. Uma cópia do BCD é feita antes e dá para desfazer pelo WinTunex.`n`nContinuar?"
                $a = [Windows.MessageBox]::Show($m, "WinTunex", "YesNo", "Warning")
                if ($a -ne "Yes") { return }
                Start-GuiAction "Desligar VBS/HVCI" 'param($A) [void](Invoke-PBTweakApply -Id "vbs_off")' @{}
            }
            else { Start-GuiAction "Religar VBS/HVCI" 'param($A) [void](Invoke-PBTweakRevert -Id "vbs_off")' @{} }
        }
        "report" { Start-GuiAction "Gerar relatório" 'param($A) [void](New-PBReport -Open)' @{} }
        "maintenance" { Start-GuiAction "Manutenção automática" 'param($A) [void](Invoke-PBMaintenance)' @{} }
        "sched-on" { Start-GuiAction "Agendar manutenção mensal" 'param($A) [void](Register-PBMaintenance)' @{} }
        "sched-off" { Start-GuiAction "Remover manutenção agendada" 'param($A) [void](Unregister-PBMaintenance)' @{} }
        "agent-on" { Start-GuiAction "Ativar monitor na bandeja" 'param($A) [void](Register-PBAgentStartup)' @{} }
        "agent-off" { Start-GuiAction "Desativar monitor na bandeja" 'param($A) [void](Unregister-PBAgentStartup)' @{} }
        "agent-start" { Start-GuiAction "Iniciar monitor na bandeja" 'param($A) Start-PBAgentNow' @{} }
        "open-logs" { try { Start-Process explorer.exe (Get-PBSubPath "logs") } catch { } }
        "license-install" {
            $dlg = New-Object Microsoft.Win32.OpenFileDialog
            $dlg.Title = "Escolha o arquivo de licença do WinTunex"; $dlg.Filter = "Licença WinTunex (*.lic)|*.lic|Todos os arquivos|*.*"
            if ($dlg.ShowDialog()) {
                $ok = $false; try { $ok = Install-PBLicense -Path $dlg.FileName } catch { }
                Update-GuiLicense
                if ($ok) { [void][Windows.MessageBox]::Show($script:License.Message, "WinTunex", "OK", "Information") } else { [void][Windows.MessageBox]::Show("Licença rejeitada: o arquivo está alterado, não foi emitido pelo autor ou não é do WinTunex.", "WinTunex", "OK", "Warning") }
                Refresh-GuiPage
            }
        }
        "integrity-check" { Start-GuiAction "Verificar integridade dos arquivos" 'param($A) $r = Test-PBIntegrity; Write-PBLog $r.Message -Level $(if ($r.Status -eq "ok") { "Ok" } else { "Warn" }); foreach ($x in @($r.Modified)) { Write-PBLog ("   alterado: " + $x) -Level Warn }; foreach ($x in @($r.Missing)) { Write-PBLog ("   ausente: " + $x) -Level Warn }; foreach ($x in @($r.Extra)) { Write-PBLog ("   extra: " + $x) -Level Warn }' @{} }
        "open-license-text" { try { Start-Process notepad.exe (Join-Path $script:Root "LICENCA.txt") } catch { } }
        "open-data" { try { Start-Process explorer.exe (Get-PBDataPath) } catch { } }
        "open-reports" { try { Start-Process explorer.exe (Get-PBSubPath "reports") } catch { } }
    }
}

# --- Páginas -----------------------------------------------------------------------------------------------------
$script:PageDefs = @(
    @{ Id = "home"; Group = "PRINCIPAL"; Icon = "🏠"; Title = "Início"; Subtitle = "Saúde do PC, otimização com um clique e o que merece atenção."; Build = "Build-PageHome" },
    @{ Id = "monitor"; Group = "PRINCIPAL"; Icon = "📈"; Title = "Monitor em tempo real"; Subtitle = "CPU, RAM, GPU, disco, rede e os processos que mais pesam agora."; Build = "Build-PageMonitor" },
    @{ Id = "profiles"; Group = "OTIMIZAR"; Icon = "🎯"; Title = "Perfis"; Subtitle = "Conjuntos de ajustes com um clique. Todos reversíveis."; Build = "Build-PageProfiles" },
    @{ Id = "tweaks"; Group = "OTIMIZAR"; Icon = "🛠"; Title = "Ajustes"; Subtitle = "Cada ajuste guarda o valor original antes de mudar e pode ser desfeito."; Build = "Build-PageTweaks" },
    @{ Id = "memory"; Group = "OTIMIZAR"; Icon = "🧠"; Title = "Memória RAM"; Subtitle = "Limpeza igual ao RAMMap: working sets, lista modificada e standby, quando você pedir."; Build = "Build-PageMemory" },
    @{ Id = "gaming"; Group = "OTIMIZAR"; Icon = "🕹"; Title = "Gaming Runtime"; Subtitle = "Limite de FPS, CPU Level 1, launchers mais leves e checklist. Opcionais com custo ficam separados. Tudo reversível."; Build = "Build-PageGaming" },
    @{ Id = "disk"; Group = "OTIMIZAR"; Icon = "💾"; Title = "Discos e SSD"; Subtitle = "Saúde, temperatura, teste de velocidade, relatório e reparo. SSD recebe TRIM; HDD é desfragmentado."; Build = "Build-PageDisk" },
    @{ Id = "storage"; Group = "OTIMIZAR"; Icon = "📊"; Title = "Analisador de espaço"; Subtitle = "Veja quais pastas e arquivos mais ocupam o disco e o que dá para liberar com segurança."; Build = "Build-PageStorage" },
    @{ Id = "cleanup"; Group = "OTIMIZAR"; Icon = "🧹"; Title = "Limpeza"; Subtitle = "Analisa antes de apagar; só mexe em pastas conhecidas e seguras."; Build = "Build-PageCleanup" },
    @{ Id = "startup"; Group = "OTIMIZAR"; Icon = "🚀"; Title = "Inicialização"; Subtitle = "Desative o que abre com o Windows. Nada é apagado: dá para reativar."; Build = "Build-PageStartup" },
    @{ Id = "gpu"; Group = "DIAGNÓSTICO"; Icon = "🎮"; Title = "GPU e jogos"; Subtitle = "Identifica a placa e diagnostica travamentos/crashes pelos eventos do Windows."; Build = "Build-PageGpu" },
    @{ Id = "launcher"; Group = "DIAGNÓSTICO"; Icon = "⌨"; Title = "Launcher de comandos"; Subtitle = "Veja o comando exato, rode um a um ou em sequência e acompanhe a saída."; Build = "Build-PageLauncher" },
    @{ Id = "history"; Group = "SISTEMA"; Icon = "🕘"; Title = "Histórico e desfazer"; Subtitle = "Tudo o que o WinTunex fez, com opção de desfazer."; Build = "Build-PageHistory" },
    @{ Id = "automation"; Group = "SISTEMA"; Icon = "⏱"; Title = "Automação e relatórios"; Subtitle = "Manutenção mensal, monitor na bandeja e relatórios."; Build = "Build-PageAutomation" },
    @{ Id = "about"; Group = "SISTEMA"; Icon = "ℹ"; Title = "Sobre e licença"; Subtitle = "Autoria, licença, integridade e como o WinTunex protege o seu Windows."; Build = "Build-PageAbout" }
)

function Get-PageDef { param ([string]$Id) foreach ($p in $script:PageDefs) { if ($p.Id -eq $Id) { return $p } } return $script:PageDefs[0] }

# ---- Início ----
function New-UiStatCard {
    param ([string]$Title, [string]$Value, [string]$Sub, [string]$Color = "Text", $Bar = $null, [string]$BarColor = "Accent")
    $c = New-UiCard 250
    Add-Child $c.Stack (New-UiText $Title "Small" "Muted")
    $v = New-UiText $Value "Big" $Color $false
    $v.Margin = New-Object Windows.Thickness(0, 4, 0, 0)
    Add-Child $c.Stack $v
    if ($null -ne $Bar) { Add-Child $c.Stack (New-UiBar $Bar $BarColor) }
    $s = New-UiText $Sub "Small" "Muted"
    $s.Margin = New-Object Windows.Thickness(0, 6, 0, 0)
    Add-Child $c.Stack $s
    return $c
}

function Build-PageHome {
    $root = New-UiPanel
    $health = $script:Cache["health"]
    $opt = $script:Cache["optimize"]

    # Aviso de licença: só aparece quando importa (avaliação, expirada, cópia alterada, política).
    $notes = @()
    if ($null -ne $script:License) {
        if ($script:License.Status -eq "eval") { $notes += @{ T = ("Avaliação: " + $script:License.DaysLeft + " dia(s) restante(s). Uso comercial exige licença (Sobre e licença)."); C = "Warn" } }
        elseif ($script:License.Status -in @("eval-expired", "license-expired")) { $notes += @{ T = ($script:License.Message); C = "Bad" } }
    }
    if ($null -ne $script:Integrity -and $script:Integrity.Status -in @("modified", "badsig")) { $notes += @{ T = ("Aviso de integridade: " + $script:Integrity.Message); C = "Bad" } }
    if ((Get-PBPolicy).readOnly) { $notes += @{ T = "A política da empresa deixou o WinTunex em modo somente leitura."; C = "Warn" } }
    foreach ($n in $notes) {
        $nc = New-UiCard; $nc.Border.Margin = New-Object Windows.Thickness(0, 0, 0, 10); $nc.Border.Padding = New-Object Windows.Thickness(14, 10, 14, 10)
        Add-Child $nc.Stack (New-UiText $n.T "Small" $n.C)
        Add-Child $root $nc.Border
    }

    # --- Destaque: medidor + otimizar agora ---
    $hero = New-UiCard
    $hero.Border.Padding = New-Object Windows.Thickness(24)
    $hero.Border.Margin = New-Object Windows.Thickness(0, 0, 0, 14)
    $g = New-UiGrid @("172", "*")
    $pct = 0; $center = "—"; $col = "Muted"; $cap = "sem leitura"
    if ($null -ne $health) {
        $sc = Get-PBHealthScore $health
        $pct = $sc.Score; $center = [string]$sc.Score; $cap = $sc.Grade
        $col = "Accent"; if ($sc.Score -lt 90) { $col = "Warn" }; if ($sc.Score -lt 70) { $col = "Bad" }
    }
    Set-GridCell $g (New-UiRing -Percent $pct -Size 148 -Thickness 13 -Color $col -Center $center -Caption $cap) 0
    $sp = New-UiPanel
    $sp.VerticalAlignment = "Center"
    Add-Child $sp (New-UiText "Otimização inteligente" "Title")
    $d = New-UiText "Mede o PC, limpa temporários antigos, libera o cache de RAM só se a memória estiver apertada e mostra o que ainda vale ajustar. Esta rotina automática não força escrita no SSD; a limpeza completa de RAM, estilo RAMMap, fica na página Memória RAM e roda quando você pedir." "Body" "Muted"
    $d.Margin = New-Object Windows.Thickness(0, 4, 0, 14)
    Add-Child $sp $d
    $bp = New-UiPanel "Horizontal" $true
    foreach ($b in @((New-UiButton "⚡  Otimizar agora" "optimize"), (New-UiButton "Otimizar + ajustes básicos" "optimize-base" "" "BtnGhost"), (New-UiButton "Verificar saúde" "health" "" "BtnGhost"))) {
        $b.Margin = New-Object Windows.Thickness(0, 0, 8, 8); Add-Child $bp $b
    }
    Add-Child $sp $bp
    if ($null -ne $opt) {
        $verb = "liberou"; if ($opt.DryRun) { $verb = "poderia liberar" }
        $txt = "Última otimização: {0} {1}; nota {2} → {3}." -f $verb, (Format-PBBytes $opt.FreedBytes), $opt.ScoreBefore, $opt.ScoreAfter
        if ($opt.AppliedTweaks -gt 0) { $txt += " " + $opt.AppliedTweaks + $(if ($opt.DryRun) { " ajuste(s) básico(s) seriam aplicados (simulação)." } else { " ajuste(s) básico(s) aplicado(s)." }) }
        if (@($opt.PendingTweaks).Count -gt 0) { $txt += " " + @($opt.PendingTweaks).Count + " ajuste(s) básico(s) seguro(s) ainda por aplicar." }
        Add-Child $sp (New-UiPill $txt "Accent")
        if ($null -ne $opt.FirstScore -and [int]$opt.RunCount -gt 1) {
            $fw = ""; try { $fw = ([datetime]$opt.FirstWhen).ToString("dd/MM") } catch { }
            $ft = New-UiText ("Desde a primeira otimização registrada ({0}): nota {1} → {2} em {3} execuções." -f $fw, $opt.FirstScore, $opt.ScoreAfter, $opt.RunCount) "Small" "Muted"
            $ft.Margin = New-Object Windows.Thickness(0, 8, 0, 0); Add-Child $sp $ft
        }
        if ([int]$opt.ScoreBefore -eq [int]$opt.ScoreAfter -and -not $opt.DryRun) {
            $nm = New-UiText "A nota não mudou nesta execução: a otimização só atua em temporários, cache de RAM e ajustes básicos. O que ainda desconta pontos está listado em 'Por que esta nota' abaixo." "Small" "Muted"
            $nm.Margin = New-Object Windows.Thickness(0, 8, 0, 0); Add-Child $sp $nm
        }
        elseif (@($opt.Changes).Count -gt 0) {
            $cl = (@($opt.Changes) | ForEach-Object { "{0}: −{1} → −{2}" -f $_.Name, $_.From, $_.To }) -join "; "
            $cn = New-UiText ("O que mudou na nota: " + $cl) "Small" "Muted"; $cn.Margin = New-Object Windows.Thickness(0, 8, 0, 0); Add-Child $sp $cn
        }
        if ($opt.MemoryNote) { $mn = New-UiText $opt.MemoryNote "Small" "Muted"; $mn.Margin = New-Object Windows.Thickness(0, 8, 0, 0); Add-Child $sp $mn }
    }
    Set-GridCell $g $sp 1
    Add-Child $hero.Stack $g
    Add-Child $root $hero.Border

    # --- Por que esta nota: cada ponto descontado, com o motivo medido ---
    if ($null -ne $health) {
        $why = New-UiCard; $why.Border.Margin = New-Object Windows.Thickness(0, 0, 0, 14)
        Add-Child $why.Stack (New-UiText "Por que esta nota" "H2")
        $sc2 = Get-PBHealthScore $health
        $intro = ("Nota = 100 − pontos descontados ({0} no total). Cada desconto vem de uma medição deste PC. A nota avalia saúde e manutenção do Windows; ela não mede nem promete FPS. {1} itens medidos." -f $sc2.Lost, $sc2.Measured)
        $it = New-UiText $intro "Small" "Muted"; $it.Margin = New-Object Windows.Thickness(0, 0, 0, 8)
        Add-Child $why.Stack $it
        if (@($sc2.Breakdown).Count -eq 0) { Add-Child $why.Stack (New-UiText "Nenhum item desconta pontos neste momento." "Small" "Good") }
        foreach ($b in @($sc2.Breakdown)) {
            $rg = New-UiGrid @("64", "*", "auto")
            Set-GridCell $rg (New-UiText ("−" + $b.Lost) "Bold" "Warn" $false) 0
            $rp = New-UiPanel
            Add-Child $rp (New-UiText $b.Name "Bold")
            Add-Child $rp (New-UiText $b.Detail "Small" "Muted")
            Set-GridCell $rg $rp 1
            if ($b.Fix) {
                $nav2 = switch ($b.Fix) { "cleanup" { "cleanup" } "memory" { "memory" } "startup" { "startup" } "gpu" { "gpu" } "disk" { "disk" } default { "home" } }
                $fb = New-UiButton $b.FixLabel "nav" $nav2 "BtnGhost"; $fb.Margin = New-Object Windows.Thickness(8, 0, 0, 0)
                Set-GridCell $rg $fb 2
            }
            $rg.Margin = New-Object Windows.Thickness(0, 0, 0, 8)
            Add-Child $why.Stack $rg
        }
        if (@($sc2.Unmeasured).Count -gt 0) {
            $um = New-UiText ("Não medidos (não contam na nota): " + (@($sc2.Unmeasured) -join ", ")) "Small" "Muted"
            $um.Margin = New-Object Windows.Thickness(0, 4, 0, 0); Add-Child $why.Stack $um
        }
        Add-Child $root $why.Border
    }

    # --- Cartões de estado ---
    $row = New-UiPanel "Horizontal" $true
    $m = Get-PBMemoryInfo
    $mcol = "Accent"; if ($m.UsedPercent -ge 80) { $mcol = "Warn" }; if ($m.UsedPercent -ge 90) { $mcol = "Bad" }
    $c = New-UiStatCard "Memória RAM" ("{0}%" -f $m.UsedPercent) ("{0} de {1} em uso" -f (Format-PBBytes $m.UsedBytes), (Format-PBBytes $m.TotalBytes)) $mcol $m.UsedPercent $mcol
    $bp3 = New-UiPanel "Horizontal"; $bp3.Margin = New-Object Windows.Thickness(0, 12, 0, 0)
    Add-Child $bp3 (New-UiButton "Limpar RAM (RAMMap)" "ram-clean-all" "" "BtnGhost")
    Add-Child $c.Stack $bp3
    Add-Child $row $c.Border

    $dv = "—"; $dsub = "não foi possível ler"; $dpct = 0; $dcol = "Accent"
    try {
        $di = New-Object System.IO.DriveInfo ($env:SystemDrive.TrimEnd("\"))
        $dpct = [int](100 * ($di.TotalSize - $di.AvailableFreeSpace) / $di.TotalSize)
        $dv = Format-PBBytes $di.AvailableFreeSpace
        $dsub = "livres de {0} ({1})" -f (Format-PBBytes $di.TotalSize), $env:SystemDrive
        if ($dpct -ge 85) { $dcol = "Warn" }; if ($dpct -ge 93) { $dcol = "Bad" }
    }
    catch { }
    $c = New-UiStatCard "Disco do sistema" $dv $dsub "Text" $dpct $dcol
    $bp4 = New-UiPanel "Horizontal"; $bp4.Margin = New-Object Windows.Thickness(0, 12, 0, 0)
    Add-Child $bp4 (New-UiButton "Limpeza" "nav" "cleanup" "BtnGhost")
    Add-Child $c.Stack $bp4
    Add-Child $row $c.Border

    $store = Get-PBBackupStore
    $activeName = "Padrão do Windows"
    foreach ($p in (Get-PBProfileCatalog)) {
        if ($p.Apply.Count -gt 0) { $st = Get-PBProfileStatus -Profile $p -Store $store; if ($st.Active) { $activeName = $p.Name; break } }
    }
    if ($activeName -eq "Padrão do Windows" -and $store.Count -gt 0) { $activeName = "Personalizado" }
    $total = @(Get-PBTweakCatalog).Count
    $c = New-UiStatCard "Perfil ativo" $activeName ("{0} de {1} ajustes do WinTunex aplicados" -f $store.Count, $total) "Text"
    $c.Stack.Children[1].FontSize = 22
    $bp2 = New-UiPanel "Horizontal"; $bp2.Margin = New-Object Windows.Thickness(0, 12, 0, 0)
    Add-Child $bp2 (New-UiButton "Perfis" "nav" "profiles" "BtnGhost"); Add-Child $bp2 (New-UiButton "Ajustes" "nav" "tweaks" "BtnGhost")
    Add-Child $c.Stack $bp2
    Add-Child $row $c.Border
    Add-Child $root $row

    # --- Perfis rápidos ---
    Add-Child $root (New-UiText "Perfis rápidos" "H2")
    $pr = New-UiPanel "Horizontal" $true
    foreach ($p in (Get-PBProfileCatalog)) {
        if ($p.Id -eq "default") { continue }
        $pc = New-UiCard 250
        $head = New-UiPanel "Horizontal"
        Add-Child $head (New-UiText $p.Icon "Title" "Text" $false)
        $nm = New-UiText $p.Name "Bold" "Text" $false; $nm.Margin = New-Object Windows.Thickness(8, 0, 0, 0); $nm.VerticalAlignment = "Center"
        Add-Child $head $nm
        Add-Child $pc.Stack $head
        $st = Get-PBProfileStatus -Profile $p -Store $store
        $pill = New-UiPill $(if ($st.Active) { "● ativo" } else { "{0}/{1} ajustes" -f $st.Applied, $st.Total }) $(if ($st.Active) { "Good" } else { "Muted" })
        $pill.Margin = New-Object Windows.Thickness(0, 10, 0, 10)
        Add-Child $pc.Stack $pill
        $bb = New-UiButton "Aplicar" "profile" $p.Id "BtnGhost"; $bb.HorizontalAlignment = "Left"
        Add-Child $pc.Stack $bb
        Add-Child $pr $pc.Border
    }
    Add-Child $root $pr

    # --- Verificações ---
    Add-Child $root (New-UiText "Verificações" "H2")
    if ($null -eq $health) {
        Add-Child $root (New-UiText "Clique em 'Verificar saúde' (ou 'Otimizar agora') para analisar disco, RAM, antivírus, inicialização, estabilidade da GPU e mais. Verificar não altera nada." "Body" "Muted")
    }
    else {
        foreach ($x in $health) {
            $card = New-UiCard; $card.Border.Padding = New-Object Windows.Thickness(14, 9, 14, 9); $card.Border.Margin = New-Object Windows.Thickness(0, 0, 0, 7)
            $g = New-UiGrid @("24", "*", "auto", "auto")
            $dot = New-UiText "●" "Body" (Get-StatusBrushName $x.Status)
            Set-GridCell $g $dot 0
            $sp = New-UiPanel
            Add-Child $sp (New-UiText $x.Name "Bold")
            Add-Child $sp (New-UiText $x.Detail "Small" "Muted")
            Set-GridCell $g $sp 1
            if ($x.Fix) {
                $nav = switch ($x.Fix) { "cleanup" { "cleanup" } "memory" { "memory" } "startup" { "startup" } "gpu" { "gpu" } "disk" { "disk" } default { "home" } }
                $btn = New-UiButton $x.FixLabel "nav" $nav "BtnGhost"; $btn.Margin = New-Object Windows.Thickness(8, 0, 0, 0)
                Set-GridCell $g $btn 2
            }
            if ($null -ne $x.Penalty) {
                $pt = "0"; $pc2 = "Muted"
                if ($x.Id -eq "tweaks") { $pt = "" }
                elseif ($x.Measured -eq $false) { $pt = "não medido" }
                elseif ([double]$x.Penalty -gt 0) { $pt = "−" + $x.Penalty; $pc2 = "Warn" }
                $ptx = New-UiText $pt "Small" $pc2 $false; $ptx.VerticalAlignment = "Center"; $ptx.Margin = New-Object Windows.Thickness(10, 0, 0, 0)
                Set-GridCell $g $ptx 3
            }
            Add-Child $card.Stack $g
            Add-Child $root $card.Border
        }
    }
    return $root
}

# ---- Monitor ----
$script:MonUi = @{}
$script:MonHist = @{}
$script:MonState = $null
$script:MonWorker = $null
$script:MonTimer = $null
$script:MonTop = @{}

function New-MonTile {
    param ([string]$Key, [string]$Title)
    $card = New-UiCard 268
    Add-Child $card.Stack (New-UiText $Title "Small" "Muted")
    $v = New-UiText "--" "Big"
    $sub = New-UiText " " "Small" "Muted"
    $canvas = New-Object Windows.Controls.Canvas
    $canvas.Height = 44; $canvas.Width = 232; $canvas.ClipToBounds = $true; $canvas.Margin = New-Object Windows.Thickness(0, 8, 0, 0)
    $fill = New-Object Windows.Shapes.Polygon
    $fill.Fill = $script:BS.Accent
    $line = New-Object Windows.Shapes.Polyline
    $line.Stroke = $script:B.Accent; $line.StrokeThickness = 1.6; $line.StrokeLineJoin = "Round"
    [void]$canvas.Children.Add($fill)
    [void]$canvas.Children.Add($line)
    Add-Child $card.Stack $v; Add-Child $card.Stack $sub; Add-Child $card.Stack $canvas
    $script:MonUi[$Key] = @{ Value = $v; Sub = $sub; Line = $line; Fill = $fill; Level = "" }
    $script:MonHist[$Key] = New-Object System.Collections.Generic.List[double]
    return $card.Border
}

function Update-MonTile {
    # Warn/Bad em % do máximo da escala; a cor do gráfico e do número acompanha o nível.
    param ([string]$Key, [string]$Value, [string]$Sub, [double]$Sample, [double]$Max = 100, [double]$WarnPct = 80, [double]$BadPct = 92)
    $ui = $script:MonUi[$Key]
    if ($null -eq $ui) { return }
    $ui.Value.Text = $Value
    $ui.Sub.Text = $Sub
    if ($Max -le 0) { $Max = 1 }
    $lvlPct = 100 * [math]::Min($Sample, $Max) / $Max
    $lvl = "Accent"; if ($lvlPct -ge $WarnPct) { $lvl = "Warn" }; if ($lvlPct -ge $BadPct) { $lvl = "Bad" }
    if ($ui.Level -ne $lvl) {
        $ui.Level = $lvl
        $ui.Line.Stroke = $script:B[$lvl]
        $ui.Fill.Fill = $script:BS[$lvl]
        $ui.Value.Foreground = $(if ($lvl -eq "Accent") { $script:B.Text } else { $script:B[$lvl] })
    }
    $h = $script:MonHist[$Key]
    $h.Add($Sample)
    while ($h.Count -gt 60) { $h.RemoveAt(0) }
    $pc = New-Object Windows.Media.PointCollection
    $fc = New-Object Windows.Media.PointCollection
    $step = 232.0 / 59.0
    $x0 = (60 - $h.Count) * $step          # o ponto mais novo fica sempre na direita
    $i = 0
    [void]$fc.Add((New-Object Windows.Point($x0, 44.0)))
    foreach ($s in $h) {
        $x = $x0 + $i * $step
        $y = 44.0 - ([math]::Min($s, $Max) / $Max * 42.0) - 1
        $pt = New-Object Windows.Point($x, $y)
        [void]$pc.Add($pt); [void]$fc.Add($pt)
        $i++
    }
    [void]$fc.Add((New-Object Windows.Point(($x0 + ($h.Count - 1) * $step), 44.0)))
    $ui.Line.Points = $pc
    $ui.Fill.Points = $fc
}

function Build-PageMonitor {
    $root = New-UiPanel
    $script:MonUi = @{}
    $script:MonHist = @{}
    $wrap = New-UiPanel "Horizontal" $true
    foreach ($t in @(@("cpu", "CPU"), @("ram", "Memória RAM"), @("gpu", "GPU (carga máxima por motor)"), @("vram", "Memória de vídeo (VRAM)"), @("disk", "Disco"), @("net", "Rede"), @("temp", "Temperatura (zona térmica ACPI)"))) {
        Add-Child $wrap (New-MonTile $t[0] $t[1])
    }
    Add-Child $root $wrap

    $cols = New-UiPanel "Horizontal" $true
    $c1 = New-UiCard 410; Add-Child $c1.Stack (New-UiText "Mais CPU agora" "Bold")
    $script:MonTop.Cpu = New-UiText "coletando..." "Mono" "Gray" $false
    Add-Child $c1.Stack $script:MonTop.Cpu
    $c2 = New-UiCard 410; Add-Child $c2.Stack (New-UiText "Mais RAM agora" "Bold")
    $script:MonTop.Ram = New-UiText "coletando..." "Mono" "Gray" $false
    Add-Child $c2.Stack $script:MonTop.Ram
    Add-Child $cols $c1.Border; Add-Child $cols $c2.Border
    Add-Child $root $cols

    $selfCard = New-UiCard
    Add-Child $selfCard.Stack (New-UiText "Consumo do próprio WinTunex" "Bold")
    $script:MonTop.Self = New-UiText "coletando..." "Mono" "Gray" $false
    Add-Child $selfCard.Stack $script:MonTop.Self
    Add-Child $root $selfCard.Border
    $bp = New-UiPanel "Horizontal"
    Add-Child $bp (New-UiButton "Limpar RAM (RAMMap)" "ram-clean-all")
    Add-Child $bp (New-UiButton "Perfil Games" "profile" "games" "BtnGhost")
    Add-Child $root $bp
    Add-Child $root (New-UiText "A temperatura vem da zona térmica ACPI, que nem todo PC expõe e nem sempre corresponde à CPU/GPU. Para a temperatura real da placa de vídeo, use o overlay do Radeon Software/Adrenalin. Carga da GPU e VRAM vêm dos contadores do Windows (iguais aos do Gerenciador de Tarefas)." "Small" "Muted")
    $root.Children[$root.Children.Count - 1].Margin = New-Object Windows.Thickness(0, 14, 0, 0)

    Start-GuiMonitor
    return $root
}

function Start-GuiMonitor {
    Stop-GuiMonitor
    $script:MonState = [hashtable]::Synchronized(@{ Run = $true; Snap = $null; Error = $null })
    $script:MonWorker = Start-PBMonitorWorker -State $script:MonState -IntervalMs 3000
    $script:MonTimer = New-Object Windows.Threading.DispatcherTimer
    $script:MonTimer.Interval = [timespan]::FromSeconds(1)
    $script:MonTimer.Add_Tick({ Update-GuiMonitor })
    $script:MonTimer.Start()
}

function Stop-GuiMonitor {
    if ($null -ne $script:MonTimer) { try { $script:MonTimer.Stop() } catch { } $script:MonTimer = $null }
    if ($null -ne $script:MonWorker) { try { Stop-PBMonitorWorker $script:MonWorker } catch { } $script:MonWorker = $null }
}

function Update-GuiMonitor {
    if ($script:CurrentPage -ne "monitor" -or $null -eq $script:MonState) { return }
    # Janela minimizada: o coletor pausa e não consome nada.
    $script:MonState.Pause = ($script:Window.WindowState -eq [Windows.WindowState]::Minimized)
    $s = $script:MonState.Snap
    if ($null -eq $s -or $s.Time -eq $script:MonLastTime) { return }
    $script:MonLastTime = $s.Time
    Update-MonTile "cpu" ("{0}%" -f $s.Cpu) " " $s.Cpu
    Update-MonTile "ram" ("{0}%" -f $s.RamPercent) ("{0} de {1}" -f (Format-PBBytes $s.RamUsed), (Format-PBBytes $s.RamTotal)) $s.RamPercent
    Update-MonTile "gpu" ("{0}%" -f $s.GpuUtil) " " $s.GpuUtil
    $vt = $s.GpuVramTotal
    $vsub = Format-PBBytes $s.GpuVramUsed; if ($vt -gt 0) { $vsub = "{0} de {1}" -f (Format-PBBytes $s.GpuVramUsed), (Format-PBBytes $vt) }
    $vp = 0; if ($vt -gt 0) { $vp = 100 * $s.GpuVramUsed / $vt }
    Update-MonTile "vram" ("{0:N0}%" -f $vp) $vsub $vp
    Update-MonTile "disk" ("{0}%" -f $s.Disk) ("leitura {0}/s · escrita {1}/s" -f (Format-PBBytes $s.DiskRead), (Format-PBBytes $s.DiskWrite)) $s.Disk
    $net = $s.NetDown + $s.NetUp
    $hn = $script:MonHist["net"]; $mx = 1MB; foreach ($v in $hn) { if ($v -gt $mx) { $mx = $v } }; if ($net -gt $mx) { $mx = $net }
    Update-MonTile "net" ("↓ {0}/s" -f (Format-PBBytes $s.NetDown)) ("↑ {0}/s" -f (Format-PBBytes $s.NetUp)) $net $mx 101 101
    if ($null -ne $s.TempC) { Update-MonTile "temp" ("{0} °C" -f $s.TempC) " " $s.TempC 110 68 77 } else { Update-MonTile "temp" "n/d" "O Windows não expõe sensor ACPI neste PC" 0 }

    if ($script:MonTop.Self -and $null -ne $s.Self) {
        $script:MonTop.Self.Text = ("CPU {0:N1}%  ·  RAM {1}  ·  gravou {2} em disco desde que abriu" -f $s.Self.CpuPercent, (Format-PBBytes $s.Self.RamBytes), (Format-PBBytes $s.Self.WrittenBytes))
    }
    if ($script:MonTop.Cpu) {
        $lines = @(); foreach ($p in $s.TopCpu) { $lines += ("{0,-26} {1,6:N1}%" -f $p.Name, $p.Cpu) }
        $script:MonTop.Cpu.Text = ($lines -join "`n")
        $lines = @(); foreach ($p in $s.TopRam) { $lines += ("{0,-26} {1,10}" -f $p.Name, (Format-PBBytes $p.RamBytes)) }
        $script:MonTop.Ram.Text = ($lines -join "`n")
    }
}

# ---- Perfis ----
function Build-PageProfiles {
    $root = New-UiPanel
    $store = Get-PBBackupStore
    foreach ($p in (Get-PBProfileCatalog)) {
        $card = New-UiCard; $card.Border.Margin = New-Object Windows.Thickness(0, 0, 0, 12)
        $g = New-UiGrid @("46", "*", "auto")
        Set-GridCell $g (New-UiText $p.Icon "Big") 0
        $sp = New-UiPanel
        Add-Child $sp (New-UiText $p.Name "Title")
        Add-Child $sp (New-UiText $p.Description "Body" "Muted")
        $st = Get-PBProfileStatus -Profile $p -Store $store
        if ($p.Apply.Count -gt 0) {
            $txt = "{0} de {1} ajustes aplicados" -f $st.Applied, $st.Total
            $col = "Muted"; if ($st.Active) { $col = "Good"; $txt = "● Ativo — " + $txt }
            Add-Child $sp (New-UiText $txt "Small" $col)
        }
        $sp.Margin = New-Object Windows.Thickness(8, 0, 12, 0)
        Set-GridCell $g $sp 1
        $label = "Aplicar"; if ($p.Id -eq "default") { $label = "Restaurar" }
        $style = "BtnPrimary"; if ($p.Id -eq "default") { $style = "BtnDanger" }
        $btn = New-UiButton $label "profile" $p.Id $style
        $btn.VerticalAlignment = "Center"
        Set-GridCell $g $btn 2
        Add-Child $card.Stack $g
        Add-Child $root $card.Border
    }
    Add-Child $root (New-UiText "Todo ajuste guarda o valor original e pode ser desfeito pelo próprio WinTunex, sem depender do ponto de restauração do Windows. Marque 'Modo simulação' (canto superior direito) para ver exatamente o que seria feito sem alterar nada." "Small" "Muted")
    $rc = New-Object Windows.Controls.CheckBox
    $rc.Content = "Também criar um ponto de restauração do Windows antes de aplicar (só se a Proteção do Sistema já estiver ligada; o WinTunex nunca a liga)"
    $rc.Margin = New-Object Windows.Thickness(0, 12, 0, 0)
    $rc.IsChecked = [bool](Get-PBSetting -Name "restorePoint" -Default $false)
    $rc.Add_Click({ param($s, $e) Set-PBSetting -Name "restorePoint" -Value ([bool]$s.IsChecked) })
    Add-Child $root $rc
    $bp = New-UiPanel "Horizontal"; $bp.Margin = New-Object Windows.Thickness(0, 10, 0, 0)
    Add-Child $bp (New-UiButton "Criar ponto de restauração agora" "restore-point" "" "BtnGhost")
    Add-Child $root $bp
    return $root
}

# ---- Ajustes ----
$script:TweakFilter = "Todos"

function Build-PageTweaks {
    $root = New-UiPanel
    $ov = @(Get-PBTweakOverview)
    $cats = @(); foreach ($o in $ov) { if ($cats -notcontains $o.Tweak.Category) { $cats += $o.Tweak.Category } }
    $activeCount = @($ov | Where-Object { $_.State -ne "Off" -or $_.HasBackup }).Count

    # Filtros por categoria
    $chips = New-UiPanel "Horizontal" $true
    $chips.Margin = New-Object Windows.Thickness(0, 0, 0, 6)
    $labels = @("Todos", "Ativos") + $cats
    if ($labels -notcontains $script:TweakFilter) { $script:TweakFilter = "Todos" }
    foreach ($l in $labels) {
        $n = $ov.Count
        if ($l -eq "Ativos") { $n = $activeCount } elseif ($l -ne "Todos") { $n = @($ov | Where-Object { $_.Tweak.Category -eq $l }).Count }
        $style = "BtnGhost"; if ($l -eq $script:TweakFilter) { $style = "BtnPrimary" }
        $b = New-UiButton ("{0}  {1}" -f $l, $n) "tweak-filter" $l $style
        $b.Padding = New-Object Windows.Thickness(12, 5, 12, 5)
        $b.Margin = New-Object Windows.Thickness(0, 0, 8, 8)
        Add-Child $chips $b
    }
    Add-Child $root $chips

    $shown = @($ov | Where-Object {
            if ($script:TweakFilter -eq "Todos") { $true }
            elseif ($script:TweakFilter -eq "Ativos") { $_.State -ne "Off" -or $_.HasBackup }
            else { $_.Tweak.Category -eq $script:TweakFilter }
        })
    if ($shown.Count -eq 0) { Add-Child $root (New-UiText "Nenhum ajuste nesta visão." "Body" "Muted") }

    $lastCat = ""
    foreach ($o in $shown) {
        $t = $o.Tweak
        if ($script:TweakFilter -in @("Todos", "Ativos") -and $t.Category -ne $lastCat) { Add-Child $root (New-UiText $t.Category "H2"); $lastCat = $t.Category }
        $card = New-UiCard; $card.Border.Margin = New-Object Windows.Thickness(0, 0, 0, 8); $card.Border.Padding = New-Object Windows.Thickness(14, 11, 14, 11)
        $g = New-UiGrid @("108", "*", "auto")
        $pillText = "Desligado"; $pillCol = "Muted"
        if ($o.State -eq "Applied") { $pillText = "● Ativo"; $pillCol = "Good" } elseif ($o.State -eq "Partial") { $pillText = "◐ Parcial"; $pillCol = "Warn" }
        Set-GridCell $g (New-UiPill $pillText $pillCol) 0
        $sp = New-UiPanel
        $riskCol = "Muted"; if ($t.Risk -eq "Moderado") { $riskCol = "Warn" } elseif ($t.Risk -eq "Avançado") { $riskCol = "Bad" }
        $head = New-UiPanel "Horizontal"
        Add-Child $head (New-UiText $t.Name "Bold")
        $rk = New-UiText ("   " + $t.Risk + $(if ($t.Reboot) { " · exige reiniciar" } else { "" })) "Small" $riskCol; $rk.VerticalAlignment = "Center"
        Add-Child $head $rk
        Add-Child $sp $head
        Add-Child $sp (New-UiText $t.Description "Small" "Muted")
        $sp.Margin = New-Object Windows.Thickness(0, 0, 12, 0)
        Set-GridCell $g $sp 1
        if ($o.State -eq "Applied" -or $o.HasBackup -or $o.State -eq "Partial") { $b = New-UiButton "Desfazer" "tweak-revert" $t.Id "BtnGhost" }
        else { $b = New-UiButton "Aplicar" "tweak-apply" $t.Id "BtnPrimary" }
        $b.VerticalAlignment = "Center"
        Set-GridCell $g $b 2
        Add-Child $card.Stack $g
        Add-Child $root $card.Border
    }
    $bp = New-UiPanel "Horizontal"; $bp.Margin = New-Object Windows.Thickness(0, 14, 0, 0)
    Add-Child $bp (New-UiButton "Desfazer tudo" "revert-all" "" "BtnDanger")
    Add-Child $bp (New-UiButton "Exportar backup dos originais" "export-backup" "" "BtnGhost")
    Add-Child $root $bp
    return $root
}

# ---- Memória ----
$script:RamChecks = @{}
function Build-PageMemory {
    $root = New-UiPanel
    $script:RamChecks = @{}
    $m = Get-PBMemoryInfo
    $row = New-UiPanel "Horizontal" $true
    foreach ($t in @(@("Em uso", ("{0}%" -f $m.UsedPercent), ("{0} de {1}" -f (Format-PBBytes $m.UsedBytes), (Format-PBBytes $m.TotalBytes))), @("Livre", (Format-PBBytes $m.FreeBytes), "memória disponível sem cache"), @("Em espera (standby)", (Format-PBBytes $m.StandbyBytes), "cache que o Windows pode devolver"), @("Modificada", (Format-PBBytes $m.ModifiedBytes), "aguardando gravar em disco"))) {
        $c = New-UiCard 268
        Add-Child $c.Stack (New-UiText $t[0] "Small" "Muted"); Add-Child $c.Stack (New-UiText $t[1] "Big"); Add-Child $c.Stack (New-UiText $t[2] "Small" "Muted")
        Add-Child $row $c.Border
    }
    Add-Child $root $row

    Add-Child $root (New-UiText "Limpeza igual ao RAMMap" "H2")
    $intro = New-UiText "Cada operação abaixo é a mesma do menu Empty do RAMMap (mesma chamada do Windows). Marque o que quiser e rode: não há checagem de 'não é necessário', ela sempre executa." "Small" "Muted"
    $intro.Margin = New-Object Windows.Thickness(0, 0, 0, 8)
    Add-Child $root $intro
    foreach ($s in @(Get-PBRamCleanSteps)) {
        $card = New-UiCard; $card.Border.Margin = New-Object Windows.Thickness(0, 0, 0, 8); $card.Border.Padding = New-Object Windows.Thickness(14, 10, 14, 10)
        $g = New-UiGrid @("30", "*", "auto")
        $cb = New-Object Windows.Controls.CheckBox; $cb.IsChecked = $true; $cb.VerticalAlignment = "Center"
        $script:RamChecks[$s.Id] = $cb
        Set-GridCell $g $cb 0
        $sp = New-UiPanel
        Add-Child $sp (New-UiText ($s.Name + "   · RAMMap: " + $s.RamMap) "Bold")
        Add-Child $sp (New-UiText $s.Detail "Small" "Muted")
        Set-GridCell $g $sp 1
        $sw = New-UiText $s.Switch "Mono" "Accent"; $sw.VerticalAlignment = "Center"
        Set-GridCell $g $sw 2
        Add-Child $card.Stack $g
        Add-Child $root $card.Border
    }
    $bp = New-UiPanel "Horizontal" $true; $bp.Margin = New-Object Windows.Thickness(0, 6, 0, 0)
    foreach ($b in @((New-UiButton "🧠  Limpar RAM agora" "ram-clean"), (New-UiButton "Limpar tudo (Empty All)" "ram-clean-all" "" "BtnGhost"), (New-UiButton "Só standby (leve)" "mem-light" "" "BtnGhost"), (New-UiButton "Usar o RAMMap oficial" "rammap" "" "BtnGhost"))) {
        $b.Margin = New-Object Windows.Thickness(0, 0, 8, 8); Add-Child $bp $b
    }
    Add-Child $root $bp
    $n = New-UiText ("O que esperar, sem enfeite: a lista modificada é gravada no disco (escrita no SSD) e os programas abertos precisam buscar de volta o que o Windows tirou deles, então o PC pode ficar 1 a 3 segundos mais lento logo depois e o ganho de RAM livre não dura se você continuar usando os mesmos arquivos. É o mesmo efeito do RAMMap. Por isso o WinTunex só faz isso quando você clica; a rotina 'Otimizar agora' e a manutenção automática continuam só limpando quando a memória está realmente apertada.`n`nO RAMMap oficial (Sysinternals) é baixado só quando você usa esse botão; vale a licença da Microsoft. Os mesmos comandos aparecem no registro, com a opção equivalente do RAMMap (-Ew, -Es, -Em, -Et, -E0). Exige Administrador.") "Small" "Muted"
    $n.Margin = New-Object Windows.Thickness(0, 10, 0, 0)
    Add-Child $root $n
    return $root
}

# ---- Gaming Runtime ----
# Seleção da página Gaming (visual até clicar em APLICAR). Plano de FPS/CPU em cache: a leitura usa CIM e não deve rodar a cada clique.
$script:GameSel = @{ Fps = ""; Cpu = $null; CpuApplied = $null; Hz = 0; Plan = $null; CpuPlan = $null; Topo = $null }
try { $script:GameSel.Fps = [string](Get-PBSetting -Name "fpsMode" -Default "vrr") } catch { $script:GameSel.Fps = "vrr" }

function New-UiOption {
    # Cartão selecionável no estilo do modelo (borda colorida quando ativo). Bloqueado: esmaecido e explica o motivo ao clicar.
    param ([string]$Title, [string]$TagText, [string]$TagColor, [string]$Sub, [string]$Desc, [bool]$Selected, [string]$SelColor, [string]$Cmd, [string]$Id, $Extra, [bool]$Locked = $false)
    $b = New-Object Windows.Controls.Border
    $b.CornerRadius = New-Object Windows.CornerRadius(9)
    $b.Padding = New-Object Windows.Thickness(14, 11, 14, 11)
    $b.Margin = New-Object Windows.Thickness(0, 0, 0, 10)
    $b.BorderThickness = New-Object Windows.Thickness(1)
    $b.Background = (New-Brush "#0B0B0B"); $b.BorderBrush = $script:B.Border
    if ($Selected) { $b.BorderBrush = $script:B[$SelColor]; $b.Background = $script:BS[$SelColor] }
    if ($Locked) { $b.Opacity = 0.6 }
    $b.Cursor = [Windows.Input.Cursors]::Hand
    $s = New-Object Windows.Controls.StackPanel
    $g = New-UiGrid @("*", "auto")
    $tt = New-UiText $(if ($Selected) { "● " + $Title } else { "○ " + $Title }) "Bold" "White" $false
    $tt.FontSize = 13.5
    Set-GridCell $g $tt 0
    Set-GridCell $g (New-UiPill $TagText $TagColor) 1
    [void]$s.Children.Add($g)
    $subTxt = New-UiText $Sub "Mono" "Gray"; $subTxt.FontSize = 11; $subTxt.Margin = New-Object Windows.Thickness(0, 5, 0, 2)
    [void]$s.Children.Add($subTxt)
    $descTxt = New-UiText $Desc "Small" "Muted"; $descTxt.FontSize = 11.5
    [void]$s.Children.Add($descTxt)
    $b.Child = $s
    $b.Tag = @{ Cmd = $Cmd; Id = $Id; Extra = $Extra }
    $b.Add_MouseLeftButtonUp({ param($s2, $e2) Invoke-GuiCommand $s2.Tag })
    return $b
}

function New-UiMetric {
    param ([string]$Label, [string]$Value, [string]$Sub, [string]$Color = "White")
    $c = New-UiCard
    $c.Border.Margin = New-Object Windows.Thickness(0, 0, 12, 12); $c.Border.Padding = New-Object Windows.Thickness(15, 12, 15, 12)
    $l = New-UiText $Label "Small" "Muted" $false; $l.FontWeight = "Bold"; $l.FontFamily = New-Object Windows.Media.FontFamily("Cascadia Mono, Consolas"); $l.FontSize = 10.5
    Add-Child $c.Stack $l
    $v = New-UiText $Value "Big" $Color $false; $v.FontSize = 26; $v.Margin = New-Object Windows.Thickness(0, 6, 0, 2)
    Add-Child $c.Stack $v
    Add-Child $c.Stack (New-UiText $Sub "Small" "Muted")
    return $c.Border
}

function New-UiSwitch {
    param ([string]$Key, [string]$Label, [bool]$Default, [string]$Tip = "")
    $cb = New-Object Windows.Controls.CheckBox
    $cb.Style = $script:Window.FindResource("SwitchCheck")
    $cb.Content = $Label
    $cb.Margin = New-Object Windows.Thickness(0, 4, 20, 4)
    $cb.Tag = $Key
    if ($Tip) { $cb.ToolTip = $Tip }
    $cb.IsChecked = [bool](Get-PBSetting -Name ("gameT_" + $Key) -Default $Default)
    $cb.Add_Click({ param($s3, $e3) Set-PBSetting -Name ("gameT_" + $s3.Tag) -Value ([bool]$s3.IsChecked) })
    return $cb
}

function Build-PageGaming {
    $root = New-UiPanel
    $gs = $script:GameSel
    if ($null -eq $gs.Plan) {
        $adv = Get-PBFrameCapAdvice
        $gs.Hz = [int]$adv.RefreshHz
        $gs.Plan = @(Get-PBFpsModePlan -RefreshHz $gs.Hz)
        $gs.CpuPlan = @(Get-PBCpuLevelPlan)
        $gs.Topo = Get-PBCpuTopology
    }
    if ($null -eq $gs.CpuApplied) { $gs.CpuApplied = [int](Get-PBCpuLevelState) }
    if ($null -eq $gs.Cpu) { $gs.Cpu = [int]$gs.CpuApplied }
    $drv = 0; foreach ($m in $gs.Plan) { if ($m.Id -eq "vrr") { $drv = $m.Driver } }
    $hzTxt = "n/d"; if ($gs.Hz -ge 50) { $hzTxt = ("{0} Hz" -f $gs.Hz) }
    $drvTxt = "—"; if ($drv -gt 0) { $drvTxt = ("{0} FPS" -f $drv) }
    $cpuTxt = "—"; $cpuSub = "CPU não identificada"
    if ($gs.Topo.Cores -gt 0) { $cpuTxt = ("{0}N / {1}T" -f $gs.Topo.Cores, $gs.Topo.Logical); $cpuSub = $gs.Topo.Name }

    # Telemetria: só o que é lido de verdade. FPS/1% low/frametime exigem PresentMon/CapFrameX e não são inventados.
    $tg = New-UiGrid @("*", "*", "*", "*")
    Set-GridCell $tg (New-UiMetric "MONITOR" $hzTxt "Taxa de atualização detectada" "Accent") 0
    Set-GridCell $tg (New-UiMetric "LIMITE NO DRIVER (VRR)" $drvTxt "Taxa do monitor − 3 (modo VRR Hybrid)" "Good") 1
    Set-GridCell $tg (New-UiMetric "CPU" $cpuTxt $cpuSub "White") 2
    Set-GridCell $tg (New-UiMetric "FPS / 1% LOW / FRAMETIME" "—" "Não medido aqui: use CapFrameX ou PresentMon (ver validação abaixo)" "Muted") 3
    Add-Child $root $tg

    $cols = New-UiGrid @("*", "*")
    # --- Modo de limite de FPS
    $pf = New-UiCard; $pf.Border.Margin = New-Object Windows.Thickness(0, 0, 12, 12)
    $h = New-UiText "LIMITE DE FPS" "Bold" "White" $false; $h.FontSize = 13
    Add-Child $pf.Stack $h
    $hs = New-UiText "Escolha o modo; vale ao clicar em APLICAR." "Small" "Muted"; $hs.Margin = New-Object Windows.Thickness(0, 2, 0, 12)
    Add-Child $pf.Stack $hs
    foreach ($m in $gs.Plan) {
        $sel = ($gs.Fps -eq $m.Id)
        $tag = $m.Tag; if ($sel) { $tag = "ATIVO" }
        $col = "Muted"; if ($sel) { $col = "Accent" } elseif ($m.Id -eq "vrr") { $col = "Good" }
        Add-Child $pf.Stack (New-UiOption $m.Name $tag $col $m.Sub $m.Desc $sel "Accent" "gr-pick" "fps" $m.Id)
    }
    Set-GridCell $cols $pf.Border 0

    # --- Níveis de CPU
    $pc = New-UiCard; $pc.Border.Margin = New-Object Windows.Thickness(0, 0, 0, 12)
    $h2 = New-UiText "AJUSTE DE CPU" "Bold" "White" $false; $h2.FontSize = 13
    Add-Child $pc.Stack $h2
    $hs2 = New-UiText "Só o Level 1 é aplicado pelo WinTunex. Os outros ficam travados, com o motivo." "Small" "Muted"; $hs2.Margin = New-Object Windows.Thickness(0, 2, 0, 12)
    Add-Child $pc.Stack $hs2
    foreach ($lv in $gs.CpuPlan) {
        if ($lv.Available) {
            $sel = ($gs.Cpu -eq 1)
            $tag = $lv.Tag; $col = "Good"; if ($gs.CpuApplied -eq 1) { $tag = "APLICADO" }
            $dsc = $lv.Desc; if ($lv.Note) { $dsc += " " + $lv.Note }
            # clicar de novo no Level 1 selecionado tira a seleção (APLICAR então desfaz)
            $val = 1; if ($sel) { $val = 0 }
            Add-Child $pc.Stack (New-UiOption $lv.Name $tag $col $lv.Sub $dsc $sel "Good" "gr-pick" "cpu" $val)
        }
        else {
            $col = "Muted"; if ($lv.Risk -eq "extreme") { $col = "Bad" }
            Add-Child $pc.Stack (New-UiOption $lv.Name $lv.Tag $col $lv.Sub $lv.Desc $false "Muted" "gr-locked" "cpu" $lv.Reason $true)
        }
    }
    Set-GridCell $cols $pc.Border 1
    Add-Child $root $cols

    # --- Barra de ação: onde aplicar + APLICAR
    $bar = New-Object Windows.Controls.Border
    $bar.Background = (New-Brush "#050505"); $bar.BorderBrush = $script:B.Border; $bar.BorderThickness = New-Object Windows.Thickness(1)
    $bar.CornerRadius = New-Object Windows.CornerRadius(12); $bar.Padding = New-Object Windows.Thickness(16, 10, 16, 10); $bar.Margin = New-Object Windows.Thickness(0, 0, 0, 14)
    $bg = New-UiGrid @("*", "auto")
    $sw = New-UiPanel "Horizontal" $true
    Add-Child $sw (New-UiSwitch "shortcuts" "Atalhos leves (Discord + Steam)" $true "Cria 'Discord (leve)' e 'Steam (leve)' na Área de Trabalho, sem GPU no launcher. Os originais não mudam.")
    Add-Child $sw (New-UiSwitch "epic" "Epic leve (15 FPS na interface)" $false "Limita o FPS da interface do Epic Games Launcher pelo Engine.ini, com cópia do original.")
    Add-Child $sw (New-UiSwitch "cache" "Limpar cache dos launchers" $true "Só caches regeneráveis do Discord, Steam e Epic.")
    Set-GridCell $bg $sw 0
    $ap = New-UiPanel "Horizontal"
    $ro = New-UiText ("PERFIL: " + $gs.Fps.ToUpper() + " + CPU " + $(if ([int]$gs.Cpu -eq 1) { "LEVEL 1" } else { "SEM AJUSTE" })) "Mono" "Gray" $false
    $ro.FontSize = 11; $ro.VerticalAlignment = "Center"; $ro.Margin = New-Object Windows.Thickness(0, 0, 14, 0)
    Add-Child $ap $ro
    $bu = New-UiButton "APLICAR" "gr-apply"; $bu.Padding = New-Object Windows.Thickness(24, 9, 24, 9)
    Add-Child $ap $bu
    $bz = New-UiButton "Desfazer" "gr-undo" "" "BtnGhost"
    Add-Child $ap $bz
    $ap.VerticalAlignment = "Center"
    Set-GridCell $bg $ap 1
    $bar.Child = $bg
    Add-Child $root $bar
    $nt = New-UiText "Fortnite: se estiver instalado e fechado, o limite do jogo é gravado no GameUserSettings.ini (com cópia e sem travar o arquivo). Warzone, Apex e PUBG não são alterados: arquivos de configuração deles ficam para você ajustar dentro do jogo. O Discord e o Steam têm também ajustes manuais, listados abaixo." "Small" "Muted"
    Add-Child $root $nt

    Add-Child $root (New-UiText "Ferramentas avançadas" "H2")
    $c1 = New-UiCard
    Add-Child $c1.Stack (New-UiText "Preparar para jogar" "Title")
    Add-Child $c1.Stack (New-UiText "Aplica o perfil Games (reversível) e limpa só o cache regenerável do Discord, Steam e Epic. Não liga nada de risco: VBS, Defender e vigia de RAM são opcionais, abaixo." "Body" "Muted")
    $bp = New-UiPanel "Horizontal" $true; $bp.Margin = New-Object Windows.Thickness(0, 10, 0, 0)
    foreach ($b in @((New-UiButton "🕹  Preparar para jogar" "gr-prep"), (New-UiButton "Verificar prontidão" "gr-checks" "" "BtnGhost"), (New-UiButton "Limpar cache dos launchers" "gr-cache" "" "BtnGhost"))) { $b.Margin = New-Object Windows.Thickness(0, 0, 8, 8); Add-Child $bp $b }
    Add-Child $c1.Stack $bp
    Add-Child $root $c1.Border

    Add-Child $root (New-UiText "Prontidão" "H2")
    $chk = $script:Cache["gamechecks"]
    if ($null -eq $chk) { Add-Child $root (New-UiText "Clique em 'Verificar prontidão' para ler CPU, RAM, pagefile, VBS, HAGS, flags perigosas do BCD, launchers e o limite de FPS ideal." "Small" "Muted") }
    else {
        foreach ($c in @($chk)) {
            $card = New-UiCard; $card.Border.Margin = New-Object Windows.Thickness(0, 0, 0, 8); $card.Border.Padding = New-Object Windows.Thickness(14, 10, 14, 10)
            $g = New-UiGrid @("90", "*")
            $col = "Accent"; $lab = "INFO"; if ($c.Status -eq "ok") { $col = "Good"; $lab = "OK" } elseif ($c.Status -eq "warn") { $col = "Warn"; $lab = "ATENÇÃO" }
            Set-GridCell $g (New-UiPill $lab $col) 0
            $sp = New-UiPanel
            Add-Child $sp (New-UiText $c.Title "Bold")
            Add-Child $sp (New-UiText $c.Detail "Small" "Muted")
            Set-GridCell $g $sp 1
            Add-Child $card.Stack $g
            Add-Child $root $card.Border
        }
    }

    Add-Child $root (New-UiText "Launchers (Discord, Steam, Epic)" "H2")
    $c2 = New-UiCard
    Add-Child $c2.Stack (New-UiText "Atalhos leves: criam 'Steam (leve)' e 'Discord (leve)' na Área de Trabalho com GPU/compositor desligados no launcher (menos RAM/VRAM em jogo). Os atalhos e a instalação originais não são alterados; desfazer apaga só os atalhos. O flag -no-browser da especificação ficou de fora porque quebra loja, biblioteca e overlay do Steam." "Small" "Muted")
    $r1 = New-UiPanel "Horizontal" $true; $r1.Margin = New-Object Windows.Thickness(0, 8, 0, 0)
    foreach ($b in @((New-UiButton "Criar atalhos leves" "gr-shortcuts" "" "BtnPrimary" $true), (New-UiButton "Remover atalhos" "gr-shortcuts" "" "BtnGhost" $false))) { $b.Margin = New-Object Windows.Thickness(0, 0, 8, 8); Add-Child $r1 $b }
    Add-Child $c2.Stack $r1
    Add-Child $c2.Stack (New-UiText "Epic Games Launcher: limita o FPS da interface a 15 pelo Engine.ini (bloco delimitado, com cópia do original). A interface fica menos fluida de propósito; vale na próxima abertura." "Small" "Muted")
    $r2 = New-UiPanel "Horizontal" $true; $r2.Margin = New-Object Windows.Thickness(0, 8, 0, 0)
    foreach ($b in @((New-UiButton "Limitar FPS do Epic" "gr-epic" "" "BtnGhost" $true), (New-UiButton "Liberar" "gr-epic" "" "BtnGhost" $false))) { $b.Margin = New-Object Windows.Thickness(0, 0, 8, 8); Add-Child $r2 $b }
    Add-Child $c2.Stack $r2
    Add-Child $c2.Stack (New-UiText "Configurações dentro do Steam (manual): desative o Overlay em jogo, a gravação em segundo plano e ligue o 'modo de baixo desempenho' da interface. No Discord: Aceleração de hardware e Overlay desligados em Configurações > Avançado." "Small" "Muted")
    Add-Child $root $c2.Border

    Add-Child $root (New-UiText "Opcionais com custo (você decide)" "H2")
    $c3 = New-UiCard
    Add-Child $c3.Stack (New-UiText "Exclusões do Defender para pastas de jogos" "Bold")
    Add-Child $c3.Stack (New-UiText "Menos varredura ao carregar jogos; em troca, mods/cracks nessas pastas não são varridos. Só as pastas do Steam/Epic detectadas; nunca a unidade inteira." "Small" "Muted")
    $r3 = New-UiPanel "Horizontal" $true; $r3.Margin = New-Object Windows.Thickness(0, 8, 0, 12)
    foreach ($b in @((New-UiButton "Excluir pastas de jogos" "gr-defender" "" "BtnGhost" $true), (New-UiButton "Remover exclusões" "gr-defender" "" "BtnGhost" $false))) { $b.Margin = New-Object Windows.Thickness(0, 0, 8, 0); Add-Child $r3 $b }
    Add-Child $c3.Stack $r3

    $vt = Get-PBTweakById "vbs_off"
    $vst = "Off"; try { $vst = Get-PBTweakState -Tweak $vt } catch { }
    Add-Child $c3.Stack (New-UiText ("VBS / Integridade de Memória (HVCI) desligados   · risco Avançado · " + $(if ($vst -eq "Applied") { "aplicado (reinicie)" } else { "não aplicado" })) "Bold")
    Add-Child $c3.Stack (New-UiText "Pode render de poucos % a ~10% em jogos limitados por CPU, mas REDUZ a segurança e quebra WSL2/Hyper-V/Sandbox/Docker. Meça antes e depois. Faz cópia do BCD e pede confirmação." "Small" "Muted")
    $r4 = New-UiPanel "Horizontal" $true; $r4.Margin = New-Object Windows.Thickness(0, 8, 0, 12)
    foreach ($b in @((New-UiButton "Desligar VBS/HVCI" "gr-vbs" "" "BtnDanger" $true), (New-UiButton "Religar" "gr-vbs" "" "BtnGhost" $false))) { $b.Margin = New-Object Windows.Thickness(0, 0, 8, 0); Add-Child $r4 $b }
    Add-Child $c3.Stack $r4

    $cb = New-Object Windows.Controls.CheckBox
    $cb.Content = "Vigia de standby durante jogos (só RAM de até 16 GB, RAM livre < 2 GB, jogo aberto, no máx. a cada 5 min; exige o monitor da bandeja ligado)"
    $cb.IsChecked = [bool](Get-PBSetting -Name "gameStandbyWatch" -Default $false)
    $cb.Add_Click({ param($s, $e) Set-PBSetting -Name "gameStandbyWatch" -Value ([bool]$s.IsChecked) })
    Add-Child $c3.Stack $cb
    Add-Child $root $c3.Border

    Add-Child $root (New-UiText "Outros ajustes desta especificação estão na página Ajustes: Resolução de timer global, Modelo flip do DXGI, Divisão de CPU 0x26/0x2A e Modo MSI da GPU." "Small" "Muted")
    Add-Child $root (New-UiText "Como validar (antes e depois)" "H2")
    $c4 = New-UiCard
    foreach ($l in (Get-PBGameValidationChecklist)) { $tx = New-UiText ("• " + $l) "Small" "Gray"; $tx.Margin = New-Object Windows.Thickness(0, 4, 0, 0); Add-Child $c4.Stack $tx }
    Add-Child $root $c4.Border
    return $root
}

# ---- Discos ----
function Build-PageDisk {
    $root = New-UiPanel
    $d = $script:Cache["disks"]
    $hl = $script:Cache["diskhealth"]
    $bench = @{}; try { $bench = Get-PBDiskBenchSaved } catch { }
    $bp = New-UiPanel "Horizontal" $true
    foreach ($b in @((New-UiButton "🩺  Verificar saúde e temperatura" "dh-scan"), (New-UiButton "Analisar discos" "disk-scan" "" "BtnGhost"), (New-UiButton "💾  Otimizar todos" "disk-optimize-all" "" "BtnGhost"), (New-UiButton "📊  Analisar espaço" "nav" "storage" "BtnGhost"), (New-UiButton "📄  Relatório" "disk-report" "" "BtnGhost"))) {
        $b.Margin = New-Object Windows.Thickness(0, 0, 8, 8); Add-Child $bp $b
    }
    Add-Child $root $bp
    Add-GuiSurfaceCard $root
    if ($null -eq $d) {
        $h = New-UiText "Clique em 'Verificar saúde e temperatura' para ler SMART, temperatura e eventos de cada disco e identificar quais volumes são SSD/NVMe e quais são HDD." "Body" "Muted"
        $h.Margin = New-Object Windows.Thickness(0, 6, 0, 10)
        Add-Child $root $h
    }
    else {
        $tc = New-UiCard; $tc.Border.Margin = New-Object Windows.Thickness(0, 6, 0, 12)
        $trimOn = $d.Trim
        if ($trimOn -eq $true) { Add-Child $tc.Stack (New-UiPill "● TRIM do Windows ativo" "Good") }
        elseif ($trimOn -eq $false) {
            Add-Child $tc.Stack (New-UiPill "TRIM DESATIVADO" "Bad")
            $tb = New-UiButton "Ativar o TRIM" "trim-enable"; $tb.Margin = New-Object Windows.Thickness(0, 10, 0, 0); $tb.HorizontalAlignment = "Left"
            Add-Child $tc.Stack $tb
        }
        else { Add-Child $tc.Stack (New-UiPill "TRIM: não foi possível ler" "Warn") }
        Add-Child $root $tc.Border
    }

    if ($null -ne $hl) {
        $hl = @($hl)
        $nb = @($hl | Where-Object { $_.Status -eq "bad" }).Count
        $nw = @($hl | Where-Object { $_.Status -eq "warn" }).Count
        Add-Child $root (New-UiText "Saúde dos dispositivos" "H2")
        $sum = New-UiCard; $sum.Border.Margin = New-Object Windows.Thickness(0, 0, 0, 10)
        if ($nb -gt 0) { Add-Child $sum.Stack (New-UiPill ("PRECISA DE ATENÇÃO AGORA: " + $nb + " dispositivo(s) crítico(s)") "Bad"); Add-Child $sum.Stack (New-UiText "Faça backup dos dados importantes antes de qualquer outra coisa." "Small" "Muted") }
        elseif ($nw -gt 0) { Add-Child $sum.Stack (New-UiPill ("Atenção: " + $nw + " dispositivo(s) com alertas") "Warn") }
        elseif ($hl.Count -eq 0) { Add-Child $sum.Stack (New-UiPill "Não foi possível ler os discos (execute como Administrador)" "Warn") }
        else { Add-Child $sum.Stack (New-UiPill "● Nenhum dispositivo precisa de atenção" "Good") }
        Add-Child $root $sum.Border
        foreach ($dev in $hl) {
            $card = New-UiCard; $card.Border.Margin = New-Object Windows.Thickness(0, 0, 0, 8); $card.Border.Padding = New-Object Windows.Thickness(14, 12, 14, 12)
            $g = New-UiGrid @("*", "auto")
            $sp = New-UiPanel
            Add-Child $sp (New-UiText ($dev.Name + "   · " + $dev.Media + " " + $dev.Bus + " · " + (Format-PBBytes $dev.SizeBytes)) "Bold")
            $m = @()
            if ($null -ne $dev.TempC) { $m += ("Temperatura " + $dev.TempC + " °C") }
            if ($null -ne $dev.WearPct -and $dev.Media -eq "SSD") { $m += ("Desgaste " + $dev.WearPct + "%") }
            if ($null -ne $dev.PowerOnHours) { $m += ("" + $dev.PowerOnHours + " h ligado") }
            $m += ("Windows: " + $dev.Health)
            if (@($dev.Letters).Count -gt 0) { $m += ("Volumes " + ((@($dev.Letters) | ForEach-Object { $_ + ":" }) -join " ")) }
            Add-Child $sp (New-UiText ($m -join "  ·  ") "Small" "Muted")
            foreach ($f in @($dev.Findings)) { $x = New-UiText ("• " + $f) "Small"; $x.Margin = New-Object Windows.Thickness(0, 4, 0, 0); Add-Child $sp $x }
            foreach ($a in @($dev.Actions)) { $x = New-UiText ("→ " + $a) "Small" "Accent"; $x.Margin = New-Object Windows.Thickness(0, 4, 0, 0); Add-Child $sp $x }
            $sp.Margin = New-Object Windows.Thickness(0, 0, 12, 0)
            Set-GridCell $g $sp 0
            $pt = "Sem dados SMART"; $pc = "Muted"
            if ($dev.Status -eq "ok") { $pt = "● Saudável"; $pc = "Good" } elseif ($dev.Status -eq "warn") { $pt = "Atenção"; $pc = "Warn" } elseif ($dev.Status -eq "bad") { $pt = "Crítico"; $pc = "Bad" }
            $pill = New-UiPill $pt $pc; $pill.VerticalAlignment = "Top"
            Set-GridCell $g $pill 1
            Add-Child $card.Stack $g
            Add-Child $root $card.Border
        }
    }

    if ($null -ne $d) {
        Add-Child $root (New-UiText "Volumes" "H2")
        foreach ($v in @($d.Volumes)) {
            $card = New-UiCard; $card.Border.Margin = New-Object Windows.Thickness(0, 0, 0, 8); $card.Border.Padding = New-Object Windows.Thickness(14, 12, 14, 12)
            $g = New-UiGrid @("90", "*", "auto")
            $mc = "Muted"; if ($v.Media -eq "SSD") { $mc = "Accent" } elseif ($v.Media -eq "HDD") { $mc = "Warn" }
            Set-GridCell $g (New-UiPill $v.Media $mc) 0
            $sp = New-UiPanel
            $used = 0; if ($v.SizeBytes -gt 0) { $used = [math]::Round(100 * ($v.SizeBytes - $v.FreeBytes) / $v.SizeBytes) }
            $lbl = $v.Letter + ":"; if ($v.Label) { $lbl += "  " + $v.Label }
            Add-Child $sp (New-UiText ($lbl + "   · " + $v.FileSystem) "Bold")
            Add-Child $sp (New-UiText ("{0} {1}  ·  {2} livres de {3}" -f $v.Bus, $v.Model, (Format-PBBytes $v.FreeBytes), (Format-PBBytes $v.SizeBytes)) "Small" "Muted")
            Add-Child $sp (New-UiBar $used $(if ($used -ge 90) { "Bad" } elseif ($used -ge 80) { "Warn" } else { "Accent" }))
            $act = "Otimizar: desfragmentação (defrag /O)"; if ($v.Media -eq "SSD") { $act = "Otimizar: TRIM (defrag /L). Não desfragmenta." } elseif ($v.Media -ne "HDD") { $act = "Tipo não identificado: o Windows escolhe a operação (defrag /O)." }
            Add-Child $sp (New-UiText $act "Small" "Muted")
            $bk = $null; if ($bench.ContainsKey($v.Letter)) { $bk = $bench[$v.Letter] }
            if ($null -ne $bk -and $bk.Verdict -ne "erro") {
                $bt = New-UiText ("Último teste: leitura {0} MB/s · escrita {1} MB/s · 4K leitura {2} op/s · 4K escrita {3} op/s" -f $bk.SeqRead, $bk.SeqWrite, $bk.Rand4kRead, $bk.Rand4kWrite) "Small" $(if ($bk.Verdict -eq "warn") { "Warn" } else { "Good" })
                $bt.Margin = New-Object Windows.Thickness(0, 4, 0, 0); Add-Child $sp $bt
                foreach ($n in @($bk.Notes)) { $nt = New-UiText ("   " + $n) "Small" "Muted"; Add-Child $sp $nt }
            }
            $sp.Margin = New-Object Windows.Thickness(0, 0, 12, 0)
            Set-GridCell $g $sp 1
            $bs = New-UiPanel "Horizontal" $true; $bs.VerticalAlignment = "Center"
            foreach ($b in @((New-UiButton "Mapa de setores" "surface-scan" $v.Letter "BtnGhost"), (New-UiButton "Teste de velocidade" "disk-bench" $v.Letter "BtnGhost"), (New-UiButton "Reparar" "disk-repair" $v.Letter "BtnGhost"), (New-UiButton "Otimizar" "disk-optimize" $v.Letter))) { Add-Child $bs $b }
            Set-GridCell $g $bs 2
            Add-Child $card.Stack $g
            Add-Child $root $card.Border
        }
    }
    $n = New-UiText "Como ler isto: a saúde vem dos dados que o disco expõe ao Windows (SMART: temperatura, desgaste, erros) e dos eventos de disco dos últimos 30 dias; discos USB muitas vezes não expõem SMART. O teste de velocidade compara com valores típicos para o tipo de disco, não com a garantia do fabricante. Um disco pode falhar sem aviso: backup é a única proteção real. SSD não é desfragmentado: a otimização correta é o TRIM, que o Windows já faz toda semana." "Small" "Muted"
    $n.Margin = New-Object Windows.Thickness(0, 10, 0, 0)
    Add-Child $root $n
    return $root
}

# ---- GPU ----
function Build-PageGpu {
    $root = New-UiPanel
    $gpus = @(Get-PBGpuInfo)
    foreach ($g in $gpus) {
        $adv = $null; try { $adv = Get-PBGpuAdvice -Gpu $g } catch { }
        $c = New-UiCard
        Add-Child $c.Stack (New-UiText $g.Name "Title")
        Add-Child $c.Stack (New-UiText ("Fabricante: {0}  ·  Driver {1} ({2})  ·  {3}" -f $g.Vendor, $g.DriverVersion, $g.DriverDate, $g.Resolution) "Small" "Muted")
        if ($null -ne $adv -and $adv.Known) {
            $pl = New-UiPanel "Horizontal" $true; $pl.Margin = New-Object Windows.Thickness(0, 8, 0, 0)
            $p1 = New-UiPill ("Reconhecida: " + $adv.Model) "Good"; $p1.Margin = New-Object Windows.Thickness(0, 0, 8, 0); Add-Child $pl $p1
            $p2 = New-UiPill ($adv.FamilyName) "Accent"; $p2.Margin = New-Object Windows.Thickness(0, 0, 8, 0); Add-Child $pl $p2
            $p3 = New-UiPill ("VRAM " + $adv.Vram) "Muted"; Add-Child $pl $p3
            Add-Child $c.Stack $pl
            $hn = New-UiText ("HAGS: " + $adv.HagsNote) "Small" "Gray"; $hn.Margin = New-Object Windows.Thickness(0, 8, 0, 0); Add-Child $c.Stack $hn
        }
        elseif ($g.Vendor -in @("NVIDIA", "AMD")) { $un = New-UiText "Modelo fora do catálogo do WinTunex: valem as dicas gerais. O diagnóstico de estabilidade funciona normalmente." "Small" "Warn"; $un.Margin = New-Object Windows.Thickness(0, 8, 0, 0); Add-Child $c.Stack $un }
        if ($null -ne $adv -and @($adv.RecTweaks).Count -gt 0 -and $g.Vendor -in @("NVIDIA", "AMD")) {
            $names = @(); foreach ($rid in $adv.RecTweaks) { $tw = Get-PBTweakById $rid; if ($null -ne $tw) { $names += $tw.Name } }
            $rn = New-UiText ("Ajustes recomendados (" + @($names).Count + "): " + ($names -join "; ")) "Small" "Muted"; $rn.Margin = New-Object Windows.Thickness(0, 8, 0, 0); Add-Child $c.Stack $rn
            $rb = New-UiButton "Aplicar ajustes recomendados" "gpu-recommended" $g.Name; $rb.Margin = New-Object Windows.Thickness(0, 10, 0, 0); $rb.HorizontalAlignment = "Left"
            Add-Child $c.Stack $rb
        }
        Add-Child $root $c.Border
    }
    $hc = New-UiCard
    Add-Child $hc.Stack (New-UiText ("HAGS (agendamento de GPU por hardware): " + (Get-PBHagsState)) "Bold")
    Add-Child $hc.Stack (New-UiText "Se o jogo fecha, dá tela preta ou o driver 'para de responder', teste com o perfil 'Games estável (GPU)'." "Small" "Muted")
    $bp = New-UiPanel "Horizontal"; $bp.Margin = New-Object Windows.Thickness(0, 10, 0, 0)
    Add-Child $bp (New-UiButton "Diagnosticar estabilidade (30 dias)" "stability")
    Add-Child $bp (New-UiButton "Aplicar 'Games estável (GPU)'" "profile" "games_stable" "BtnGhost")
    Add-Child $bp (New-UiButton "Pacote de suporte (.zip)" "support-bundle" "" "BtnGhost")
    Add-Child $hc.Stack $bp
    Add-Child $root $hc.Border

    $d = $script:Cache["stability"]
    if ($null -ne $d) {
        $r = $d.Report
        Add-Child $root (New-UiText "Resultado do diagnóstico" "H2")
        $row = New-UiPanel "Horizontal" $true
        foreach ($t in @(@("Resets do driver (TDR)", $r.Tdr), @("Erros WHEA", $r.Whea), @("Reinícios inesperados", $r.KernelPower41), @("Telas azuis", $r.BugCheck), @("Erros do driver de vídeo", $r.GpuDriverErrors))) {
            $c = New-UiCard 190
            $col = "Good"; if ([int]$t[1] -gt 0) { $col = "Warn" }
            Add-Child $c.Stack (New-UiText $t[0] "Small" "Muted"); Add-Child $c.Stack (New-UiText ([string]$t[1]) "Big" $col)
            Add-Child $row $c.Border
        }
        Add-Child $root $row
        $fc = New-UiCard
        Add-Child $fc.Stack (New-UiText "O que isso indica" "Bold")
        foreach ($f in $r.Findings) { $tx = New-UiText ("• " + $f) "Body" "Gray"; $tx.Margin = New-Object Windows.Thickness(0, 6, 0, 0); Add-Child $fc.Stack $tx }
        Add-Child $root $fc.Border
        $rc = New-UiCard
        Add-Child $rc.Stack (New-UiText "O que tentar (nessa ordem)" "Bold")
        foreach ($f in $d.Rec) { $tx = New-UiText ("• " + $f) "Body" "Gray"; $tx.Margin = New-Object Windows.Thickness(0, 6, 0, 0); Add-Child $rc.Stack $tx }
        Add-Child $root $rc.Border
        if ($r.Events.Count -gt 0) {
            Add-Child $root (New-UiText "Eventos recentes" "H2")
            $lines = @(); foreach ($e in ($r.Events | Select-Object -First 30)) { $lines += ("{0:dd/MM HH:mm}  {1,-13} id {2,-5} {3}" -f $e.Time, $e.Kind, $e.Id, $e.Message) }
            $mc = New-UiCard; Add-Child $mc.Stack (New-UiText ($lines -join "`n") "Mono" "Gray" $false)
            Add-Child $root $mc.Border
        }
    }
    $cat = Get-PBGpuCatalog
    $fam = Get-PBGpuFamilies
    Add-Child $root (New-UiText ("Placas reconhecidas (" + @($cat).Count + " modelos)") "H2")
    $cc = New-UiCard
    $byFam = @{}; foreach ($m in $cat) { if (-not $byFam.ContainsKey($m.Family)) { $byFam[$m.Family] = @() }; $byFam[$m.Family] += $m.Model }
    foreach ($fk in @("nv_blackwell", "nv_ada", "nv_ampere", "nv_turing", "nv_pascal", "amd_rdna4", "amd_rdna3", "amd_rdna2", "amd_rdna1", "amd_gcn", "intel_arc")) {
        if (-not $byFam.ContainsKey($fk)) { continue }
        Add-Child $cc.Stack (New-UiText $fam[$fk].Name "Bold")
        $ml = New-UiText ((@($byFam[$fk]) | Sort-Object) -join "  ·  ") "Small" "Muted"; $ml.Margin = New-Object Windows.Thickness(0, 2, 0, 8); Add-Child $cc.Stack $ml
    }
    Add-Child $root $cc.Border
    Add-Child $root (New-UiText "O WinTunex não altera clock, tensão nem ventoinha da GPU: isso é feito no driver (Painel NVIDIA/NVIDIA App ou Radeon Software) e o valor estável depende de cada placa. Ele reconhece o modelo, mostra se há evidência de instabilidade e aplica os ajustes do Windows (HAGS, TDR, energia, MPO) adequados à geração da placa. Versões mobile (Laptop/Max-Q) são reconhecidas pelo nome do modelo." "Small" "Muted")
    return $root
}

# ---- Limpeza ----
$script:CleanChecks = @{}
# ---- Analisador de espaço ----
$script:StorageNav = @()
$script:StorageDirty = $false
$script:StorageEdited = $false
$script:StorageStarting = $false
$script:StorageSel = @{}
$script:StSelBars = @()
$script:StBr = $null
$script:StCatBr = $null
$script:StProgText = $null
$script:StProgCur = $null
$script:StProgBar = $null
$script:StProgTimer = $null
$script:StTmTimer = $null
$script:StTmCanvas = $null

function Get-GuiStorageBrushes {
    if ($null -eq $script:StBr) {
        $script:StBr = @{
            "limpavel"  = New-Brush "#10B981"
            "revisar"   = New-Brush "#F59E0B"
            "nao-mexer" = New-Brush "#64748B"
            "info"      = New-Brush "#38BDF8"
            "none"      = New-Brush "#243247"
            "dirFill"   = New-Brush "#141E2E"
            "contFill"  = New-Brush "#0A101B"
            "otherFill" = New-Brush "#0F1622"
            "black"     = New-Brush "#000000"
        }
        $script:StCatBr = @()
        foreach ($ct in (Get-PBStorageCategoryDefs)) { $script:StCatBr += (New-Brush ("#D0" + $ct.Color.Substring(1))) }
    }
    return $script:StBr
}

function Get-GuiStorageItems {
    param ($Node)
    $items = New-Object System.Collections.Generic.List[object]
    foreach ($c in @($Node.Children)) {
        $adv = $null; $cls = "other"
        if (-not $c.IsOther) {
            $adv = Get-PBStorageAdvice $c.Path
            $cls = $adv.Class
            if (-not $cls) { if ($c.IsDir) { $cls = "dir" } else { $cls = "file" } }
        }
        $items.Add([pscustomobject]@{ Node = $c; Advice = $adv; Class = $cls })
    }
    return $items.ToArray()
}

function Update-GuiTreemap {
    # Desenha o mapa aninhado no tamanho real do quadro. Poucos elementos (limite no módulo) para ficar rápido.
    param ($Canvas)
    $node = $Canvas.Tag
    if ($null -eq $node) { return }
    $cw = $Canvas.ActualWidth; $ch = $Canvas.ActualHeight
    if ($cw -lt 40 -or $ch -lt 40) { return }
    $Canvas.Children.Clear()
    $br = Get-GuiStorageBrushes
    $rects = Get-PBTreemapNested -Node $node -Width $cw -Height $ch -MaxDepth 3 -MaxRects 450
    $one = New-Object Windows.Thickness(1)
    $rad = New-Object Windows.CornerRadius(3)
    $tot = [double]$node.Size
    if ($tot -le 0) { return }
    foreach ($r in $rects) {
        $nd = $r.Node
        $b = New-Object Windows.Controls.Border
        $b.Width = [math]::Max(1, $r.W - 1); $b.Height = [math]::Max(1, $r.H - 1)
        [Windows.Controls.Canvas]::SetLeft($b, $r.X); [Windows.Controls.Canvas]::SetTop($b, $r.Y)
        $b.CornerRadius = $rad; $b.BorderThickness = $one; $b.ClipToBounds = $true
        $adv = $null
        if (-not $nd.IsOther -and $r.W -ge 24 -and $r.H -ge 16) { $adv = Get-PBStorageAdvice $nd.Path }
        $line = $br["none"]
        if ($null -ne $adv -and $adv.Class) { $line = $br[$adv.Class] }
        $label = $true
        if ($nd.IsOther) { $b.Background = $br["otherFill"]; $b.BorderBrush = $br["none"] }
        elseif ($nd.IsDir) {
            if ($r.Container) { $b.Background = $br["contFill"] } else { $b.Background = $br["dirFill"] }
            $b.BorderBrush = $line
        }
        else {
            $ci = $nd.Cat; if ($ci -lt 0) { $ci = 10 }
            $b.Background = $script:StCatBr[$ci]; $b.BorderBrush = $br["black"]
            if ($null -ne $adv -and $adv.Class -and $adv.Class -ne "info") { $b.BorderBrush = $line }
        }
        $pct = 100.0 * $nd.Size / $tot
        $tip = $nd.Name + "`n" + (Format-PBBytes $nd.Size) + ("  ·  {0:N1}%" -f $pct)
        if ($nd.Files -gt 1) { $tip += ("  ·  {0:N0} arquivos" -f $nd.Files) }
        if ($null -ne $adv -and $adv.Label) { $tip += "`n" + $adv.Label + ": " + $adv.Advice }
        if ($nd.IsDir -and -not $nd.IsOther) { $tip += "`n(clique para abrir)" }
        $b.ToolTip = $tip
        if (-not $nd.IsOther) { $b.Cursor = [Windows.Input.Cursors]::Hand }
        if ($r.Container -and $r.W -gt 50) {
            $l1 = New-Object Windows.Controls.TextBlock
            $l1.Text = $nd.Name + "  " + (Format-PBBytes $nd.Size); $l1.FontSize = 11; $l1.FontWeight = "SemiBold"; $l1.Foreground = $script:B.Text
            $l1.TextTrimming = "CharacterEllipsis"; $l1.VerticalAlignment = "Top"; $l1.Margin = New-Object Windows.Thickness(5, 1, 4, 0); $l1.IsHitTestVisible = $false
            $b.Child = $l1
        }
        elseif (-not $r.Container -and $r.W -gt 58 -and $r.H -gt 30) {
            $sp = New-Object Windows.Controls.StackPanel
            $sp.Margin = New-Object Windows.Thickness(5, 3, 4, 2); $sp.IsHitTestVisible = $false
            $l1 = New-Object Windows.Controls.TextBlock
            $l1.Text = $nd.Name; $l1.FontSize = 11; $l1.FontWeight = "SemiBold"; $l1.Foreground = $script:B.Text; $l1.TextTrimming = "CharacterEllipsis"
            [void]$sp.Children.Add($l1)
            $l2 = New-Object Windows.Controls.TextBlock
            $l2.Text = (Format-PBBytes $nd.Size); $l2.FontSize = 10; $l2.Foreground = $script:B.Text; $l2.Opacity = 0.8; $l2.TextTrimming = "CharacterEllipsis"
            [void]$sp.Children.Add($l2)
            $b.Child = $sp
        }
        $b.Tag = $r
        [void]$Canvas.Children.Add($b)
    }
}

function Update-GuiStorageSelBars {
    # Resume a seleção (sem contar item dentro de pasta também selecionada) e atualiza as barras da página.
    $paths = @($script:StorageSel.Keys | Sort-Object)
    $cnt = 0; $sum = 0.0; $prev = ""
    foreach ($pp in $paths) {
        if ($prev -and ($pp.StartsWith($prev + "\") -or $pp.StartsWith($prev + "/"))) { continue }
        $prev = $pp; $cnt++; $sum += [double]$script:StorageSel[$pp].Bytes
    }
    foreach ($bar in $script:StSelBars) {
        if ($cnt -gt 0) { $bar.Panel.Visibility = "Visible"; $bar.Text.Text = ("{0} item(ns) selecionado(s)  ·  {1}" -f $cnt, (Format-PBBytes $sum)) }
        else { $bar.Panel.Visibility = "Collapsed" }
    }
}

function Set-GuiStorageSel {
    param ($Node, $On)
    if ($On) { $script:StorageSel[$Node.Path] = [pscustomobject]@{ Path = $Node.Path; Bytes = [double]$Node.Size; Name = $Node.Name; IsDir = [bool]$Node.IsDir; Files = [int64]$Node.Files } }
    else { $script:StorageSel.Remove($Node.Path) }
    Update-GuiStorageSelBars
}

function New-GuiStorageSelBar {
    $c = New-UiCard
    $c.Border.Margin = New-Object Windows.Thickness(0, 0, 0, 10); $c.Border.Padding = New-Object Windows.Thickness(14, 10, 14, 10)
    $c.Border.BorderBrush = $script:B.Accent
    $g = New-UiGrid @("*", "auto", "auto")
    $tx = New-UiText "" "Bold" "Accent" $false; $tx.VerticalAlignment = "Center"
    Set-GridCell $g $tx 0
    $bc = New-UiButton "Limpar seleção" "storage-sel-clear" "" "BtnGhost"; $bc.Margin = New-Object Windows.Thickness(0, 0, 8, 0)
    Set-GridCell $g $bc 1
    $bs = New-UiButton "🗑  Enviar selecionados para a Lixeira" "storage-recycle-sel" "" "BtnPrimary"
    Set-GridCell $g $bs 2
    Add-Child $c.Stack $g
    $c.Border.Visibility = "Collapsed"
    $script:StSelBars += @(@{ Panel = $c.Border; Text = $tx })
    return $c.Border
}

function Update-GuiStorageProgress {
    $sc = $script:Cache["storage"]
    if ($script:CurrentPage -ne "storage" -or $null -eq $script:StProgText) { if ($null -ne $script:StProgTimer) { $script:StProgTimer.Stop() }; return }
    if ($null -eq $sc) { $script:StProgText.Text = "Preparando a leitura…"; return }
    if ($sc.Finished) { $script:StProgTimer.Stop(); return }
    $script:StProgText.Text = ("{0:N0} arquivos  ·  {1}  ·  {2:N0} pastas" -f $sc.Files, (Format-PBBytes $sc.Bytes), $sc.Dirs)
    $cur = [string]$sc.Current
    if ($cur.Length -gt 90) { $cur = "…" + $cur.Substring($cur.Length - 89) }
    $script:StProgCur.Text = $cur
    $used = [double]($sc.DriveTotal - $sc.DriveFree)
    if ($sc.Root -match '^[A-Za-z]:\\?$' -and $used -gt 0) { $script:StProgBar.IsIndeterminate = $false; $script:StProgBar.Value = [math]::Min(99, 100.0 * $sc.Bytes / $used) }
    else { $script:StProgBar.IsIndeterminate = $true }
}

function New-GuiLegendChip {
    param ($Brush, [string]$Caption)
    $sp = New-Object Windows.Controls.StackPanel
    $sp.Orientation = "Horizontal"; $sp.Margin = New-Object Windows.Thickness(0, 0, 14, 4)
    $sq = New-Object Windows.Controls.Border
    $sq.Width = 11; $sq.Height = 11; $sq.CornerRadius = New-Object Windows.CornerRadius(2); $sq.Background = $Brush; $sq.VerticalAlignment = "Center"; $sq.Margin = New-Object Windows.Thickness(0, 0, 6, 0)
    [void]$sp.Children.Add($sq)
    [void]$sp.Children.Add((New-UiText $Caption "Small" "Muted" $false))
    return $sp
}

function Add-GuiStorageButtons {
    # Botões de uma linha da lista: abrir, Explorer, limpeza conhecida, Lixeira.
    param ($Panel, $Item, [bool]$CanRecycle)
    $nd = $Item.Node
    if ($nd.IsOther) { return }
    $btns = @()
    if ($nd.IsDir) { $btns += (New-UiButton "Abrir" "storage-open" $nd.Path "BtnGhost" $nd) }
    $btns += (New-UiButton "Explorer" "storage-explorer" $nd.Path "BtnGhost" $nd.IsDir)
    if ($null -ne $Item.Advice -and $Item.Advice.Cleanup) { $btns += (New-UiButton "Limpar" "storage-clean" $Item.Advice.Cleanup "BtnGhost" $Item.Advice.Label) }
    elseif ($null -ne $Item.Advice -and $Item.Advice.Nav) { $btns += (New-UiButton "Como resolver" "nav" $Item.Advice.Nav "BtnGhost") }
    if ($CanRecycle) { $btns += (New-UiButton "Lixeira" "storage-recycle" $nd.Path "BtnGhost" $nd) }
    foreach ($bt in $btns) { $bt.Margin = New-Object Windows.Thickness(6, 0, 0, 0); $bt.Padding = New-Object Windows.Thickness(10, 4, 10, 4); Add-Child $Panel $bt }
}

function New-GuiStorageCheck {
    param ($Node)
    $cb = New-Object Windows.Controls.CheckBox
    $cb.VerticalAlignment = "Center"; $cb.Margin = New-Object Windows.Thickness(0, 0, 10, 0)
    $cb.IsChecked = $script:StorageSel.ContainsKey($Node.Path)
    $cb.Tag = $Node
    $cb.ToolTip = "Selecionar para enviar à Lixeira junto com outros itens"
    $cb.Add_Click({ param($s, $e) Set-GuiStorageSel $s.Tag ([bool]$s.IsChecked) })
    return $cb
}

function Build-PageStorage {
    $root = New-UiPanel
    $script:StSelBars = @()
    $scan = $script:Cache["storage"]

    # Limpeza do WinTunex: só marca o mapa como desatualizado se algo foi de fato removido
    $cl = $script:Cache["storage_cleaned"]
    if ($null -ne $cl) {
        $script:Cache.Remove("storage_cleaned")
        try { if ([double]$cl -gt 0) { $script:StorageDirty = $true } } catch { }
    }

    # Itens enviados à Lixeira na última ação: o mapa se atualiza sem reanalisar
    $rm = $script:Cache["storage_removed"]
    if ($null -ne $rm) {
        $script:Cache.Remove("storage_removed")
        if ($null -ne $scan -and $scan.Finished) {
            foreach ($rp in @($rm)) {
                if (-not (Remove-PBStorageNode -Scan $scan -Path $rp)) { $script:StorageDirty = $true }
                $script:StorageSel.Remove($rp)
            }
            $script:StorageEdited = $true
        }
    }
    if ($null -ne $scan) { $script:StorageStarting = $false }

    # --- Escolha do que analisar ---
    $bp = New-UiPanel "Horizontal" $true
    $drives = @()
    try { foreach ($dr in [System.IO.DriveInfo]::GetDrives()) { if ($dr.DriveType -eq "Fixed" -and $dr.IsReady) { $drives += $dr } } } catch { }
    foreach ($dr in $drives) {
        $lbl = "💽  " + $dr.Name.TrimEnd("\") + "  (" + (Format-PBBytes $dr.AvailableFreeSpace) + " livres)"
        $b = New-UiButton $lbl "storage-scan" $dr.Name; $b.Margin = New-Object Windows.Thickness(0, 0, 8, 8); Add-Child $bp $b
    }
    $pk = New-UiButton "📁  Escolher pasta…" "storage-pick" "" "BtnGhost"; $pk.Margin = New-Object Windows.Thickness(0, 0, 8, 8); Add-Child $bp $pk
    if ($null -ne $scan -and $scan.Finished) {
        $rs = New-UiButton "↻  Reanalisar" "storage-scan" $scan.Root "BtnGhost"; $rs.Margin = New-Object Windows.Thickness(0, 0, 8, 8); Add-Child $bp $rs
    }
    Add-Child $root $bp
    $qa = New-UiPanel "Horizontal" $true
    $up = [Environment]::GetFolderPath("UserProfile")
    $quick = @()
    if ($up) { $quick += , @("👤  Meu usuário", $up) }
    $dl = ""; if ($up) { $dl = Join-Path $up "Downloads" }
    if ($dl) { $quick += , @("⬇  Downloads", $dl) }
    $quick += , @("🖥  Área de Trabalho", [Environment]::GetFolderPath("Desktop"))
    $quick += , @("📄  Documentos", [Environment]::GetFolderPath("MyDocuments"))
    $quick += , @("⚙  AppData", $env:LOCALAPPDATA)
    foreach ($qe in $quick) {
        if ($qe[1] -and (Test-Path -LiteralPath $qe[1] -PathType Container)) { $qb = New-UiButton $qe[0] "storage-scan" $qe[1] "BtnGhost"; $qb.Margin = New-Object Windows.Thickness(0, 0, 8, 8); $qb.ToolTip = "Análise rápida de " + $qe[1]; Add-Child $qa $qb }
    }
    Add-Child $root $qa

    if ($null -eq $scan -and -not $script:StorageStarting) {
        $h = New-UiText "Escolha uma unidade ou pasta. O WinTunex só lê: mostra o mapa colorido do que mais ocupa espaço, explica o que é cada item conhecido e deixa você marcar vários itens e enviá-los de uma vez para a Lixeira. Para algo rápido, comece por 'Meu usuário' ou 'Downloads' (é onde mais se acumula lixo e a leitura leva segundos)." "Body" "Muted"
        $h.Margin = New-Object Windows.Thickness(0, 6, 0, 10)
        Add-Child $root $h
        return $root
    }
    if ($null -eq $scan -or -not $scan.Finished) {
        $c = New-UiCard; $c.Border.Margin = New-Object Windows.Thickness(0, 6, 0, 12)
        $ttl = "Preparando…"; if ($null -ne $scan) { $ttl = "Analisando " + $scan.Root }
        Add-Child $c.Stack (New-UiText $ttl "Bold")
        $script:StProgText = New-UiText "Preparando a leitura…" "Body" "Accent"; $script:StProgText.Margin = New-Object Windows.Thickness(0, 6, 0, 0)
        Add-Child $c.Stack $script:StProgText
        $script:StProgBar = New-UiBar 0 "Accent" 6; $script:StProgBar.IsIndeterminate = $true
        Add-Child $c.Stack $script:StProgBar
        $script:StProgCur = New-UiText "" "Small" "Muted"; $script:StProgCur.Margin = New-Object Windows.Thickness(0, 6, 0, 0)
        Add-Child $c.Stack $script:StProgCur
        Add-Child $c.Stack (New-UiText "Dá para cancelar a qualquer momento; nada é alterado. Se o PC tiver disco rígido (HDD), a leitura é feita com cuidado e pode levar mais tempo." "Small" "Muted")
        Add-Child $root $c.Border
        if ($null -eq $script:StProgTimer) {
            $script:StProgTimer = New-Object Windows.Threading.DispatcherTimer
            $script:StProgTimer.Interval = [TimeSpan]::FromMilliseconds(400)
            $script:StProgTimer.Add_Tick({ Update-GuiStorageProgress })
        }
        $script:StProgTimer.Start()
        return $root
    }
    $script:StProgText = $null

    $sum = Get-PBStorageSummary -Scan $scan
    Add-Child $root (New-GuiStorageSelBar)
    if ($script:StorageDirty) {
        $dc = New-UiCard; $dc.Border.Margin = New-Object Windows.Thickness(0, 0, 0, 10); $dc.Border.Padding = New-Object Windows.Thickness(14, 10, 14, 10)
        Add-Child $dc.Stack (New-UiText "A Limpeza removeu arquivos que o mapa não acompanha: os tamanhos abaixo podem estar desatualizados. Clique em Reanalisar." "Small" "Warn")
        Add-Child $root $dc.Border
    }

    # --- Resumo ---
    $sc = New-UiCard; $sc.Border.Margin = New-Object Windows.Thickness(0, 6, 0, 12)
    Add-Child $sc.Stack (New-UiText ($scan.Root + "  ·  " + (Format-PBBytes $sum.Bytes) + " em " + ("{0:N0}" -f $sum.Files) + " arquivos e " + ("{0:N0}" -f $sum.Dirs) + " pastas") "Bold")
    $m = @(("Lido em " + ("{0:N1}" -f $sum.Seconds) + " s (" + ("{0:N0}" -f $sum.FilesPerSec) + " arquivos/s, " + $sum.Threads + " thread(s))"))
    if ($sum.NativeNote) { $m += [string]$sum.NativeNote }
    if ($sum.DriveTotal -gt 0) { $m += ("Unidade: " + (Format-PBBytes $sum.DriveTotal) + ", " + (Format-PBBytes $sum.DriveFree) + " livres") }
    Add-Child $sc.Stack (New-UiText ($m -join "  ·  ") "Small" "Muted")
    if ($sum.DriveTotal -gt 0) {
        $uc = "Accent"; if ($sum.UsedPct -ge 85) { $uc = "Warn" }; if ($sum.UsedPct -ge 95) { $uc = "Bad" }
        Add-Child $sc.Stack (New-UiBar $sum.UsedPct $uc)
        Add-Child $sc.Stack (New-UiText ("" + $sum.UsedPct + "% da unidade em uso") "Small" "Muted")
    }
    if ($sum.Cancelled) { $p1 = New-UiPill "Análise cancelada: valores parciais" "Warn"; $p1.Margin = New-Object Windows.Thickness(0, 8, 0, 0); Add-Child $sc.Stack $p1 }
    if ($sum.Error) { $p1 = New-UiPill ("Erro: " + $sum.Error) "Bad"; $p1.Margin = New-Object Windows.Thickness(0, 8, 0, 0); Add-Child $sc.Stack $p1 }
    if ($script:StorageEdited) { $t0 = New-UiText "Itens enviados à Lixeira já saíram do mapa. O espaço livre da unidade só aumenta quando a Lixeira for esvaziada; os totais por tipo são os da análise." "Small" "Accent"; $t0.Margin = New-Object Windows.Thickness(0, 6, 0, 0); Add-Child $sc.Stack $t0 }
    $notes = @()
    if ($sum.Unaccounted -gt 100MB) { $notes += ("Há " + (Format-PBBytes $sum.Unaccounted) + " em uso na unidade que a leitura não alcançou: pontos de restauração, arquivos protegidos do sistema e metadados do NTFS. Execute como Administrador para ler mais.") }
    if ($sum.Errors -gt 0) { $notes += ("" + ("{0:N0}" -f $sum.Errors) + " pasta(s)/arquivo(s) sem permissão ou em uso não foram lidos" + $(if ($sum.ErrorPaths.Count -gt 0) { " (ex.: " + $sum.ErrorPaths[0] + ")" } else { "" }) + ".") }
    if ($sum.CloudFiles -gt 0) { $notes += ("" + ("{0:N0}" -f $sum.CloudFiles) + " arquivo(s) só na nuvem (" + (Format-PBBytes $sum.CloudBytes) + ") não foram contados: não ocupam espaço no disco.") }
    if ($sum.Skipped -gt 0) { $notes += ("" + $sum.Skipped + " atalho(s)/junção(ões) de pasta foram ignorados para não contar o mesmo conteúdo duas vezes.") }
    $notes += "Tamanhos são os dos arquivos (como nas Propriedades). O Explorer pode mostrar 'tamanho em disco' diferente, e o WinSxS aparece maior que o real."
    foreach ($nt in $notes) { $t = New-UiText $nt "Small" "Muted"; $t.Margin = New-Object Windows.Thickness(0, 6, 0, 0); Add-Child $sc.Stack $t }
    Add-Child $root $sc.Border
    if ($null -eq $scan.Tree) { return $root }

    # --- Candidatos a limpeza (o que a Limpeza do WinTunex cobre) ---
    $cand = @(Get-PBStorageCandidates -Scan $scan)
    if ($cand.Count -gt 0) {
        $tot = 0.0; foreach ($cd in $cand) { $tot += $cd.Bytes }
        Add-Child $root (New-UiText ("Dá para liberar com segurança (até " + (Format-PBBytes $tot) + ")") "H2")
        $cc = New-UiCard; $cc.Border.Margin = New-Object Windows.Thickness(0, 0, 0, 12)
        foreach ($cd in $cand) {
            $g = New-UiGrid @("*", "auto", "auto")
            $sp = New-UiPanel
            Add-Child $sp (New-UiText $cd.Advice.Label "Bold")
            Add-Child $sp (New-UiText ($cd.Node.Path + " — " + $cd.Advice.Advice) "Small" "Muted")
            $sp.Margin = New-Object Windows.Thickness(0, 4, 12, 4)
            Set-GridCell $g $sp 0
            $sz = New-UiText (Format-PBBytes $cd.Bytes) "Bold" "Good" $false; $sz.VerticalAlignment = "Center"; $sz.Margin = New-Object Windows.Thickness(0, 0, 12, 0)
            Set-GridCell $g $sz 1
            $lb = New-UiButton "Limpar" "storage-clean" $cd.Advice.Cleanup "BtnPrimary" $cd.Advice.Label; $lb.VerticalAlignment = "Center"
            Set-GridCell $g $lb 2
            Add-Child $cc.Stack $g
        }
        Add-Child $cc.Stack (New-UiText "A Limpeza só apaga o que é seguro (temporários com mais de 24 h, caches recriáveis) e mostra o resultado no log. Com 'Modo simulação' ligado, nada é apagado." "Small" "Muted")
        Add-Child $root $cc.Border
    }

    # --- Navegação ---
    $nav = @($script:StorageNav | Where-Object { $_ })
    if ($nav.Count -eq 0) { $nav = @($scan.Root) }
    $cur = $null; $depthOk = 0
    for ($i = 0; $i -lt $nav.Count; $i++) { $f = Find-PBStorageNode -Scan $scan -Path $nav[$i]; if ($null -eq $f) { break }; $cur = $f; $depthOk = $i + 1 }
    if ($null -eq $cur) { $cur = $scan.Tree; $depthOk = 1; $nav = @($scan.Root) }
    $script:StorageNav = @($nav | Select-Object -First $depthOk)

    Add-Child $root (New-UiText "Mapa de espaço" "H2")
    $cr = New-UiPanel "Horizontal" $true
    if ($script:StorageNav.Count -gt 1) { $upb = New-UiButton "↑ Subir" "storage-up" "" "BtnGhost"; $upb.Margin = New-Object Windows.Thickness(0, 0, 8, 6); Add-Child $cr $upb }
    for ($i = 0; $i -lt $script:StorageNav.Count; $i++) {
        $nm = $script:StorageNav[$i].TrimEnd("\")
        if ($i -gt 0) { $nm = Split-Path $script:StorageNav[$i] -Leaf }
        if ($i -eq 0) { $nm = $scan.Root }
        if ($i -lt $script:StorageNav.Count - 1) { $bc = New-UiButton $nm "storage-crumb" ([string]$i) "BtnGhost"; $bc.Margin = New-Object Windows.Thickness(0, 0, 4, 6); Add-Child $cr $bc; $sep = New-UiText "›" "Body" "Muted" $false; $sep.Margin = New-Object Windows.Thickness(0, 4, 6, 0); Add-Child $cr $sep }
        else { $lt = New-UiText $nm "Bold" "Accent" $false; $lt.Margin = New-Object Windows.Thickness(4, 4, 8, 6); Add-Child $cr $lt }
    }
    Add-Child $root $cr

    $items = @(Get-GuiStorageItems -Node $cur)
    $mc = New-UiCard; $mc.Border.Margin = New-Object Windows.Thickness(0, 0, 0, 12)
    Add-Child $mc.Stack (New-UiText ((Format-PBBytes $cur.Size) + " em " + ("{0:N0}" -f $cur.Files) + " arquivos nesta pasta") "Small" "Muted")
    if ($items.Count -eq 0) {
        $msg = "Esta pasta está vazia ou sem itens legíveis."
        if ($cur.Truncated) { $msg = "O mapa não guardou o conteúdo desta pasta (muito profundo). Clique em 'Analisar esta pasta' para detalhar."; $ab = New-UiButton "Analisar esta pasta" "storage-scan" $cur.Path; $ab.Margin = New-Object Windows.Thickness(0, 8, 0, 0); $ab.HorizontalAlignment = "Left" }
        Add-Child $mc.Stack (New-UiText $msg "Body" "Muted")
        if ($cur.Truncated) { Add-Child $mc.Stack $ab }
    }
    else {
        [void](Get-GuiStorageBrushes)
        $cv = New-Object Windows.Controls.Canvas
        $cv.Height = 400; $cv.Margin = New-Object Windows.Thickness(0, 10, 0, 8)
        $cv.ClipToBounds = $true
        $cv.Background = $script:StBr["black"]
        $cv.Tag = $cur
        $cv.Add_SizeChanged({ param($s, $e)
                if ($s.Children.Count -eq 0) { Update-GuiTreemap $s; return }
                if ($null -eq $script:StTmTimer) {
                    $script:StTmTimer = New-Object Windows.Threading.DispatcherTimer
                    $script:StTmTimer.Interval = [TimeSpan]::FromMilliseconds(160)
                    $script:StTmTimer.Add_Tick({ $script:StTmTimer.Stop(); if ($null -ne $script:StTmCanvas) { Update-GuiTreemap $script:StTmCanvas } })
                }
                $script:StTmCanvas = $s; $script:StTmTimer.Stop(); $script:StTmTimer.Start()
            })
        $cv.Add_MouseLeftButtonUp({ param($s, $e)
                $src = $e.OriginalSource
                if ($src -is [Windows.Controls.Border] -and $null -ne $src.Tag -and $null -ne $src.Tag.Node) { Invoke-GuiCommand @{ Cmd = "storage-open"; Id = $src.Tag.Node.Path; Extra = $src.Tag.Node } }
            })
        Add-Child $mc.Stack $cv
        # legenda: só os tipos que existem nesta análise
        $lg = New-UiPanel "Horizontal" $true
        $cats = @(Get-PBStorageCategories -Scan $scan)
        foreach ($ct in $cats) { Add-Child $lg (New-GuiLegendChip (New-Brush $ct.Color) $ct.Name) }
        Add-Child $mc.Stack $lg
        $lg2 = New-UiPanel "Horizontal" $true
        Add-Child $lg2 (New-GuiLegendChip (New-Brush "#10B981") "Borda verde: limpeza segura")
        Add-Child $lg2 (New-GuiLegendChip (New-Brush "#F59E0B") "Amarela: revise você mesmo")
        Add-Child $lg2 (New-GuiLegendChip (New-Brush "#64748B") "Cinza: não mexer")
        Add-Child $mc.Stack $lg2
        Add-Child $mc.Stack (New-UiText "Cada bloco tem o tamanho proporcional ao espaço ocupado. Pastas mostram o conteúdo por dentro; clique em uma para entrar. Passe o mouse para ver detalhes." "Small" "Muted")
    }
    Add-Child $root $mc.Border

    # --- Por tipo de arquivo ---
    $cats2 = @(Get-PBStorageCategories -Scan $scan)
    if ($cats2.Count -gt 0) {
        Add-Child $root (New-UiText "Por tipo de arquivo (análise inteira)" "H2")
        $tc = New-UiCard; $tc.Border.Margin = New-Object Windows.Thickness(0, 0, 0, 12)
        foreach ($ct in $cats2) {
            $g = New-UiGrid @("16", "190", "100", "*")
            $sq = New-Object Windows.Controls.Border
            $sq.Width = 11; $sq.Height = 11; $sq.CornerRadius = New-Object Windows.CornerRadius(2); $sq.Background = (New-Brush $ct.Color); $sq.VerticalAlignment = "Center"; $sq.HorizontalAlignment = "Left"
            Set-GridCell $g $sq 0
            $n1 = New-UiText $ct.Name "Body" "Text" $false; $n1.VerticalAlignment = "Center"; Set-GridCell $g $n1 1
            $n2 = New-UiText (Format-PBBytes $ct.Bytes) "Bold" "Text" $false; $n2.VerticalAlignment = "Center"; Set-GridCell $g $n2 2
            $pb = New-UiBar $ct.Pct "Accent" 6; $pb.Foreground = (New-Brush $ct.Color); $pb.VerticalAlignment = "Center"; $pb.ToolTip = ("{0:N1}%  ·  {1:N0} arquivos" -f $ct.Pct, $ct.Files)
            Set-GridCell $g $pb 3
            $g.Margin = New-Object Windows.Thickness(0, 3, 0, 3)
            Add-Child $tc.Stack $g
        }
        Add-Child $root $tc.Border
    }

    # --- Lista dos maiores itens desta pasta ---
    if ($items.Count -gt 0) {
        Add-Child $root (New-UiText "Maiores itens nesta pasta" "H2")
        $pc = @{ "limpavel" = "Good"; "revisar" = "Warn"; "nao-mexer" = "Muted"; "info" = "Accent" }
        foreach ($it in $items) {
            $nd = $it.Node
            $can = $false; if (-not $nd.IsOther) { $can = ((Test-PBStoragePathProtected -Path $nd.Path) -eq "") }
            $rc = New-UiCard; $rc.Border.Margin = New-Object Windows.Thickness(0, 0, 0, 6); $rc.Border.Padding = New-Object Windows.Thickness(14, 10, 14, 10)
            $g = New-UiGrid @("30", "*", "120", "auto")
            if ($can) { Set-GridCell $g (New-GuiStorageCheck $nd) 0 }
            $sp = New-UiPanel
            $ic = "📄 "; if ($nd.IsDir) { $ic = "📁 " }; if ($nd.IsOther) { $ic = "… " }
            Add-Child $sp (New-UiText ($ic + $nd.Name) "Bold")
            if ($null -ne $it.Advice -and $it.Advice.Label) {
                $pl = New-UiPill $it.Advice.Label $pc[$it.Class]; $pl.Margin = New-Object Windows.Thickness(0, 4, 0, 0); Add-Child $sp $pl
                $ad = New-UiText $it.Advice.Advice "Small" "Muted"; $ad.Margin = New-Object Windows.Thickness(0, 4, 0, 0); Add-Child $sp $ad
            }
            $sp.Margin = New-Object Windows.Thickness(0, 0, 12, 0)
            Set-GridCell $g $sp 1
            $pct = 0.0; if ($cur.Size -gt 0) { $pct = 100.0 * $nd.Size / $cur.Size }
            $sz = New-UiPanel
            Add-Child $sz (New-UiText (Format-PBBytes $nd.Size) "Bold" "Text" $false)
            Add-Child $sz (New-UiText (("{0:N1}" -f $pct) + "%" + $(if ($nd.Files -gt 1) { "  ·  " + ("{0:N0}" -f $nd.Files) + " arq." } else { "" })) "Small" "Muted" $false)
            $bcol = "Accent"; if ($it.Class -eq "limpavel") { $bcol = "Good" } elseif ($it.Class -eq "revisar") { $bcol = "Warn" }
            Add-Child $sz (New-UiBar $pct $bcol 4)
            $sz.Margin = New-Object Windows.Thickness(0, 0, 12, 0)
            Set-GridCell $g $sz 2
            $bpn = New-UiPanel "Horizontal"; $bpn.VerticalAlignment = "Center"
            Add-GuiStorageButtons -Panel $bpn -Item $it -CanRecycle $can
            Set-GridCell $g $bpn 3
            Add-Child $rc.Stack $g
            Add-Child $root $rc.Border
        }
    }

    # --- Maiores arquivos da análise inteira ---
    $top = @($scan.TopFiles | Select-Object -First 25)
    if ($top.Count -gt 0) {
        Add-Child $root (New-UiText ("Maiores arquivos (análise inteira)") "H2")
        foreach ($f in $top) {
            $can = ((Test-PBStoragePathProtected -Path $f.Path) -eq "")
            $rc = New-UiCard; $rc.Border.Margin = New-Object Windows.Thickness(0, 0, 0, 6); $rc.Border.Padding = New-Object Windows.Thickness(14, 8, 14, 8)
            $g = New-UiGrid @("30", "90", "*", "auto")
            if ($can) { Set-GridCell $g (New-GuiStorageCheck $f) 0 }
            $s1 = New-UiText (Format-PBBytes $f.Size) "Bold" "Text" $false; $s1.VerticalAlignment = "Center"; Set-GridCell $g $s1 1
            $sp = New-UiPanel
            Add-Child $sp (New-UiText $f.Name "Bold")
            Add-Child $sp (New-UiText $f.Path "Small" "Muted")
            $fa = Get-PBStorageAdvice $f.Path
            if ($fa.Label) { $ft = New-UiText ($fa.Label + ": " + $fa.Advice) "Small" "Accent"; Add-Child $sp $ft }
            $sp.Margin = New-Object Windows.Thickness(0, 0, 12, 0)
            Set-GridCell $g $sp 2
            $bpn = New-UiPanel "Horizontal"; $bpn.VerticalAlignment = "Center"
            Add-GuiStorageButtons -Panel $bpn -Item ([pscustomobject]@{ Node = $f; Advice = $fa; Class = "file" }) -CanRecycle $can
            Set-GridCell $g $bpn 3
            Add-Child $rc.Stack $g
            Add-Child $root $rc.Border
        }
    }
    Add-Child $root (New-GuiStorageSelBar)
    Update-GuiStorageSelBars
    return $root
}

function Build-PageCleanup {
    $root = New-UiPanel
    $script:CleanChecks = @{}
    $analysis = $script:Cache["cleanup"]
    $targets = Get-PBCleanupTargets
    foreach ($t in $targets) {
        $card = New-UiCard; $card.Border.Margin = New-Object Windows.Thickness(0, 0, 0, 8); $card.Border.Padding = New-Object Windows.Thickness(14, 10, 14, 10)
        $g = New-UiGrid @("30", "*", "auto")
        $cb = New-Object Windows.Controls.CheckBox; $cb.IsChecked = [bool]$t.Default; $cb.VerticalAlignment = "Center"
        $script:CleanChecks[$t.Id] = $cb
        Set-GridCell $g $cb 0
        $sp = New-UiPanel
        $riskCol = "Muted"; if ($t.Risk -eq "Moderado") { $riskCol = "Warn" }
        Add-Child $sp (New-UiText ($t.Name + "   · " + $t.Risk) "Bold")
        if ($t.Note) { Add-Child $sp (New-UiText $t.Note "Small" $riskCol) }
        Set-GridCell $g $sp 1
        $sizeText = "—"
        if ($null -ne $analysis) { foreach ($a in $analysis) { if ($a.Target.Id -eq $t.Id) { $sizeText = ("{0} ({1} arq.)" -f (Format-PBBytes $a.Bytes), $a.Count) } } }
        $sz = New-UiText $sizeText "Bold" "Accent"; $sz.VerticalAlignment = "Center"
        Set-GridCell $g $sz 2
        Add-Child $card.Stack $g
        Add-Child $root $card.Border
    }
    $bp = New-UiPanel "Horizontal"; $bp.Margin = New-Object Windows.Thickness(0, 10, 0, 0)
    Add-Child $bp (New-UiButton "Analisar tamanhos" "cleanup-analyze" "" "BtnGhost")
    Add-Child $bp (New-UiButton "Limpar selecionados" "cleanup-run")
    Add-Child $root $bp
    Add-Child $root (New-UiText "Arquivos temporários só são apagados se tiverem mais de 24 h; arquivos em uso são ignorados. Com 'Modo simulação' ligado, o WinTunex só informa quanto liberaria." "Small" "Muted")
    $root.Children[$root.Children.Count - 1].Margin = New-Object Windows.Thickness(0, 12, 0, 0)
    return $root
}

# ---- Inicialização ----
function Build-PageStartup {
    $root = New-UiPanel
    $items = @(Get-PBStartupItems)
    if ($items.Count -eq 0) { Add-Child $root (New-UiText "Nenhum programa de inicialização encontrado." "Body" "Muted"); return $root }
    $on = @($items | Where-Object Enabled).Count
    Add-Child $root (New-UiText ("{0} ativos de {1}" -f $on, $items.Count) "Small" "Muted")
    foreach ($i in $items) {
        $card = New-UiCard; $card.Border.Margin = New-Object Windows.Thickness(0, 6, 0, 0); $card.Border.Padding = New-Object Windows.Thickness(14, 8, 14, 8)
        $g = New-UiGrid @("80", "*", "auto")
        $st = New-UiText $(if ($i.Enabled) { "● Ativo" } else { "Desativado" }) "Bold" $(if ($i.Enabled) { "Good" } else { "Muted" }); $st.VerticalAlignment = "Center"
        Set-GridCell $g $st 0
        $sp = New-UiPanel
        Add-Child $sp (New-UiText $i.Name "Bold")
        Add-Child $sp (New-UiText ($i.Source + " — " + $i.Command) "Small" "Muted")
        $sp.Margin = New-Object Windows.Thickness(0, 0, 12, 0)
        Set-GridCell $g $sp 1
        $b = New-UiButton $(if ($i.Enabled) { "Desativar" } else { "Ativar" }) "startup-toggle" $i.Name $(if ($i.Enabled) { "BtnGhost" } else { "BtnPrimary" }) $i
        $b.VerticalAlignment = "Center"
        Set-GridCell $g $b 2
        Add-Child $card.Stack $g
        Add-Child $root $card.Border
    }
    return $root
}

# ---- Launcher ----
$script:CmdChecks = @{}
$script:CustomBox = $null
function Build-PageLauncher {
    $root = New-UiPanel
    $script:CmdChecks = @{}
    $cat = Get-PBCommandCatalog
    foreach ($group in ($cat | Group-Object Category)) {
        Add-Child $root (New-UiText $group.Name "H2")
        foreach ($e in $group.Group) {
            $card = New-UiCard; $card.Border.Margin = New-Object Windows.Thickness(0, 0, 0, 8); $card.Border.Padding = New-Object Windows.Thickness(14, 10, 14, 10)
            $g = New-UiGrid @("30", "*", "auto")
            $cb = New-Object Windows.Controls.CheckBox; $cb.VerticalAlignment = "Top"; $cb.Margin = New-Object Windows.Thickness(0, 4, 0, 0)
            $script:CmdChecks[$e.Id] = $cb
            Set-GridCell $g $cb 0
            $sp = New-UiPanel
            $extra = "   · " + $e.Risk; if ($e.Reboot) { $extra += " · exige reiniciar" }; if ($e.Minutes -gt 2) { $extra += " · ~" + $e.Minutes + " min" }
            Add-Child $sp (New-UiText ($e.Name + $extra) "Bold")
            Add-Child $sp (New-UiText $e.Description "Small" "Muted")
            $cmdText = New-UiText ((Get-PBCommandText $e)) "Mono" "Cyan" $false; $cmdText.Margin = New-Object Windows.Thickness(0, 6, 0, 0)
            Add-Child $sp $cmdText
            $sp.Margin = New-Object Windows.Thickness(0, 0, 12, 0)
            Set-GridCell $g $sp 1
            $b = New-UiButton "Executar" "cmd-run" $e.Id "BtnPrimary"; $b.VerticalAlignment = "Center"
            Set-GridCell $g $b 2
            Add-Child $card.Stack $g
            Add-Child $root $card.Border
        }
    }
    $bp = New-UiPanel "Horizontal"; $bp.Margin = New-Object Windows.Thickness(0, 10, 0, 0)
    Add-Child $bp (New-UiButton "Executar marcados em sequência" "cmd-seq")
    Add-Child $root $bp

    Add-Child $root (New-UiText "Modo avançado: comando livre no CMD" "H2")
    $cc = New-UiCard
    $script:CustomBox = New-Object Windows.Controls.TextBox
    $script:CustomBox.FontFamily = New-Object Windows.Media.FontFamily("Cascadia Mono, Consolas")
    Add-Child $cc.Stack $script:CustomBox
    $bp2 = New-UiPanel "Horizontal"; $bp2.Margin = New-Object Windows.Thickness(0, 10, 0, 0)
    Add-Child $bp2 (New-UiButton "Executar no CMD" "cmd-custom" "" "BtnGhost")
    Add-Child $cc.Stack $bp2
    Add-Child $cc.Stack (New-UiText "Roda com cmd.exe /c como Administrador; fica registrado no Histórico. Use só comandos que você entende." "Small" "Muted")
    Add-Child $root $cc.Border
    return $root
}

# ---- Histórico ----
function Build-PageHistory {
    $root = New-UiPanel
    $bp = New-UiPanel "Horizontal" $true
    foreach ($b in @((New-UiButton "Desfazer tudo" "revert-all" "" "BtnDanger"), (New-UiButton "Exportar backup" "export-backup" "" "BtnGhost"), (New-UiButton "Abrir pasta de logs" "open-logs" "" "BtnGhost"), (New-UiButton "Abrir pasta de dados" "open-data" "" "BtnGhost"))) { $b.Margin = New-Object Windows.Thickness(0, 0, 8, 8); Add-Child $bp $b }
    Add-Child $root $bp

    Add-Child $root (New-UiText "Ajustes aplicados agora" "H2")
    $store = Get-PBBackupStore
    if ($store.Count -eq 0) { Add-Child $root (New-UiText "Nenhum. O Windows está com os padrões." "Body" "Muted") }
    foreach ($id in $store.Keys) {
        $t = Get-PBTweakById $id
        if ($null -eq $t) { continue }
        $card = New-UiCard; $card.Border.Margin = New-Object Windows.Thickness(0, 0, 0, 6); $card.Border.Padding = New-Object Windows.Thickness(14, 8, 14, 8)
        $g = New-UiGrid @("*", "auto")
        $sp = New-UiPanel; Add-Child $sp (New-UiText $t.Name "Bold"); Add-Child $sp (New-UiText ("desde " + $store[$id].time) "Small" "Muted")
        Set-GridCell $g $sp 0
        $b = New-UiButton "Desfazer" "tweak-revert" $id "BtnGhost"; $b.VerticalAlignment = "Center"
        Set-GridCell $g $b 1
        Add-Child $card.Stack $g
        Add-Child $root $card.Border
    }

    Add-Child $root (New-UiText "Últimas ações" "H2")
    $j = @(Get-PBJournal -Last 120)
    if ($j.Count -eq 0) { Add-Child $root (New-UiText "Nada registrado ainda." "Body" "Muted") }
    else {
        $lines = @(); foreach ($e in $j) { $lines += ("{0}  {1,-15} {2}{3}" -f ([string]$e.time).Replace("T", " "), $e.action, $e.target, $(if ($e.dryRun) { "  [simulação]" } else { "" })) }
        $c = New-UiCard; Add-Child $c.Stack (New-UiText ($lines -join "`n") "Mono" "Gray" $false)
        Add-Child $root $c.Border
    }
    return $root
}

# ---- Automação ----
function Build-PageAutomation {
    $root = New-UiPanel
    $s = Get-PBScheduleState
    $c1 = New-UiCard
    Add-Child $c1.Stack (New-UiText "Manutenção mensal automática" "Title")
    Add-Child $c1.Stack (New-UiText "Todo mês (dia 1, 03:00; se o PC estiver desligado, roda quando ligar): limpeza segura de temporários, RAM leve e um relatório HTML. Não aplica nem desfaz ajustes." "Body" "Muted")
    $st = "Desativada"; if ($s.Maintenance) { $st = "● Ativa"; if ($s.NextRun) { $st += " — próxima: " + ([datetime]$s.NextRun).ToString("dd/MM/yyyy HH:mm") } }
    Add-Child $c1.Stack (New-UiText $st "Bold" $(if ($s.Maintenance) { "Good" } else { "Muted" }))
    $bp = New-UiPanel "Horizontal"; $bp.Margin = New-Object Windows.Thickness(0, 10, 0, 0)
    Add-Child $bp (New-UiButton "Agendar" "sched-on"); Add-Child $bp (New-UiButton "Remover" "sched-off" "" "BtnGhost"); Add-Child $bp (New-UiButton "Executar agora" "maintenance" "" "BtnGhost")
    Add-Child $c1.Stack $bp
    Add-Child $root $c1.Border

    $c2 = New-UiCard
    Add-Child $c2.Stack (New-UiText "Monitor na bandeja" "Title")
    Add-Child $c2.Stack (New-UiText "Ícone perto do relógio que avisa quando a RAM, CPU, disco ou temperatura passam do limite, com atalhos para liberar RAM e abrir o WinTunex." "Body" "Muted")
    Add-Child $c2.Stack (New-UiText $(if ($s.Agent) { "● Inicia com o Windows" } else { "Não inicia com o Windows" }) "Bold" $(if ($s.Agent) { "Good" } else { "Muted" }))
    $bp2 = New-UiPanel "Horizontal"; $bp2.Margin = New-Object Windows.Thickness(0, 10, 0, 0)
    Add-Child $bp2 (New-UiButton "Ativar na inicialização" "agent-on"); Add-Child $bp2 (New-UiButton "Iniciar agora" "agent-start" "" "BtnGhost"); Add-Child $bp2 (New-UiButton "Desativar" "agent-off" "" "BtnGhost")
    Add-Child $c2.Stack $bp2
    Add-Child $root $c2.Border

    $c3 = New-UiCard
    Add-Child $c3.Stack (New-UiText "Relatórios" "Title")
    Add-Child $c3.Stack (New-UiText "HTML (para ler) e JSON (para scripts) com sistema, verificações, estabilidade da GPU, inicialização e ajustes aplicados." "Body" "Muted")
    $bp3 = New-UiPanel "Horizontal"; $bp3.Margin = New-Object Windows.Thickness(0, 10, 0, 0)
    Add-Child $bp3 (New-UiButton "Gerar e abrir relatório" "report"); Add-Child $bp3 (New-UiButton "Abrir pasta de relatórios" "open-reports" "" "BtnGhost")
    Add-Child $c3.Stack $bp3
    Add-Child $root $c3.Border
    Add-Child $root (New-UiText "Linha de comando: WinTunex-Console.cmd -Action Check -Json | Optimize [-Name baseline] | Report | Profile -Name games | Revert | Memory | Maintenance | Monitor" "Mono" "Muted")
    return $root
}

# ---- Sobre ----
function Build-PageAbout {
    $root = New-UiPanel
    $br = Get-PBBrand; $bi = Get-PBBuildInfo; $lic = $script:License
    $a = New-UiCard
    Add-Child $a.Stack (New-UiText ("WinTunex  ·  build " + (Get-PBBuild)) "Title")
    Add-Child $a.Stack (New-UiText ("Criado e de propriedade de " + $br.Owner + ". " + $br.Rights + ".") "Bold")
    Add-Child $a.Stack (New-UiText ("© " + $br.Year + " " + $br.Owner + ". Uso, cópia, modificação e distribuição apenas conforme a licença. Copiar, revender, remover os créditos ou redistribuir sem autorização do autor é proibido.") "Small" "Muted")
    if ($bi.CopyId) { Add-Child $a.Stack (New-UiText ("Cópia " + $bi.CopyId + $(if ($bi.Customer) { " · entregue a: " + $bi.Customer } else { "" })) "Small" "Muted") }
    $bp0 = New-UiPanel "Horizontal" $true; $bp0.Margin = New-Object Windows.Thickness(0, 10, 0, 0)
    Add-Child $bp0 (New-UiButton "Ler a licença de uso" "open-license-text" "" "BtnGhost")
    Add-Child $a.Stack $bp0
    Add-Child $root $a.Border

    Add-Child $root (New-UiText "Licença" "H2")
    $lc = New-UiCard
    if ($null -ne $lic) {
        $pc = "Warn"; $pt = $lic.Edition
        if ($lic.Status -eq "licensed") { $pc = "Good"; $pt = "● " + $lic.Edition } elseif ($lic.Status -eq "dev") { $pc = "Muted" } elseif ($lic.Status -in @("eval-expired", "license-expired")) { $pc = "Bad" }
        Add-Child $lc.Stack (New-UiPill $pt $pc)
        $lm = New-UiText $lic.Message "Body"; $lm.Margin = New-Object Windows.Thickness(0, 8, 0, 0); Add-Child $lc.Stack $lm
        if ($lic.Status -eq "licensed") { Add-Child $lc.Stack (New-UiText ("Licenciado: " + $lic.Licensee + "  ·  Edição: " + $lic.Edition + "  ·  Assentos: " + $lic.Seats + "  ·  ID " + $lic.Id) "Small" "Muted") }
    }
    $lb = New-UiButton "Instalar licença (.lic)" "license-install"; $lb.Margin = New-Object Windows.Thickness(0, 10, 0, 0); $lb.HorizontalAlignment = "Left"
    Add-Child $lc.Stack $lb
    Add-Child $root $lc.Border

    Add-Child $root (New-UiText "Integridade e política" "H2")
    $ic = New-UiCard
    $ig = $script:Integrity
    if ($null -ne $ig) {
        $ip = "Muted"; $it = "Sem manifesto (build de teste)"
        if ($ig.Status -eq "ok") { $ip = "Good"; $it = "● Arquivos íntegros" } elseif ($ig.Status -in @("modified", "badsig")) { $ip = "Bad"; $it = "Cópia alterada" } elseif ($ig.Status -eq "nokey") { $it = "Build sem chave (desenvolvimento)" }
        Add-Child $ic.Stack (New-UiPill $it $ip)
        $im = New-UiText $ig.Message "Small" "Muted"; $im.Margin = New-Object Windows.Thickness(0, 6, 0, 0); Add-Child $ic.Stack $im
    }
    $pol = Get-PBPolicy
    if ($pol.Present) { $pm = New-UiText ("Política da empresa ativa: " + $pol.Source + $(if ($pol.readOnly) { " (somente leitura)" } else { "" })) "Small" "Warn"; $pm.Margin = New-Object Windows.Thickness(0, 6, 0, 0); Add-Child $ic.Stack $pm }
    $ib = New-UiButton "Verificar integridade agora" "integrity-check" "" "BtnGhost"; $ib.Margin = New-Object Windows.Thickness(0, 10, 0, 0); $ib.HorizontalAlignment = "Left"
    Add-Child $ic.Stack $ib
    Add-Child $root $ic.Border

    Add-Child $root (New-UiText "Como o WinTunex protege o seu Windows" "H2")
    $c = New-UiCard
    Add-Child $c.Stack (New-UiText "Cada alteração segue as mesmas regras:" "Body" "Muted")
    foreach ($t in @(
            "Antes de mudar, o valor original (ou a ausência dele) é gravado em backups.json; desfazer devolve exatamente aquilo.",
            "Ponto de restauração do Windows: opcional (desligado por padrão) e só se a Proteção do Sistema já estiver ligada; o WinTunex nunca a liga, porque isso reserva espaço e passa a copiar blocos a cada escrita no SSD.",
            "O que o WinTunex grava em disco: apenas a pasta %LOCALAPPDATA%\WinTunex (backups, histórico, log até 2 MB/dia e relatórios, poucos KB) e as mudanças que você pede. Ele não sobrescreve nem apaga arquivos seus.",
            "A limpeza de RAM completa (estilo RAMMap) e o teste de velocidade do disco só rodam quando você clica; a rotina automática só libera cache quando a memória está realmente apertada.",
            "Programas pesados (SFC, DISM, chkdsk) rodam com prioridade baixa de CPU e de disco; o monitor pausa com a janela minimizada.",
            "O Modo simulação mostra os comandos equivalentes (reg add, powercfg, sc config) sem executar nada.",
            "Tudo o que roda aparece no registro de execução, com o comando exato; o histórico guarda quem, quando e o quê.",
            "Nada é baixado sem você pedir. O RAMMap (Sysinternals) só é baixado quando você usa essa opção e só é executado se a assinatura digital for válida e da Microsoft.",
            "O WinTunex não envia dados para a internet: não há telemetria. O pacote de suporte é um arquivo local que você decide se envia.",
            "Não há ajustes de segurança desligados (Defender, UAC, Firewall, SmartScreen) e nenhum overclock/undervolt de GPU.",
            "Os ajustes de usuário (HKCU) valem para a conta que abriu o WinTunex; abra com a mesma conta que usa no dia a dia.")) {
        $x = New-UiText ("• " + $t) "Body" "Gray"; $x.Margin = New-Object Windows.Thickness(0, 6, 0, 0); Add-Child $c.Stack $x
    }
    Add-Child $root $c.Border
    $bp = New-UiPanel "Horizontal"
    Add-Child $bp (New-UiButton "Abrir pasta de dados" "open-data" "" "BtnGhost")
    Add-Child $root $bp
    return $root
}

# --- Navegação -----------------------------------------------------------------------------------------------------
function Show-GuiPage {
    param ([string]$Id, [switch]$NoAnim)
    if ($script:CurrentPage -eq "monitor" -and $Id -ne "monitor") { Stop-GuiMonitor }
    $offset = 0.0
    if ($NoAnim -and $script:CurrentPage -eq $Id) {
        $old = $script:Ui.PageHost.Content
        if ($old -is [Windows.Controls.ScrollViewer]) { $offset = [double]$old.VerticalOffset }
    }
    $def = Get-PageDef $Id
    $script:CurrentPage = $def.Id
    $script:Ui.PageTitle.Text = $def.Title
    $script:Ui.PageSubtitle.Text = $def.Subtitle
    $content = $null
    try { $content = & $def.Build }
    catch {
        $content = New-UiPanel
        Add-Child $content (New-UiText ("Não foi possível montar esta página: " + $_.Exception.Message) "Body" "Bad")
        Add-GuiLog ("Erro ao montar a página " + $def.Id + ": " + $_.Exception.Message) "Error"
    }
    $content = @($content) | Where-Object { $_ -is [Windows.UIElement] } | Select-Object -Last 1
    if ($null -eq $content) { $content = New-UiPanel; Add-Child $content (New-UiText "Página vazia." "Body" "Muted") }
    $sv = New-Object Windows.Controls.ScrollViewer
    $sv.VerticalScrollBarVisibility = "Auto"
    $content.Margin = New-Object Windows.Thickness(30, 8, 30, 26)
    $sv.Content = $content
    $script:Ui.PageHost.Content = $sv
    if ($NoAnim) {
        Complete-GuiEntrance
        if ($offset -gt 0) { $sv.UpdateLayout(); $sv.ScrollToVerticalOffset($offset) }
    }
    else { Start-GuiEntrance $content }
}

function Select-GuiPage {
    param ([string]$Id)
    foreach ($rb in $script:Ui.Sidebar.Children) { if ($rb.Tag -eq $Id) { $rb.IsChecked = $true; return } }
    Show-GuiPage $Id
}

function Refresh-GuiPage {
    if ($script:CurrentPage -in @("launcher", "monitor")) { return }
    Show-GuiPage $script:CurrentPage -NoAnim
}

# Barra lateral agrupada
$lastGroup = ""
foreach ($p in $script:PageDefs) {
    if ($p.Group -ne $lastGroup) {
        $lastGroup = $p.Group
        $hd = New-Object Windows.Controls.TextBlock
        $hd.Text = $p.Group
        $hd.FontSize = 10; $hd.FontWeight = "Bold"
        $hd.Foreground = (New-Brush "#475569")
        $hd.Margin = New-Object Windows.Thickness(24, 14, 0, 5)
        [void]$script:Ui.Sidebar.Children.Add($hd)
    }
    $rb = New-Object Windows.Controls.RadioButton
    $rb.Style = $script:Window.FindResource("NavButton")
    $rb.GroupName = "nav"
    $row = New-Object Windows.Controls.StackPanel
    $row.Orientation = "Horizontal"
    $ic = New-Object Windows.Controls.TextBlock
    $ic.Text = $p.Icon; $ic.Width = 28; $ic.FontSize = 14
    $tt = New-Object Windows.Controls.TextBlock
    $tt.Text = $p.Title
    [void]$row.Children.Add($ic); [void]$row.Children.Add($tt)
    $rb.Content = $row
    $rb.Tag = $p.Id
    $rb.Add_Checked({ param($s, $e) Show-GuiPage $s.Tag })
    [void]$script:Ui.Sidebar.Children.Add($rb)
}

$script:Ui.BtnCancel.Add_Click({ Stop-GuiAction })
$script:Ui.BtnClearLog.Add_Click({ $script:Ui.LogBox.Document.Blocks.Clear() })
$script:Ui.BtnCopyLog.Add_Click({
        $tr = New-Object Windows.Documents.TextRange($script:Ui.LogBox.Document.ContentStart, $script:Ui.LogBox.Document.ContentEnd)
        try { [Windows.Clipboard]::SetText($tr.Text) } catch { }
    })

if ($null -ne $script:Ui.BtnQuickOptimize) {
    $script:Ui.BtnQuickOptimize.Add_Click({ Invoke-GuiCommand @{ Cmd = "optimize"; Id = ""; Extra = $null } })
}
$themeSaved = "futuristic"
try { $themeSaved = [string](Get-PBSetting -Name "uiTheme" -Default "futuristic") } catch { }
Set-GuiTheme $themeSaved -NoSave
if ($null -ne $script:Ui.ThemeFuturist) { $script:Ui.ThemeFuturist.Add_Click({ Set-GuiTheme "futuristic"; Refresh-GuiPage; Show-GuiToast "Visual Futurístico ativado." }) }
if ($null -ne $script:Ui.ThemeClean) { $script:Ui.ThemeClean.Add_Click({ Set-GuiTheme "clean"; Refresh-GuiPage; Show-GuiToast "Visual Clean ativado: sem brilhos nem animações." }) }
if ($null -ne $script:Ui.AnimToggle) {
    $script:Ui.AnimToggle.IsChecked = $script:AnimOn
    $script:Ui.AnimToggle.Add_Click({ param($s, $e) $script:AnimOn = [bool]$s.IsChecked; try { Set-PBSetting -Name "animations" -Value $script:AnimOn } catch { } })
}
# Sem aceleração de vídeo o brilho de fundo (gradiente grande) custaria CPU: fica desligado.
if ($null -ne $script:Ui.GlowLayer -and $script:RenderTier -lt 1) { $script:Ui.GlowLayer.Visibility = "Collapsed" }
if ($script:Theme -eq "clean" -and $null -ne $script:Ui.GlowLayer) { $script:Ui.GlowLayer.Visibility = "Collapsed" }

$script:Window.Add_Closing({
        param($s, $e)
        if ($null -ne $script:Run) {
            $a = [Windows.MessageBox]::Show("Uma ação ainda está em andamento. Cancelar e fechar?", "WinTunex", "YesNo", "Warning")
            if ($a -ne "Yes") { $e.Cancel = $true; return }
            Stop-GuiAction
        }
        Stop-GuiMonitor
        try { $script:QueueTimer.Stop(); $script:IdleTimer.Stop(); Complete-GuiEntrance } catch { }
        Remove-GuiWorker -Async
    })

$script:Window.Dispatcher.Add_UnhandledException({
        param($s, $e)
        try { Add-GuiLog ("Erro interno: " + $e.Exception.Message) "Error"; Add-PBJournal -Action "gui-error" -Target "dispatcher" -Detail $e.Exception.Message -Result "erro" } catch { }
        $e.Handled = $true
    })

Add-GuiLog ("WinTunex build " + (Get-PBBuild) + " pronto. Tudo o que for executado aparece aqui, com o comando exato.") "Info"
if ($script:ThemeError) { Add-GuiLog ("O tema novo não carregou neste Windows (" + $script:ThemeError + "). Usando o visual básico; as funções são as mesmas.") "Warn" }
if ($null -ne $script:License) {
    $lvl = "Info"; if ($script:License.Status -in @("eval-expired", "license-expired")) { $lvl = "Warn" }
    Add-GuiLog $script:License.Message $lvl
}
if ($null -ne $script:Integrity -and $script:Integrity.Status -in @("modified", "badsig")) { Add-GuiLog ("Integridade: " + $script:Integrity.Message + " Esta cópia foi alterada depois de assinada pelo autor.") "Warn" }
if ((Get-PBPolicy).Present) { Add-GuiLog ("Política da empresa ativa (" + (Get-PBPolicy).Source + ")." + $(if ((Get-PBPolicy).message) { " " + (Get-PBPolicy).message } else { "" })) "Info" }
Select-GuiPage $Page
[void]$script:Window.ShowDialog()
