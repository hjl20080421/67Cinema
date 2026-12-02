# =====================================================================
#  67影院  ——  找片源 · 下载 · 入库 · 播放 一体化
#
#  功能：
#    · 列出正在下载 / 已完成 / 已停止 的任务
#    · 正在下载：暂停、继续、结束（保留文件）、删除（连文件一起删）
#    · 已完成：打开文件夹、删除（连文件一起删）
#    · 实时刷新进度、速度、剩余时间、连接数
#
#  用法：双击桌面「67影院」（VBS 隐藏启动，不闪黑框）
#        powershell -ExecutionPolicy Bypass -File 看片神器.ps1
#        powershell -ExecutionPolicy Bypass -File 看片神器.ps1 -SelfTest
# =====================================================================

[CmdletBinding()]
param(
    [int]$RefreshMs = 1200,
    [switch]$SelfTest,
    [string]$Snapshot = '',
    [string]$SnapshotSearch = '',
    [string]$TestSearch = '',
    [switch]$TestPlay,
    [switch]$TestCover
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, WindowsFormsIntegration, System.Windows.Forms, System.Drawing
Add-Type -AssemblyName Microsoft.VisualBasic -ErrorAction SilentlyContinue

# ---- 单实例：靠命名互斥体（窗口标题比对有启动竞态，两个实例会同时拿到"没有别人"）----
$isTestRun = $SelfTest -or $Snapshot -or $SnapshotSearch -or $TestSearch -or $TestPlay -or $TestCover
if (-not $isTestRun) {
    $script:appMutex = $null
    $hasher = [Security.Cryptography.SHA256]::Create()
    try {
        $folderBytes = [Text.Encoding]::UTF8.GetBytes($PSScriptRoot.ToUpperInvariant())
        $instanceId = [BitConverter]::ToString($hasher.ComputeHash($folderBytes)).Replace('-', '')
    } finally { $hasher.Dispose() }
    $isFirst = $true
    try {
        $created = $false
        $script:appMutex = [System.Threading.Mutex]::new($true, "Local\KPSQ67-$instanceId", [ref]$created)
        $isFirst = $created
    } catch {
        $isFirst = $true
    }
    if (-not $isFirst) {
        # 已经有实例在跑：把它叫到前面来，最多等 4 秒（对方可能还在建窗口）
        for ($i = 0; $i -lt 20; $i++) {
            $pids = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
                Where-Object { $_.CommandLine -and $_.CommandLine.IndexOf($PSScriptRoot + '\', [StringComparison]::OrdinalIgnoreCase) -ge 0 } |
                Select-Object -ExpandProperty ProcessId)
            $o = @(Get-Process -Name powershell -ErrorAction SilentlyContinue |
                Where-Object { $_.Id -ne $PID -and $_.Id -in $pids -and $_.MainWindowTitle -in @('67影院', '67 Cinema', '看片神器', '界面语言 / Interface language', 'TMDB API 设置', 'TMDB API setup') })
            if ($o.Count -gt 0) {
                try { [void][Microsoft.VisualBasic.Interaction]::AppActivate($o[0].Id) } catch { }
                break
            }
            Start-Sleep -Milliseconds 200
        }
        return
    }
}

$ScriptDir = $PSScriptRoot
. (Join-Path $ScriptDir '影视核心.ps1')
. (Join-Path $ScriptDir '后台任务.ps1')
. (Join-Path $ScriptDir '桌面版本.ps1')
if (-not $isTestRun) { Initialize-DesktopDiagnostics -Path (Join-Path $ScriptDir 'desktop-diagnostics.json') }
Add-DesktopDiagnostic 'app.open'
$LibScript = Join-Path $ScriptDir '影视核心.ps1'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
try { $cfg = Load-Config }
catch {
    Add-DesktopDiagnostic 'config.error'
    throw
}
. (Join-Path $ScriptDir '界面语言.ps1')
if ($cfg.ui_language -in @('zh-CN','en')) {
    $script:uiLanguage = $cfg.ui_language
} elseif (-not $isTestRun) {
    $choice = Select-DesktopLanguage
    if (-not $choice) { return }
    $script:uiLanguage = $choice
    try { Save-DesktopLanguage $choice }
    catch {
        [void][Windows.MessageBox]::Show(((Get-UiText '无法保存界面语言：') + $_.Exception.Message), (Get-UiText '界面语言'))
    }
}
$DownloadDir = $cfg.download_dir
$script:rpcOk = $false
$script:lastErr = ''
$script:noticeUntil = [datetime]::MinValue

function Format-Size {
    param([double]$b)
    if ($b -ge 1GB) { return ('{0:N2} GB' -f ($b / 1GB)) }
    if ($b -ge 1MB) { return ('{0:N1} MB' -f ($b / 1MB)) }
    if ($b -ge 1KB) { return ('{0:N0} KB' -f ($b / 1KB)) }
    return ('{0:N0} B' -f $b)
}

function Format-Eta {
    param([double]$sec)
    if ($sec -le 0 -or $sec -gt 8640000) { return '--' }
    $t = [timespan]::FromSeconds($sec)
    if ($t.TotalHours -ge 1) { return ('{0}h {1:D2}m' -f [int][math]::Floor($t.TotalHours), $t.Minutes) }
    if ($t.TotalMinutes -ge 1) { return ('{0}m {1:D2}s' -f $t.Minutes, $t.Seconds) }
    return ('{0}s' -f $t.Seconds)
}

function Get-TaskName {
    param($t)
    if ($t.bittorrent -and $t.bittorrent.info -and $t.bittorrent.info.name) { return $t.bittorrent.info.name }
    if ($t.files -and @($t.files).Count -gt 0) {
        $p = @($t.files)[0].path
        if ($p) { return (Split-Path $p -Leaf) }
    }
    return $t.gid
}

# =====================================================================
#                              界面
# =====================================================================
$xaml = Read-DesktopMarkup (Join-Path $ScriptDir '主窗口.xaml')


$reader = New-Object System.Xml.XmlNodeReader $xaml
$win = [Windows.Markup.XamlReader]::Load($reader)

$ui = @{}
foreach ($n in @('TitleBar', 'TitleLogo', 'BtnRefresh', 'BtnFolder', 'BtnDownloadDirectory', 'BtnMin', 'BtnMax', 'MaxGlyph', 'BtnClose', 'SectionTitle', 'DownloadStats', 'LaunchCoverHost',
        'StatDlCount', 'StatDlSpeed', 'StatDoneCount', 'StatDoneSize', 'StatDisk', 'StatDir',
        'TabDl', 'TabPaused', 'TabDone', 'TabFailed', 'TabStop', 'TabSearch', 'TabLib', 'TabProfile',
        'ScrollProfile', 'ViewingToday', 'ViewingWeek', 'ViewingAll', 'ViewingCompleted', 'ViewingChart', 'ViewingRecent', 'ViewingRecentEmpty',
        'ScrollDl', 'ScrollPaused', 'ScrollDone', 'ScrollFailed', 'ScrollStop', 'PanelDl', 'PanelPaused', 'PanelDone', 'PanelFailed', 'PanelStop', 'ScrollSearch', 'PanelSearch', 'ScrollLib', 'PanelLib', 'SearchBar', 'SearchBox', 'SearchHint', 'SearchGo', 'SearchSourceText',
        'SetupReminderOverlay', 'SetupReminderSubhd', 'SetupReminderLater',
        'SearchAll', 'SearchMovies', 'SearchSeries', 'SearchAnime', 'SourceResolutionBar', 'ResolutionAll', 'Resolution1080', 'Resolution4k',
        'RpcDot', 'RpcText', 'FooterNote', 'AutoImport', 'BtnLog', 'BtnCookie', 'BtnLanguage',
        'LogOverlay', 'LogBox', 'LogTitle', 'LogClose',
        'BtnAbout', 'AboutOverlay', 'AboutBrand', 'TmdbCreditLogo', 'AboutTmdbSite', 'AboutClose', 'AboutVersion', 'AboutCheckUpdate', 'AboutReleasePage', 'AboutStatus',
        'AboutDownload', 'AboutDownloadProgress', 'AboutDownloadCancel',
        'AboutTmdbSetup', 'AboutTmdbCredential', 'AboutTmdbSave', 'AboutTmdbWarning', 'AboutExportLog',
        'SubtitleChoiceOverlay', 'SubtitleChoiceTitle', 'SubtitleChoiceZh', 'SubtitleChoiceBilingual',
        'SubtitleChoiceEn', 'SubtitleChoiceOriginal', 'SubtitleChoiceHint', 'SubtitleChoiceCookie',
        'SubtitleChoiceClose', 'SubtitleChoiceApply', 'SubtitleChoiceFind',
        'CookieOverlay', 'CookieBox', 'CookieHelp', 'CookieSave', 'CookieCancel', 'CookieOpenSite', 'CookieTutorialHost', 'CookieTutorial',
        'PlayerOverlay', 'PlayerHeaderHost', 'PlayerHeader', 'PlayerTitle', 'PlayerClose', 'PlayerMin', 'PlayerExitApp',
        'VideoHost', 'PlayerControls', 'RowPlayerTitle', 'RowPlayerCtrl',
        'ConfirmOverlay', 'ConfirmTitle', 'ConfirmText', 'ConfirmOk', 'ConfirmCancel')) {
    $ui[$n] = $win.FindName($n)
}

# 载入 Logo（标题栏 + 任务栏图标）
try {
    $logoPng = Join-Path $ScriptDir '品牌67.png'
    if (-not [IO.File]::Exists($logoPng)) { $logoPng = Join-Path $ScriptDir 'logo-rounded.png' }
    if (Test-Path $logoPng) {
        $biLogo = New-Object Windows.Media.Imaging.BitmapImage
        $biLogo.BeginInit()
        $biLogo.UriSource = New-Object System.Uri($logoPng)
        $biLogo.CacheOption = 'OnLoad'
        $biLogo.DecodePixelWidth = 240
        $biLogo.EndInit()
        $ui.TitleLogo.Source = $biLogo
    }
    $logoIco = Join-Path $ScriptDir '品牌67-金色.ico'
    if (-not [IO.File]::Exists($logoIco)) { $logoIco = Join-Path $ScriptDir 'logo.ico' }
    if ($ui.TitleLogo.Source -and [IO.Path]::GetFileName($logoPng) -eq '品牌67.png') {
        $win.Icon = $ui.TitleLogo.Source
    } elseif (Test-Path $logoIco) {
        $win.Icon = [Windows.Media.Imaging.BitmapFrame]::Create((New-Object System.Uri($logoIco)))
    }
} catch { }

$brushes = @{
    accent   = $win.FindResource('Acid')
    accentAlt = $win.FindResource('Lilac')
    success  = $win.FindResource('Acid')
    danger   = $win.FindResource('Pink')
    warn     = $win.FindResource('Gold')
    dim      = $win.FindResource('Muted')
    track    = $win.FindResource('Raised')
    trackBar = $win.FindResource('Line')
    textSub  = $win.FindResource('Muted')
    textMain = $win.FindResource('Paper')
    successDim = [Windows.Media.BrushConverter]::new().ConvertFromString('#59C6FF3D')
    accentDim = [Windows.Media.BrushConverter]::new().ConvertFromString('#8CC5AFFF')
}

$script:rowRefs = @{}
$script:pendingConfirm = $null
$script:pendingTarget = $null
foreach ($pn in @($ui.PanelDl, $ui.PanelPaused, $ui.PanelDone, $ui.PanelFailed, $ui.PanelStop)) { $pn.Tag = '__init__' }

$script:pipelineRunning = $false
$script:currentTab = 'dl'

# =====================================================================
#                            小工具
# =====================================================================
function New-Btn {
    param([string]$Text, $Bg, $Fg, $Border, [string]$Tip = '')
    $b = New-Object Windows.Controls.Button
    $b.Content = $Text
    $b.Style = $win.FindResource('RowBtn')
    if ($Bg) { $b.Background = $Bg }
    if ($Fg) { $b.Foreground = $Fg }
    if ($Border) { $b.BorderBrush = $Border }
    $b.Margin = '0,0,6,0'
    if ($Tip) { $b.ToolTip = $Tip }
    return $b
}

function New-Ellipse {
    param($Fill, [double]$Size = 7)
    $e = New-Object Windows.Shapes.Ellipse
    $e.Width = $Size; $e.Height = $Size
    $e.Fill = $Fill
    $e.VerticalAlignment = 'Center'
    return $e
}

function New-UiGlyph {
    param([string]$Name, $Stroke = $brushes.textSub, [double]$Size = 18)
    $path = [Windows.Shapes.Path]::new()
    $path.Style = $win.FindResource('Glyph')
    $path.Data = $win.FindResource('Glyph' + $Name)
    $path.Stroke = $Stroke
    $path.Width = $Size
    $path.Height = $Size
    return $path
}

function New-UiBadge {
    param([string]$Text, [switch]$Accent)
    $label = [Windows.Controls.TextBlock]::new()
    $label.Text = $Text
    $label.FontSize = 11
    $label.FontWeight = 'SemiBold'
    $label.Foreground = if ($Accent) { $brushes.accent } else { $brushes.accentAlt }
    $badge = [Windows.Controls.Border]::new()
    $badge.CornerRadius = [Windows.CornerRadius]::new(6)
    $badge.Padding = '7,2'
    $badge.Background = if ($Accent) { $win.FindResource('Selected') } else { $brushes.track }
    $badge.Child = $label
    return $badge
}

function New-EmptyCard {
    param([string]$Icon, [string]$Title, [string]$Description, [switch]$FindMedia)
    $card = [Windows.Controls.Border]::new()
    $card.Style = $win.FindResource('Card')
    $card.Padding = '20,25,20,24'
    $card.Margin = '0,0,0,10'
    $stack = [Windows.Controls.StackPanel]::new()
    $stack.HorizontalAlignment = 'Center'
    $stack.MaxWidth = 420

    $stamp = [Windows.Controls.Border]::new()
    $stamp.Width = 49; $stamp.Height = 49
    $stamp.Background = $win.FindResource('Selected')
    $stamp.CornerRadius = [Windows.CornerRadius]::new(13)
    $stamp.HorizontalAlignment = 'Center'
    $stamp.RenderTransformOrigin = [Windows.Point]::new(0.5, 0.5)
    $stamp.RenderTransform = [Windows.Media.RotateTransform]::new(-6)
    $stamp.Child = New-UiGlyph $Icon $brushes.accent 24
    [void]$stack.Children.Add($stamp)

    $headline = [Windows.Controls.TextBlock]::new()
    $headline.Text = $Title
    $headline.FontSize = 18; $headline.FontWeight = 'Bold'
    $headline.TextAlignment = 'Center'
    $headline.Margin = '0,12,0,0'
    [void]$stack.Children.Add($headline)

    $body = [Windows.Controls.TextBlock]::new()
    $body.Text = $Description
    $body.Foreground = $brushes.textSub
    $body.TextAlignment = 'Center'; $body.TextWrapping = 'Wrap'
    $body.Margin = '0,5,0,0'
    [void]$stack.Children.Add($body)

    if ($FindMedia) {
        $buttons = [Windows.Controls.WrapPanel]::new()
        $buttons.HorizontalAlignment = 'Center'
        $buttons.Margin = '0,14,0,0'
        $open = New-AccentBtn (Get-UiText '搜索影片')
        $open.Margin = '0,0,7,5'
        $open.Add_Click({ $ui.TabSearch.IsChecked = $true; [void]$ui.SearchBox.Focus() })
        [void]$buttons.Children.Add($open)
        [void]$buttons.Children.Add((New-LinkFolderButton))
        [void]$stack.Children.Add($buttons)
    }
    $card.Child = $stack
    return $card
}

function Set-UiNotice {
    param([string]$Message, [string]$Tone = 'accent', [int]$Seconds = 8)
    $script:noticeUntil = (Get-Date).AddSeconds($Seconds)
    $ui.FooterNote.Text = $Message
    $ui.FooterNote.Foreground = $brushes[$Tone]
}

. (Join-Path $ScriptDir '下载界面.ps1')

# =====================================================================
#                          操作
# =====================================================================
function Get-TaskByGid {
    param([string]$Gid)
    try { return (Invoke-Aria2 'aria2.tellStatus' @($Gid)) }
    catch {
        if ($script:canceledDownloads.ContainsKey($Gid)) { return $script:canceledDownloads[$Gid] }
        Set-UiNotice ((Get-UiText '任务已不可用：') + $_.Exception.Message) 'danger'
        return $null
    }
}

function Invoke-StopTask {
    param([string]$Gid)
    $task = Get-TaskByGid $Gid
    if (-not $task) { return }
    try {
        if ($task.status -in @('active', 'waiting', 'paused')) {
            Invoke-Aria2 'aria2.forceRemove' @($Gid) | Out-Null
            if (Add-CanceledDownloadRecord $task) { Set-UiNotice (Get-UiText '已取消下载，文件已保留') 'success' }
            else { Set-UiNotice (Get-UiText '已取消下载，无法保存取消记录') 'warn' }
        }
    } catch { Set-UiNotice ((Get-UiText '取消下载失败：') + $_.Exception.Message) 'danger' }
    Refresh-Ui -Fresh
}

function Invoke-DeleteTask {
    param([string]$Gid)
    $task = Get-TaskByGid $Gid
    if (-not $task) { return }
    try {
        $task = Resolve-AriaTask -Task $task
        $taskId = $task.gid
        if ($script:imp.Gid -eq $taskId -or $script:impQueue.Contains($taskId)) {
            Set-UiNotice (Get-UiText '这个任务正在入库或排队，请等它结束后重试') 'warn'
            return
        }
        if ($script:imported[$taskId] -eq 'done') {
            Set-UiNotice (Get-UiText '视频已入库，请在「媒体库」删除') 'warn'
            return
        }
        $beforeStop = $task
        $wasRunning = $task.status -in @('active', 'waiting', 'paused')
        if (-not $wasRunning -and $script:canceledDownloads.ContainsKey($taskId)) {
            $beforeStop = $script:canceledDownloads[$taskId]
        }
        $root = Get-AriaTaskDownloadRoot -Task $beforeStop
        $diskBefore = Get-FolderDiskFreeSpace -Folder $root
        if ($wasRunning) {
            $null = Add-CanceledDownloadRecord $beforeStop
            $stopFailure = $null
            try { Invoke-Aria2 'aria2.forceRemove' @($taskId) | Out-Null }
            catch { $stopFailure = $_ }
            for ($i = 0; $i -lt 20; $i++) {
                try { $task = Invoke-Aria2 'aria2.tellStatus' @($taskId) }
                catch {
                    # A paused task may disappear from aria2 immediately instead of moving to stopped history.
                    if ($_.Exception.Message -notmatch ('(?i)^GID\s+' + [regex]::Escape($taskId) + '\s+is not found\.?$')) { throw }
                    $task = $script:canceledDownloads[$taskId]
                }
                if ($task.status -in @('removed', 'error', 'complete')) { break }
                if ($stopFailure) { throw $stopFailure }
                Start-Sleep -Milliseconds 100
            }
            if ($task.status -notin @('removed', 'error', 'complete')) { throw (Get-UiText '下载任务尚未停止，文件暂未删除') }
        }
        if ($task.followedBy) {
            $child = Resolve-AriaTask -Task $task
            Invoke-DeleteTask $child.gid
            return
        }
        $number = Remove-DownloadFiles -Task $task -Root $root -PreviousTask $beforeStop -OtherTasks @(Get-AriaTasks)
        if ($number -gt 0 -and $diskBefore) {
            $script:downloadDeletionDisk = @{ Folder = $root; Before = $diskBefore.Bytes; Until = [datetime]::UtcNow.AddSeconds(12) }
        }
        Remove-DownloadHistory $taskId
        Update-TaskLists -AllRaw $script:lastAriaTasks
        $success = if ($number -gt 0) { $(if ($script:uiLanguage -eq 'en') { "Deleted $number download files" } else { "已删除 $number 个下载文件" }) } else { (Get-UiText '已移除下载任务') }
        Set-UiNotice $success 'success'
    } catch { Set-UiNotice ((Get-UiText '删除未完成：') + (Get-UiErrorMessage $_.Exception)) 'danger' }
    finally { $null = Update-DiskFreeSpace }
    Refresh-Ui -Fresh
}

function Remove-TaskRecord {
    param([string]$Gid)
    try {
        Remove-DownloadHistory $Gid
        Set-UiNotice (Get-UiText '已移除任务记录') 'success'
    } catch { Set-UiNotice ((Get-UiText '移除记录失败：') + $_.Exception.Message) 'danger' }
    Refresh-Ui -Fresh
}

function Open-TaskFolder {
    param([string]$Gid)
    $t = Get-TaskByGid $Gid
    if (-not $t) { return }
    try {
        $t = Resolve-AriaTask -Task $t
        $root = Get-AriaTaskDownloadRoot -Task $t
        $paths = @(Get-AriaFilePaths -Task $t -Root $root)
    }
    catch { Set-UiNotice ((Get-UiText '无法打开下载目录：') + (Get-UiErrorMessage $_.Exception)) 'danger'; return }
    $target = $null
    if ($paths.Count -gt 0) { $target = Split-Path $paths[0] -Parent }
    if (-not $target -or -not (Test-Path -LiteralPath $target)) { $target = if ($t.dir) { $t.dir } else { $root } }
    if ($target -and (Test-Path -LiteralPath $target)) { Start-Process explorer.exe -ArgumentList "`"$target`"" }
}

# ---- 确认框 ----
function Show-Confirm {
    param([string]$Title, [string]$Text, [string]$Action, $Target)
    $script:pendingTarget = $Target
    $ui.ConfirmTitle.Text = $Title
    $ui.ConfirmText.Text = $Text
    $script:pendingConfirm = $Action
    $ui.ConfirmOverlay.Visibility = 'Visible'
}

function Invoke-StopConfirm {
    param([string]$Gid)
    $t = Get-TaskByGid $Gid
    if (-not $t) { return }
    Show-Confirm -Title (Get-UiText '取消这个下载？') -Text ($(if ($script:uiLanguage -eq 'en') { "Task: {0}`n`nThe task will be canceled. The existing {1} will stay in the folder. Add the original source again to try resuming." } else { "任务：{0}`n`n任务会被取消，已下载的 {1} 会保留在原文件夹。可以重新添加原资源尝试续传。" }) -f (Get-TaskName $t), (Format-Size ([double]$t.completedLength))) `
        -Action 'stop' -Target $Gid
}

function Invoke-DeleteConfirm {
    param([string]$Gid)
    $t = Get-TaskByGid $Gid
    if (-not $t) { return }
    try { $t = Resolve-AriaTask -Task $t } catch {
        Set-UiNotice ((Get-UiText '无法删除：') + (Get-UiErrorMessage $_.Exception)) 'danger'
        return
    }
    $verb = (Get-UiText '删除')
    $extra = ''
    if ($t.status -in @('active', 'waiting', 'paused')) {
        $verb = (Get-UiText '停止并删除')
        $extra = $(if ($script:uiLanguage -eq 'en') { "`n`nThis will stop the active download first." } else { "`n`n注意：这会先停掉正在进行的下载。" })
    }
    Show-Confirm -Title ($verb + (Get-UiText '这些文件？')) -Text ($(if ($script:uiLanguage -eq 'en') { "Task: {0}`nDownloaded: {1} / {2}`nLocation: {3}{4}`n`nThe files will be permanently deleted." } else { "任务：{0}`n已下载：{1} / {2}`n位置：{3}{4}`n`n文件会被永久删除，不进回收站。" }) -f (Get-TaskName $t), (Format-Size ([double]$t.completedLength)), (Format-Size ([double]$t.totalLength)), $t.dir, $extra) `
        -Action 'delete' -Target $t.gid
}

# =====================================================================
#                         搜片源
# =====================================================================
$script:shows = @()
$script:search = @{
    Stage = 'idle'; Query = ''; Show = $null; ImdbId = $null; Category = 'all'; LookupKind = 'shows'
    Seasons = @(); Season = 0; Streams = @(); Message = ''; Kind = 'tv'; Resolution = 'all'
}
$script:job = $null
. (Join-Path $ScriptDir '搜索海报.ps1')

function Get-TileBrush {
    param([string]$Seed)
    $palette = @('#302346', '#233239', '#32351E', '#392638', '#2B2C49')
    if (-not $Seed) { $Seed = 'x' }
    $h = 0
    foreach ($ch in $Seed.ToCharArray()) { $h = ($h * 31 + [int]$ch) % 100000 }
    return $palette[$h % $palette.Count]
}

function New-SearchPoster {
    param([string]$Name, [string]$PosterUrl = '')

    $wrap = New-Object Windows.Controls.Grid
    $wrap.Width = 72
    $wrap.Height = 106
    $wrap.ClipToBounds = $true
    $wrap.Margin = '0,0,13,0'

    $tile = New-Object Windows.Controls.Border
    $tile.CornerRadius = [Windows.CornerRadius]::new(7)
    $tile.Background = [Windows.Media.BrushConverter]::new().ConvertFromString((Get-TileBrush $Name))

    $ch = '?'
    if ($Name) { $ch = $Name.Substring(0, 1) }
    $tb = New-Object Windows.Controls.TextBlock
    $tb.Text = $ch
    $tb.FontSize = 23
    $tb.FontWeight = 'SemiBold'
    $tb.Foreground = $brushes.textMain
    $tb.HorizontalAlignment = 'Center'
    $tb.VerticalAlignment = 'Center'
    $tile.Child = $tb
    $wrap.Children.Add($tile) | Out-Null
    Add-SearchPoster -Container $wrap -Url $PosterUrl
    $wrap.Clip = [Windows.Media.RectangleGeometry]::new([Windows.Rect]::new(0, 0, $wrap.Width, $wrap.Height), 7, 7)
    $wrap.VerticalAlignment = 'Center'
    return $wrap
}

function New-AccentBtn {
    param([string]$Text)
    $button = [Windows.Controls.Button]::new()
    $button.Style = $win.FindResource('PrimaryBtn')
    $button.Content = $Text
    return $button
}

function New-SearchCard {
    param($Show)

    $card = [Windows.Controls.Border]::new()
    $card.Style = $win.FindResource('Row')
    $card.Margin = '0,0,9,9'
    $card.Padding = '12,12'
    $layout = [Windows.Controls.DockPanel]::new()
    $poster = New-SearchPoster -Name $Show.Name -PosterUrl $Show.Poster
    [Windows.Controls.DockPanel]::SetDock($poster, 'Left')
    [void]$layout.Children.Add($poster)

    $info = [Windows.Controls.Grid]::new()
    $info.RowDefinitions.Add([Windows.Controls.RowDefinition]::new())
    $actions = [Windows.Controls.RowDefinition]::new(); $actions.Height = 'Auto'
    $info.RowDefinitions.Add($actions)

    $copy = [Windows.Controls.StackPanel]::new()
    $title = [Windows.Controls.TextBlock]::new()
    $title.Text = $Show.Name
    $title.ToolTip = $Show.Name
    $title.FontSize = 15; $title.FontWeight = 'Bold'
    $title.TextTrimming = 'CharacterEllipsis'
    [void]$copy.Children.Add($title)

    $meta = [Windows.Controls.StackPanel]::new()
    $meta.Margin = '0,5,0,0'; $meta.Orientation = 'Horizontal'
    [void]$meta.Children.Add((New-UiBadge (Get-UiText (Get-MediaKindLabel $Show.Kind)) -Accent:($Show.Kind -eq 'movie')))
    if ($Show.Year) {
        $year = [Windows.Controls.TextBlock]::new()
        $year.Text = $Show.Year; $year.Foreground = $brushes.textSub
        $year.FontFamily = [Windows.Media.FontFamily]::new('Segoe UI')
        $year.FontSize = 12; $year.Margin = '8,0,0,0'; $year.VerticalAlignment = 'Center'
        [void]$meta.Children.Add($year)
    }
    [void]$copy.Children.Add($meta)

    $summaryText = if ($Show.Original -and $Show.Original -ne $Show.Name) { $Show.Original } else { $Show.Overview }
    if ($summaryText) {
        $summary = [Windows.Controls.TextBlock]::new()
        $summary.Text = ($summaryText -replace '\s+', ' ').Trim()
        $summary.TextTrimming = 'CharacterEllipsis'; $summary.Foreground = $brushes.textSub
        $summary.FontSize = 11; $summary.Margin = '0,5,0,0'
        $summary.ToolTip = if ($Show.Overview) { $Show.Overview } else { $summary.Text }
        [void]$copy.Children.Add($summary)
    }
    [void]$info.Children.Add($copy)

    $btn = New-Btn -Text $(if ($Show.Kind -eq 'movie') { (Get-UiText '查看片源') } else { (Get-UiText '查看季') }) -Fg $brushes.accent
    $btn.Tag = $Show; $btn.HorizontalAlignment = 'Right'; $btn.Margin = '0,5,0,0'
    $btn.Add_Click({ param($s, $e) if ($s.Tag.Kind -eq 'movie') { Start-MovieLoad $s.Tag } else { Start-SeasonLoad $s.Tag } })
    [Windows.Controls.Grid]::SetRow($btn, 1)
    [void]$info.Children.Add($btn)
    [void]$layout.Children.Add($info)
    $card.Child = $layout
    return $card
}


function New-StreamCard {
    param($Item)

    $card = New-Object Windows.Controls.Border
    $card.Style = $win.FindResource('Row')

    $g = New-Object Windows.Controls.Grid
    $r2 = New-Object Windows.Controls.RowDefinition; $r2.Height = 'Auto'
    $g.RowDefinitions.Add((New-Object Windows.Controls.RowDefinition))
    $g.RowDefinitions.Add($r2)
    $c1 = New-Object Windows.Controls.ColumnDefinition
    $c2 = New-Object Windows.Controls.ColumnDefinition; $c2.Width = 'Auto'
    $g.ColumnDefinitions.Add($c1); $g.ColumnDefinitions.Add($c2)

    $title = New-Object Windows.Controls.TextBlock
    $title.Text = $Item.PackName
    if (-not $title.Text) { $title.Text = $Item.FileName }
    if (-not $title.Text) { $title.Text = $Item.Name }
    $title.FontSize = 13
    $title.FontWeight = 'SemiBold'
    $title.Foreground = $brushes.textMain
    $title.TextTrimming = 'CharacterEllipsis'
    [Windows.Controls.Grid]::SetColumn($title, 0)
    $g.Children.Add($title) | Out-Null

    $size = New-Object Windows.Controls.TextBlock
    $size.Text = Get-SourceSizeText -Item $Item -Season $script:search.Season -Seasons $script:search.Seasons -Movie:($script:search.Kind -eq 'movie')
    $size.MinWidth = 176
    $size.TextAlignment = 'Right'
    $size.TextTrimming = 'None'
    $size.FontSize = 12
    $size.Foreground = $brushes.textSub
    $size.HorizontalAlignment = 'Right'
    [Windows.Controls.Grid]::SetColumn($size, 1)
    $g.Children.Add($size) | Out-Null

    $sub = New-Object Windows.Controls.Grid
    $sub.Margin = '0,7,0,0'
    $sc1 = New-Object Windows.Controls.ColumnDefinition
    $sc2 = New-Object Windows.Controls.ColumnDefinition; $sc2.Width = 'Auto'
    $sub.ColumnDefinitions.Add($sc1); $sub.ColumnDefinitions.Add($sc2)
    [Windows.Controls.Grid]::SetRow($sub, 1)
    [Windows.Controls.Grid]::SetColumnSpan($sub, 2)
    $g.Children.Add($sub) | Out-Null

    $meta = New-Object Windows.Controls.TextBlock
    $meta.FontSize = 11.5
    $meta.Foreground = $brushes.textSub
    $meta.TextTrimming = 'CharacterEllipsis'
    $meta.VerticalAlignment = 'Center'
    $bits = @()
    if ($Item.Quality) { $bits += $(if ($Item.Quality -eq '2160p') { '4K' } else { $Item.Quality }) }
    switch ([int]$Item.SubLevel) {
        3 { $bits += (Get-UiText '★★★ 明确中文') }
        2 { $bits += (Get-UiText '★★ 官方字幕') }
        1 { $bits += (Get-UiText '★ 可能含字幕') }
    }
    $bits += ((Get-UiText '{0} 做种') -f $Item.Seeders)
    if ($multiSeason) { $bits += (Get-UiText '多季合集') }
    elseif ($Item.IsPack) { $bits += (Get-UiText '整季包') }
    $meta.Text = ($bits -join '   ·   ')
    [Windows.Controls.Grid]::SetColumn($meta, 0)
    $sub.Children.Add($meta) | Out-Null

    $btn = New-AccentBtn (Get-UiText '下载')
    $btn.Tag = $Item
    $btn.Add_Click({ param($s, $e) Start-Download $s.Tag })
    [Windows.Controls.Grid]::SetColumn($btn, 1)
    $sub.Children.Add($btn) | Out-Null

    $card.Child = $g
    return $card
}

function New-SearchToast {
    param([string]$Text, $Color)
    $card = [Windows.Controls.Border]::new()
    $card.Style = $win.FindResource('Card')
    $card.Padding = '15,12'
    $row = [Windows.Controls.DockPanel]::new()
    $marker = [Windows.Controls.Border]::new()
    $marker.Width = 3; $marker.Background = $Color
    $marker.CornerRadius = [Windows.CornerRadius]::new(2)
    $marker.Margin = '0,0,11,0'
    [void]$row.Children.Add($marker)
    $label = [Windows.Controls.TextBlock]::new()
    $label.Text = $Text; $label.TextWrapping = 'Wrap'
    [void]$row.Children.Add($label)
    $card.Child = $row
    return $card
}

function Render-Search {
    $panel = $ui.PanelSearch
    $script:posterTargets = [ordered]@{}
    $panel.Children.Clear()
    $s = $script:search
    $sources = @($script:shows | ForEach-Object Source | Where-Object { $_ } | Select-Object -Unique)
    $tmdb = Get-TmdbAuth -Cfg $cfg
    $until = $script:catalogRoutes[$tmdb.BaseUrl + '|429']
    $usingPublic = $sources -contains 'Cinemeta' -or $script:searchCredentialIssue -or -not $tmdb.Enabled -or
        ($sources.Count -eq 0 -and $until -and [datetime]::UtcNow -lt $until)
    $sourceLabel = if ($usingPublic) { '搜索源：公共目录' } else { '搜索源：TMDB' }
    $ui.SearchSourceText.Text = Get-UiText $sourceLabel
    $ui.SourceResolutionBar.Visibility = if ($s.Stage -eq 'streams') { 'Visible' } else { 'Collapsed' }

    switch ($s.Stage) {
        'idle' {
            [void]$panel.Children.Add((New-EmptyCard 'Search' (Get-UiText '按片名找片源') (Get-UiText '同名作品可以加上发行年份，也可以先选电影、电视剧或番剧。')))
        }
        'loading' {
            $panel.Children.Add((New-SearchToast $s.Message $brushes.accent)) | Out-Null
        }
        'error' {
            $panel.Children.Add((New-SearchToast $s.Message $brushes.danger)) | Out-Null
            $label = switch ($s.LookupKind) { 'streams' { (Get-UiText '重试片源') }; 'seasons' { (Get-UiText '重试季列表') }; default { (Get-UiText '重试搜索') } }
            $retry = New-AccentBtn $label
            $retry.Margin = '2,16,0,0'
            $retry.HorizontalAlignment = 'Left'
            $retry.Add_Click({ Retry-MediaLookup })
            $panel.Children.Add($retry) | Out-Null
            if ($script:shows.Count) {
                $back = New-AccentBtn (Get-UiText '返回')
                $back.Margin = '2,8,0,0'
                $back.HorizontalAlignment = 'Left'
                $back.Add_Click({ [void](Back-SearchPage) })
                $panel.Children.Add($back) | Out-Null
            }
        }
        'shows' {
            $matchesForCategory = @($script:shows | Where-Object {
                $s.Category -eq 'all' -or $_.Kind -eq $s.Category
            } | Select-Object -First 18)
            if (-not $matchesForCategory.Count) {
                $message = if ($s.Category -eq 'all') { (Get-UiText '未找到匹配影片，可换个片名或加上年份。') }
                    else { (Get-UiText '「{0}」分类下没有匹配影片。') -f (Get-UiText (Get-MediaKindLabel $s.Category)) }
                $panel.Children.Add((New-SearchToast $message $brushes.warn)) | Out-Null
            } else {
                $results = [Windows.Controls.Primitives.UniformGrid]::new()
                $results.Columns = 2
                foreach ($show in $matchesForCategory) { [void]$results.Children.Add((New-SearchCard $show)) }
                [void]$panel.Children.Add($results)
                if ($script:posterTargets.Count) { $posterTimer.Start(); Update-SearchPosters }
            }
        }
        'seasons' {
            $crumb = [Windows.Controls.DockPanel]::new()
            $crumb.Margin = '2,0,0,12'
            $bk = New-Btn -Text (Get-UiText '返回') -Bg $brushes.track
            $bk.Padding = '12,4'
            $bk.Margin = '0,0,10,0'
            $bk.Add_Click({ [void](Back-SearchPage) })
            $crumb.Children.Add($bk) | Out-Null
            $lb = New-Object Windows.Controls.TextBlock
            $nm = $s.Show.Name
            if ($s.Show.Original -and $s.Show.Original -ne $s.Show.Name) { $nm = $nm + ' / ' + $s.Show.Original }
            $lb.Text = $nm + (Get-UiText '   ·   选择要下载哪一季')
            $lb.TextTrimming = 'CharacterEllipsis'
            $lb.ToolTip = $lb.Text
            $lb.FontSize = 12.5
            $lb.Foreground = $brushes.textSub
            $lb.VerticalAlignment = 'Center'
            $crumb.Children.Add($lb) | Out-Null
            $panel.Children.Add($crumb) | Out-Null

            $wrap = New-Object Windows.Controls.WrapPanel
            foreach ($se in $s.Seasons) {
                $btn = New-Btn -Text ((Get-UiText '第 {0} 季 · {1} 集') -f $se.Season, $se.Episodes) -Bg $brushes.track
                $btn.Padding = '15,9'
                $btn.Margin = '0,0,8,8'
                $btn.FontSize = 12.5
                $btn.Tag = [int]$se.Season
                $btn.Add_Click({ param($x, $e) Start-StreamLoad ([int]$x.Tag) })
                $wrap.Children.Add($btn) | Out-Null
            }
            $panel.Children.Add($wrap) | Out-Null
        }
        'streams' {
            $limit = if ($s.Kind -eq 'movie') { 14 } else { 12 }
            $streams = @($s.Streams | Where-Object {
                $s.Resolution -eq 'all' -or $_.Quality -eq $s.Resolution
            } | Select-Object -First $limit)

            $crumb = [Windows.Controls.DockPanel]::new()
            $crumb.Margin = '2,0,0,12'
            $bk = New-Btn -Text (Get-UiText '返回') -Bg $brushes.track
            $bk.Padding = '12,4'
            $bk.Margin = '0,0,10,0'
            $bk.Add_Click({ [void](Back-SearchPage) })
            $crumb.Children.Add($bk) | Out-Null
            $refresh = New-Btn -Text (Get-UiText '刷新片源') -Bg $brushes.track -Tip (Get-UiText '重新查询片源和做种数')
            $refresh.Add_Click({ Start-StreamLoad -Season $script:search.Season -Reload })
            [Windows.Controls.DockPanel]::SetDock($refresh, 'Right')
            $crumb.Children.Add($refresh) | Out-Null
            $lb = New-Object Windows.Controls.TextBlock
            $nm = $s.Show.Name
            if ($s.Kind -eq 'movie') { $lb.Text = ((Get-UiText '{0}   ·   电影   ·   {1} 个片源') -f $nm, $streams.Count) } else { $lb.Text = ((Get-UiText '{0}   ·   第 {1} 季   ·   {2} 个候选片源') -f $nm, $s.Season, $streams.Count) }
            $lb.FontSize = 12.5
            $lb.Foreground = $brushes.textSub
            $lb.VerticalAlignment = 'Center'
            $lb.TextTrimming = 'CharacterEllipsis'
            $crumb.Children.Add($lb) | Out-Null
            $panel.Children.Add($crumb) | Out-Null

            if ($streams.Count -eq 0) {
                $panel.Children.Add((New-SearchToast (Get-UiText '没有符合当前筛选条件的片源。') $brushes.warn)) | Out-Null
            } else {
                foreach ($st in $streams) { $panel.Children.Add((New-StreamCard $st)) | Out-Null }
            }
        }
    }
}

function Set-SearchStage {
    param([string]$Stage, [string]$Message = '')
    $script:search.Stage = $Stage
    $script:search.Message = $Message
    if ($Stage -in @('idle', 'shows', 'seasons')) { $ui.ScrollSearch.ScrollToTop() }
    Render-Search
}

function Back-SearchPage {
    $s = $script:search
    $sourceParent = if ($s.Kind -ne 'movie' -and $s.Seasons.Count) { 'seasons' } else { 'shows' }
    $target = switch ($s.Stage) {
        'streams' { $sourceParent }
        'seasons' { 'shows' }
        'shows' { 'idle' }
        { $_ -in @('loading', 'error') } {
            switch ($s.LookupKind) {
                'streams' { $sourceParent }
                'seasons' { 'shows' }
                default { 'idle' }
            }
        }
    }
    if (-not $target) { return $false }

    $script:queuedSearch = $null
    if ($script:job -and -not $script:job.IgnoreResult) {
        $script:job.IgnoreResult = $true
        if (-not $script:job.Handle.IsCompleted) {
            try { [void]$script:job.PS.BeginStop($null, $null) } catch { }
        }
    }
    if ($target -eq 'idle') { $script:shows = @() }
    Set-SearchStage $target
    return $true
}

# ---------------- 后台任务 ----------------
function Start-BgJob {
    param([string]$Kind, [string]$Body, [hashtable]$ArgMap, [string]$CacheKey)
    if ($script:job) { return }
    try {
        $script:job = Start-UiWorker -Body $Body -Arguments $ArgMap
        $script:job.Kind = $Kind
        $script:job.CacheKey = $CacheKey
        $lookupTimer.Start()
    } catch { Set-SearchStage 'error' (Get-UiErrorMessage $_.Exception) }
}

function Check-BgJob {
    if (-not $script:job) { return }
    $j = $script:job
    if (-not $j.Handle.IsCompleted) { return }
    $script:job = $null
    $lookupTimer.Stop()
    $failure = ''
    try { $result = @(Receive-UiWorker $j) }
    catch { $failure = Get-UiErrorMessage $_.Exception }
    if ($script:queuedSearch) {
        $next = $script:queuedSearch
        $script:queuedSearch = $null
        Start-ShowSearch -Query $next
        return
    }
    if ($j.IgnoreResult) { return }
    if ($failure) {
        Add-DesktopDiagnostic 'search.error'
        Set-SearchStage 'error' (Get-UiText $failure)
        return
    }

    if ($j.Kind -eq 'shows') {
        $response = $result | Select-Object -First 1
        $script:searchCredentialIssue = $response.CredentialIssue
        $script:shows = @($response.Items | Where-Object { $_ })
        if ($response.Error) {
            Add-DesktopDiagnostic 'search.error'
            Set-SearchStage 'error' (Get-UiText $response.Error)
        } else { Set-SearchStage 'shows' }
        if ($script:searchCredentialIssue -and $script:currentTab -eq 'search') {
            Show-TmdbCredentialIssue $script:searchCredentialIssue
        }
        return
    }
    $payload = $result | Select-Object -First 1
    if (-not $payload) { Set-SearchStage 'error' (Get-UiText '检索没有返回结果，请重试'); return }
    if ($j.CacheKey) {
        if ($script:lookupCache.Count -ge 40 -and -not $script:lookupCache.Contains($j.CacheKey)) {
            $script:lookupCache.RemoveAt(0)
        }
        $seconds = if ($j.Kind -eq 'seasons') { 900 } elseif ($payload.Items.Count) { 120 } else { 15 }
        $script:lookupCache[$j.CacheKey] = @{ Result = $payload; Expires = [datetime]::UtcNow.AddSeconds($seconds) }
    }
    Set-LookupResult -Kind $j.Kind -Result $payload
}

$lookupTimer = [Windows.Threading.DispatcherTimer]::new()
$lookupTimer.Interval = [timespan]::FromMilliseconds(150)
$lookupTimer.Add_Tick({ Check-BgJob })
$win.Add_Closed({ $lookupTimer.Stop() })

# ---------------- 三个动作 ----------------
function Start-ShowSearch {
    param([string]$Query = $ui.SearchBox.Text)

    $q = $Query.Trim()
    if (-not $q) { return }
    if ($script:job) {
        if (-not $script:job.IgnoreResult -and $script:job.Kind -eq 'shows' -and $q -eq $script:search.Query) {
            $script:queuedSearch = $null
            Set-SearchStage 'loading' ((Get-UiText '正在搜索「{0}」…') -f $q)
        } else {
            $script:queuedSearch = $q
            Set-SearchStage 'loading' ((Get-UiText '已排队搜索「{0}」…') -f $q)
        }
        return
    }
    $script:search.Query = $q
    $script:search.LookupKind = 'shows'
    $script:search.Show = $null
    $script:search.ImdbId = $null
    $script:search.Season = 0
    $script:search.Seasons = @()
    $script:search.Streams = @()
    $script:search.Kind = 'tv'
    $script:shows = @()
    $script:searchCredentialIssue = ''
    Set-SearchStage 'loading' ((Get-UiText '正在搜索「{0}」…') -f $q)

    $body = @'
param([string]$Query, [string]$Service, [bool]$CheckAnime, [hashtable]$Routes)
$ErrorActionPreference = 'Stop'
& $Service -Query $Query -CheckAnime:$CheckAnime -Routes $Routes
'@
    Start-BgJob -Kind 'shows' -Body $body -ArgMap @{ Query = $q; Service = (Join-Path $ScriptDir '片名查询.ps1'); CheckAnime = ($script:search.Category -eq 'anime'); Routes = $script:catalogRoutes }
}

. (Join-Path $ScriptDir '片源检索.ps1')
. (Join-Path $ScriptDir '搜索设置.ps1')

function Start-Download {
    param($Item)
    if (-not $Item -or $script:downloadJob) { return }
    $body = @'
param($Item, [string]$Lib, [string]$DownloadDirectory)
$ErrorActionPreference = 'Stop'
. $Lib
$cfg = Load-Config
Start-AriaEngine -Directory $DownloadDirectory -Executable $cfg.aria2c
$existing = @(Get-AriaTasks | Where-Object { $_.infoHash -eq $Item.Hash -and $_.status -notin @('removed', 'error') })
if ($existing.Count) { return [pscustomobject]@{ Already = $true; Status = $existing[0].status } }
$magnet = New-Magnet $Item
$options = @{ dir = $DownloadDirectory; 'seed-time' = '0' }
$gid = Invoke-Aria2 'aria2.addUri' @(@($magnet), $options)
[pscustomobject]@{ Already = $false; Gid = $gid }
'@
    try {
        $script:downloadJob = Start-UiWorker -Body $body -Arguments @{ Item = $Item; Lib = $LibScript; DownloadDirectory = $DownloadDir }
        $downloadPollTimer.Start()
        Set-UiNotice (Get-UiText '正在连接下载引擎并添加任务…') 'accent'
    } catch { Set-UiNotice ((Get-UiText '加入下载失败：') + $_.Exception.Message) 'danger' }
}

function Check-DownloadJob {
    if (-not $script:downloadJob -or -not $script:downloadJob.Handle.IsCompleted) { return }
    $job = $script:downloadJob
    $script:downloadJob = $null
    try {
        $result = Receive-UiWorker $job | Select-Object -First 1
        if (-not $result) { throw (Get-UiText '下载引擎未返回任务') }
        if ($job.Retry) {
            $ui.TabDl.IsChecked = $true
            Set-UiNotice (Get-UiText '已在原文件夹重新加入下载') 'success'
        } elseif ($result.Already) {
            if ($result.Status -eq 'complete') { $ui.TabDone.IsChecked = $true }
            else { $ui.TabDl.IsChecked = $true }
            Set-UiNotice (Get-UiText '这个资源已经在下载列表里') 'warn'
        } else {
            $ui.TabDl.IsChecked = $true
            Set-UiNotice (Get-UiText '已加入下载队列，正在获取元数据…') 'success'
        }
        Refresh-Ui -Fresh
    } catch {
        $message = Get-UiText $(if ($job.Retry) { '重试下载失败：' } else { '加入下载失败：' })
        Set-UiNotice ($message + (Get-UiText (Get-UiErrorMessage $_.Exception))) 'danger'
    }
}

function Start-DownloadRetry {
    param([string]$Gid)
    if ($script:downloadJob) { Set-UiNotice (Get-UiText '已有下载请求在处理，请稍后重试') 'warn'; return }
    $body = @'
param($Core, $Gid)
$ErrorActionPreference = 'Stop'
. $Core
$cfg = Load-Config
[pscustomobject]@{ Gid = (Restart-AriaDownload -Gid $Gid) }
'@
    try {
        $script:downloadJob = Start-UiWorker -Body $body -Arguments @{ Core = $LibScript; Gid = $Gid }
        $script:downloadJob.Retry = $true
        $downloadPollTimer.Start()
        Set-UiNotice (Get-UiText '正在重试下载…') 'accent'
    } catch { Set-UiNotice ((Get-UiText '重试下载失败：') + (Get-UiErrorMessage $_.Exception)) 'danger' }
}

function Get-CookieSavedDate {
    $date = [datetime]::MinValue
    $culture = [Globalization.CultureInfo]::InvariantCulture
    if ([datetime]::TryParseExact([string]$cfg.subhd_cookie_date, 'yyyy-MM-dd', $culture,
            [Globalization.DateTimeStyles]::None, [ref]$date)) {
        return $date.ToString('yyyy-MM-dd', $culture)
    }
}

$script:cookieRevision = 0
$script:cookieSiteState = ''
$script:cookieSiteCheckedAt = $null

function Get-CookieSiteLabel {
    if (!$cfg.subhd_cookie) { return '字幕站：未设置' }
    switch ($script:cookieSiteState) {
        'ready' { return '字幕站：取字幕成功' }
        'login' { return '字幕站：需重新登录' }
        'verification' { return '字幕站：需微信验证' }
        'blocked' { return '字幕站：访问被拒' }
        'connection' { return '字幕站：连接异常' }
        'unconfirmed' { return '字幕站：下载未确认' }
        default { return '字幕站：待实际验证' }
    }
}

function Update-CookieSiteState {
    param([string]$Text, [int]$Revision)
    if ($Revision -ne $script:cookieRevision) { return }
    $state = Read-SubtitleSiteState $Text
    if ($state) {
        $script:cookieSiteState = $state
        $script:cookieSiteCheckedAt = Get-Date
        Update-CookieUi
    }
}

function Get-CookieStatusText {
    if (-not $cfg.subhd_cookie) { return (Get-UiText '尚未设置 Cookie。设置后可用它从 SubHD 下载字幕。') }
    $savedDate = Get-CookieSavedDate
    $savedText = if ($savedDate) { $(if ($script:uiLanguage -eq 'en') { "Saved on this device on $savedDate." } else { "本机保存日期为 $savedDate。" }) } else { (Get-UiText '这份 Cookie 没有保存日期记录。') }
    $report = if ($script:cookieSiteCheckedAt) {
        (Get-UiText '最近一次站点反馈（{0}） · {1}') -f $script:cookieSiteCheckedAt.ToString('HH:mm'), (Get-UiText (Get-CookieSiteLabel))
    } else { Get-UiText '保存日期不代表到期时间，状态会在实际取字幕后更新。' }
    return "$savedText`r`n$report"
}

function Update-CookieUi {
    $ui.BtnCookie.Content = Get-UiText (Get-CookieSiteLabel)
    $tone = if ($cfg.subhd_cookie -and $script:cookieSiteState -in @('','ready')) { $brushes.accent } else { $brushes.warn }
    $ui.BtnCookie.Foreground = $tone
    $ui.BtnCookie.BorderBrush = $tone
    $ui.BtnCookie.ToolTip = Get-CookieStatusText
}

function Get-CookieGuide {
    return @(
        (Get-UiText '配置 SubHD 后可尝试匹配更多中文字幕。未配置时，部分影片可能缺少中文字幕。')
        (Get-UiText 'SubHD 的微信下载验证通常在同一浏览器保留约 30 天。站点再次要求验证时，重新登录或完成微信验证，再复制新的 Cookie。')
        ''
        (Get-UiText '在 Edge 或 Chrome 中更新 SubHD Cookie')
        (Get-UiText '1. 打开 subhd.tv 的一个字幕详情页并登录。点一次「下载字幕文件」。如果弹出微信验证，就按页面提示完成。等下载解锁后，保持在同一个浏览器的字幕页，按 F12 打开开发者工具。')
        (Get-UiText '2. 切到「网络 / Network」，勾选「禁用缓存 / Disable cache」，按 Ctrl+R 刷新。等页面加载完成，网络慢时可能要等约一分钟。')
        (Get-UiText '3. 点「文档 / Doc」，点击左侧请求列表加载出来的第一行。在右侧「标头 / Headers」的「常规 / General」里，确认请求 URL 和地址栏一致。')
        (Get-UiText '4. 往下找到「请求标头 / Request Headers」，复制 Cookie 右侧的完整值，包括自动换行的部分。只复制这一项。响应标头里的 Set-Cookie 是另一项。')
        (Get-UiText '5. 回到 67影院，将内容粘贴到「在此粘贴 Cookie」输入框，点「保存」，再回「字幕设置」点「查找字幕」。')
    ) -join "`r`n"
}

function Show-CookiePanel {
    $ui.CookieHelp.Text = ((Get-CookieStatusText), (Get-CookieGuide) -join "`r`n`r`n")
    $ui.CookieBox.Clear()
    $ui.CookieOverlay.Visibility = 'Visible'
    try { $ui.CookieBox.Focus() | Out-Null } catch { }
}

function Open-CookieTutorial {
    $path = Join-Path $ScriptDir '67影院 SubHD 字幕登录视频教程.mp4'
    if (-not [IO.File]::Exists($path)) {
        [void][Windows.MessageBox]::Show($win, (Get-UiText '找不到本地字幕教程，请重新安装更新包。'), (Get-UiText '观看视频教程'))
        return
    }
    if ($MpvExe -and [IO.File]::Exists($MpvExe)) {
        try {
            Start-Process -FilePath $MpvExe -ArgumentList @('--no-config', '--', ('"{0}"' -f $path)) -ErrorAction Stop
            return
        } catch { }
    }
    try {
        Start-Process -FilePath $path -ErrorAction Stop
    } catch {
        [void][Windows.MessageBox]::Show($win, (Get-UiText '无法打开视频教程，请检查本机播放器。'), (Get-UiText '观看视频教程'))
    }
}

function Close-CookiePanel {
    $ui.CookieBox.Clear()
    $ui.CookieOverlay.Visibility = 'Collapsed'
    if ($script:cookiePlayback) {
        $restoreFull = $script:mpv -eq $script:cookiePlayback.Player -and $script:cookiePlayback.Full
        $script:cookiePlayback = $null
        $ui.VideoHost.Visibility = 'Visible'
        if ($restoreFull -and -not $script:playerFull) { Toggle-Full }
    }
}

function Save-CookieValue {
    $value = $ui.CookieBox.Password
    if ([string]::IsNullOrWhiteSpace($value)) { Set-UiNotice (Get-UiText '请先粘贴 Cookie') 'warn'; return }
    try {
        $script:cfg = Set-SubtitleCookie $value
        $script:cookieRevision++
        $script:cookieSiteState = ''
        $script:cookieSiteCheckedAt = $null
        Close-CookiePanel
        Update-CookieUi
        Set-UiNotice (Get-UiText '已保存字幕 Cookie') 'success'
    } catch {
        $message = if ($_.Exception.Message -eq 'Cookie 格式不正确') { 'Cookie 格式不正确' } else { '无法保存字幕站设置' }
        $ui.CookieHelp.Text = (Get-UiText $message) + "`r`n`r`n" + (Get-CookieGuide)
        Set-UiNotice (Get-UiText $message) 'danger'
    }
}

function Show-Log {
    param([string]$Title = (Get-UiText '任务日志'))
    $ui.LogTitle.Text = $Title
    $ui.LogOverlay.Visibility = 'Visible'
}

function Append-Log {
    param([string]$Text)
    if (-not $Text) { return }
    $ui.LogBox.AppendText($Text)
    $ui.LogBox.ScrollToEnd()
}

. (Join-Path $ScriptDir '媒体字幕状态.ps1')
. (Join-Path $ScriptDir '入库字幕任务.ps1')
. (Join-Path $ScriptDir '媒体库导航.ps1')

$script:libShow = $null

. (Join-Path $ScriptDir '媒体库索引.ps1')
Initialize-LibraryIndex

function New-LinkFolderButton {
    $button = New-Btn -Text (Get-UiText '选择已有影片文件夹') -Tip (Get-UiText '加入媒体库，文件留在原位置')
    $button.Add_Click({
        $picker = [Windows.Forms.FolderBrowserDialog]::new()
        $picker.Description = Get-UiText '选择已有影片文件夹'
        $picker.ShowNewFolderButton = $false
        try {
            if ($picker.ShowDialog() -ne [Windows.Forms.DialogResult]::OK) { return }
            $script:cfg = Set-LinkedLibraryFolder -Path $picker.SelectedPath
            $script:libShow = $null
            Render-Library -Refresh
        } catch { Set-UiNotice ((Get-UiText '无法保存文件夹') + ' · ' + (Get-UiErrorMessage $_.Exception)) 'warn' }
        finally { $picker.Dispose() }
    })
    return $button
}

function New-EpisodeRow {
    param($Item, $Entry, [IO.FileInfo[]]$Sidecars)
    $card = New-Object Windows.Controls.Border
    $card.Style = $win.FindResource('Row')
    $isFocusedEpisode = $Item.File.FullName -eq $script:libFocusPath
    if ($isFocusedEpisode) { $card.BorderBrush = $brushes.accent }

    $g = New-Object Windows.Controls.Grid
    $c1 = New-Object Windows.Controls.ColumnDefinition
    $c2 = New-Object Windows.Controls.ColumnDefinition; $c2.Width = 'Auto'
    $g.ColumnDefinitions.Add($c1); $g.ColumnDefinitions.Add($c2)

    $sp = New-Object Windows.Controls.StackPanel
    $t1 = New-Object Windows.Controls.TextBlock
    $sfx = ''
    if ($Item.Season -ge 0 -and $Item.Episode -gt 0) { $sfx = 'S{0:D2}E{1:D2}' -f $Item.Season, $Item.Episode }
    elseif ($Item.Episode -gt 0) { $sfx = 'E{0:D2}' -f $Item.Episode }
    $t1.Text = if ($sfx -and $Item.Title) { "$sfx  ·  $($Item.Title)" }
        elseif ($sfx) { $sfx }
        else { $Item.File.BaseName }
    $t1.FontSize = 13
    $t1.FontWeight = 'SemiBold'
    $t1.Foreground = $brushes.textMain
    $t1.TextTrimming = 'CharacterEllipsis'
    $sp.Children.Add($t1) | Out-Null

    $t2 = New-Object Windows.Controls.TextBlock
    $t2.Text = (Format-Size $Item.File.Length) + '   ·   ' + $Item.File.Name
    $t2.FontSize = 11
    $t2.Foreground = $brushes.textSub
    $t2.Margin = '0,4,0,0'
    $t2.TextTrimming = 'CharacterEllipsis'
    $sp.Children.Add($t2) | Out-Null
    $subtitle = Get-EpisodeSubtitleStatus -Video $Item.File -Sidecars $Sidecars
    $status = [Windows.Controls.TextBlock]::new()
    $status.Text = if ($subtitle.Reason) { (Get-UiText $subtitle.Text) -f (Get-UiText $subtitle.Reason) } else { Get-UiText $subtitle.Text }
    $status.ToolTip = $status.Text
    $status.FontSize = 11
    $status.Foreground = if ($subtitle.Ready) { $brushes.textSub } else { $brushes.warn }
    $status.Margin = '0,4,0,0'
    $status.TextTrimming = 'CharacterEllipsis'
    [void]$sp.Children.Add($status)
    [Windows.Controls.Grid]::SetColumn($sp, 0)
    $g.Children.Add($sp) | Out-Null

    $actions = [Windows.Controls.StackPanel]::new()
    $actions.Orientation = 'Horizontal'
    $actions.VerticalAlignment = 'Center'
    $btn = New-AccentBtn (Get-UiText '播放')
    Set-LibraryPlaybackButton -Button $btn -File $Item.File
    if ($script:libNext -and $Item.File.FullName -eq $script:libNext.Episode.File.FullName) {
        $btn.Content = Get-UiText '播放下一集'
        $btn.Style = $win.FindResource('PrimaryBtn')
    } else { Request-LegacyPlaybackDuration -File $Item.File -Button $btn }
    $btn.Tag = $Item.File.FullName
    $btn.Add_Click({ param($s, $e) Start-Play $s.Tag })
    $actions.Children.Add($btn) | Out-Null

    $custom = New-Btn -Text (Get-UiText '字幕设置') -Tip (Get-UiText '为此视频选择字幕')
    $custom.Tag = @{ Entry = $Entry; File = $Item.File }
    $custom.Add_Click({
        param($sender, $event)
        $target = $sender.Tag
        $script:libFocusPath = $target.File.FullName
        Show-SubtitleChoice -Entry $target.Entry -File $target.File
    })
    [void]$actions.Children.Add($custom)

    if (-not $Entry.Linked) {
        $delete = New-Btn -Text (Get-UiText '删除') -Bg $brushes.track -Fg $brushes.danger -Tip (Get-UiText '删除这个视频和配套字幕')
        $delete.Tag = $Item.File.FullName
        $delete.Add_Click({ param($s, $e) Invoke-LibraryDeleteConfirm -Target $s.Tag })
        [void]$actions.Children.Add($delete)
    }
    [Windows.Controls.Grid]::SetColumn($actions, 1)
    $g.Children.Add($actions) | Out-Null

    $card.Child = $g
    $card.Tag = $Item.File.FullName
    $card.Add_MouseLeftButtonDown({ param($s, $e) if ($e.ClickCount -eq 2) { Start-Play $s.Tag } })
    return $card
}

. (Join-Path $ScriptDir '媒体库封面.ps1')
Initialize-LibraryPosters

function Get-LibraryEntryTitle($Entry) {
    if ($null -eq $Entry.Season) { return $Entry.Dir.Name }
    $seasonLabel = switch ($Entry.Season) {
        -1 { Get-UiText '未识别季' }
        0 { Get-UiText '特别篇' }
        default { (Get-UiText '第 {0} 季') -f $Entry.Season }
    }
    return $Entry.Dir.Name + ' · ' + $seasonLabel
}

function Set-LibrarySubtitleAction($Button, $Entry) {
    $Button.Tag = $Entry
    $Button.Add_Click({
        param($sender, $event)
        Show-SubtitleChoice -Entry $sender.Tag
    })
}

function New-LibraryCard {
    param($Show)

    $Episodes = $Show.Episodes

    $card = [Windows.Controls.Border]::new()
    $card.Style = $win.FindResource('Row')
    $card.Margin = '0,0,9,9'
    $card.Tag = $Show.Key
    $card.Add_MouseLeftButtonDown({
        param($sender, $event)
        if ($event.ClickCount -eq 2) { Open-LibraryEntry -Key $sender.Tag }
    })

    $stack = [Windows.Controls.StackPanel]::new()
    $heading = [Windows.Controls.DockPanel]::new()
    $poster = if ($Show.Linked) {
        $icon = [Windows.Controls.Border]::new()
        $icon.Width = 46; $icon.Height = 52; $icon.Margin = '0,0,12,0'
        $icon.Background = $brushes.track
        $icon.CornerRadius = '8'
        $icon.Child = New-UiGlyph 'Library' $brushes.accent 20
        $icon
    } else { New-LibraryPoster -Show $Show -VideoBaseName $Episodes[0].File.BaseName }
    [Windows.Controls.DockPanel]::SetDock($poster, 'Left')
    [void]$heading.Children.Add($poster)

    $copy = [Windows.Controls.StackPanel]::new()
    $copy.VerticalAlignment = 'Center'
    $name = [Windows.Controls.TextBlock]::new()
    $name.Text = Get-LibraryEntryTitle $Show; $name.ToolTip = $name.Text
    $name.FontSize = 15; $name.FontWeight = 'Bold'; $name.TextTrimming = 'CharacterEllipsis'
    [void]$copy.Children.Add($name)

    $metadata = [Windows.Controls.TextBlock]::new()
    $total = 0L
    foreach ($episode in $Episodes) { $total += $episode.File.Length }
    $countLabel = if ($Show.Category -eq '电影' -or $Show.Linked) { $(if ($script:uiLanguage -eq 'en') { "$($Episodes.Count) videos" } else { "$($Episodes.Count) 个视频" }) } else { $(if ($script:uiLanguage -eq 'en') { "$($Episodes.Count) episodes" } else { "$($Episodes.Count) 集" }) }
    $metadata.Text = (Get-UiText $Show.Category) + '  ·  ' + $countLabel + '  ·  ' + (Format-Size $total)
    $metadata.Foreground = $brushes.textSub; $metadata.FontSize = 11
    $metadata.Margin = '0,4,0,0'; $metadata.TextTrimming = 'CharacterEllipsis'
    [void]$copy.Children.Add($metadata)
    [void]$heading.Children.Add($copy)
    [void]$stack.Children.Add($heading)

    $actions = [Windows.Controls.WrapPanel]::new()
    $actions.Margin = '0,13,0,0'
    $open = New-AccentBtn (Get-UiText '查看')
    $open.Margin = '0,0,6,0'; $open.Tag = $Show.Key
    $open.Add_Click({ param($sender, $event) Open-LibraryEntry -Key $sender.Tag })
    [void]$actions.Children.Add($open)

    if ($null -ne $Show.Season) {
        $resume = Get-SeasonContinueEpisode $Show
        if ($resume) {
            $label = if ($resume.Episode -gt 0) { (Get-UiText '继续看 {0}') -f (Get-EpisodeActionTitle $resume) } else { Get-UiText '继续观看' }
            $continueButton = New-AccentBtn $label
            $continueButton.Margin = '0,0,6,0'
            $continueButton.Tag = @{ Key = $Show.Key; Path = $resume.File.FullName }
            $continueButton.Add_Click({ param($sender, $event) Open-LibraryEntry -Key $sender.Tag.Key -PlayPath $sender.Tag.Path })
            [void]$actions.Children.Add($continueButton)
        }
    }

    if ($Show.Linked) {
        $unlink = New-Btn -Text (Get-UiText '从媒体库移除') -Tip (Get-UiText '文件留在原位置')
        $unlink.Tag = $Show.Dir.FullName
        $unlink.Add_Click({
            param($sender, $event)
            try {
                $script:cfg = Set-LinkedLibraryFolder -Path $sender.Tag -Remove
                Render-Library -Refresh
            } catch { Set-UiNotice (Get-UiText '无法保存文件夹') 'warn' }
        })
        [void]$actions.Children.Add($unlink)
        [void]$stack.Children.Add($actions)
        $card.Child = $stack
        return $card
    }

    $sub = New-Btn -Text (Get-UiText '字幕设置') -Tip (Get-UiText '为当前条目匹配字幕')
    Set-LibrarySubtitleAction -Button $sub -Entry $Show
    [void]$actions.Children.Add($sub)

    $deleteLabel = if ($null -eq $Show.Season) { Get-UiText '删除' } else { Get-UiText '删除本季' }
    $delete = New-Btn -Text $deleteLabel -Fg $brushes.danger -Tip (Get-UiText '删除当前条目的视频和配套字幕')
    $delete.Tag = $Show
    $delete.Add_Click({
        param($sender, $event)
        $entry = $sender.Tag
        $arguments = @{ Target = $entry.Dir.FullName; WholeTitle = $true }
        if ($null -ne $entry.Season) { $arguments.Season = $entry.Season }
        Invoke-LibraryDeleteConfirm @arguments
    })
    [void]$actions.Children.Add($delete)
    [void]$stack.Children.Add($actions)
    $card.Child = $stack
    return $card
}


function Render-Library {
    param([switch]$Refresh)

    if ($Refresh) { Invalidate-LibraryIndex }
    Request-LibraryIndex
    $panel = $ui.PanelLib
    $script:libraryPosterTargets.Clear()
    $panel.Children.Clear()
    $index = $script:libraryIndex
    if (-not $index) {
        $message = if ($script:libraryIndexError -and -not $script:libraryIndexJob) {
            (Get-UiText '读取媒体库失败。可按 F5 重试。')
        } else { (Get-UiText '正在读取媒体库…') }
        [void]$panel.Children.Add((New-SearchToast $message $brushes.accent))
        return
    }
    if ($script:libShow -and -not $index.ByKey.ContainsKey($script:libShow)) { $script:libShow = $null }

    if (-not $script:libShow) {
        $cards = [Windows.Controls.Primitives.UniformGrid]::new()
        $cards.Columns = 2
        foreach ($show in $index.Shows) {
            [void]$cards.Children.Add((New-LibraryCard -Show $show))
        }
        if ($cards.Children.Count) {
            $folderButton = New-LinkFolderButton
            $folderButton.HorizontalAlignment = 'Left'
            $folderButton.Margin = '0,0,0,9'
            [void]$panel.Children.Add($folderButton)
            [void]$panel.Children.Add($cards)
            $script:libraryPosterTimer.Start()
        }
        else { [void]$panel.Children.Add((New-EmptyCard 'Library' (Get-UiText '媒体库还是空的') (Get-UiText '搜索影片，或加入电脑里已有的视频文件夹。') -FindMedia)) }
        return
    }

    $entry = $index.ByKey[$script:libShow]
    $crumb = [Windows.Controls.DockPanel]::new()
    $crumb.Margin = '2,0,0,12'
    $bk = New-Btn -Text (Get-UiText '返回') -Bg $brushes.track
    $bk.Padding = '12,4'
    $bk.Margin = '0,0,10,0'
    $bk.Add_Click({ [void](Close-LibraryEntry) })
    $crumb.Children.Add($bk) | Out-Null

    $bkSub = New-Btn -Text (Get-UiText '字幕设置') -Bg $brushes.track -Fg $brushes.success -Border $brushes.success -Tip (Get-UiText '为当前条目匹配字幕')
    $bkSub.Padding = '12,4'
    $bkSub.Margin = '0,0,10,0'
    Set-LibrarySubtitleAction -Button $bkSub -Entry $entry
    $crumb.Children.Add($bkSub) | Out-Null
    $lb = New-Object Windows.Controls.TextBlock
    $lb.Text = Get-LibraryEntryTitle $entry
    $lb.FontSize = 14
    $lb.FontWeight = 'Bold'
    $lb.TextTrimming = 'CharacterEllipsis'
    $lb.ToolTip = $lb.Text
    $lb.Foreground = $brushes.textMain
    $lb.VerticalAlignment = 'Center'
    $crumb.Children.Add($lb) | Out-Null
    $panel.Children.Add($crumb) | Out-Null

    $subtitlesByDirectory = @{}
    $focusRow = $null
    foreach ($episode in $entry.Episodes) {
        $folder = $episode.File.DirectoryName
        if (!$subtitlesByDirectory.ContainsKey($folder)) {
            $subtitlesByDirectory[$folder] = @(Get-ChildItem -LiteralPath $folder -File -ErrorAction SilentlyContinue |
                Where-Object { ($SubExt -contains $_.Extension -or $_.Extension -eq '.idx') -and $_.BaseName -notmatch '(?i)[. _-]forced(?:[. _-]|$)' })
        }
        $row = New-EpisodeRow -Item $episode -Entry $entry -Sidecars $subtitlesByDirectory[$folder]
        [void]$panel.Children.Add($row)
        if ($episode.File.FullName -eq $script:libFocusPath) { $focusRow = $row }
    }
    Queue-LibraryScrollToEpisode -Row $focusRow
}

. (Join-Path $ScriptDir '媒体删除.ps1')
. (Join-Path $ScriptDir '播放进度.ps1')
. (Join-Path $ScriptDir '观影统计.ps1')
. (Join-Path $ScriptDir '播放器.ps1')

# =====================================================================
#                          事件绑定
# =====================================================================
function Toggle-WindowSize {
    $win.WindowState = if ($win.WindowState -eq 'Maximized') { 'Normal' } else { 'Maximized' }
}

$ui.TitleBar.Add_MouseLeftButtonDown({
    param($sender, $event)
    if ($event.ClickCount -eq 2) { Toggle-WindowSize; return }
    try { $win.DragMove() } catch { }
})
$ui.BtnMax.Add_Click({ Toggle-WindowSize })
$win.Add_StateChanged({
    $isMaximized = $win.WindowState -eq 'Maximized'
    $ui.MaxGlyph.Data = $win.FindResource($(if ($isMaximized) { 'GlyphRestore' } else { 'GlyphMax' }))
    $label = if ($isMaximized) { (Get-UiText '还原窗口') } else { (Get-UiText '最大化') }
    $ui.BtnMax.ToolTip = $label
    [Windows.Automation.AutomationProperties]::SetName($ui.BtnMax, $label)
})
$ui.BtnMin.Add_Click({ $win.WindowState = 'Minimized' })
$ui.BtnClose.Add_Click({ $win.Close() })
$ui.BtnRefresh.Add_Click({ Invoke-ManualRefresh })
function Update-DownloadDirectoryControls {
    $ui.BtnFolder.ToolTip = (Get-UiText '打开下载目录') + [Environment]::NewLine + $DownloadDir
    $ui.BtnDownloadDirectory.ToolTip = (Get-UiText '选择新下载的存放位置') + [Environment]::NewLine + $DownloadDir
}

function Set-UiDownloadDirectory([string]$Directory) {
    $script:cfg = Set-DownloadDirectory $Directory
    $script:DownloadDir = $script:cfg.download_dir
    $script:downloadDeletionDisk = $null
    Update-DownloadDirectoryControls
    $null = Update-DiskFreeSpace
    Set-UiNotice ((Get-UiText '新下载将保存到 {0}') -f $DownloadDir) 'success'
}

Update-DownloadDirectoryControls
$ui.BtnFolder.Add_Click({ Start-Process explorer.exe -ArgumentList "`"$DownloadDir`"" })
$ui.BtnDownloadDirectory.Add_Click({
    $dialog = [Windows.Forms.FolderBrowserDialog]::new()
    try {
        $dialog.Description = Get-UiText '选择新下载的存放位置。已有任务保留原位置。'
        if ([IO.Directory]::Exists($DownloadDir)) { $dialog.SelectedPath = $DownloadDir }
        if ($dialog.ShowDialog() -ne [Windows.Forms.DialogResult]::OK) { return }
        Set-UiDownloadDirectory $dialog.SelectedPath
    } catch { Set-UiNotice ((Get-UiText '无法保存下载位置：') + (Get-UiErrorMessage $_.Exception)) 'danger' }
    finally { $dialog.Dispose() }
})
$ui.BtnLog.Add_Click({ Show-Log })
$ui.LogClose.Add_Click({ $ui.LogOverlay.Visibility = 'Collapsed' })
$ui.BtnCookie.Add_Click({ Show-CookiePanel })
function Show-About {
    param([switch]$FocusCredential)

    $ui.AboutBrand.Source = $ui.TitleLogo.Source
    if (-not $ui.TmdbCreditLogo.Source) {
        $logo = Join-Path $ScriptDir 'tmdb-logo.png'
        $bitmap = [Windows.Media.Imaging.BitmapImage]::new()
        $bitmap.BeginInit()
        $bitmap.CacheOption = [Windows.Media.Imaging.BitmapCacheOption]::OnLoad
        $bitmap.UriSource = [uri]::new($logo)
        $bitmap.EndInit()
        $ui.TmdbCreditLogo.Source = $bitmap
    }
    $ui.AboutOverlay.Visibility = 'Visible'
    if ($FocusCredential) { [void]$ui.AboutTmdbCredential.Focus() }
    else { [void]$ui.AboutClose.Focus() }
}
$ui.BtnAbout.Add_Click({ Show-About })
$ui.AboutClose.Add_Click({ $ui.AboutOverlay.Visibility = 'Collapsed' })
. (Join-Path $ScriptDir '关于窗口.ps1')
$ui.AboutTmdbSite.Add_Click({ Start-Process 'https://www.themoviedb.org/' })
$ui.BtnLanguage.Add_Click({
    $choice = Select-DesktopLanguage -Owner $win
    if (-not $choice) { return }
    try {
        Save-DesktopLanguage $choice
        if ($choice -ne $script:uiLanguage) {
            [void][Windows.MessageBox]::Show($win, (Get-UiText '退出并重新打开 67影院后，界面将使用所选语言。'), (Get-UiText '界面语言'))
        }
    } catch { Set-UiNotice ((Get-UiText '无法保存界面语言：') + $_.Exception.Message) 'danger' }
})
$ui.CookieSave.Add_Click({ Save-CookieValue })
$ui.CookieCancel.Add_Click({ Close-CookiePanel })
$ui.CookieOpenSite.Add_Click({ Start-Process 'https://subhd.tv/' })
$ui.CookieTutorial.Add_Click({ Open-CookieTutorial })
if (-not [IO.File]::Exists((Join-Path $ScriptDir '67影院 SubHD 字幕登录视频教程.mp4'))) {
    $ui.CookieTutorialHost.Visibility = 'Collapsed'
}
foreach ($filter in @($ui.ResolutionAll, $ui.Resolution1080, $ui.Resolution4k)) {
    $filter.Add_Checked({
        param($sender, $event)
        $script:search.Resolution = [string]$sender.Tag
        if ($script:search.Stage -eq 'streams') {
            $ui.ScrollSearch.ScrollToTop()
            Render-Search
        }
    })
}
foreach ($filter in @($ui.SearchAll, $ui.SearchMovies, $ui.SearchSeries, $ui.SearchAnime)) {
    $filter.Add_Checked({
        param($sender, $event)
        $script:search.Category = [string]$sender.Tag
        if (-not $script:job -and $script:search.Stage -in @('shows', 'seasons', 'streams')) { Set-SearchStage 'shows' }
    })
}
$ui.SearchGo.Add_Click({ Start-ShowSearch })
$ui.SearchBox.Add_PreviewKeyDown({
    param($sender, $event)
    if ($event.Key -ne [Windows.Input.Key]::Return) { return }
    $event.Handled = $true
    if (-not $event.IsRepeat) { Start-ShowSearch -Query $sender.Text }
})
$ui.SearchBox.Add_TextChanged({ $ui.SearchHint.Visibility = if ("$($ui.SearchBox.Text)".Length -gt 0) { 'Collapsed' } else { 'Visible' } })

$ui.ConfirmCancel.Add_Click({
        $script:pendingConfirm = $null
        $script:pendingTarget = $null
        $ui.ConfirmOverlay.Visibility = 'Collapsed'
    })
$ui.ConfirmOk.Add_Click({
        $act = $script:pendingConfirm
        $target = $script:pendingTarget
        $script:pendingConfirm = $null
        $script:pendingTarget = $null
        $ui.ConfirmOverlay.Visibility = 'Collapsed'
        if ($act -eq 'stop') { Invoke-StopTask $target }
        elseif ($act -eq 'delete') { Invoke-DeleteTask $target }
        elseif ($act -eq 'delete-library') { Invoke-LibraryDelete -Plan $target }
    })

$switchTab = {
    param([string]$Which)
    $script:currentTab = $Which
    $ui.SectionTitle.Text = switch ($Which) {
        'dl' { (Get-UiText '正在下载') }; 'paused' { (Get-UiText '已暂停') }; 'failed' { (Get-UiText '下载失败') }; 'done' { (Get-UiText '已完成') }; 'stop' { (Get-UiText '已取消') }; 'search' { (Get-UiText '找片源') }; 'lib' { (Get-UiText '媒体库') }; 'profile' { (Get-UiText '我的') }
    }
    $ui.DownloadStats.Visibility = if ($Which -in @('dl', 'paused', 'done', 'failed', 'stop')) { 'Visible' } else { 'Collapsed' }
    $null = Update-DiskFreeSpace
    $ui.ScrollDl.Visibility = if ($Which -eq 'dl') { 'Visible' } else { 'Collapsed' }
    $ui.ScrollPaused.Visibility = if ($Which -eq 'paused') { 'Visible' } else { 'Collapsed' }
    $ui.ScrollFailed.Visibility = if ($Which -eq 'failed') { 'Visible' } else { 'Collapsed' }
    $ui.ScrollDone.Visibility = if ($Which -eq 'done') { 'Visible' } else { 'Collapsed' }
    $ui.ScrollStop.Visibility = if ($Which -eq 'stop') { 'Visible' } else { 'Collapsed' }
    $ui.ScrollSearch.Visibility = if ($Which -eq 'search') { 'Visible' } else { 'Collapsed' }
    $ui.ScrollLib.Visibility = if ($Which -eq 'lib') { 'Visible' } else { 'Collapsed' }
    $ui.ScrollProfile.Visibility = if ($Which -eq 'profile') { 'Visible' } else { 'Collapsed' }
    if ($Which -eq 'lib') { Render-Library }
    if ($Which -eq 'profile') { Render-ViewingProfile }
    $ui.SearchBar.Visibility = if ($Which -eq 'search') { 'Visible' } else { 'Collapsed' }
    if ($Which -eq 'search') { Render-Search }
}
$ui.TabDl.Add_Checked({ & $switchTab 'dl' })
$ui.TabPaused.Add_Checked({ & $switchTab 'paused' })
$ui.TabFailed.Add_Checked({ & $switchTab 'failed' })
$ui.TabDone.Add_Checked({ & $switchTab 'done' })
$ui.TabStop.Add_Checked({ & $switchTab 'stop' })
$ui.TabSearch.Add_Checked({ & $switchTab 'search' })
$ui.TabLib.Add_Checked({ & $switchTab 'lib' })
$ui.TabProfile.Add_Checked({ & $switchTab 'profile' })

$ui.PlayerClose.Add_Click({ Stop-Mpv })
$ui.PlayerMin.Add_Click({ $win.WindowState = 'Minimized' })
$ui.PlayerExitApp.Add_Click({ $win.Close() })
$ui.PlayerHeader.Add_MouseLeftButtonDown({
    param($sender, $event)
    if (-not $script:mpv -or $ui.PlayerClose.IsMouseOver -or
        $ui.PlayerMin.IsMouseOver -or $ui.PlayerExitApp.IsMouseOver) { return }
    if ($event.ClickCount -eq 2) {
        $event.Handled = $true
        Toggle-Full
    } elseif (-not $script:playerFull) {
        try { $win.DragMove() } catch [InvalidOperationException] { }
    }
})
$win.Add_Closed({ try { Close-FsBar } catch { } })

function Invoke-DesktopBack {
    if ($ui.ConfirmOverlay.Visibility -eq 'Visible') {
        $ui.ConfirmOverlay.Visibility = 'Collapsed'
        $script:pendingConfirm = $null
        $script:pendingTarget = $null
    } elseif ($ui.LogOverlay.Visibility -eq 'Visible') { $ui.LogOverlay.Visibility = 'Collapsed' }
    elseif ($ui.CookieOverlay.Visibility -eq 'Visible') { Close-CookiePanel }
    elseif ($ui.SubtitleChoiceOverlay.Visibility -eq 'Visible') { Close-SubtitleChoice }
    elseif ($ui.AboutOverlay.Visibility -eq 'Visible') { $ui.AboutOverlay.Visibility = 'Collapsed' }
    elseif ($ui.SetupReminderOverlay.Visibility -eq 'Visible') { Close-SetupReminder }
    elseif ($script:mpv) { return (Invoke-PlayerKey 'Escape') }
    elseif ($script:currentTab -eq 'lib') { return (Close-LibraryEntry) }
    elseif ($script:currentTab -eq 'search') { return (Back-SearchPage) }
    else { return $false }
    return $true
}

$win.Add_PreviewKeyDown({
    param($s, $e)
    if ($e.Key -eq 'F5') { Invoke-ManualRefresh; $e.Handled = $true; return }
    if ($e.Key -eq 'Escape') {
        if ($e.IsRepeat) { $e.Handled = $true; return }
        $e.Handled = Invoke-DesktopBack
    } elseif (Invoke-PlayerKey $e.Key) { $e.Handled = $true }
})

$script:nextDiskUpdate = [datetime]::MinValue
$script:downloadDeletionDisk = $null

function Get-FolderDiskFreeSpace {
    param([string]$Folder)
    try {
        $root = [IO.Path]::GetPathRoot([IO.Path]::GetFullPath($Folder))
        $disk = [IO.DriveInfo]::new($root)
        return @{ Drive = $root.TrimEnd('\', '/'); Bytes = $disk.AvailableFreeSpace }
    } catch { return $null }
}

function Update-DiskFreeSpace {
    $now = [datetime]::UtcNow
    if ($script:downloadDeletionDisk -and $script:downloadDeletionDisk.Until -le $now) { $script:downloadDeletionDisk = $null }
    $useLibrary = $script:currentTab -eq 'lib'
    $deletion = if ($script:currentTab -in @('dl', 'paused', 'failed', 'done', 'stop')) { $script:downloadDeletionDisk }
    $script:nextDiskUpdate = $now.AddSeconds($(if ($deletion) { 1 } else { 5 }))
    $folder = if ($deletion) { $deletion.Folder } elseif ($useLibrary) { $cfg.library_root } else { $DownloadDir }
    $disk = Get-FolderDiskFreeSpace -Folder $folder
    if (-not $disk) {
        $ui.StatDir.Text = ''
        $ui.StatDisk.Text = '--'
        $ui.StatDisk.ToolTip = Get-UiText '无法读取可用磁盘空间'
        return $false
    }

    $ui.StatDisk.Text = Format-Size $disk.Bytes
    $ui.StatDir.Text = $disk.Drive
    $label = if ($deletion) { Get-UiText '删除的下载任务' } elseif ($useLibrary) { Get-UiText '媒体库' } else { Get-UiText '下载目录' }
    $details = (Get-UiText '{0}所在磁盘 · {1:N0} 字节可用') -f $label, $disk.Bytes
    if ($deletion -and $disk.Bytes -gt $deletion.Before) {
        $increase = Format-Size ($disk.Bytes - $deletion.Before)
        $ui.StatDir.Text += " · +$increase"
        $details += "`n" + ((Get-UiText '较删除前多 {0} 可用') -f $increase)
    }
    $ui.StatDisk.ToolTip = $details
    $ui.StatDir.ToolTip = $details
    return $true
}

function Invoke-ManualRefresh {
    $diskReady = Update-DiskFreeSpace
    if ($script:currentTab -eq 'lib') {
        $script:manualLibraryRefresh = $true
        Render-Library -Refresh
        Refresh-Ui -Fresh
        if ($script:libraryIndexJob) { Set-UiNotice (Get-UiText '正在刷新媒体库…') }
        else {
            $script:manualLibraryRefresh = $false
            Set-UiNotice ((Get-UiText '媒体库刷新失败：') + $script:libraryIndexError) 'warn'
        }
        return
    } elseif ($script:currentTab -eq 'search') { Render-Search }
    elseif ($script:currentTab -eq 'profile') { Render-ViewingProfile }
    Refresh-Ui -Fresh
    if ($diskReady) { Set-UiNotice (Get-UiText '磁盘空间和页面已刷新') 'success' }
    else { Set-UiNotice (Get-UiText '页面已刷新，暂时无法读取磁盘空间') 'warn' }
}

$null = Update-DiskFreeSpace

# 定时刷新
$timer = New-Object Windows.Threading.DispatcherTimer
$timer.Interval = [timespan]::FromMilliseconds($RefreshMs)
$timer.Add_Tick({
    Check-ImportTask
    Check-SubTask
    if ([datetime]::UtcNow -ge $script:nextDiskUpdate) { $null = Update-DiskFreeSpace }
    Refresh-Ui
})

if ($TestPlay) {
    $win.Show()
    $win.UpdateLayout()
    try {
        $media = Get-LibraryShows | ForEach-Object { Get-ShowEpisodes $_.Dir.FullName } | Select-Object -First 1
        if (-not $media) { throw '媒体库里没有可测试的视频' }
        Start-Play $media.File.FullName
        for ($attempt = 0; $attempt -lt 30; $attempt++) {
            [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([action] { }, [Windows.Threading.DispatcherPriority]::Background)
            Update-Player
            if ($script:mpv.Duration -gt 1) { break }
            Start-Sleep -Milliseconds 100
        }
        if (-not $script:mpv -or $script:mpv.Duration -le 1) { throw 'mpv 未完成加载或无法读取视频时长' }
        if ($script:mpv.Proc.MainWindowHandle -ne [IntPtr]::Zero) { throw 'mpv 打开了独立主窗口' }
        Invoke-Mpv '{"command":["set_property","pause",true]}' | Out-Null
        $script:windowControls.Seek.Value = 250
        Seek-To -Slider $script:windowControls.Seek
        Start-Sleep -Milliseconds 250
        if ([Math]::Abs([double](Get-MpvProp 'time-pos') - $script:mpv.Duration / 4) -gt 0.5) { throw '播放进度跳转偏差过大' }
        $widthBefore = $win.Width
        Toggle-Full
        if (-not $script:playerFull -or -not $script:fsBar) { throw '进入全屏失败' }
        $script:fsControls.Seek.Value = 600
        Seek-To -Slider $script:fsControls.Seek
        Start-Sleep -Milliseconds 250
        if ([Math]::Abs([double](Get-MpvProp 'time-pos') - $script:mpv.Duration * 0.6) -gt 0.5) { throw '全屏进度跳转偏差过大' }
        [void](Invoke-PlayerKey 'Escape')
        if ($script:playerFull -or -not $script:mpv -or [Math]::Abs($widthBefore - $win.Width) -gt 1) { throw '退出全屏未恢复播放窗口' }
        if (-not (Set-PlayerSpeed -Rate 1.25)) { throw '无法选择播放倍速' }
        if ([double](Get-MpvProp 'speed') -ne 1.25) { throw '倍速未生效' }
        if ((Get-MpvProp 'track-list/count') -lt 1) { throw '播放器未加载媒体轨道' }
        'Player self-test passed.'
    } finally {
        Stop-Mpv
        $win.Close()
    }
    return
}

if ($TestSearch) {
    $win.Show()
    $win.UpdateLayout()
    $ui.TabSearch.IsChecked = $true
    $ui.SearchBox.Text = $TestSearch
    [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([action] { }, [Windows.Threading.DispatcherPriority]::Background)
    $before = @(Get-Process powershell -ErrorAction SilentlyContinue).Count
    "[Test] 触发搜索: $TestSearch"
    try { Start-ShowSearch } catch { "[Test] Start-ShowSearch 抛错: $($_.Exception.Message)" }
    $n = 0
    while ($script:job -and $n -lt 200) {
        try { Check-BgJob } catch { "[Test] Check-BgJob 抛错: $($_.Exception.Message)" }
        if ($script:job -and ($n % 8) -eq 0) { "[Test] {0:N1}s state={1}" -f ($n*0.25), $script:job.PS.InvocationStateInfo.State }
        [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([action] { }, [Windows.Threading.DispatcherPriority]::Background)
        Start-Sleep -Milliseconds 250
        $n++
    }
    [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([action] { }, [Windows.Threading.DispatcherPriority]::Background)
    if ($script:search.Stage -eq 'shows' -and $script:shows.Count -gt 0) {
        $mvFirst = @($script:shows | Where-Object { $_.Kind -eq 'movie' }) | Select-Object -First 1
        if ($mvFirst) {
            "[Test] 命中电影：" + $mvFirst.Name + " (" + $mvFirst.Year + ")"
            try { Start-MovieLoad $mvFirst } catch { "[Test] Start-MovieLoad 抛错: $($_.Exception.Message)" }
            $n = 0
            while ($script:job -and $n -lt 200) { try { Check-BgJob } catch { } ; [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([action] { }, [Windows.Threading.DispatcherPriority]::Background); Start-Sleep -Milliseconds 250; $n++ }
            "[Test] 电影片源数={0}" -f $script:search.Streams.Count
            $script:search.Stage = 'streams'
            Render-Search
        }
        } elseif ($script:shows.Count -gt 0) {
        $n = 0
        while ($script:job -and $n -lt 200) { try { Check-BgJob } catch { } ; [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([action] { }, [Windows.Threading.DispatcherPriority]::Background); Start-Sleep -Milliseconds 250; $n++ }
        "[Test] 季阶段={0}  季数={1}" -f $script:search.Stage, $script:search.Seasons.Count
        if ($script:search.Seasons.Count -gt 0) {
            try { Start-StreamLoad ([int]$script:search.Seasons[0].Season) } catch { "[Test] Start-StreamLoad 抛错: $($_.Exception.Message)" }
            $n = 0
            while ($script:job -and $n -lt 240) { try { Check-BgJob } catch { } ; [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([action] { }, [Windows.Threading.DispatcherPriority]::Background); Start-Sleep -Milliseconds 250; $n++ }
            "[Test] ImdbId={0}  Season={1}" -f $script:search.ImdbId, $script:search.Season
            "[Test] 片源阶段={0}  片源数={1}" -f $script:search.Stage, $script:search.Streams.Count
        }
    }
    try {
        $psi2 = New-Object System.Diagnostics.ProcessStartInfo
        $psi2.FileName = "$env:SystemRoot\System32\cmd.exe"
        $psi2.Arguments = '/c "' + "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" + '" -NoProfile -Command "Start-Sleep -Milliseconds 1200" > "' + (Join-Path $env:TEMP "wintest.log") + '" 2>&1"'
        $psi2.UseShellExecute = $false
        $psi2.CreateNoWindow = $true
        $pr2 = [System.Diagnostics.Process]::Start($psi2)
        Start-Sleep -Milliseconds 700
        "[Test] 子进程窗口句柄={0} （0 = 没有窗口）" -f $pr2.MainWindowHandle
        $pr2.WaitForExit(6000) | Out-Null
    } catch { "[Test] 窗口测试失败: $($_.Exception.Message)" }

    "[Test] 耗时 {0:N1} 秒" -f ($n*0.25)
    "[Test] 阶段={0}  剧数={1}  消息={2}" -f $script:search.Stage, $script:shows.Count, $script:search.Message
    "[Test] 界面异常次数={0}" -f $script:uiErrCount
    "[Test] powershell 进程数 {0} -> {1}" -f $before, @(Get-Process powershell -ErrorAction SilentlyContinue).Count
    $win.Close()
    return
}

if ($Snapshot) {
    $win.Show()
    $win.UpdateLayout()

    function Save-Shot {
        param([string]$Path)
        $w = [int]$win.ActualWidth
        $h = [int]$win.ActualHeight
        $rtb = New-Object Windows.Media.Imaging.RenderTargetBitmap($w, $h, 96, 96, [Windows.Media.PixelFormats]::Pbgra32)
        $rtb.Render($win)
        $enc = New-Object Windows.Media.Imaging.PngBitmapEncoder
        $enc.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($rtb))
        $fs = [System.IO.File]::Create($Path)
        $enc.Save($fs)
        $fs.Close()
        "Snapshot: $Path  ({0}x{1})" -f $w, $h
    }
    function Pump {
        for ($i = 0; $i -lt 6; $i++) {
            [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([action] { }, [Windows.Threading.DispatcherPriority]::Background)
        }
        Start-Sleep -Milliseconds 1200
    }

    if ($SnapshotSearch) {
        $ui.TabSearch.IsChecked = $true
        $ui.SearchBox.Text = $SnapshotSearch
        $script:search.Query = $SnapshotSearch
        $script:shows = @(Search-CinemaMedia -Query $SnapshotSearch -Cfg $cfg)
        $script:search.Stage = 'shows'
        Render-Search
        Pump
        Save-Shot ([System.IO.Path]::ChangeExtension($Snapshot, "-search-shows.png"))

        if ($script:shows.Count -gt 0) {
            $show = @($script:shows | Where-Object { $_.Kind -eq 'movie' }) + @($script:shows) | Select-Object -First 1
            if ($show.Kind -eq 'movie') {
                $imdbM = Resolve-MovieImdbId -Show $show -Cfg $cfg
                if ($imdbM) {
                    $script:search.ImdbId = $imdbM
                    $script:search.Kind = 'movie'
                    $script:search.Season = 1
                    $script:search.Seasons = @()
                    $script:search.Streams = @(Select-BestMovieSources -ImdbId $imdbM -Cfg $cfg -MaxResults 14 -Title $show.Name -OrigTitle $show.Original)
                    $script:search.Stage = 'streams'
                    Render-Search
                    Pump
                    Save-Shot ([System.IO.Path]::ChangeExtension($Snapshot, "-search-streams.png"))
                }
            } else {
            $imdb = Resolve-ImdbId -Show $show -Cfg $cfg
            if ($imdb) {
                $seasons = @(Get-SeasonList -ImdbId $imdb)
                if ($seasons.Count -gt 0) {
                    $script:search.Show = $show
                    $script:search.ImdbId = $imdb
                    $script:search.Seasons = $seasons
                    $se = [int](($seasons | Sort-Object Season | Select-Object -First 1).Season)
                    $script:search.Season = $se
                    $script:search.Streams = @(Select-BestSources -ImdbId $imdb -Season $se -Cfg $cfg -MaxResults 12)
                    $script:search.Stage = 'streams'
                    Render-Search
                    Pump
                    Save-Shot ([System.IO.Path]::ChangeExtension($Snapshot, "-search-streams.png"))
                }
            }
            }
        }
        $ui.TabDl.IsChecked = $true
    }

    foreach ($tab in @('dl', 'paused', 'done', 'failed', 'stop', 'search', 'lib')) {
        if ($tab -eq 'dl') { $ui.TabDl.IsChecked = $true }
        elseif ($tab -eq 'paused') { $ui.TabPaused.IsChecked = $true }
        elseif ($tab -eq 'failed') { $ui.TabFailed.IsChecked = $true }
        elseif ($tab -eq 'done') { $ui.TabDone.IsChecked = $true }
        elseif ($tab -eq 'stop') { $ui.TabStop.IsChecked = $true }
        elseif ($tab -eq 'search') { $ui.TabSearch.IsChecked = $true }
        else { $ui.TabLib.IsChecked = $true }
        Refresh-Ui -Sync
        Pump
        Refresh-Ui -Sync
        Save-Shot ([System.IO.Path]::ChangeExtension($Snapshot, "-$tab.png"))
    }
    $win.Close()
    return
}
if ($SelfTest) {
    Refresh-Ui -Sync
    "SelfTest: 正在下载 {0} 条, 已完成 {1} 条, 已停止 {2} 条" -f $ui.PanelDl.Children.Count, $ui.PanelDone.Children.Count, $ui.PanelStop.Children.Count
    "SelfTest: 行引用缓存 {0} 条" -f $script:rowRefs.Count
    "SelfTest: 标题 = {0}" -f $ui.StatDlCount.Text
"SelfTest: 未找到的控件 = [{0}]" -f ((@($ui.Keys | Where-Object { $null -eq $ui[$_] })) -join ",")
try { Render-Search; "SelfTest: Render-Search OK, 子元素 {0}" -f $ui.PanelSearch.Children.Count } catch { "SelfTest: Render-Search 异常 -> {0}" -f $_.Exception.Message }
    $win.Close()
    return
}

# 任何未捕获的界面异常都不弹框，只在底栏提示 + 写进日志
$script:uiErrCount = 0
$win.Dispatcher.Add_UnhandledException({
    param($s, $e)
    $e.Handled = $true
    $script:uiErrCount++
    Add-DesktopDiagnostic 'ui.error'
    try { Append-Log ($(if ($script:uiLanguage -eq 'en') { "`r`n[Interface error] " } else { "`r`n[界面异常] " }) + $e.Exception.Message + "`r`n") } catch { }
    try {
        $ui.FooterNote.Text = (Get-UiText '操作出错：') + $e.Exception.Message
        $ui.FooterNote.Foreground = $brushes.danger
    } catch { }
})

$win.Add_Loaded({
    $timer.Start()
    try { Refresh-Ui -Fresh; Render-Search } catch { }
})
$win.Add_Closing({ Stop-Mpv -SkipLibraryRefresh })
$win.Add_Closed({
    $timer.Stop()
    foreach ($worker in @($script:job, $script:downloadJob)) {
        if ($worker -and $worker.Handle.IsCompleted) { $worker.PS.Dispose() }
        elseif ($worker) { [void]$worker.PS.BeginStop($null, $null) }
    }
    foreach ($job in @($script:imp, $script:subt)) {
        if ($job) { $job.Proc.Dispose() }
    }
})
function New-CoverCard {
    $card = [Windows.Controls.Border]::new()
    $card.Width = 440
    $card.Height = 252
    $card.Background = $win.FindResource('Surface')
    $card.BorderBrush = [Windows.Media.BrushConverter]::new().ConvertFromString('#72582B')
    $card.BorderThickness = [Windows.Thickness]::new(1)
    $card.CornerRadius = [Windows.CornerRadius]::new(20)

    $stack = [Windows.Controls.StackPanel]::new()
    $stack.VerticalAlignment = 'Center'
    $stack.HorizontalAlignment = 'Center'

    $image = [Windows.Controls.Image]::new()
    $image.Width = 112
    $image.Height = 112
    $image.Source = $ui.TitleLogo.Source
    [Windows.Media.RenderOptions]::SetBitmapScalingMode($image, 'HighQuality')
    [void]$stack.Children.Add($image)

    $title = [Windows.Controls.TextBlock]::new()
    $title.Text = $win.Title
    $title.FontFamily = [Windows.Media.FontFamily]::new('Microsoft YaHei UI')
    $title.FontSize = 25
    $title.FontWeight = 'Bold'
    $title.Foreground = $brushes.textMain
    $title.HorizontalAlignment = 'Center'
    $title.Margin = '0,13,0,0'
    [void]$stack.Children.Add($title)

    $subtitle = [Windows.Controls.TextBlock]::new()
    $subtitle.Text = (Get-UiText '找片源 · 下载 · 入库 · 播放')
    $subtitle.FontFamily = $title.FontFamily
    $subtitle.FontSize = 12
    $subtitle.Foreground = $brushes.textSub
    $subtitle.HorizontalAlignment = 'Center'
    $subtitle.Margin = '0,5,0,0'
    [void]$stack.Children.Add($subtitle)

    $card.Child = $stack
    return $card
}

function Show-LaunchCover {
    $surface = $ui.LaunchCoverHost
    [void]$surface.Children.Add((New-CoverCard))
    $surface.Visibility = 'Visible'

    $fade = [Windows.Media.Animation.DoubleAnimation]::new(1, 0,
        [Windows.Duration]::new([timespan]::FromMilliseconds(320)))
    $fade.BeginTime = [timespan]::FromMilliseconds(320)
    $fade.Add_Completed({
        $ui.LaunchCoverHost.Visibility = 'Collapsed'
        $ui.LaunchCoverHost.Children.Clear()
        if (-not $isTestRun) { Show-SetupReminder }
    })
    $surface.BeginAnimation([Windows.UIElement]::OpacityProperty, $fade)
}

$win.Add_ContentRendered({
    if ($script:launchCoverShown) { return }
    $script:launchCoverShown = $true
    Show-LaunchCover
})

if ($TestCover) {
    $preview = [Windows.Window]::new()
    $preview.WindowStyle = 'None'
    $preview.ResizeMode = 'NoResize'
    $preview.AllowsTransparency = $true
    $preview.Background = [Windows.Media.Brushes]::Transparent
    $preview.SizeToContent = 'WidthAndHeight'
    $preview.WindowStartupLocation = 'CenterScreen'
    $preview.ShowInTaskbar = $false
    $preview.Content = New-CoverCard
    $previewTimer = [Windows.Threading.DispatcherTimer]::new()
    $previewTimer.Interval = [timespan]::FromSeconds(5)
    $previewTimer.Add_Tick({ $previewTimer.Stop(); $preview.Close() })
    $previewTimer.Start()
    [void]$preview.ShowDialog()
    return
}

$ui.TabLib.IsChecked = $true
$win.ShowDialog() | Out-Null
