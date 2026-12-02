# 一条任务行
function New-Row {
    param($Task, [string]$Kind)

    $card = New-Object Windows.Controls.Border
    $card.Style = $win.FindResource('Row')

    $grid = New-Object Windows.Controls.Grid
    $grid.RowDefinitions.Add((New-Object Windows.Controls.RowDefinition))
    $r2 = New-Object Windows.Controls.RowDefinition; $r2.Height = 'Auto'
    $grid.RowDefinitions.Add($r2)
    $c1 = New-Object Windows.Controls.ColumnDefinition
    $c2 = New-Object Windows.Controls.ColumnDefinition; $c2.Width = 'Auto'
    $grid.ColumnDefinitions.Add($c1); $grid.ColumnDefinitions.Add($c2)

    # 第一行：标题 + 右侧大小
    $title = New-Object Windows.Controls.TextBlock
    $title.Text = Get-TaskName $Task
    $title.FontSize = 13
    $title.FontWeight = 'SemiBold'
    $title.Foreground = $brushes.textMain
    $title.TextTrimming = 'CharacterEllipsis'
    $title.VerticalAlignment = 'Center'
    [Windows.Controls.Grid]::SetColumn($title, 0)
    $grid.Children.Add($title) | Out-Null

    $sizeTb = New-Object Windows.Controls.TextBlock
    $sizeTb.FontSize = 12
    $sizeTb.FontFamily = [Windows.Media.FontFamily]::new('Segoe UI')
    $sizeTb.Margin = '12,0,0,0'
    $sizeTb.Foreground = $brushes.textSub
    $sizeTb.VerticalAlignment = 'Center'
    $sizeTb.HorizontalAlignment = 'Right'
    $sizeTb.Text = ''
    [Windows.Controls.Grid]::SetColumn($sizeTb, 1)
    $grid.Children.Add($sizeTb) | Out-Null

    # 第二行：进度条 + 元信息 + 按钮
    $sub = New-Object Windows.Controls.Grid
    $sub.Margin = '0,9,0,0'
    $sc1 = New-Object Windows.Controls.ColumnDefinition      # 进度条/信息
    $sc2 = New-Object Windows.Controls.ColumnDefinition; $sc2.Width = 'Auto'   # 按钮
    $sub.ColumnDefinitions.Add($sc1); $sub.ColumnDefinitions.Add($sc2)
    [Windows.Controls.Grid]::SetRow($sub, 1)
    [Windows.Controls.Grid]::SetColumnSpan($sub, 2)
    $grid.Children.Add($sub) | Out-Null

    $left = New-Object Windows.Controls.StackPanel
    [Windows.Controls.Grid]::SetColumn($left, 0)
    $sub.Children.Add($left) | Out-Null

    # 进度条（两列按比例分配，天然自适应宽度）
    $bar = New-Object Windows.Controls.Grid
    $bar.Height = 5
    $bar.Margin = '0,0,15,8'
    $bc1 = New-Object Windows.Controls.ColumnDefinition
    $bc1.Width = [Windows.GridLength]::new(0, [Windows.GridUnitType]::Star)
    $bc2 = New-Object Windows.Controls.ColumnDefinition
    $bc2.Width = [Windows.GridLength]::new(100, [Windows.GridUnitType]::Star)
    $bar.ColumnDefinitions.Add($bc1); $bar.ColumnDefinitions.Add($bc2)

    $fill = New-Object Windows.Controls.Border
    $fill.CornerRadius = [Windows.CornerRadius]::new(4)
    $fill.Background = $brushes.accent
    $bar.Children.Add($fill) | Out-Null
    $track = New-Object Windows.Controls.Border
    $track.CornerRadius = [Windows.CornerRadius]::new(4)
    $track.Background = $brushes.trackBar
    [Windows.Controls.Grid]::SetColumn($track, 1)
    $bar.Children.Add($track) | Out-Null
    $left.Children.Add($bar) | Out-Null

    # 元信息：状态 · 速度 · 剩余 · 连接
    $meta = New-Object Windows.Controls.TextBlock
    $meta.FontSize = 11
    $meta.Foreground = $brushes.textSub
    $meta.TextTrimming = 'CharacterEllipsis'
    [void]$meta.SetBinding([Windows.FrameworkElement]::ToolTipProperty, [Windows.Data.Binding]@{ Path = 'Text'; Source = $meta })
    $left.Children.Add($meta) | Out-Null

    # 右侧按钮区
    $btns = New-Object Windows.Controls.StackPanel
    $btns.Orientation = 'Horizontal'
    $btns.VerticalAlignment = 'Bottom'
    [Windows.Controls.Grid]::SetColumn($btns, 1)
    $sub.Children.Add($btns) | Out-Null

    $refs = @{ Card = $card; Title = $title; Size = $sizeTb; Meta = $meta
        Fill = $fill; Track = $track; ColFill = $bc1; ColTrack = $bc2; Btns = @{} }

    # ---- 按钮 ----
    $t = $Task
    if ($Kind -in @('dl', 'paused')) {
        $bPause = New-Btn -Text (Get-UiText '暂停')
        $bPause.Add_Click({ param($sender, $event) Start-DownloadToggle $sender })
        $bPause.Tag = $t.gid
        $bPause.IsEnabled = -not $script:downloadActions.ContainsKey($t.gid)
        $btns.Children.Add($bPause) | Out-Null
        $refs.Btns.Pause = $bPause

        $bStop = New-Btn -Text (Get-UiText '取消下载') -Bg $brushes.track -Fg $brushes.warn -Border $brushes.warn -Tip (Get-UiText '取消任务，保留已下载文件')
        $bStop.Add_Click({ param($s, $e) Invoke-StopConfirm $s.Tag })
        $bStop.Tag = $t.gid
        $btns.Children.Add($bStop) | Out-Null

        $bDel = New-Btn -Text (Get-UiText '停止并删除') -Bg $brushes.track -Fg $brushes.danger -Border $brushes.danger -Tip (Get-UiText '停止任务并删除残留文件')
        $bDel.Add_Click({ param($s, $e) Invoke-DeleteConfirm $s.Tag })
        $bDel.Tag = $t.gid
        $btns.Children.Add($bDel) | Out-Null
    }
    elseif ($Kind -eq 'done') {
        $bOpen = New-Btn -Text (Get-UiText '打开文件夹') -Bg $brushes.track -Tip (Get-UiText '在资源管理器中打开')
        $bOpen.Add_Click({ param($s, $e) Open-TaskFolder $s.Tag })
        $bOpen.Tag = $t.gid
        $btns.Children.Add($bOpen) | Out-Null

        $st = "$($script:imported[$t.gid])"
        if ($st -eq 'done') {
            $bImp = New-Btn -Text (Get-UiText '已入库') -Bg $brushes.track -Fg $brushes.success -Border $brushes.success -Tip (Get-UiText '文件已导入媒体库')
            $bImp.IsEnabled = $false
        } elseif ($st -in @('running', 'queued')) {
            $bImp = New-Btn -Text $(if ($st -eq 'queued') { (Get-UiText '已排队') } else { (Get-UiText '入库中…') }) -Bg $brushes.track -Tip (Get-UiText '正在导入，进度看右下「日志」')
            $bImp.IsEnabled = $false
        } else {
            if ($st -eq 'failed') {
                $bImp = New-Btn -Text (Get-UiText '重新入库') -Bg $brushes.track -Fg $brushes.warn -Border $brushes.warn -Tip (Get-UiText '上次没导成功，点这里重试；原因看「日志」')
            } else {
                $bImp = New-Btn -Text (Get-UiText '入库') -Bg $brushes.track -Fg $brushes.success -Border $brushes.success -Tip (Get-UiText '导入内置媒体库，并按配置匹配字幕')
            }
            $bImp.Add_Click({ param($s, $e) Start-ImportTask $s.Tag })
        }
        $bImp.Tag = $t.gid
        $btns.Children.Add($bImp) | Out-Null

        if ($st -eq 'done') {
            $bDel = New-Btn -Text (Get-UiText '移除记录') -Bg $brushes.track -Tip (Get-UiText '该视频已入库，可到「媒体库」删除视频')
            $bDel.Add_Click({ param($s, $e) Remove-TaskRecord $s.Tag })
        } else {
            $bDel = New-Btn -Text (Get-UiText '删除') -Bg $brushes.track -Fg $brushes.danger -Border $brushes.danger -Tip (Get-UiText '删除文件并从列表移除')
            $bDel.Add_Click({ param($s, $e) Invoke-DeleteConfirm $s.Tag })
        }
        $bDel.Tag = $t.gid
        $btns.Children.Add($bDel) | Out-Null
    }
    else {
        if ($Kind -eq 'failed') {
            $retry = New-Btn -Text (Get-UiText '重试') -Fg $brushes.accent -Tip (Get-UiText '在原文件夹重试，可用的下载进度会保留')
            $retry.Tag = $t.gid
            $retry.Add_Click({ param($sender, $event) Start-DownloadRetry $sender.Tag })
            [void]$btns.Children.Add($retry)
        }
        $bOpen = New-Btn -Text (Get-UiText '打开文件夹') -Bg $brushes.track -Tip (Get-UiText '在资源管理器中打开')
        $bOpen.Add_Click({ param($s, $e) Open-TaskFolder $s.Tag })
        $bOpen.Tag = $t.gid
        $btns.Children.Add($bOpen) | Out-Null

        $bDel = New-Btn -Text (Get-UiText '删除') -Bg $brushes.track -Fg $brushes.danger -Border $brushes.danger -Tip (Get-UiText '删除残留文件')
        $bDel.Add_Click({ param($s, $e) Invoke-DeleteConfirm $s.Tag })
        $bDel.Tag = $t.gid
        $btns.Children.Add($bDel) | Out-Null

        $bRm = New-Btn -Text (Get-UiText '移除记录') -Bg $brushes.track -Tip (Get-UiText '只从列表移除，不动文件')
        $bRm.Add_Click({ param($s, $e) Remove-TaskRecord $s.Tag })
        $bRm.Tag = $t.gid
        $btns.Children.Add($bRm) | Out-Null
    }

    $card.Child = $grid
    $card.Tag = $t.gid
    $refs.Row = $card
    $refs.ImportState = if ($Kind -eq 'done') { [string]$script:imported[$t.gid] } else { '' }
    $script:rowRefs[$t.gid] = $refs
    return $card
}

function Update-RowVisual {
    param($Task, [string]$Kind)

    $refs = $script:rowRefs[$Task.gid]
    if (-not $refs) { return }
    $name = Get-TaskName $Task
    $visual = @($name, $Task.status, $Task.totalLength, $Task.completedLength, $Task.downloadSpeed,
        $Task.connections, $Task.numSeeders, $Task.errorMessage, $Task.dir, @($Task.files).Count) -join "`n"
    if ($refs.Visual -ceq $visual) { return }
    $refs.Visual = $visual

    $total = [double]$Task.totalLength
    $done = [double]$Task.completedLength
    $spd = [double]$Task.downloadSpeed
    $pct = 0
    if ($total -gt 0) { $pct = [math]::Min(100, 100 * $done / $total) }

    $refs.Title.Text = $name
    $refs.Size.Text = if ($total -gt 0) { (Format-Size $total) } else { '' }

    if ($Kind -in @('dl', 'paused')) {
        $paused = $Task.status -eq 'paused'
        $pauseButton = $refs.Btns.Pause
        if ($pauseButton) {
            $caption = if ($paused) { (Get-UiText '继续') } else { (Get-UiText '暂停') }
            if ($null -eq $refs.Paused -or $refs.Paused -ne $paused) {
                $pauseButton.Content = $caption
                $pauseButton.Style = $win.FindResource($(if ($paused) { 'ResumeTaskBtn' } else { 'PauseTaskBtn' }))
                $pauseButton.ToolTip = if ($paused) { (Get-UiText '继续下载') } else { (Get-UiText '暂停下载') }
                $refs.Paused = $paused
            }
        }
        $refs.Fill.Background = if ($paused) { $brushes.accentAlt } else { $brushes.accent }
        $refs.Meta.Foreground = if ($paused) { $brushes.accentAlt } else { $brushes.textSub }
        if ($total -le 0) {
            $refs.ColFill.Width = [Windows.GridLength]::new(0, [Windows.GridUnitType]::Star)
            $refs.ColTrack.Width = [Windows.GridLength]::new(100, [Windows.GridUnitType]::Star)
            $refs.Meta.Text = if ($paused) { (Get-UiText '已暂停 · 资源大小未知') } else { (Get-UiText '正在获取资源信息…') }
            return
        }
        $w = [math]::Max(0.6, $pct)
        $refs.ColFill.Width = [Windows.GridLength]::new($w, [Windows.GridUnitType]::Star)
        $refs.ColTrack.Width = [Windows.GridLength]::new((100 - $w), [Windows.GridUnitType]::Star)

        if ($paused) {
            if ($Task.PSObject.Properties['numSeeders']) { $refs.Meta.Text = ((Get-UiText '已暂停 · {0} / {1} · {2}% · 做种 {3}') -f (Format-Size $done), (Format-Size $total), [math]::Round($pct, 1), [int]$Task.numSeeders) } else { $refs.Meta.Text = ((Get-UiText '已暂停 · {0} / {1} · {2}%') -f (Format-Size $done), (Format-Size $total), [math]::Round($pct, 1)) }
        } else {
            $eta = '--'
            if ($spd -gt 0) { $eta = Format-Eta (($total - $done) / $spd) }
            $seedTxt = ''
            if ($Task.PSObject.Properties['numSeeders']) { $seedTxt = (Get-UiText ' · 做种 ') + [int]$Task.numSeeders }
            $status = if ($Task.status -eq 'waiting') { (Get-UiText '等待下载') } else { (Get-UiText '下载中') }
            $refs.Meta.Text = $status + ((Get-UiText ' · {0}% · {1} / {2} · {3}/s · 剩余 {4} · 连接 {5}{6}') -f `
                [math]::Round($pct, 1), (Format-Size $done), (Format-Size $total),
                (Format-Size $spd), $eta, $Task.connections, $seedTxt)
        }
        return
    }

    $refs.ColFill.Width = [Windows.GridLength]::new(100, [Windows.GridUnitType]::Star)
    $refs.ColTrack.Width = [Windows.GridLength]::new(0, [Windows.GridUnitType]::Star)

    if ($Kind -eq 'done') {
        $refs.Fill.Background = $brushes.success
        $files = @($Task.files).Count
        $refs.Meta.Text = ((Get-UiText '已完成 · {0} 个文件 · {1}') -f $files, $Task.dir)
    } else {
        if ($Task.status -eq 'error') {
            $refs.Fill.Background = $brushes.danger
            $refs.Meta.Text = ((Get-UiText '失败 · ') + $Task.errorMessage)
        } else {
            $refs.Fill.Background = $brushes.dim
            $refs.Meta.Text = ((Get-UiText '已取消 · 保留 {0} / {1}') -f (Format-Size $done), (Format-Size $total))
        }
    }
}

$script:canceledDownloadsPath = Join-Path $ScriptDir 'canceled-downloads.json'
$script:canceledDownloads = @{}
try {
    if ([IO.File]::Exists($script:canceledDownloadsPath)) {
        $stored = [IO.File]::ReadAllText($script:canceledDownloadsPath, [Text.Encoding]::UTF8) | ConvertFrom-Json -ErrorAction Stop
        foreach ($entry in $stored.PSObject.Properties) {
            if ($entry.Name -match '^[a-f0-9]{16}$' -and $entry.Value.gid -eq $entry.Name) { $script:canceledDownloads[$entry.Name] = $entry.Value }
        }
    }
} catch { Set-UiNotice (Get-UiText '无法读取已取消下载记录') 'warn' }

function Add-CanceledDownloadRecord {
    param($Task)

    $script:canceledDownloads[$Task.gid] = [pscustomobject]@{
        gid = $Task.gid; status = 'removed'; dir = $Task.dir; infoHash = $Task.infoHash
        totalLength = $Task.totalLength; completedLength = $Task.completedLength
        bittorrent = @{ info = @{ name = $Task.bittorrent.info.name } }
        files = @(foreach ($file in $Task.files) { @{ path = $file.path; selected = $file.selected; length = $file.length } })
    }
    try {
        Write-AtomicJson -Path $script:canceledDownloadsPath -Value $script:canceledDownloads
        return $true
    } catch { return $false }
}

function Remove-DownloadHistory {
    param([string]$Gid)

    $archive = $script:canceledDownloads[$Gid]
    try { $null = Invoke-Aria2 -Config $cfg 'aria2.removeDownloadResult' @($Gid) }
    catch { if (!$archive -or $_.Exception.Message -notmatch '(?i)\bGID\s+[^\s]+\s+is not found') { throw } }
    if ($archive) {
        $script:canceledDownloads.Remove($Gid)
        try { Write-AtomicJson -Path $script:canceledDownloadsPath -Value $script:canceledDownloads }
        catch { $script:canceledDownloads[$Gid] = $archive; throw }
    }
    $script:lastAriaTasks = @($script:lastAriaTasks | Where-Object gid -ne $Gid)
}

# =====================================================================
#                          列表刷新
# =====================================================================
function Update-Panel {
    param($Panel, $Items, [string]$Kind)

    $signature = (@(foreach ($task in $Items) {
        if ($Kind -eq 'done') { "$($task.gid):$($script:imported[$task.gid])" } else { $task.gid }
    }) -join '|')
    if ([string]$Panel.Tag -ne $signature) {
        $wanted = @{}
        foreach ($task in $Items) {
            $wanted[$task.gid] = if ($Kind -eq 'done') { [string]$script:imported[$task.gid] } else { '' }
        }
        $existing = @{}
        for ($i = $Panel.Children.Count - 1; $i -ge 0; $i--) {
            $row = $Panel.Children[$i]
            $gid = [string]$row.Tag
            $refs = $script:rowRefs[$gid]
            $ownsRef = $refs -and [object]::ReferenceEquals($refs.Row, $row)
            if ($wanted.ContainsKey($gid) -and $ownsRef -and $refs.ImportState -eq $wanted[$gid]) {
                $existing[$gid] = $row
            } else {
                $Panel.Children.RemoveAt($i)
                if ($ownsRef) { $script:rowRefs.Remove($gid) }
            }
        }

        for ($i = 0; $i -lt $Items.Count; $i++) {
            $task = $Items[$i]
            $row = $existing[$task.gid]
            if (-not $row) { $row = New-Row $task $Kind }
            elseif ($i -lt $Panel.Children.Count -and [object]::ReferenceEquals($Panel.Children[$i], $row)) { continue }
            else { $Panel.Children.Remove($row) }
            $Panel.Children.Insert($i, $row)
        }
        if (-not $Items.Count) {
            $empty = switch ($Kind) {
                'dl' { New-EmptyCard 'Download' (Get-UiText '暂无下载任务') (Get-UiText '添加片源后，可以在这里看进度或暂停下载。') -FindMedia }
                'paused' { New-EmptyCard 'Stop' (Get-UiText '没有暂停的任务') (Get-UiText '暂停会保留任务和进度，可以在这里继续。') }
                'done' { New-EmptyCard 'Done' (Get-UiText '还没有已完成的任务') (Get-UiText '下载完成后，可以在这里打开文件夹或导入媒体库。') }
                'failed' { New-EmptyCard 'Stop' (Get-UiText '没有失败的任务') (Get-UiText '下载失败后，可以在这里查看原因和重试。') }
                default { New-EmptyCard 'Stop' (Get-UiText '没有取消的任务') (Get-UiText '取消的任务会显示在这里，已下载文件仍在原处。') }
            }
            [void]$Panel.Children.Add($empty)
        }
        $Panel.Tag = $signature
    }
    foreach ($task in $Items) { Update-RowVisual $task $Kind }
}

$script:rpcPoll = $null
$script:rpcRevision = 0
$script:restoreAriaOnPoll = $false
$script:hasTaskSnapshot = $false
$script:lastAriaTasks = @()
$script:downloadActions = @{}
$script:nextPipelineCheck = [datetime]::MinValue
$script:nextIdlePoll = [datetime]::MinValue

function Apply-DownloadSnapshot {
    param($Snapshot)

    $script:rpcOk = $Snapshot.Status -eq 'ok'
    $script:ariaIdle = $Snapshot.Status -eq 'idle'
    if ($Snapshot.Status -eq 'error') { Add-DesktopDiagnostic 'download.connection-error' -ThrottleSeconds 60 }
    $script:nextIdlePoll = if ($script:ariaIdle) { [datetime]::UtcNow.AddSeconds(3) } else { [datetime]::MinValue }
    $script:lastErr = [string]$Snapshot.Message
    if ($null -ne $Snapshot.PipelineRunning) { $script:pipelineRunning = $Snapshot.PipelineRunning }
    if ($script:rpcOk) { $script:lastAriaTasks = @($Snapshot.Tasks) }
    Update-TaskLists -AllRaw $script:lastAriaTasks
}

function Refresh-Ui {
    param([switch]$Sync, [switch]$Fresh)

    if ($Sync -or $Fresh) {
        $script:rpcRevision++
        $script:nextIdlePoll = [datetime]::MinValue
    }
    if ($Fresh) { $script:restoreAriaOnPoll = $true }
    if ($Sync) {
        $restore = $script:restoreAriaOnPoll
        $script:restoreAriaOnPoll = $false
        Apply-DownloadSnapshot (Read-DownloadSnapshot -Config $cfg -RestoreQueue:$restore)
        return
    }
    if ($script:rpcPoll -or [datetime]::UtcNow -lt $script:nextIdlePoll) { return }
    $checkPipeline = [datetime]::UtcNow -ge $script:nextPipelineCheck
    $body = @'
param($Core, [bool]$CheckPipeline, [bool]$RestoreQueue)
$ErrorActionPreference = 'Stop'
. $Core
$cfg = Load-Config
Read-DownloadSnapshot -Config $cfg -CheckPipeline:$CheckPipeline -RestoreQueue:$RestoreQueue
'@
    try {
        $script:rpcPoll = Start-UiWorker -Body $body -Arguments @{ Core = $LibScript; CheckPipeline = $checkPipeline; RestoreQueue = $script:restoreAriaOnPoll }
        $script:restoreAriaOnPoll = $false
        $script:rpcPoll.Revision = $script:rpcRevision
        $script:rpcPoll.CheckPipeline = $checkPipeline
        $downloadPollTimer.Start()
    } catch { Apply-DownloadSnapshot @{ Status = 'error'; Message = (Get-UiErrorMessage $_.Exception) } }
}

function Start-DownloadToggle {
    param($Button)

    $gid = [string]$Button.Tag
    $row = $script:rowRefs[$gid]
    if (-not $row -or $script:downloadActions.ContainsKey($gid)) { return }
    $method = if ($row.Paused) { 'aria2.unpause' } else { 'aria2.forcePause' }
    $body = @'
param($Core, $Method, $Gid)
$ErrorActionPreference = 'Stop'
. $Core
$cfg = Load-Config
$null = Invoke-Aria2 -Config $cfg $Method @($Gid)
'@
    try {
        $script:downloadActions[$gid] = Start-UiWorker -Body $body -Arguments @{ Core = $LibScript; Method = $method; Gid = $gid }
        $script:downloadActions[$gid].NextStatus = if ($row.Paused) { 'waiting' } else { 'paused' }
        $Button.IsEnabled = $false
        $downloadPollTimer.Start()
    } catch { Set-UiNotice ((Get-UiText '操作失败：') + (Get-UiErrorMessage $_.Exception)) 'danger' }
}

function Check-DownloadUpdates {
    Check-DownloadJob
    $refresh = $false
    foreach ($gid in @($script:downloadActions.Keys)) {
        $action = $script:downloadActions[$gid]
        if (-not $action.Handle.IsCompleted) { continue }
        $script:downloadActions.Remove($gid)
        $row = $script:rowRefs[$gid]
        try {
            $null = Receive-UiWorker $action
            $task = $script:lastAriaTasks | Where-Object gid -eq $gid | Select-Object -First 1
            if ($row.Btns.Pause -and $task -and $task.status -in @('active', 'waiting', 'paused')) {
                $task.status = $action.NextStatus
                Update-TaskLists -AllRaw $script:lastAriaTasks
                Set-UiNotice (Get-UiText $(if ($action.NextStatus -eq 'paused') { '已暂停，可在「已暂停」继续' } else { '已继续下载' })) 'success'
            }
            $refresh = $true
        }
        catch { Set-UiNotice ((Get-UiText '操作失败：') + (Get-UiErrorMessage $_.Exception)) 'danger' }
        finally { if ($row.Btns.Pause) { $row.Btns.Pause.IsEnabled = $true } }
    }
    if ($refresh) { Refresh-Ui -Fresh }

    if ($script:rpcPoll -and $script:rpcPoll.Handle.IsCompleted) {
        $job = $script:rpcPoll
        $script:rpcPoll = $null
        try { $snapshot = Receive-UiWorker $job | Select-Object -First 1 }
        catch { $snapshot = @{ Status = 'error'; Message = (Get-UiErrorMessage $_.Exception) } }
        if ($job.CheckPipeline -and $null -ne $snapshot.PipelineRunning) {
            $script:pipelineRunning = $snapshot.PipelineRunning
            $script:nextPipelineCheck = [datetime]::UtcNow.AddSeconds(15)
        }
        if ($job.Revision -eq $script:rpcRevision) { Apply-DownloadSnapshot $snapshot }
        else { Refresh-Ui }
    }
    if (-not $script:rpcPoll -and -not $script:downloadActions.Count -and -not $script:downloadJob) { $downloadPollTimer.Stop() }
}

$downloadPollTimer = [Windows.Threading.DispatcherTimer]::new()
$downloadPollTimer.Interval = [timespan]::FromMilliseconds(120)
$downloadPollTimer.Add_Tick({ Check-DownloadUpdates })
$win.Add_Closed({
    $downloadPollTimer.Stop()
    foreach ($job in @($script:downloadActions.Values) + @($script:rpcPoll)) {
        if ($job -and $job.Handle.IsCompleted) { $job.PS.Dispose() }
        elseif ($job) { [void]$job.PS.BeginStop($null, $null) }
    }
})

function Update-TaskLists {
    param([object[]]$AllRaw)
    if ($script:rpcOk -and -not $script:hasTaskSnapshot) {
        $script:hasTaskSnapshot = $true
        foreach ($task in $AllRaw) {
            if ($task.status -eq 'complete' -and -not $script:imported.ContainsKey($task.gid)) {
                $script:imported[$task.gid] = 'preexisting'
            }
        }
    }

    # [METADATA] 是磁力解析元数据时的临时任务，出结果后会被真正的下载任务接管；
    # 停止/失败之后剩下的那条记录只是垃圾，不显示也不占列表
    $visibleIds = @{}
    $all = @($allRaw | Where-Object {
            -not ($_.followedBy -and $_.status -eq 'complete')
        })
    foreach ($task in $all) { if ($task.gid) { $visibleIds[$task.gid] = $true } }
    $all += @($script:canceledDownloads.Values | Where-Object { !$visibleIds.ContainsKey($_.gid) })

    $dl = @($all | Where-Object { $_.status -in @('active', 'waiting') } |
        Sort-Object { if ($_.status -eq 'active') { 0 } else { 1 } }, @{ Expression = { [double]$_.totalLength }; Descending = $true })
    $paused = @($all | Where-Object status -eq 'paused')
    $done = @($all | Where-Object { $_.status -eq 'complete' -and -not $_.followedBy -and [double]$_.totalLength -gt 0 } |
        Sort-Object @{ Expression = { [double]$_.completedLength }; Descending = $true })
    $failed = @($all | Where-Object status -eq 'error' |
        Sort-Object @{ Expression = { [double]$_.completedLength }; Descending = $true })
    $stop = @($all | Where-Object status -eq 'removed' |
        Sort-Object @{ Expression = { [double]$_.completedLength }; Descending = $true })

    Update-Panel $ui.PanelDl $dl 'dl'
    Update-Panel $ui.PanelPaused $paused 'paused'
    Update-Panel $ui.PanelDone $done 'done'
    Update-Panel $ui.PanelFailed $failed 'failed'
    Update-Panel $ui.PanelStop $stop 'stop'

    # 统计
    $ui.StatDlCount.Text = "$($dl.Count)"
    $spdSum = 0
    foreach ($d in $dl) { $spdSum += [double]$d.downloadSpeed }
    $ui.StatDlSpeed.Text = (Format-Size $spdSum) + '/s'

    $ui.StatDoneCount.Text = "$($done.Count)"
    $doneSize = 0
    foreach ($d in $done) { $doneSize += [double]$d.completedLength }
    $ui.StatDoneSize.Text = Format-Size $doneSize

    $ui.TabDl.Content = $(if ($script:uiLanguage -eq 'en') { "Downloading $($dl.Count)" } else { "正在下载 $($dl.Count)" })
    $ui.TabDone.Content = $(if ($script:uiLanguage -eq 'en') { "Completed $($done.Count)" } else { "已完成 $($done.Count)" })
    $ui.TabPaused.Content = (Get-UiText '已暂停') + ' ' + $paused.Count
    $ui.TabFailed.Content = (Get-UiText '下载失败') + ' ' + $failed.Count
    $ui.TabStop.Content = (Get-UiText '已取消') + ' ' + $stop.Count

    # 自动入库：勾选了就自动处理已完成的任务
    if ($script:rpcOk -and $ui.AutoImport.IsChecked -eq $true -and -not $script:imp -and -not $script:subt -and -not $script:pipelineRunning) {
        foreach ($d in $done) {
            $stD = "$($script:imported[$d.gid])"
            if ($script:pendingConfirm -eq 'delete' -and $script:pendingTarget -eq $d.gid) { continue }
            if (-not $stD) { Start-ImportTask -Gid $d.gid -Silent; break }
        }
    }

    # RPC 状态
    if ($script:rpcOk) {
        $ui.RpcDot.Fill = $brushes.success
        $ui.RpcText.Text = ($(if ($script:uiLanguage -eq 'en') { "aria2 connected · port " } else { "已连接 aria2 · 端口 " }) + (Get-AriaPort -Config $cfg))
    } elseif ($script:ariaIdle) {
        $ui.RpcDot.Fill = $brushes.dim
        $ui.RpcText.Text = if ($AllRaw.Count) { (Get-UiText '下载引擎离线 · 显示上次任务') } else { (Get-UiText '下载引擎待机 · 添加任务时启动') }
    } else {
        $ui.RpcDot.Fill = $brushes.danger
        $ui.RpcText.Text = if ($AllRaw.Count) { (Get-UiText '下载引擎未响应 · 显示上次任务') } else { (Get-UiText '下载引擎未响应，可刷新重试') }
    }
    $ui.RpcText.ToolTip = $script:lastErr
    Update-CookieUi
    if ((Get-Date) -lt $script:noticeUntil) { return }
    if ($script:imp) {
        $ui.FooterNote.Text = (Get-UiText '正在入库…  点右下「日志」看进度')
        $ui.FooterNote.Foreground = $brushes.accent
    } elseif ($script:pipelineRunning) {
        $ui.FooterNote.Text = (Get-UiText '! 一键追剧 正在运行 · 删除或结束任务会打断它 · ') + (Get-Date -Format 'HH:mm:ss')
        $ui.FooterNote.Foreground = $brushes.warn
    } else {
        $ui.FooterNote.Text = (Get-UiText '更新于 ') + (Get-Date -Format 'HH:mm:ss') + (Get-UiText '   ·   F5 刷新')
        $ui.FooterNote.Foreground = $brushes.textSub
    }
}

function Get-TaskByGid {
    param([string]$Gid)
    try { return (Invoke-Aria2 -Config $cfg 'aria2.tellStatus' @($Gid)) }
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
            Invoke-Aria2 -Config $cfg 'aria2.forceRemove' @($Gid) | Out-Null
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
        $task = Resolve-AriaTask -Config $cfg -Task $task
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
        $root = Get-AriaTaskDownloadRoot -Config $cfg -Task $beforeStop
        $diskBefore = Get-FolderDiskFreeSpace -Folder $root
        if ($wasRunning) {
            $null = Add-CanceledDownloadRecord $beforeStop
            $stopFailure = $null
            try { Invoke-Aria2 -Config $cfg 'aria2.forceRemove' @($taskId) | Out-Null }
            catch { $stopFailure = $_ }
            for ($i = 0; $i -lt 20; $i++) {
                try { $task = Invoke-Aria2 -Config $cfg 'aria2.tellStatus' @($taskId) }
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
            $child = Resolve-AriaTask -Config $cfg -Task $task
            Invoke-DeleteTask $child.gid
            return
        }
        $number = Remove-DownloadFiles -Task $task -Root $root -PreviousTask $beforeStop -OtherTasks @(Get-AriaTasks -Config $cfg)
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
        $t = Resolve-AriaTask -Config $cfg -Task $t
        $root = Get-AriaTaskDownloadRoot -Config $cfg -Task $t
        $paths = @(Get-AriaFilePaths -Task $t -Root $root)
    }
    catch { Set-UiNotice ((Get-UiText '无法打开下载目录：') + (Get-UiErrorMessage $_.Exception)) 'danger'; return }
    $target = $null
    if ($paths.Count -gt 0) { $target = Split-Path $paths[0] -Parent }
    if (-not $target -or -not (Test-Path -LiteralPath $target)) { $target = if ($t.dir) { $t.dir } else { $root } }
    if ($target -and (Test-Path -LiteralPath $target)) { Start-Process explorer.exe -ArgumentList "`"$target`"" }
}

# ---- 确认框 ----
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
    try { $t = Resolve-AriaTask -Config $cfg -Task $t } catch {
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

function Start-Download {
    param($Item)
    if (-not $Item -or $script:downloadJob) { return }
    $body = @'
param($Item, [string]$Lib, [string]$DownloadDirectory)
$ErrorActionPreference = 'Stop'
. $Lib
$cfg = Load-Config
Start-AriaEngine -Config $cfg -Directory $DownloadDirectory -Executable $cfg.aria2c
$existing = @(Get-AriaTasks -Config $cfg | Where-Object { $_.infoHash -eq $Item.Hash -and $_.status -notin @('removed', 'error') })
if ($existing.Count) { return [pscustomobject]@{ Already = $true; Status = $existing[0].status } }
$magnet = New-Magnet $Item
$options = @{ dir = $DownloadDirectory; 'seed-time' = '0' }
$gid = Invoke-Aria2 -Config $cfg 'aria2.addUri' @(@($magnet), $options)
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
        Add-DesktopDiagnostic 'download.action-error' -ThrottleSeconds 20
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
[pscustomobject]@{ Gid = (Restart-AriaDownload -Config $cfg -Gid $Gid) }
'@
    try {
        $script:downloadJob = Start-UiWorker -Body $body -Arguments @{ Core = $LibScript; Gid = $Gid }
        $script:downloadJob.Retry = $true
        $downloadPollTimer.Start()
        Set-UiNotice (Get-UiText '正在重试下载…') 'accent'
    } catch { Set-UiNotice ((Get-UiText '重试下载失败：') + (Get-UiErrorMessage $_.Exception)) 'danger' }
}
