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

function New-AccentBtn {
    param([string]$Text)
    $button = [Windows.Controls.Button]::new()
    $button.Style = $win.FindResource('PrimaryBtn')
    $button.Content = $Text
    return $button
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
function Show-Confirm {
    param([string]$Title, [string]$Text, [string]$Action, $Target)
    $script:pendingTarget = $Target
    $ui.ConfirmTitle.Text = $Title
    $ui.ConfirmText.Text = $Text
    $script:pendingConfirm = $Action
    $ui.ConfirmOverlay.Visibility = 'Visible'
}

# =====================================================================
#                         搜片源
# =====================================================================
. (Join-Path $ScriptDir '搜索界面.ps1')
. (Join-Path $ScriptDir '搜索设置.ps1')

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
    Restore-PlayerAfterCookiePanel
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

. (Join-Path $ScriptDir '媒体库界面.ps1')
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
    elseif (Test-PlayerActive) { return (Invoke-PlayerKey 'Escape') }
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
        $media = Get-LibraryShows -Root $cfg.library_root | ForEach-Object { Get-ShowEpisodes $_.Dir.FullName } | Select-Object -First 1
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
    while ($searchSession.Worker -and $n -lt 200) {
        try { Check-BgJob } catch { "[Test] Check-BgJob 抛错: $($_.Exception.Message)" }
        if ($searchSession.Worker -and ($n % 8) -eq 0) { "[Test] {0:N1}s state={1}" -f ($n*0.25), $searchSession.Worker.PS.InvocationStateInfo.State }
        [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([action] { }, [Windows.Threading.DispatcherPriority]::Background)
        Start-Sleep -Milliseconds 250
        $n++
    }
    [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([action] { }, [Windows.Threading.DispatcherPriority]::Background)
    if ($searchSession.Stage -eq 'shows' -and $searchSession.Results.Count -gt 0) {
        $mvFirst = @($searchSession.Results | Where-Object { $_.Kind -eq 'movie' }) | Select-Object -First 1
        if ($mvFirst) {
            "[Test] 命中电影：" + $mvFirst.Name + " (" + $mvFirst.Year + ")"
            try { Start-MovieLoad $mvFirst } catch { "[Test] Start-MovieLoad 抛错: $($_.Exception.Message)" }
            $n = 0
            while ($searchSession.Worker -and $n -lt 200) { try { Check-BgJob } catch { } ; [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([action] { }, [Windows.Threading.DispatcherPriority]::Background); Start-Sleep -Milliseconds 250; $n++ }
            "[Test] 电影片源数={0}" -f $searchSession.Streams.Count
            $searchSession.Stage = 'streams'
            Render-Search
        }
        } elseif ($searchSession.Results.Count -gt 0) {
        $n = 0
        while ($searchSession.Worker -and $n -lt 200) { try { Check-BgJob } catch { } ; [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([action] { }, [Windows.Threading.DispatcherPriority]::Background); Start-Sleep -Milliseconds 250; $n++ }
        "[Test] 季阶段={0}  季数={1}" -f $searchSession.Stage, $searchSession.Seasons.Count
        if ($searchSession.Seasons.Count -gt 0) {
            try { Start-StreamLoad ([int]$searchSession.Seasons[0].Season) } catch { "[Test] Start-StreamLoad 抛错: $($_.Exception.Message)" }
            $n = 0
            while ($searchSession.Worker -and $n -lt 240) { try { Check-BgJob } catch { } ; [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([action] { }, [Windows.Threading.DispatcherPriority]::Background); Start-Sleep -Milliseconds 250; $n++ }
            "[Test] ImdbId={0}  Season={1}" -f $searchSession.ImdbId, $searchSession.Season
            "[Test] 片源阶段={0}  片源数={1}" -f $searchSession.Stage, $searchSession.Streams.Count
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
    "[Test] 阶段={0}  剧数={1}  消息={2}" -f $searchSession.Stage, $searchSession.Results.Count, $searchSession.Message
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
        $searchSession.Query = $SnapshotSearch
        $searchSession.Results = @(Search-CinemaMedia -Query $SnapshotSearch -Cfg $cfg)
        $searchSession.Stage = 'shows'
        Render-Search
        Pump
        Save-Shot ([System.IO.Path]::ChangeExtension($Snapshot, "-search-shows.png"))

        if ($searchSession.Results.Count -gt 0) {
            $show = @($searchSession.Results | Where-Object { $_.Kind -eq 'movie' }) + @($searchSession.Results) | Select-Object -First 1
            if ($show.Kind -eq 'movie') {
                $imdbM = Resolve-MovieImdbId -Show $show -Cfg $cfg
                if ($imdbM) {
                    $searchSession.ImdbId = $imdbM
                    $searchSession.Kind = 'movie'
                    $searchSession.Season = 1
                    $searchSession.Seasons = @()
                    $searchSession.Streams = @(Select-BestMovieSources -ImdbId $imdbM -Cfg $cfg -MaxResults 14 -Title $show.Name -OrigTitle $show.Original)
                    $searchSession.Stage = 'streams'
                    Render-Search
                    Pump
                    Save-Shot ([System.IO.Path]::ChangeExtension($Snapshot, "-search-streams.png"))
                }
            } else {
            $imdb = Resolve-ImdbId -Show $show -Cfg $cfg
            if ($imdb) {
                $seasons = @(Get-SeasonList -ImdbId $imdb)
                if ($seasons.Count -gt 0) {
                    $searchSession.Show = $show
                    $searchSession.ImdbId = $imdb
                    $searchSession.Seasons = $seasons
                    $se = [int](($seasons | Sort-Object Season | Select-Object -First 1).Season)
                    $searchSession.Season = $se
                    $searchSession.Streams = @(Select-BestSources -ImdbId $imdb -Season $se -Cfg $cfg -MaxResults 12)
                    $searchSession.Stage = 'streams'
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
    $ui.TabLib.IsChecked = $true
    $deadline = [datetime]::UtcNow.AddSeconds(15)
    while ($script:libraryIndexJob -and [datetime]::UtcNow -lt $deadline) {
        [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([action]{}, [Windows.Threading.DispatcherPriority]::Background)
        Start-Sleep -Milliseconds 30
    }
    if ($script:libraryIndexJob) { throw 'SelfTest: Library index timed out' }
    if (-not $script:libraryIndex) { throw 'SelfTest: Library index did not load' }
    $grid = $ui.PanelLib.Children | Where-Object { $_ -is [Windows.Controls.Primitives.UniformGrid] } | Select-Object -First 1
    $cards = if ($grid) { $grid.Children.Count } else { 0 }
    if ($cards -ne $script:libraryIndex.Shows.Count) { throw 'SelfTest: Library card count did not match the index' }
    "SelfTest: Library cards = $cards"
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
    $worker = $script:downloadJob
    if ($worker -and $worker.Handle.IsCompleted) { $worker.PS.Dispose() }
    elseif ($worker) { [void]$worker.PS.BeginStop($null, $null) }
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
