Import-Module (Join-Path $PSScriptRoot 'PlaybackHistory.psm1') -Scope Local

function Initialize-PlaybackProgress {
    param([string]$Path)
    try { $script:playbackHistory = Open-PlaybackHistory -Path $Path }
    catch {
        $script:playbackHistory = Open-PlaybackHistory -Path $Path -IgnoreExisting
        Append-Log ($(if ($script:uiLanguage -eq 'en') { "`r`nCould not read playback progress: " } else { "`r`n读取播放进度失败：" }) + $_.Exception.Message + "`r`n")
    }
}

Initialize-PlaybackProgress -Path (Join-Path $ScriptDir 'playback-progress.json')

function Get-PlaybackRecord {
    param([IO.FileInfo]$File)
    Get-PlaybackHistoryRecord -History $script:playbackHistory -File $File
}

function Test-PlaybackCompleted {
    param([IO.FileInfo]$File)
    Test-PlaybackHistoryCompleted -History $script:playbackHistory -File $File
}

function Get-PlaybackResume {
    param([IO.FileInfo]$File)
    Get-PlaybackHistoryResume -History $script:playbackHistory -File $File
}

function Get-PlaybackProgressEntries {
    Get-PlaybackHistoryEntries -History $script:playbackHistory
}

function Write-PlaybackProgressError {
    param([Exception]$Failure)
    Add-DesktopDiagnostic 'player.progress-error' -ThrottleSeconds 60
    Append-Log ($(if ($script:uiLanguage -eq 'en') { "`r`nCould not save playback progress: " } else { "`r`n保存播放进度失败：" }) + $Failure.Message + "`r`n")
}

function Remove-PlaybackProgress {
    param([string[]]$Paths)
    try {
        Remove-PlaybackHistoryRecords -History $script:playbackHistory -Paths $Paths
        return $true
    } catch { Write-PlaybackProgressError $_.Exception; return $false }
}

function Set-PlaybackRecord {
    param([IO.FileInfo]$File, [double]$Position, [double]$Duration, [switch]$Completed, [switch]$KeepLastPlayed)
    try {
        Save-PlaybackHistoryRecord -History $script:playbackHistory @PSBoundParameters
        return $true
    } catch { Write-PlaybackProgressError $_.Exception; return $false }
}

function Save-PlaybackCheckpoint {
    param([hashtable]$Playback, [switch]$Final, [switch]$Finished)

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
