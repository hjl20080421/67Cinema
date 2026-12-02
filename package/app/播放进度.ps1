$script:playbackProgressPath = Join-Path $ScriptDir 'playback-progress.json'
$script:playbackProgress = @{}
try {
    if ([IO.File]::Exists($script:playbackProgressPath)) {
        $stored = [IO.File]::ReadAllText($script:playbackProgressPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
        foreach ($entry in $stored.PSObject.Properties) { $script:playbackProgress[$entry.Name] = $entry.Value }
    }
} catch {
    Append-Log ($(if ($script:uiLanguage -eq 'en') { "`r`nCould not read playback progress: " } else { "`r`n读取播放进度失败：" }) + $_.Exception.Message + "`r`n")
}

function Get-PlaybackRecord {
    param([IO.FileInfo]$File)

    $saved = $script:playbackProgress[$File.FullName]
    if ($saved -and "$($saved.Length)" -eq "$($File.Length)" -and
        "$($saved.Modified)" -eq "$($File.LastWriteTimeUtc.Ticks)") { return $saved }
    return $null
}

function Test-WatchedThreshold {
    param([double]$Position, [double]$Duration)
    return $Duration -gt 0 -and $Position -ge ($Duration * 0.95)
}

function Test-PlaybackCompleted {
    param([IO.FileInfo]$File)

    $saved = Get-PlaybackRecord $File
    return ($saved -and $saved.Completed -eq $true)
}

function Get-PlaybackResume {
    param([IO.FileInfo]$File)

    $saved = Get-PlaybackRecord $File
    if (-not $saved -or $saved.Completed -eq $true) { return 0.0 }
    $position = 0.0
    if (-not [double]::TryParse([string]$saved.Seconds, [ref]$position) -or
        [double]::IsNaN($position) -or [double]::IsInfinity($position) -or $position -lt 1) { return 0.0 }
    return $position
}

function Write-PlaybackProgress {
    try {
        Write-AtomicJson -Path $script:playbackProgressPath -Value $script:playbackProgress
        return $true
    } catch {
        Append-Log ($(if ($script:uiLanguage -eq 'en') { "`r`nCould not save playback progress: " } else { "`r`n保存播放进度失败：" }) + $_.Exception.Message + "`r`n")
        return $false
    }
}

function Remove-PlaybackProgress {
    param([string[]]$Paths)

    $removed = @{}
    foreach ($path in $Paths) {
        if ($script:playbackProgress.ContainsKey($path)) {
            $removed[$path] = $script:playbackProgress[$path]
            $script:playbackProgress.Remove($path)
        }
    }
    if (-not $removed.Count -or (Write-PlaybackProgress)) { return $true }
    foreach ($path in $removed.Keys) { $script:playbackProgress[$path] = $removed[$path] }
    return $false
}

function Set-PlaybackRecord {
    param([IO.FileInfo]$File, [double]$Position, [double]$Duration, [switch]$Completed, [switch]$KeepLastPlayed)

    $path = $File.FullName
    $before = $script:playbackProgress[$path]
    $script:playbackProgress[$path] = @{
        Seconds = $(if ($Completed) { 0.0 } else { [math]::Round($Position, 2) })
        Duration = $Duration; Completed = [bool]$Completed
        Length = "$($File.Length)"; Modified = "$($File.LastWriteTimeUtc.Ticks)"
        LastPlayedUtc = $(if ($KeepLastPlayed) { $before.LastPlayedUtc } else { [datetime]::UtcNow.Ticks })
    }
    if (Write-PlaybackProgress) { return $true }
    if ($null -eq $before) { $script:playbackProgress.Remove($path) }
    else { $script:playbackProgress[$path] = $before }
    return $false
}

function Save-PlaybackCheckpoint {
    param([switch]$Final, [switch]$Finished)

    $playback = $script:mpv
    if (-not $playback -or $playback.Completed) { return }
    if ($Final -and -not $Finished -and -not $playback.Proc.HasExited) {
        $position = Get-MpvProp 'time-pos'
        if ($null -ne $position) { $playback.Position = [double]$position }
        if ($playback.Duration -le 0) { $playback.Duration = [double](Get-MpvProp 'duration') }
    }
    $position = $playback.Position
    $now = [datetime]::UtcNow
    $completed = $Finished -or (Test-WatchedThreshold -Position $position -Duration $playback.Duration)
    if (-not $Final -and $now -lt $playback.NextSave -and (-not $completed -or $playback.MarkFailed)) { return }
    $file = $playback.File
    if ($completed) {
        $playback.NextSave = $now.AddSeconds(8)
        if (Set-PlaybackRecord -File $file -Duration $playback.Duration -Completed) {
            $playback.Completed = $true
            $ui.PlayerTitle.Text = $file.Name + (Get-UiText ' · 已完播')
        } else { $playback.MarkFailed = $true }
        return
    }

    if ($null -eq $position -or [double]::IsNaN($position) -or
        [double]::IsInfinity($position) -or $position -lt 0 -or $playback.ResumePending) { return }
    $replaceCompleted = $playback.ReplayingCompleted -and (Test-PlaybackCompleted $file)
    if ($replaceCompleted -and $playback.Duration -le 0) { return }
    $playback.NextSave = $now.AddSeconds(8)
    if ($position -lt 1 -and -not $playback.ReplayingCompleted) {
        if (Remove-PlaybackProgress -Paths @($file.FullName)) { $playback.SavedPosition = 0.0 }
        return
    }
    $position = [math]::Round([double]$position, 2)
    if ($position -eq $playback.SavedPosition -and -not $replaceCompleted) { return }
    if (Set-PlaybackRecord -File $file -Position $position -Duration $playback.Duration) {
        $playback.SavedPosition = $position
    }
}

function Set-LibraryPlaybackButton {
    param($Button, [IO.FileInfo]$File)

    $record = Get-PlaybackRecord $File
    if ($record.Completed -eq $true) {
        $Button.Content = (Get-UiText '已完播')
        $Button.ToolTip = (Get-UiText '从头重播')
        $Button.Style = $win.FindResource('WatchedBtn')
        return
    }
    $resume = Get-PlaybackResume -File $File
    $Button.Style = $win.FindResource('PrimaryBtn')
    $Button.ToolTip = $null
    $Button.Content = if ($resume -ge 1 -or ($record -and $record.Duration -gt 0)) {
        (Get-UiText '续播 ') + (Format-Tc $resume)
    } else { Get-UiText '播放' }
}

$script:durationQueue = [ordered]@{}
$script:durationChecked = @{}
$script:durationJob = $null

function Request-LegacyPlaybackDuration {
    param([IO.FileInfo]$File, $Button)

    $record = Get-PlaybackRecord $File
    if (-not $record -or $record.Completed -or $record.Duration -gt 0 -or (Get-PlaybackResume $File) -lt 1) { return }
    $path = $File.FullName
    if ($script:durationJob -and $script:durationJob.Path -eq $path) {
        $script:durationJob.Button = $Button
        return
    }
    if ($script:durationChecked.ContainsKey($path) -or -not [IO.File]::Exists($MpvExe)) { return }
    $script:durationQueue[$path] = $Button
    $durationTimer.Start()
}

function Update-LegacyPlaybackDuration {
    if ($script:durationJob) {
        $job = $script:durationJob
        if (-not $job.Worker.Handle.IsCompleted) { return }
        $script:durationJob = $null
        try {
            $duration = [double](Receive-UiWorker $job.Worker | Select-Object -First 1)
            if ($duration -gt 0 -and [IO.File]::Exists($job.Path)) {
                $file = Get-Item -LiteralPath $job.Path
                $record = Get-PlaybackRecord $file
                $position = Get-PlaybackResume $file
                if ($record -and -not $record.Completed -and $record.Duration -le 0 -and $position -ge 1) {
                    $completed = Test-WatchedThreshold -Position $position -Duration $duration
                    if (Set-PlaybackRecord -File $file -Position $position -Duration $duration -Completed:$completed -KeepLastPlayed) {
                        Set-LibraryPlaybackButton -Button $job.Button -File $file
                    }
                }
            }
        } catch { }
    }
    if (-not $script:durationQueue.Count) { $durationTimer.Stop(); return }

    $path = @($script:durationQueue.Keys)[0]
    $button = $script:durationQueue[$path]
    $script:durationQueue.RemoveAt(0)
    $script:durationChecked[$path] = $true
    $body = @'
param([string]$MediaPath, [string]$Executable)
$ErrorActionPreference = 'Stop'
$log = Join-Path $env:TEMP ('kpsq-duration-' + [guid]::NewGuid().ToString('N') + '.log')
$process = $null
try {
    $argsList = @('--no-config', '--load-scripts=no', '--vo=null', '--ao=null', '--no-sub', '--frames=1',
        ('--log-file="' + $log + '"'), '--term-playing-msg=KPSQ-DURATION=${=duration}', '--', ('"' + $MediaPath + '"'))
    $process = Start-Process -FilePath $Executable -ArgumentList $argsList -WindowStyle Hidden -PassThru
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ($watch.ElapsedMilliseconds -lt 5000) {
        $exited = $process.WaitForExit(100)
        if ([IO.File]::Exists($log)) {
            try {
                $file = [IO.File]::Open($log, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
                $reader = [IO.StreamReader]::new($file)
                try {
                    $content = $reader.ReadToEnd()
                    if ($content -match '(?m)KPSQ-DURATION=(\d+(?:\.\d+)?)[ \t]*\r?$') {
                        return [double]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture)
                    }
                } finally { $reader.Dispose() }
            } catch [IO.IOException] { }
        }
        if ($exited) { return }
    }
} finally {
    if ($process) {
        try { if (-not $process.HasExited) { $process.Kill() } } catch { }
        $process.Dispose()
    }
    Remove-Item -LiteralPath $log -Force -ErrorAction SilentlyContinue
}
'@
    try {
        $worker = Start-UiWorker -Body $body -Arguments @{ MediaPath = $path; Executable = $MpvExe }
        $script:durationJob = @{ Path = $path; Button = $button; Worker = $worker }
    } catch { }
}

$durationTimer = [Windows.Threading.DispatcherTimer]::new()
$durationTimer.Interval = [timespan]::FromMilliseconds(150)
$durationTimer.Add_Tick({ Update-LegacyPlaybackDuration })
$win.Add_Closed({
    $durationTimer.Stop()
    if ($script:durationJob) {
        $worker = $script:durationJob.Worker
        if ($worker.Handle.IsCompleted) { $worker.PS.Dispose() }
        else { [void]$worker.PS.BeginStop($null, $null) }
    }
})

