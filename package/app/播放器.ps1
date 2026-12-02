# =====================================================================
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Text;
public class MpvWin {
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr p, EnumProc cb, IntPtr l);
    [DllImport("user32.dll")] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr a, int x, int y, int cx, int cy, uint f);
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int key);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr hwnd, uint flags);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool InvalidateRect(IntPtr hwnd, IntPtr rect, bool erase);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, IntPtr processId);
    [DllImport("user32.dll")] static extern bool GetGUIThreadInfo(uint threadId, ref GUIINFO info);
    [DllImport("user32.dll")] static extern bool IsChild(IntPtr parent, IntPtr child);
    [StructLayout(LayoutKind.Sequential)]
    struct GUIINFO {
        public int Size, Flags;
        public IntPtr Active, Focus, Capture, MenuOwner, MoveSize, Caret;
        public RECT CaretRect;
    }
    public static bool HasNativeFocus(IntPtr panel) {
        IntPtr foreground = GetForegroundWindow();
        if (foreground == IntPtr.Zero || !IsChild(foreground, panel)) return false;
        var info = new GUIINFO { Size = Marshal.SizeOf(typeof(GUIINFO)) };
        return GetGUIThreadInfo(GetWindowThreadProcessId(foreground, IntPtr.Zero), ref info)
            && (info.Focus == panel || IsChild(panel, info.Focus));
    }
    public struct RECT { public int Left, Top, Right, Bottom; }
}
"@ -ErrorAction SilentlyContinue

Add-Type -Path (Join-Path $ScriptDir '播放器通信.cs')
Add-Type -Path (Join-Path $ScriptDir '播放器鼠标.cs')

function Find-MpvHwnd {
    param([IntPtr]$Parent)
    $script:foundHwnd = [IntPtr]::Zero
    $cb = [MpvWin+EnumProc]{ param($h, $l)
        $sb = New-Object System.Text.StringBuilder 128
        [void][MpvWin]::GetClassName($h, $sb, 128)
        if ($sb.ToString() -eq 'mpv') { $script:foundHwnd = $h; return $false }
        return $true
    }
    [void][MpvWin]::EnumChildWindows($Parent, $cb, [IntPtr]::Zero)
    return $script:foundHwnd
}

function Sync-MpvWindow {
    param([switch]$Force)
    if (-not $script:mpv) { return }
    try {
        if (-not [MpvWin]::IsWindow($script:mpv.MpvHwnd)) {
            $script:mpv.MpvHwnd = Find-MpvHwnd ([IntPtr]$script:mpv.Panel.Handle)
            if ($script:mpv.MpvHwnd -eq [IntPtr]::Zero) { return }
        }
        $cr = New-Object MpvWin+RECT
        [void][MpvWin]::GetClientRect([IntPtr]$script:mpv.Panel.Handle, [ref]$cr)
        $wd = $cr.Right - $cr.Left
        $ht = $cr.Bottom - $cr.Top
        if ($wd -le 0 -or $ht -le 0) { return }
        if (-not $Force -and $script:mpv.LastW -eq $wd -and $script:mpv.LastH -eq $ht) { return }
        # 跨进程调整视频子窗口，避免视频线程失去响应时卡住 WPF。
        if ([MpvWin]::SetWindowPos($script:mpv.MpvHwnd, [IntPtr]::Zero, 0, 0, $wd, $ht, 0x4016)) {
            $script:mpv.LastW = $wd
            $script:mpv.LastH = $ht
        }
        if ($Force) { [void][MpvWin]::InvalidateRect($script:mpv.MpvHwnd, [IntPtr]::Zero, $false) }
    } catch { }
}

#                        媒体库 + 内置播放器（mpv 嵌入）
# =====================================================================
$MpvExe = Find-DesktopExecutable -Name 'mpv.exe' -Configured $cfg.mpv_exe -ToolFolder 'mpv' `
    -Fallback (Join-Path $env:ProgramFiles 'MPV Player\mpv.exe')
$script:mpv = $null
$script:playerFull = $false
# ---------------- mpv 控制 ----------------
function Invoke-Mpv {
    param([string]$Json)
    if (-not $script:mpv -or $script:mpv.Proc.HasExited) { return $null }

    $pipe = [IO.Pipes.NamedPipeClientStream]::new('.', $script:mpv.Pipe, [IO.Pipes.PipeDirection]::InOut, [IO.Pipes.PipeOptions]::Asynchronous)
    try {
        $pipe.Connect(150)
        $encoding = [Text.UTF8Encoding]::new($false)
        $request = $Json | ConvertFrom-Json
        $request | Add-Member -NotePropertyName request_id -NotePropertyValue 1 -Force
        $writer = [IO.StreamWriter]::new($pipe, $encoding, 1024, $true)
        $reader = [IO.StreamReader]::new($pipe, $encoding, $false, 1024, $true)
        $writer.AutoFlush = $true
        $writer.WriteLine(($request | ConvertTo-Json -Compress -Depth 8))
        $watch = [Diagnostics.Stopwatch]::StartNew()
        while ($watch.ElapsedMilliseconds -lt 200) {
            $lineTask = $reader.ReadLineAsync()
            if (-not $lineTask.Wait([Math]::Max(1, 200 - [int]$watch.ElapsedMilliseconds)) -or -not $lineTask.Result) { return $null }
            $reply = $lineTask.Result | ConvertFrom-Json
            if ($reply.request_id -eq 1) {
                if ($reply.error -eq 'success' -and ($request.command[0] -eq 'seek' -or
                    ($request.command[0] -in @('cycle', 'set_property') -and $request.command[1] -eq 'pause'))) {
                    $script:mpv.Revision++
                    $script:mpv.NextStatus = [datetime]::MinValue
                }
                return $reply
            }
        }
    } catch {
        return $null
    } finally {
        $pipe.Dispose()
        if ($reader) { $reader.Dispose() }
        if ($writer) { try { $writer.Dispose() } catch { } }
    }
}

function Get-MpvProp {
    param([string]$Name)
    $r = Invoke-Mpv ('{"command":["get_property","' + $Name + '"]}')
    if ($r -and $r.error -eq 'success') { return $r.data }
    return $null
}

function Stop-Mpv {
    param([switch]$Finished, [switch]$SkipLibraryRefresh, [switch]$ForRecovery)
    $hadPlayback = [bool]$script:mpv
    if ($hadPlayback) { Save-ViewingStats }
    if (-not $ForRecovery) {
        Save-PlaybackCheckpoint -Playback $script:mpv -Final -Finished:$Finished
        if (-not $SkipLibraryRefresh -and $script:currentTab -eq 'lib' -and $script:mpv -and ($Finished -or $script:mpv.Completed)) {
            Show-NextLibraryEpisode -Path $script:mpv.File.FullName
        }
    }
    $playerStatusTimer.Stop()
    $playerControlsTimer.Stop()
    $playerVolumeTimer.Stop()
    $script:pendingVolume = $null
    Close-PlayerMenus
    Exit-PlayerFullscreen
    if ($script:mpv) {
        if ($script:mpv.Watchdog) { $script:mpv.Watchdog.Cancel() }
        $process = $script:mpv.Proc
        try {
            if (-not $process.HasExited) {
                $process.Kill()
            }
        } catch { }
        if ($script:mpv.Gestures) { $script:mpv.Gestures.Dispose() }
        $process.Dispose()
        $script:mpv = $null
    }
    if ($ui.VideoHost.Children.Count) {
        $hostControl = $ui.VideoHost.Children[0]
        $ui.VideoHost.Children.Clear()
        $hostControl.Dispose()
    }
    $ui.PlayerOverlay.Visibility = 'Collapsed'
    $script:playerPointerAnchor = $null
    Set-PlayerControlsVisible $false
    if ($hadPlayback -and -not $SkipLibraryRefresh) {
        if ($script:currentTab -eq 'lib') { Render-Library }
        elseif ($script:currentTab -eq 'profile') { Render-ViewingProfile }
    }
}

function Start-Play {
    param([string]$Path, [hashtable]$RecoveryState)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    $media = Get-Item -LiteralPath $Path -ErrorAction Stop
    $Path = $media.FullName
    $subFile = Get-SelectedSubtitlePath $media
    $subtitleMode = (Get-VideoSubtitleRecord $media).Mode
    $defaultSubtitle = $null
    if (-not $subFile -and (-not $subtitleMode -or $subtitleMode -eq 'bilingual')) {
        $bilingual = [IO.FileInfo]::new((Join-Path $media.DirectoryName ($media.BaseName + '.zh-Hans-en.srt')))
        if ($bilingual.Exists -and $bilingual.Length -gt 0) { $defaultSubtitle = $bilingual.FullName }
    }
    if (-not $MpvExe) {
        Add-DesktopDiagnostic 'player.start-error' -ThrottleSeconds 20
        $ui.FooterNote.Foreground = $brushes.danger
        $ui.FooterNote.Text = (Get-UiText '找不到 mpv：') + $MpvExe
        return
    }
    Stop-Mpv -SkipLibraryRefresh -ForRecovery:([bool]$RecoveryState)
    $resume = if ($RecoveryState) { [double]$RecoveryState.Position } else { Get-PlaybackResume -File $media }
    $volume = if ($RecoveryState) { [int]$RecoveryState.Vol } else { 80 }
    $speed = if ($RecoveryState) { [double]$RecoveryState.Speed } else { 1.0 }
    $paused = [bool]($RecoveryState -and $RecoveryState.Paused)
    $muted = [bool]($RecoveryState -and $RecoveryState.Muted)
    $showSubs = -not $RecoveryState -or [bool]$RecoveryState.ShowSubs
    $completed = [bool]($RecoveryState -and $RecoveryState.Completed)
    $replayingCompleted = if ($RecoveryState) { [bool]$RecoveryState.ReplayingCompleted } else { Test-PlaybackCompleted $media }

    Add-Type -AssemblyName WindowsFormsIntegration, System.Windows.Forms, System.Drawing -ErrorAction SilentlyContinue

    $wfHost = New-Object Windows.Forms.Integration.WindowsFormsHost
    $panel = New-Object System.Windows.Forms.Panel
    $panel.BackColor = [System.Drawing.Color]::Black
    $wfHost.Child = $panel
    $ui.VideoHost.Children.Clear()
    $ui.VideoHost.Children.Add($wfHost) | Out-Null

    $ui.PlayerOverlay.Visibility = 'Visible'
    Set-PlayerControlsVisible $true -Force
    $ui.PlayerTitle.Text = if ($completed) { $media.Name + (Get-UiText ' · 已完播') } else { $media.Name }
    $script:seekHold = [datetime]::MinValue
    Publish-PlayerTimeline -Position 0 -Duration 0 -SetSeek
    $win.UpdateLayout()

    $hwnd = 0
    try { $hwnd = $panel.Handle.ToInt64() } catch { }
    if ($hwnd -eq 0) { Stop-Mpv; Set-UiNotice (Get-UiText '无法创建播放窗口') 'danger'; return }

    $pipeName = 'kmpv-' + [guid]::NewGuid().ToString('N')
    $inputConfig = Join-Path $ScriptDir '播放输入.conf'
    $gestureScript = Join-Path $ScriptDir 'player-gestures.lua'
    $doubleClickTime = [Windows.Forms.SystemInformation]::DoubleClickTime
    $doubleClickSize = [Windows.Forms.SystemInformation]::DoubleClickSize
    $doubleClickX = [Math]::Max(8, [int][Math]::Ceiling($doubleClickSize.Width / 2))
    $doubleClickY = [Math]::Max(8, [int][Math]::Ceiling($doubleClickSize.Height / 2))
    $playerWindow = [Windows.Interop.WindowInteropHelper]::new($win).Handle
    $surfaceMouse = [PlayerSurfaceMouse]::TryStart([IntPtr]$hwnd, $playerWindow, $doubleClickTime, $doubleClickX, $doubleClickY)
    $argList = @(
        "--wid=$hwnd"
        "--input-ipc-server=\\.\pipe\$pipeName"
        '--no-terminal'
        '--osc=no'
        '--no-config'
        '--input-default-bindings=no'
        '--input-doubleclick-time=0'
        '--window-dragging=no'
        "--input-conf=`"$inputConfig`""
        '--force-window=yes'
        '--keep-open=yes'
        '--sub-auto=fuzzy'
        '--sub-font-size=48'
        '--sub-pos=100'
        '--sub-use-margins=yes'
        '--sub-margin-y=28'
        "--volume=$volume"
        '--volume-max=130'
        $(if ($RecoveryState) { '--hwdec=auto-copy' } else { '--hwdec=auto-safe' })
        '--input-vo-keyboard=no'
        '--no-osd-bar'
    )
    if (-not $surfaceMouse) {
        # 在 Windows 无法启用视频区域鼠标接收时，使用 mpv 的点击事件。
        $argList += @("--script=`"$gestureScript`"",
            "--script-opts=67gestures-time_ms=$doubleClickTime,67gestures-tolerance_x=$doubleClickX,67gestures-tolerance_y=$doubleClickY")
    }
    if ($paused) { $argList += '--pause=yes' }
    $startupSubtitle = if ($subFile) { $subFile } else { $defaultSubtitle }
    if ($startupSubtitle) { $argList += "--sub-file=`"$startupSubtitle`"" }
    if ($muted) { $argList += '--mute=yes' }
    if (-not $showSubs) { $argList += '--sub-visibility=no' }
    if ($speed -ne 1.0) { $argList += '--speed=' + $speed.ToString([Globalization.CultureInfo]::InvariantCulture) }
    if ($resume -ge 1) { $argList += '--start=' + $resume.ToString('0.##', [Globalization.CultureInfo]::InvariantCulture) }
    $argList += ('"' + $Path + '"')
    try {
        $proc = Start-Process -FilePath $MpvExe -ArgumentList $argList -PassThru -WindowStyle Hidden
    } catch {
        if ($surfaceMouse) { $surfaceMouse.Dispose() }
        Stop-Mpv
        Set-UiNotice ((Get-UiText '启动 mpv 失败：') + $_.Exception.Message) 'danger'
        return
    }
    $script:mpv = @{
        Proc = $proc; Pipe = $pipeName; Panel = $panel; Vol = $volume; Duration = 0.0
        MpvHwnd = [IntPtr]::Zero; LastW = 0; LastH = 0; File = $media
        Position = $null; SavedPosition = $resume; ResumePending = ($resume -ge 1)
        Completed = $completed; ReplayingCompleted = $replayingCompleted; MarkFailed = $false
        Paused = $paused; Muted = $muted; ShowSubs = $showSubs; Speed = $speed
        StatusTask = $null; Revision = 0; StatusRevision = 0; NextStatus = [datetime]::MinValue
        NextSave = $(if ($replayingCompleted) { [datetime]::MinValue } else { [datetime]::UtcNow.AddSeconds(8) })
        Foreground = (Test-PlayerForeground); LastReply = [datetime]::UtcNow; LastMotion = [datetime]::UtcNow
        ResumeCheckAt = [datetime]::MaxValue; ResumeCheckUntil = [datetime]::MinValue
        WaitingForFrame = $false; RecoveryUsed = [bool]$RecoveryState
        SubtitleTrackChecked = $false; LocalSubtitle = $subFile; DefaultSubtitle = $defaultSubtitle; SubtitleMode = $subtitleMode
        AppliedSubMargin = 28; TargetSubMargin = 28; NextSubLayout = [datetime]::MinValue
    }
    try { $script:mpv.Watchdog = [MpvStatus]::Watch($pipeName, $proc.Id) } catch { }
    $script:mpv.Gestures = if ($surfaceMouse) { $surfaceMouse } else { [MpvGestures]::new($pipeName) }
    $playerStatusTimer.Start()
    $playerControlsTimer.Start()
    if ($script:currentTab -eq 'lib') {
        $script:libFocusPath = $Path
        $script:libNext = $null
    }
    Update-PlayerButtons
    Update-PlayerOptions
    [void]$script:windowControls.Play.Focus()
    if ($RecoveryState) {
        Set-UiNotice ((Get-UiText '已恢复播放器：') + $media.Name) 'accent'
    } elseif ($resume -ge 1) {
        Set-UiNotice ((Get-UiText '从 {0} 继续播放：{1}') -f (Format-Tc $resume), $media.Name) 'accent'
    } else {
        Set-UiNotice ((Get-UiText '正在播放：') + $media.Name) 'accent'
    }
}

function Format-Tc {
    param([double]$Sec)
    if ($Sec -lt 0 -or [double]::IsNaN($Sec)) { return '00:00' }
    $t = [timespan]::FromSeconds($Sec)
    if ($t.TotalHours -ge 1) { return ('{0}:{1:D2}:{2:D2}' -f [int][math]::Floor($t.TotalHours), $t.Minutes, $t.Seconds) }
    return ('{0:D2}:{1:D2}' -f $t.Minutes, $t.Seconds)
}

function Test-PlayerForeground {
    if (-not $win.IsVisible -or $win.WindowState -eq 'Minimized') { return $false }
    $main = [Windows.Interop.WindowInteropHelper]::new($win).Handle
    $foreground = [MpvWin]::GetForegroundWindow()
    return ($main -ne [IntPtr]::Zero -and $foreground -ne [IntPtr]::Zero -and
        ($foreground -eq $main -or [MpvWin]::GetAncestor($foreground, 3) -eq $main))
}

function Start-PlayerResumeCheck {
    param([datetime]$Now = [datetime]::UtcNow)
    if (-not $script:mpv -or $script:mpv.RecoveryUsed) { return }
    $script:mpv.ResumeCheckAt = $Now.AddSeconds(4)
    $script:mpv.ResumeCheckUntil = $Now.AddSeconds(14)
    $script:mpv.LastMotion = $Now
    $script:mpv.NextStatus = [datetime]::MinValue
}

function Restore-StalledPlayer {
    $old = $script:mpv
    if (-not $old -or $old.RecoveryUsed) { return }
    $wasFull = $script:playerFull
    $position = if ($null -ne $old.Position) { $old.Position } else { $old.SavedPosition }
    # 恢复时沿用最后一次收到的进度，避免为失去响应的进程阻塞界面。
    $state = @{ Position = $position; Vol = $old.Vol; Speed = $old.Speed; Paused = $old.Paused
        Muted = $old.Muted; ShowSubs = $old.ShowSubs; Completed = $old.Completed; ReplayingCompleted = $old.ReplayingCompleted }
    if ($null -ne $old.PendingPause) { $state.Paused = $old.PendingPause }
    Start-Play -Path $old.File.FullName -RecoveryState $state
    if ($wasFull -and $script:mpv -and $script:mpv -ne $old) { Toggle-Full }
}

function Toggle-PlayerPause {
    if (-not $script:mpv) { return }
    Set-PlayerControlsVisible $true
    $paused = -not $script:mpv.Paused
    $value = $paused.ToString().ToLowerInvariant()
    $reply = Invoke-Mpv ('{"command":["set_property","pause",' + $value + ']}')
    if ($reply.error -eq 'success') {
        $script:mpv.Paused = $paused
        $script:mpv.PendingPause = $null
        Update-PlayerButtons
    } else {
        $script:mpv.PendingPause = $paused
        Start-PlayerResumeCheck
    }
    Update-Player
}

function Read-PlayerGestures {
    if (-not $script:mpv -or -not $script:mpv.Gestures) { return }
    while ($gesture = $script:mpv.Gestures.ReadNext()) {
        if ($gesture -eq 'double') { Toggle-Full }
        else { Toggle-PlayerPause }
        if (-not $script:mpv) { return }
    }
}

function Update-Player {
    $playback = $script:mpv
    if (-not $playback) { return }
    $now = [datetime]::UtcNow
    $foreground = Test-PlayerForeground
    if ($foreground -and -not $playback.Foreground) {
        $playback.LastReply = $now
        Start-PlayerResumeCheck -Now $now
        Sync-MpvWindow -Force
        Set-PlayerControlsVisible $true
    }
    $playback.Foreground = $foreground
    if ($playback.Proc.HasExited) {
        if (-not $foreground) { return }
        if (-not $playback.RecoveryUsed) { Restore-StalledPlayer } else {
            Stop-Mpv
            Set-UiNotice (Get-UiText '播放进程已退出，可从媒体库继续播放') 'warn'
        }
        return
    }
    if ($win.WindowState -ne 'Minimized') { Sync-MpvWindow }

    if ($playback.StatusTask) {
        if (-not $playback.StatusTask.IsCompleted) { return }
        $task = $playback.StatusTask
        $playback.StatusTask = $null
        if ($playback.StatusRevision -eq $playback.Revision -and $task.Status -eq 'RanToCompletion') {
            $state = @{}
            foreach ($line in $task.Result) {
                try {
                    $reply = ConvertFrom-Json -InputObject $line -ErrorAction Stop
                    if ($reply.error -eq 'success') { $state[[int]$reply.request_id] = $reply.data }
                } catch { }
            }
            if ($state.Count) {
                $playback.LastReply = $now
                Apply-PlayerSnapshot -State $state
            }
            if (-not $script:mpv) { return }
        }
    }
    if ($foreground -and -not $playback.RecoveryUsed -and $now -ge $playback.ResumeCheckAt -and $now -le $playback.ResumeCheckUntil) {
        $offline = ($now - $playback.LastReply).TotalSeconds -ge 4
        $stalled = -not $playback.Paused -and -not $playback.WaitingForFrame -and $playback.Duration -gt 0 -and
            ($now - $playback.LastMotion).TotalSeconds -ge 4
        if ($offline -or $stalled) { Restore-StalledPlayer; return }
    }
    if ($win.WindowState -ne 'Minimized' -and $playback.AppliedSubMargin -ne $playback.TargetSubMargin -and $now -ge $playback.NextSubLayout -and
        ($now - $playback.LastReply).TotalSeconds -lt 1.5) {
        $playback.NextSubLayout = $now.AddSeconds(1)
        $margin = $playback.TargetSubMargin
        $reply = Invoke-Mpv ('{"command":["set_property","sub-margin-y",' + $margin + ']}')
        if ($reply.error -eq 'success') { $playback.AppliedSubMargin = $margin }
    }
    if ($now -lt $playback.NextStatus) { return }
    $playback.NextStatus = $now.AddMilliseconds($(if ($foreground) { 360 } else { 750 }))
    $playback.StatusRevision = $playback.Revision
    $playback.StatusTask = [MpvStatus]::ReadAsync($playback.Pipe, $playback.Duration -le 0)
}

function Apply-PlayerSnapshot {
    param([hashtable]$State)

    Update-ViewingStats -Playback $script:mpv -State $State
    $tp = $State[1]
    $pa = $State[2]
    $script:mpv.WaitingForFrame = $State[5] -eq $true -or $State[6] -eq $true
    if ($null -ne $tp) {
        if ($null -eq $script:mpv.Position -or [Math]::Abs([double]$tp - [double]$script:mpv.Position) -gt 0.02) {
            $script:mpv.LastMotion = [datetime]::UtcNow
        }
        $script:mpv.Position = [double]$tp
        if ($tp -ge 1) { $script:mpv.ResumePending = $false }
    }
    if ($State[4] -gt 0) { $script:mpv.Duration = [double]$State[4] }
    $du = $script:mpv.Duration
    if ($du -gt 0 -and $State[3] -eq $true) {
        Stop-Mpv -Finished
        return
    }
    if ($du -gt 0 -and !$script:mpv.SubtitleTrackChecked) { Update-EmbeddedSubtitleStatus }
    Save-PlaybackCheckpoint -Playback $script:mpv

    if ($null -ne $tp -and $du -gt 0) {
        $hold = ((Get-Date) - $script:seekHold).TotalMilliseconds -lt 500
        $bar = if ($script:playerFull) { $script:fsControls } else { $script:windowControls }
        $capturing = $bar -and $bar.Seek.IsMouseCaptureWithin
        if (-not $hold -and -not $capturing) { Publish-PlayerTimeline -Position $tp -Duration $du -SetSeek }
    }
    if ($null -ne $pa -and $script:mpv.Paused -ne $pa) {
        $script:mpv.Paused = $pa
        Update-PlayerButtons
    }
    if ($null -ne $pa -and $pa -eq $script:mpv.PendingPause) { $script:mpv.PendingPause = $null }
}

$playerStatusTimer = [Windows.Threading.DispatcherTimer]::new()
$playerStatusTimer.Interval = [timespan]::FromMilliseconds(120)
$playerStatusTimer.Add_Tick({ Read-PlayerGestures; Update-Player })

# ---------------- 全屏播放器控件 ----------------
$script:fsBar = $null
$script:fsHeader = $null
$script:fullscreenWasMinimized = $false
$script:seekHold = [datetime]::MinValue

function New-FullscreenControlWindow {
    param([double]$Height)

    $w = [Windows.Window]::new()
    $w.WindowStyle = 'None'
    $w.ResizeMode = 'NoResize'
    $w.Topmost = $true
    $w.ShowInTaskbar = $false
    $w.AllowsTransparency = $true
    $w.Background = [Windows.Media.Brushes]::Transparent
    $w.Height = $Height
    $w.Owner = $win
    $w.Width = $win.ActualWidth
    $w.FontFamily = $win.FontFamily
    $w.FontSize = $win.FontSize
    $w.Foreground = $win.Foreground
    $w.UseLayoutRounding = $win.UseLayoutRounding
    $w.ShowActivated = $false
    $w.Add_PreviewKeyDown({ param($s, $e) if (Invoke-PlayerKey $e.Key) { $e.Handled = $true } })
    return $w
}

function New-FsBar {
    param($ScreenBounds)
    if ($script:fsBar) { return }

    $script:fsBarBounds = $ScreenBounds
    $script:fsControls = New-PlayerControls
    $script:fsBar = New-FullscreenControlWindow -Height $script:controlBarHeight
    $script:fsBar.Content = $script:fsControls.Root
    $script:fsHeader = New-FullscreenControlWindow -Height $script:playerHeaderHeight
    $ui.PlayerHeaderHost.Child = $null
    $script:fsHeader.Content = $ui.PlayerHeader
    Update-PlayerButtons
    Update-PlayerOptions
    Publish-PlayerTimeline -Position ([double]$script:mpv.Position) -Duration $script:mpv.Duration -SetSeek
}

function Position-FsBar {
    param($ScreenBounds)
    $dpi = [Windows.Media.VisualTreeHelper]::GetDpi($win)
    foreach ($overlay in @($script:fsHeader, $script:fsBar)) {
        if (-not $overlay -or -not $overlay.IsVisible) { continue }
        $height = [int][math]::Round($overlay.Height * $dpi.DpiScaleY)
        $y = if ($overlay -eq $script:fsHeader) { $ScreenBounds.Top } else { $ScreenBounds.Bottom - $height }
        $handle = [Windows.Interop.WindowInteropHelper]::new($overlay).Handle
        [void][MpvWin]::SetWindowPos($handle, [IntPtr](-1), $ScreenBounds.Left, $y, $ScreenBounds.Width, $height, 0x0050)
    }
}

function Close-FsBar {
    if (-not $script:fsBar -and -not $script:fsHeader) { return }
    Close-PlayerMenus
    if ($script:fsControls) { $script:fsControls.SeekPreview.IsOpen = $false }
    if ($script:fsHeader) {
        $script:fsHeader.Content = $null
        $ui.PlayerHeaderHost.Child = $ui.PlayerHeader
        try { $script:fsHeader.Close() } catch { }
    }
    if ($script:fsBar) { try { $script:fsBar.Close() } catch { } }
    $script:fsHeader = $null
    $script:fsBar = $null
    $script:fsControls = $null
}

function Toggle-Full {
    if (-not $script:mpv) { return }
    if ($script:playerFull) {
        Exit-PlayerFullscreen
        Sync-MpvWindow -Force
        return
    }

    Close-PlayerMenus
    $script:windowControls.SeekPreview.IsOpen = $false
    $mainHandle = [Windows.Interop.WindowInteropHelper]::new($win).Handle
    $screen = [Windows.Forms.Screen]::FromHandle($mainHandle).Bounds
    $script:preFull = @{
        Left = $win.Left; Top = $win.Top; Width = $win.Width; Height = $win.Height
        State = $win.WindowState; Topmost = $win.Topmost
    }
    if ($win.WindowState -ne 'Normal') {
        $bounds = $win.RestoreBounds
        $script:preFull.Left = $bounds.Left; $script:preFull.Top = $bounds.Top
        $script:preFull.Width = $bounds.Width; $script:preFull.Height = $bounds.Height
    }
    try {
        $script:playerFull = $true
        $ui.RowPlayerTitle.Height = [Windows.GridLength]::new(0)
        $ui.RowPlayerCtrl.Height = [Windows.GridLength]::new(0)
        $win.WindowState = 'Normal'
        $win.Topmost = $true
        if (-not [MpvWin]::SetWindowPos($mainHandle, [IntPtr](-1), $screen.Left, $screen.Top, $screen.Width, $screen.Height, 0x0040)) {
            throw (Get-UiText '无法调整全屏窗口')
        }
        $win.UpdateLayout()
        Sync-MpvWindow
        New-FsBar -ScreenBounds $screen
        Update-PlayerSubtitleMargin
        Set-PlayerControlsVisible $true -Force
    } catch {
        Exit-PlayerFullscreen
        Set-UiNotice ((Get-UiText '进入全屏失败：') + $_.Exception.Message) 'danger'
    }
}

function Exit-PlayerFullscreen {
    if (-not $script:playerFull) { return }
    $script:playerFull = $false
    $script:fullscreenWasMinimized = $false
    Close-FsBar
    Update-PlayerOptions
    $ui.RowPlayerTitle.Height = [Windows.GridLength]::new($script:playerHeaderHeight)
    if ($script:preFull) {
        $win.Topmost = $script:preFull.Topmost
        $win.Left = $script:preFull.Left
        $win.Top = $script:preFull.Top
        $win.Width = $script:preFull.Width
        $win.Height = $script:preFull.Height
        $win.WindowState = $script:preFull.State
        $script:preFull = $null
    }
    $win.UpdateLayout()
    Update-PlayerSubtitleMargin
    Set-PlayerControlsVisible $true -Force
}

$win.Add_StateChanged({
    if (-not $script:playerFull -or -not $script:fsBar) { return }
    if ($win.WindowState -eq 'Minimized') {
        $script:fullscreenWasMinimized = $true
        Set-PlayerControlsVisible $false -Force
    } elseif ($script:fullscreenWasMinimized) {
        $script:fullscreenWasMinimized = $false
        $bounds = $script:fsBarBounds
        $handle = [Windows.Interop.WindowInteropHelper]::new($win).Handle
        if (-not [MpvWin]::SetWindowPos($handle, [IntPtr](-1), $bounds.Left, $bounds.Top, $bounds.Width, $bounds.Height, 0x0040)) {
            Exit-PlayerFullscreen
            return
        }
        $win.UpdateLayout()
        Sync-MpvWindow -Force
        Update-PlayerSubtitleMargin
        Set-PlayerControlsVisible $true -Force
    }
})

function Seek-To {
    param($Slider = $script:windowControls.Seek)
    if (-not $script:mpv -or -not $Slider) { return }
    $duration = [double]$script:mpv.Duration
    if ($duration -le 0) {
        $duration = [double](Get-MpvProp 'duration')
        if ($duration -le 0) { return }
        $script:mpv.Duration = $duration
    }
    $position = $duration * ([double]$Slider.Value / 1000.0)
    $timeText = $position.ToString('0.###', [Globalization.CultureInfo]::InvariantCulture)
    $reply = Invoke-Mpv ('{"command":["seek",' + $timeText + ',"absolute+exact"]}')
    if (-not $reply -or $reply.error -ne 'success') { return }
    $script:mpv.ResumePending = $false
    $script:mpv.Position = $position
    $script:seekHold = Get-Date
    Publish-PlayerTimeline -Position $position -Duration $duration -SetSeek
}

function Update-SeekPreview {
    param($Bar, [double]$X, [switch]$Scrub)

    if (-not $script:mpv -or $script:mpv.Duration -le 0 -or $Bar.Seek.ActualWidth -le 14) { return }
    $track = $Bar.Seek.Template.FindName('PART_Track', $Bar.Seek)
    $halfThumb = $track.Thumb.ActualWidth / 2
    $relative = ($X - $halfThumb) / ($Bar.Seek.ActualWidth - 2 * $halfThumb)
    $position = [Math]::Max(0.0, [Math]::Min(1.0, $relative))
    $time = Format-Tc ($position * $script:mpv.Duration)
    $Bar.SeekPreviewTime.Text = $time
    $Bar.SeekPreview.HorizontalOffset = [Math]::Max(0, [Math]::Min($Bar.Seek.ActualWidth - 76, $X - 38))
    $Bar.SeekPreview.IsOpen = $true
    if ($Scrub) {
        $Bar.Seek.Value = $position * $Bar.Seek.Maximum
        $Bar.Elapsed.Text = $time
    }
}

function Get-SeekPointerX($Slider) {
    $cursor = [Windows.Forms.Cursor]::Position
    return $Slider.PointFromScreen([Windows.Point]::new($cursor.X, $cursor.Y)).X
}

function Enable-SeekInput {
    param($Bar)

    $slider = $Bar.Seek
    $slider.Tag = $Bar
    # Slider 自带的点按跳转会提前处理按下事件，进度条由这一组处理器统一接管。
    $slider.IsMoveToPointEnabled = $false
    $mouseDown = [Windows.Input.MouseButtonEventHandler]{
        param($sender, $event)
        if ($event.ChangedButton -ne 'Left' -or -not $script:mpv) { return }
        $event.Handled = $true
        if ($script:mpv.Duration -le 0) {
            $script:mpv.Duration = [double](Get-MpvProp 'duration')
            if ($script:mpv.Duration -le 0) { return }
        }
        $captured = $sender.CaptureMouse()
        Update-SeekPreview -Bar $sender.Tag -X (Get-SeekPointerX $sender) -Scrub
        if (-not $captured) { Seek-To -Slider $sender }
    }
    $slider.AddHandler([Windows.Input.Mouse]::PreviewMouseDownEvent, $mouseDown, $true)
    $slider.Add_PreviewMouseMove({
        param($sender, $event)
        Update-SeekPreview -Bar $sender.Tag -X (Get-SeekPointerX $sender) -Scrub:$sender.IsMouseCaptured
    })
    $mouseUp = [Windows.Input.MouseButtonEventHandler]{
        param($sender, $event)
        if ($event.ChangedButton -ne 'Left' -or -not $sender.IsMouseCaptured) { return }
        $event.Handled = $true
        try {
            Update-SeekPreview -Bar $sender.Tag -X (Get-SeekPointerX $sender) -Scrub
            Seek-To -Slider $sender
        } finally { $sender.ReleaseMouseCapture() }
    }
    $slider.AddHandler([Windows.Input.Mouse]::PreviewMouseUpEvent, $mouseUp, $true)
    $slider.Add_MouseLeave({ param($sender, $event) if (-not $sender.IsMouseCaptured) { $sender.Tag.SeekPreview.IsOpen = $false } })
    $slider.Add_LostMouseCapture({
        param($sender, $event)
        if (-not $sender.IsMouseOver) { $sender.Tag.SeekPreview.IsOpen = $false }
    })
    $slider.Add_PreviewKeyDown({
        param($sender, $event)
        if ($event.Key -notin @([Windows.Input.Key]::Home, [Windows.Input.Key]::End)) { return }
        $event.Handled = $true
        $sender.Value = if ($event.Key -eq [Windows.Input.Key]::Home) { $sender.Minimum } else { $sender.Maximum }
        Seek-To -Slider $sender
    })
}

function Invoke-PlayerKey {
    param([string]$Key)
    if (-not $script:mpv) { return $false }
    if ($script:subtitleDialogOpen -or (Test-PlayerMenuOpen)) { return $false }
    $bar = if ($script:playerFull) { $script:fsControls } else { $script:windowControls }
    $focus = [Windows.Input.Keyboard]::FocusedElement
    if ($Key -in @('Left', 'Right') -and $focus -eq $bar.Volume) { return $false }
    if ($Key -eq 'Space' -and $focus -in @($bar.Mute, $bar.Subtitles, $bar.Speed, $bar.Full)) { return $false }
    switch ($Key) {
        'Escape' { if ($script:playerFull) { Toggle-Full } else { Stop-Mpv } }
        { $_ -in @('F', 'F11') } { Toggle-Full }
        'Left' { Invoke-Mpv '{"command":["seek",-5,"relative+exact"]}' | Out-Null; Update-Player }
        'Right' { Invoke-Mpv '{"command":["seek",5,"relative+exact"]}' | Out-Null; Update-Player }
        { $_ -in @('Up', 'Down') } {
            $volume = if ($null -ne $script:pendingVolume) { $script:pendingVolume } else { $script:mpv.Vol }
            $delta = if ($Key -eq 'Up') { 5 } else { -5 }
            Request-PlayerVolume ($volume + $delta)
            Set-PlayerControlsVisible $true
        }
        'Space' { Toggle-PlayerPause }
        default { return $false }
    }
    return $true
}

$script:nativePlayerKeys = @{ 27 = 'Escape'; 70 = 'F'; 122 = 'F11'; 37 = 'Left'; 38 = 'Up'; 39 = 'Right'; 40 = 'Down'; 32 = 'Space' }
$script:pressedPlayerKeys = @{}
$playerKeyTimer = [Windows.Threading.DispatcherTimer]::new()
$playerKeyTimer.Interval = [timespan]::FromMilliseconds(40)
$playerKeyTimer.Add_Tick({
    if (-not $script:mpv -or -not [MpvWin]::HasNativeFocus([IntPtr]$script:mpv.Panel.Handle)) {
        $script:pressedPlayerKeys.Clear()
        return
    }
    foreach ($key in $script:nativePlayerKeys.Keys) {
        $pressed = [MpvWin]::GetAsyncKeyState($key) -lt 0
        if ($pressed -and -not $script:pressedPlayerKeys[$key]) {
            [void](Invoke-PlayerKey $script:nativePlayerKeys[$key])
        }
        $script:pressedPlayerKeys[$key] = $pressed
    }
})
$win.Add_Loaded({ $playerKeyTimer.Start() })
$win.Add_Closed({ $playerKeyTimer.Stop() })

$script:playerControlsVisible = $false
$script:playerControlsDeadline = [datetime]::MinValue
$script:playerPointerAnchor = $null

function Update-PlayerSubtitleMargin {
    if (-not $script:mpv) { return }
    $margin = 28
    if ($script:playerFull -and $ui.VideoHost.ActualHeight -gt 0) {
        # 全屏始终给底栏留出字幕距离，显隐底栏不会移动字幕。
        $safeSpace = $script:controlBarHeight + 12
        $margin = [int][Math]::Max(28, [Math]::Ceiling($safeSpace * 720 / $ui.VideoHost.ActualHeight))
    }
    if ($script:mpv.TargetSubMargin -ne $margin) {
        $script:mpv.TargetSubMargin = $margin
        $script:mpv.NextSubLayout = [datetime]::MinValue
    }
}

function Set-PlayerControlsVisible {
    param([bool]$Visible, [switch]$Force)

    if ($Visible) { $script:playerControlsDeadline = [datetime]::UtcNow.AddSeconds(5) }
    if (-not $Force -and $script:playerControlsVisible -eq $Visible) { return }
    $script:playerControlsVisible = $Visible
    if (-not $Visible) {
        Close-PlayerMenus
        foreach ($bar in (Get-PlayerControls)) { $bar.SeekPreview.IsOpen = $false }
    }
    if ($script:playerFull) {
        $overlays = @($script:fsHeader, $script:fsBar) | Where-Object { $_ }
        foreach ($overlay in $overlays) {
            if ($Visible -and -not $overlay.IsVisible) { $overlay.Show() }
            elseif (-not $Visible -and $overlay.Visibility -eq 'Visible') {
                if ($overlay.IsActive -and $win.WindowState -ne 'Minimized') { [void]$win.Activate() }
                $overlay.Hide()
            }
        }
        if ($Visible) { Position-FsBar -ScreenBounds $script:fsBarBounds }
    } else {
        # 底栏显隐时保留同样的空间，播放子窗口就不会被反复缩放。
        $ui.RowPlayerCtrl.Height = [Windows.GridLength]::new($script:controlBarHeight)
        $ui.PlayerControls.Visibility = if ($Visible) { 'Visible' } else { 'Hidden' }
    }
}

function Get-PlayerCursor {
    if (-not (Test-PlayerForeground)) { return $null }
    $cursor = [Windows.Forms.Cursor]::Position
    return $ui.PlayerOverlay.PointFromScreen([Windows.Point]::new($cursor.X, $cursor.Y))
}

function Update-PlayerControlsVisibility {
    if (-not $script:mpv -or $script:subtitleDialogOpen -or (Test-PlayerMenuOpen)) { return }
    $point = Get-PlayerCursor
    $width = $ui.PlayerOverlay.ActualWidth
    $height = $ui.PlayerOverlay.ActualHeight
    $inside = $null -ne $point -and $point.X -ge 0 -and $point.X -lt $width -and
        $point.Y -ge 0 -and $point.Y -lt $height
    $moved = $false
    if ($inside) {
        if ($null -eq $script:playerPointerAnchor) { $script:playerPointerAnchor = $point }
        elseif (($point - $script:playerPointerAnchor).LengthSquared -ge 64) {
            $moved = $true
            $script:playerPointerAnchor = $point
        }
    } else { $script:playerPointerAnchor = $null }
    $bar = if ($script:playerFull) { $script:fsControls } else { $script:windowControls }
    if ($null -ne $point -and $script:mpv.Paused) { Set-PlayerControlsVisible $true; return }
    if (-not $script:playerControlsVisible) {
        if ($inside -and ($moved -or $point.Y -ge $height - 24 -or ($script:playerFull -and $point.Y -lt 24))) {
            Set-PlayerControlsVisible $true
        }
        return
    }

    $capturing = $bar -and ($bar.Seek.IsMouseCaptureWithin -or $bar.Volume.IsMouseCaptureWithin)
    $hoverBar = $inside -and (($bar -and $bar.Root.IsMouseOver) -or ($script:playerFull -and $ui.PlayerHeader.IsMouseOver))
    if ($moved -or $hoverBar -or $capturing) {
        $script:playerControlsDeadline = [datetime]::UtcNow.AddSeconds(5)
    } elseif ([datetime]::UtcNow -ge $script:playerControlsDeadline) {
        Set-PlayerControlsVisible $false
    }
}

$playerControlsTimer = [Windows.Threading.DispatcherTimer]::new()
$playerControlsTimer.Interval = [timespan]::FromMilliseconds(100)
$playerControlsTimer.Add_Tick({ Update-PlayerControlsVisibility })


$script:playbackRates = @(2.0, 1.75, 1.5, 1.25, 1.0, 0.75, 0.5)
$script:controlBarHeight = 56
$script:playerHeaderHeight = $ui.RowPlayerTitle.Height.Value
$script:windowControls = $null
$script:fsControls = $null
$script:syncVolume = $false
$script:pendingVolume = $null
$script:controlsMarkup = (Read-DesktopMarkup (Join-Path $ScriptDir '播放控制条.xaml')).OuterXml

function Get-PlayerControls {
    if ($script:windowControls) { $script:windowControls }
    if ($script:fsControls) { $script:fsControls }
}

function Format-PlayerRate {
    param([double]$Rate)
    return $Rate.ToString('0.##', [Globalization.CultureInfo]::InvariantCulture) + '×'
}

function Test-PlayerMenuOpen {
    foreach ($bar in (Get-PlayerControls)) {
        if ($bar.SpeedPicker.IsOpen -or $bar.SubtitleMenu.IsOpen) { return $true }
    }
    return $false
}

function Close-PlayerMenus {
    foreach ($bar in (Get-PlayerControls)) {
        $bar.SpeedPicker.IsOpen = $false
        $bar.SubtitleMenu.IsOpen = $false
    }
}

function New-PlayerMenu {
    param($Root, $Button, [double]$Width)

    $menu = [Windows.Controls.ContextMenu]::new()
    $menu.Style = $Root.FindResource('PlayerMenu')
    $menu.MinWidth = $Width
    $menu.PlacementTarget = $Button
    $menu.ItemContainerStyle = $Root.FindResource('PlayerMenuItem')
    $menu.Add_Closed({ $script:playerControlsDeadline = [datetime]::UtcNow.AddSeconds(5) })
    $menu.Add_PreviewKeyDown({
        param($sender, $event)
        if ($event.Key -eq 'Escape') {
            $sender.IsOpen = $false
            $event.Handled = $true
        }
    })
    $Button.ContextMenu = $menu
    $Button.Add_Click({
        param($sender, $event)
        if (-not $script:mpv) { return }
        $open = -not $sender.ContextMenu.IsOpen
        Close-PlayerMenus
        if ($open) {
            Set-PlayerControlsVisible $true
            $sender.ContextMenu.IsOpen = $true
        }
    })
    return $menu
}

function Get-SubtitleTrackForMode {
    param([object[]]$Tracks, [string]$Mode)

    $candidates = @($Tracks | Where-Object { $_.type -eq 'sub' -and -not $_.forced })
    if ($Mode -eq 'original') {
        return $candidates | Where-Object { -not $_.external } |
            Sort-Object -Property @{ Expression = { [bool]$_.default }; Descending = $true }, id |
            Select-Object -First 1
    }
    $matching = foreach ($track in $candidates) {
        $lang = [string]$track.lang
        $title = [string]$track.title
        $stem = [IO.Path]::GetFileNameWithoutExtension([string]$track.'external-filename')
        $bilingual = $stem -match '(?i)(?:^|[. _-])(?:zh-hans-en|chs-eng|chi-eng|zho-eng|bilingual)$' -or
            $title -match '(?i)中英|简英|繁英|Chinese.*English|English.*Chinese|CHS.*ENG'
        $chinese = $lang -match '(?i)^(zh(?:[-_].*)?|chi|zho|cmn)$' -or
            $title -match '(?i)Simplified|Traditional|Mandarin|简中|簡中|简体|簡體|繁中|繁体|繁體|中文字幕' -or
            $stem -match '(?i)(?:^|[. _-])(?:zh(?:-hans|-hant|-cn|-tw)?|chi|zho|chs|cht)$'
        $english = $lang -match '(?i)^en(?:[-_].*)?$|^eng$' -or
            $title -match '(?i)\bEnglish\b' -or $stem -match '(?i)(?:^|[. _-])(?:en(?:-us|-gb)?|eng)$'
        if (($Mode -eq 'bilingual' -and $bilingual) -or
            ($Mode -eq 'zh' -and $chinese -and -not $bilingual) -or
            ($Mode -eq 'en' -and $english -and -not $bilingual -and -not $chinese)) { $track }
    }
    return $matching | Sort-Object -Property @{ Expression = { [bool]$_.external }; Descending = $true }, id |
        Select-Object -First 1
}

function Select-PlayerSubtitleMode {
    param([string]$Mode)

    if (-not $script:mpv) { return }
    $track = Get-SubtitleTrackForMode -Tracks @(Get-MpvProp 'track-list') -Mode $Mode
    if (-not $track) { return }
    $reply = Invoke-Mpv (@{ command = @('set_property', 'sid', $track.id) } | ConvertTo-Json -Compress)
    if ($reply.error -ne 'success') { return }
    $script:mpv.SubtitleMode = $Mode
    $script:mpv.LocalSubtitle = $null
    $visible = Invoke-Mpv '{"command":["set_property","sub-visibility",true]}'
    if ($visible.error -eq 'success') { $script:mpv.ShowSubs = $true }
    Set-VideoSubtitleRecord -File $script:mpv.File -Mode $Mode -LocalFile ''
    Save-VideoSubtitleStatus
    Update-PlayerOptions
}

function Update-EmbeddedSubtitleStatus {
    $playback = $script:mpv
    $playback.SubtitleTrackChecked = $true
    $path = $playback.File.FullName
    $inLibrary = $script:libraryIndex.ByPath -and $script:libraryIndex.ByPath.ContainsKey($path)
    if (-not $inLibrary -and -not $playback.DefaultSubtitle -and -not $playback.SubtitleMode) { return }
    $tracks = @(Get-MpvProp 'track-list')
    if (!$tracks.Count -or !$tracks[0]) { $playback.SubtitleTrackChecked = $false; return }
    if (-not $playback.LocalSubtitle) {
        $track = if ($playback.SubtitleMode -in $script:subtitleModeLabels.Keys) {
            Get-SubtitleTrackForMode -Tracks $tracks -Mode $playback.SubtitleMode
        } elseif ($playback.DefaultSubtitle) {
            $tracks | Where-Object { $_.type -eq 'sub' -and $_.external -and
                $_.'external-filename' -eq $playback.DefaultSubtitle } | Select-Object -First 1
        }
        if ($track -and -not $track.selected) {
            $null = Invoke-Mpv (@{ command = @('set_property', 'sid', $track.id) } | ConvertTo-Json -Compress)
        }
    }
    if (-not $inLibrary) { return }
    $embedded = [bool]($tracks | Where-Object { $_.type -eq 'sub' -and !$_.external -and !$_.forced } | Select-Object -First 1)
    if ((Get-VideoSubtitleRecord $playback.File).Embedded -ne $embedded) {
        Set-VideoSubtitleRecord -File $playback.File -Embedded $embedded
        Save-VideoSubtitleStatus
    }
}

function Set-PlayerLocalSubtitle {
    param([string]$Path)

    if (!$script:mpv -or ![IO.File]::Exists($Path) -or [IO.Path]::GetExtension($Path) -notin @('.srt','.ass','.ssa','.vtt','.sub','.idx')) { return $false }
    $file = [IO.FileInfo]::new($Path)
    if ($file.Length -le 0) { return $false }
    $reply = Invoke-Mpv (@{ command = @('sub-add', $file.FullName, 'select') } | ConvertTo-Json -Compress)
    if ($reply.error -ne 'success') { return $false }
    $visible = Invoke-Mpv '{"command":["set_property","sub-visibility",true]}'
    if ($visible.error -eq 'success') { $script:mpv.ShowSubs = $true }
    $script:mpv.LocalSubtitle = $file.FullName
    $script:mpv.SubtitleMode = ''
    Set-VideoSubtitleRecord -File $script:mpv.File -LocalFile $file.FullName -Mode ''
    Save-VideoSubtitleStatus
    Update-PlayerOptions
    return $true
}

function Select-PlayerLocalSubtitle {
    if (!$script:mpv) { return }
    Set-PlayerControlsVisible $true
    $owner = if ($script:playerFull -and $script:fsBar.IsVisible) { $script:fsBar } else { $win }
    $dialog = [Microsoft.Win32.OpenFileDialog]::new()
    $dialog.Title = Get-UiText '选择本地字幕'
    $dialog.Filter = (Get-UiText '字幕文件') + '|*.srt;*.ass;*.ssa;*.vtt;*.sub;*.idx'
    $dialog.InitialDirectory = if ($script:mpv.LocalSubtitle) { Split-Path -Parent $script:mpv.LocalSubtitle } else { $script:mpv.File.DirectoryName }
    $dialog.CheckFileExists = $true
    $script:subtitleDialogOpen = $true
    try {
        if ($dialog.ShowDialog($owner) -eq $true -and !(Set-PlayerLocalSubtitle $dialog.FileName)) {
            [void][Windows.MessageBox]::Show($owner, (Get-UiText '无法加载这个字幕文件'), (Get-UiText '字幕'))
        }
    } finally {
        $script:subtitleDialogOpen = $false
        if ($script:mpv) { Set-PlayerControlsVisible $true }
    }
}

function Get-PlayerSubtitleEntry {
    if (-not $script:mpv -or -not $script:libraryIndex.ByPath) { return }
    $entry = $script:libraryIndex.ByPath[$script:mpv.File.FullName].Entry
    if ($entry -and -not $entry.Linked -and ($null -eq $entry.Season -or $entry.Season -ge 0)) { return $entry }
}

function Retry-PlayerSubtitle {
    $entry = Get-PlayerSubtitleEntry
    if (-not $entry) { return }
    $params = @{ ShowDir=$entry.Dir.FullName; Category=$entry.Category
        VideoPaths=@($script:mpv.File.FullName); FromPlayer=$true }
    if ($null -ne $entry.Season) { $params.Season = $entry.Season }
    if ($script:mpv.SubtitleMode -in @('zh','bilingual','en')) { $params.SubtitleMode = $script:mpv.SubtitleMode }
    Start-SubTask @params
}

function Add-MatchedPlayerSubtitle {
    param([string]$Mode)
    $tags = switch ($Mode) {
        'zh' { 'zh-Hans' }; 'bilingual' { 'zh-Hans-en' }; 'en' { 'en' }
        default { 'zh-Hans-en'; 'zh-Hans' }
    }
    $file = $script:mpv.File
    foreach ($tag in $tags) {
        $path = Join-Path $file.DirectoryName ($file.BaseName + '.' + $tag + '.srt')
        if (-not [IO.File]::Exists($path)) { continue }
        $reply = Invoke-Mpv (@{command=@('sub-add',$path,'select')} | ConvertTo-Json -Compress)
        if ($reply.error -eq 'success') { return }
    }
}

function Get-PlayerSubtitleHint {
    param([object[]]$Tracks)
    $file = $script:mpv.File
    if ($script:subt -and $file.FullName -in $script:subt.VideoPaths) { return '正在查找字幕…' }
    $record = Get-VideoSubtitleRecord $file
    if ($record.Reason) { return [string]$record.Reason }
    if ($script:mpv.SubtitleMode -eq 'bilingual' -and
        -not (Get-SubtitleTrackForMode $Tracks 'bilingual') -and (Get-SubtitleTrackForMode $Tracks 'zh')) {
        return '已有中文字幕，仍缺中英双语'
    }
    if ($Tracks | Where-Object { $_.type -eq 'sub' -and -not $_.forced } | Select-Object -First 1) {
        return '可以切换下方可用字幕'
    }
    if (-not $cfg.subhd_cookie -and (Get-PlayerSubtitleEntry)) { return '字幕站需要更新登录 Cookie' }
    return '未检测到可用字幕'
}

function Open-PlayerSubtitleLogin {
    if (-not $script:mpv) { return }
    $script:cookiePlayback = @{ Player=$script:mpv; Full=$script:playerFull }
    if ($script:playerFull) { Toggle-Full }
    $ui.VideoHost.Visibility = 'Hidden'
    Show-CookiePanel
}

function New-PlayerControls {
    $root = [Windows.Markup.XamlReader]::Parse($script:controlsMarkup)
    $bar = @{ Root = $root; Rates = @{} }
    foreach ($name in @('Seek', 'SeekPreview', 'SeekPreviewTime', 'Elapsed', 'Duration', 'Play', 'PlayGlyph', 'Mute', 'VolumeGlyph', 'Volume',
        'VolumeText', 'Subtitles', 'Speed', 'SpeedLabel', 'Full', 'FullGlyph')) {
        $bar[$name] = $root.FindName($name)
    }
    Enable-SeekInput $bar
    $bar.Play.Add_Click({ Toggle-PlayerPause })
    $bar.Full.Add_Click({ Toggle-Full })
    $bar.Mute.Add_Click({ Switch-PlayerOption -Property 'mute' -State 'Muted' })
    $bar.SubtitleMenu = New-PlayerMenu -Root $root -Button $bar.Subtitles -Width 280
    $reasonItem = [Windows.Controls.MenuItem]::new()
    $reasonItem.Tag = 'subtitle-reason'
    $reasonItem.IsEnabled = $false
    [void]$bar.SubtitleMenu.Items.Add($reasonItem)
    $bar.SubtitleToggle = [Windows.Controls.MenuItem]::new()
    $bar.SubtitleToggle.Header = Get-UiText '开启字幕'
    $bar.SubtitleToggle.IsCheckable = $true
    $bar.SubtitleToggle.Add_Click({
        Close-PlayerMenus
        Switch-PlayerOption -Property 'sub-visibility' -State 'ShowSubs'
    })
    $choose = [Windows.Controls.MenuItem]::new()
    $choose.Header = Get-UiText '选择本地字幕…'
    $choose.Add_Click({ Close-PlayerMenus; Select-PlayerLocalSubtitle })
    [void]$bar.SubtitleMenu.Items.Add($bar.SubtitleToggle)
    foreach ($mode in $script:subtitleModeLabels.Keys) {
        $item = [Windows.Controls.MenuItem]::new()
        $item.Header = Get-UiText $script:subtitleModeLabels[$mode]
        $item.Tag = $mode
        $item.IsCheckable = $true
        [Windows.Controls.ToolTipService]::SetShowOnDisabled($item, $true)
        $item.Add_Click({
            param($sender, $event)
            Close-PlayerMenus
            Select-PlayerSubtitleMode -Mode $sender.Tag
        })
        [void]$bar.SubtitleMenu.Items.Add($item)
    }
    $bar.SubtitleMenu.Add_Opened({
        param($sender, $event)
        if (-not $script:mpv) { return }
        $tracks = @(Get-MpvProp 'track-list')
        $hint = Get-PlayerSubtitleHint $tracks
        foreach ($item in $sender.Items) {
            switch ($item.Tag) {
                'subtitle-reason' { $item.Header = Get-UiText $hint }
                'subtitle-retry' { $item.IsEnabled = [bool](Get-PlayerSubtitleEntry) -and -not ($script:subt -or $script:imp) }
            }
            if ($item.Tag -notin $script:subtitleModeLabels.Keys) { continue }
            $track = Get-SubtitleTrackForMode -Tracks $tracks -Mode $item.Tag
            $item.IsEnabled = [bool]$track
            $item.IsChecked = $track.selected -and (-not $script:mpv.SubtitleMode -or $script:mpv.SubtitleMode -eq $item.Tag)
            $label = Get-UiText $script:subtitleModeLabels[$item.Tag]
            $item.Header = if ($track) { $label } else { "$label · $(Get-UiText '未找到')" }
            $item.ToolTip = if (-not $track -and $item.Tag -ne 'original') { Get-UiText '可以在媒体库的「字幕设置」中查找字幕。' }
        }
    })
    [void]$bar.SubtitleMenu.Items.Add($choose)
    $retry = [Windows.Controls.MenuItem]::new()
    $retry.Tag = 'subtitle-retry'
    $retry.Header = Get-UiText '重试查找字幕'
    $retry.Add_Click({ Close-PlayerMenus; Retry-PlayerSubtitle })
    [void]$bar.SubtitleMenu.Items.Add($retry)
    $login = [Windows.Controls.MenuItem]::new()
    $login.Header = Get-UiText '字幕站登录'
    $login.Add_Click({ Close-PlayerMenus; Open-PlayerSubtitleLogin })
    [void]$bar.SubtitleMenu.Items.Add($login)
    $bar.Volume.ToolTip = (Get-UiText '音量') + ' (↑ / ↓)'
    $bar.Volume.Add_ValueChanged({
        param($sender, $change)
        if (-not $script:mpv -or $script:syncVolume) { return }
        Request-PlayerVolume -Volume ([int]$change.NewValue)
    })

    $bar.SpeedPicker = New-PlayerMenu -Root $root -Button $bar.Speed -Width 104
    foreach ($rate in $script:playbackRates) {
        $option = [Windows.Controls.MenuItem]::new()
        $option.Header = Format-PlayerRate $rate
        $option.IsCheckable = $true
        $option.Tag = [double]$rate
        $option.Add_Click({
            param($sender, $event)
            Close-PlayerMenus
            [void](Set-PlayerSpeed -Rate $sender.Tag)
        })
        $bar.Rates[[double]$rate] = $option
        [void]$bar.SpeedPicker.Items.Add($option)
    }
    return $bar
}

function Publish-PlayerTimeline {
    param([double]$Position, [double]$Duration, [switch]$SetSeek)

    $elapsedText = Format-Tc $Position
    $durationText = Format-Tc $Duration
    $value = if ($Duration -gt 0) { [math]::Max(0, [math]::Min(1000, 1000 * $Position / $Duration)) } else { 0 }
    foreach ($bar in (Get-PlayerControls)) {
        $bar.Elapsed.Text = $elapsedText
        $bar.Duration.Text = $durationText
        if ($SetSeek) { $bar.Seek.Value = $value }
    }
}

function Update-PlayerButtons {
    if (-not $script:mpv) { return }
    $playLabel = if ($script:mpv.Paused) { (Get-UiText '播放') } else { (Get-UiText '暂停') }
    $playIcon = if ($script:mpv.Paused) { 'PlayIcon' } else { 'PauseIcon' }
    foreach ($bar in (Get-PlayerControls)) {
        $bar.PlayGlyph.Data = $bar.Root.FindResource($playIcon)
        $bar.Play.ToolTip = $(if ($script:uiLanguage -eq 'en') { "${playLabel} (Space)" } else { "${playLabel}（空格）" })
        [Windows.Automation.AutomationProperties]::SetName($bar.Play, $playLabel)
    }
}

function Update-PlayerOptions {
    if (-not $script:mpv) { return }
    $volumeIcon = if ($script:mpv.Muted) { 'MuteIcon' } else { 'VolumeIcon' }
    $muteLabel = if ($script:mpv.Muted) { (Get-UiText '取消静音') } else { (Get-UiText '静音') }
    $fullIcon = if ($script:playerFull) { 'ExitFullIcon' } else { 'FullIcon' }
    $fullLabel = if ($script:playerFull) { (Get-UiText '退出全屏') } else { (Get-UiText '全屏') }
    $script:syncVolume = $true
    try {
        foreach ($bar in (Get-PlayerControls)) {
            $bar.Volume.Value = $script:mpv.Vol
            $bar.VolumeText.Text = "$($script:mpv.Vol)%"
            $bar.VolumeText.Opacity = if ($script:mpv.Muted) { 0.5 } else { 1 }
            $bar.VolumeGlyph.Data = $bar.Root.FindResource($volumeIcon)
            $bar.Mute.ToolTip = $muteLabel
            [Windows.Automation.AutomationProperties]::SetName($bar.Mute, $muteLabel)
            $bar.FullGlyph.Data = $bar.Root.FindResource($fullIcon)
            $bar.Full.ToolTip = "${fullLabel}（F11）"
            [Windows.Automation.AutomationProperties]::SetName($bar.Full, $fullLabel)
            $bar.Subtitles.Opacity = if ($script:mpv.ShowSubs) { 1 } else { 0.58 }
            $bar.SubtitleToggle.IsChecked = $script:mpv.ShowSubs
            $bar.Subtitles.ToolTip = if ($script:mpv.LocalSubtitle) { [IO.Path]::GetFileName($script:mpv.LocalSubtitle) } else { Get-UiText '字幕选项' }
            [Windows.Automation.AutomationProperties]::SetName($bar.Subtitles, (Get-UiText '字幕选项'))
            $label = Format-PlayerRate $script:mpv.Speed
            $bar.SpeedLabel.Text = if ($script:mpv.Speed -eq 1) { Get-UiText '倍速' } else { $label }
            [Windows.Automation.AutomationProperties]::SetName($bar.Speed, $(if ($script:uiLanguage -eq 'en') { "Speed $label, choose playback speed" } else { "倍速 $label，选择倍速" }))
            foreach ($rate in $script:playbackRates) { $bar.Rates[[double]$rate].IsChecked = ($rate -eq $script:mpv.Speed) }
        }
    } finally { $script:syncVolume = $false }
}

function Switch-PlayerOption {
    param([string]$Property, [string]$State)
    if (-not $script:mpv) { return }
    $value = -not $script:mpv[$State]
    $jsonValue = $value.ToString().ToLowerInvariant()
    $reply = Invoke-Mpv ('{"command":["set_property","' + $Property + '",' + $jsonValue + ']}')
    if ($reply.error -eq 'success') { $script:mpv[$State] = $value }
    Update-PlayerOptions
}

function Set-PlayerSpeed {
    param([double]$Rate)
    if (-not $script:mpv -or $Rate -notin $script:playbackRates) { return $false }
    $number = $Rate.ToString([Globalization.CultureInfo]::InvariantCulture)
    $reply = Invoke-Mpv ('{"command":["set_property","speed",' + $number + ']}')
    if ($reply.error -ne 'success') {
        Update-PlayerOptions
        return $false
    }
    $script:mpv.Speed = $Rate
    Update-PlayerOptions
    return $true
}

function Request-PlayerVolume {
    param([int]$Volume)

    $script:pendingVolume = [Math]::Max(0, [Math]::Min(130, $Volume))
    if (-not $playerVolumeTimer.IsEnabled) { $playerVolumeTimer.Start() }
}

$playerVolumeTimer = [Windows.Threading.DispatcherTimer]::new()
$playerVolumeTimer.Interval = [timespan]::FromMilliseconds(80)
$playerVolumeTimer.Add_Tick({
    $playerVolumeTimer.Stop()
    if (-not $script:mpv -or $null -eq $script:pendingVolume) { return }
    $value = $script:pendingVolume
    $script:pendingVolume = $null
    $reply = Invoke-Mpv ('{"command":["set_property","volume",' + $value + ']}')
    if ($reply.error -eq 'success') { $script:mpv.Vol = $value }
    Update-PlayerOptions
})

$script:windowControls = New-PlayerControls
$ui.PlayerControls.Child = $script:windowControls.Root

function Test-PlayerActive { return [bool]$script:mpv }

function Restore-PlayerAfterCookiePanel {
    if ($script:cookiePlayback) {
        $restoreFull = $script:mpv -eq $script:cookiePlayback.Player -and $script:cookiePlayback.Full
        $script:cookiePlayback = $null
        $ui.VideoHost.Visibility = 'Visible'
        if ($restoreFull -and -not $script:playerFull) { Toggle-Full }
    }
}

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
