$script:viewingStatsPath = Join-Path $ScriptDir 'viewing-stats.json'
$script:viewingSeconds = @{}
$script:viewingStatsDirty = $false
$script:nextViewingWrite = [datetime]::UtcNow.AddSeconds(15)

try {
    if ([IO.File]::Exists($script:viewingStatsPath)) {
        $stats = [IO.File]::ReadAllText($script:viewingStatsPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
        foreach ($day in $stats.PSObject.Properties) {
            $value = $day.Value
            $date = [datetime]::MinValue
            if ([datetime]::TryParseExact($day.Name, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture,
                    [Globalization.DateTimeStyles]::None, [ref]$date) -and
                ($value -is [double] -or $value -is [long] -or $value -is [int]) -and
                $value -gt 0 -and $value -le 90000) {
                $script:viewingSeconds[$day.Name] = [double]$value
            }
        }
    }
} catch {
    Append-Log ("`r`n" + (Get-UiText '读取观影统计失败') + "`r`n")
}

function Save-ViewingStats {
    if (-not $script:viewingStatsDirty) { return }
    $script:nextViewingWrite = [datetime]::UtcNow.AddSeconds(15)
    try {
        Write-AtomicJson -Path $script:viewingStatsPath -Value $script:viewingSeconds
        $script:viewingStatsDirty = $false
    } catch { Append-Log ("`r`n" + (Get-UiText '保存观影统计失败') + "`r`n") }
}

function Get-ViewingDayKey([datetime]$Date) {
    $Date.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
}

function Add-ViewingDuration {
    param([double]$Seconds, [datetime]$EndUtc)

    $start = $EndUtc.AddSeconds(-$Seconds).ToLocalTime()
    $end = $EndUtc.ToLocalTime()
    $today = Get-ViewingDayKey $end
    if ($start.Date -ne $end.Date) {
        $before = [math]::Min($Seconds, [math]::Max(0, ($end.Date.ToUniversalTime() - $EndUtc.AddSeconds(-$Seconds)).TotalSeconds))
        $yesterday = Get-ViewingDayKey $start
        $script:viewingSeconds[$yesterday] = [double]$script:viewingSeconds[$yesterday] + $before
        $Seconds -= $before
    }
    if ($Seconds -gt 0) { $script:viewingSeconds[$today] = [double]$script:viewingSeconds[$today] + $Seconds }
    $script:viewingStatsDirty = $true
    if ($EndUtc -ge $script:nextViewingWrite) { Save-ViewingStats }
}

function Update-ViewingStats {
    param([hashtable]$Playback, [hashtable]$State, [datetime]$NowUtc = [datetime]::UtcNow)

    $previous = $Playback.ViewingSample
    $Playback.ViewingSample = $null
    if ($null -eq $State[1] -or $State[2] -ne $false -or $State[3] -eq $true -or
        $State[5] -eq $true -or $State[6] -eq $true -or $Playback.ResumePending) { return }
    $position = [double]$State[1]
    $speed = [double]$Playback.Speed
    if ($position -lt 0 -or [double]::IsNaN($position) -or [double]::IsInfinity($position) -or $speed -le 0) { return }
    $Playback.ViewingSample = @{ Position = $position; Utc = $NowUtc; Revision = $Playback.Revision; Speed = $speed }
    if (-not $previous -or $previous.Revision -ne $Playback.Revision -or $previous.Speed -ne $speed) { return }

    $elapsed = ($NowUtc - $previous.Utc).TotalSeconds
    $played = ($position - $previous.Position) / $speed
    if ($elapsed -le 0 -or $elapsed -gt 3 -or $played -le 0 -or $played -gt ($elapsed + 0.6)) { return }
    Add-ViewingDuration -Seconds ([math]::Min($elapsed, $played)) -EndUtc $NowUtc
}

function Format-ViewingDuration {
    param([double]$Seconds)
    $span = [timespan]::FromSeconds([math]::Floor([math]::Max(0, $Seconds)))
    if ($span.TotalHours -ge 1) { return (Get-UiText '{0} 小时 {1} 分钟') -f [math]::Floor($span.TotalHours), $span.Minutes }
    if ($span.TotalMinutes -ge 1) { return (Get-UiText '{0} 分钟') -f $span.Minutes }
    return (Get-UiText '{0} 秒') -f $span.Seconds
}

function Render-ViewingProfile {
    $today = [datetime]::Today
    $culture = [Globalization.CultureInfo]::GetCultureInfo($(if ($script:uiLanguage -eq 'en') { 'en-US' } else { 'zh-CN' }))
    $weekTotal = 0.0
    $max = 1.0
    $days = @(foreach ($offset in -6..0) {
        $date = $today.AddDays($offset)
        $seconds = [double]$script:viewingSeconds[(Get-ViewingDayKey $date)]
        $weekTotal += $seconds
        $max = [math]::Max($max, $seconds)
        [pscustomobject]@{ Date=$date; Seconds=$seconds }
    })
    $total = 0.0
    foreach ($seconds in $script:viewingSeconds.Values) { $total += $seconds }
    $ui.ViewingToday.Text = Format-ViewingDuration $days[-1].Seconds
    $ui.ViewingWeek.Text = Format-ViewingDuration $weekTotal
    $ui.ViewingAll.Text = Format-ViewingDuration $total
    $ui.ViewingCompleted.Text = [string]@(Get-PlaybackProgressEntries | ForEach-Object Value | Where-Object { $_.Completed -eq $true }).Count

    $ui.ViewingChart.Children.Clear()
    foreach ($day in $days) {
        $column = [Windows.Controls.StackPanel]::new()
        $column.Margin = '4,0'
        $track = [Windows.Controls.Border]::new()
        $track.Height = 68
        $track.Width = 28
        $track.Background = $brushes.track
        $track.CornerRadius = '5'
        $track.HorizontalAlignment = 'Center'
        $dateText = $day.Date.ToString('ddd', $culture)
        $duration = Format-ViewingDuration $day.Seconds
        $track.ToolTip = $day.Date.ToString('d',$culture) + ' · ' + $duration
        [Windows.Automation.AutomationProperties]::SetName($track, $track.ToolTip)
        if ($day.Seconds -gt 0) {
            $fill = [Windows.Controls.Border]::new()
            $fill.Height = [math]::Max(3, 68 * $day.Seconds / $max)
            $fill.VerticalAlignment = 'Bottom'
            $fill.CornerRadius = '5'
            $fill.Background = if ($day.Date -eq $today) { $win.FindResource('Gold') } else { $win.FindResource('Lilac') }
            $track.Child = $fill
        }
        $label = [Windows.Controls.TextBlock]::new()
        $label.Text = $dateText
        $label.Foreground = $brushes.textSub
        $label.Margin = '0,7,0,0'
        $label.HorizontalAlignment = 'Center'
        [void]$column.Children.Add($track)
        [void]$column.Children.Add($label)
        [void]$ui.ViewingChart.Children.Add($column)
    }

    $ui.ViewingRecent.Children.Clear()
    $count = 0
    foreach ($entry in (Get-PlaybackProgressEntries | Where-Object { $_.Value.LastPlayedUtc } |
            Sort-Object { [long]$_.Value.LastPlayedUtc } -Descending)) {
        try {
            $file = [IO.FileInfo]::new([string]$entry.Key)
            $lastPlayed = [datetime]::new([long]$entry.Value.LastPlayedUtc, [DateTimeKind]::Utc).ToLocalTime()
            if (-not $file.Exists -or -not (Get-PlaybackRecord $file)) { continue }
        } catch { continue }
        $card = [Windows.Controls.Border]::new()
        $card.Style = $win.FindResource('Card')
        $card.Padding = '14,9'
        $card.Margin = '0,0,0,7'
        $row = [Windows.Controls.DockPanel]::new()
        $button = New-AccentBtn (Get-UiText '播放')
        Set-LibraryPlaybackButton -Button $button -File $file
        $button.Tag = $file.FullName
        $button.Margin = '12,0,0,0'
        $button.VerticalAlignment = 'Center'
        [Windows.Controls.DockPanel]::SetDock($button, 'Right')
        $button.Add_Click({ param($sender, $event) Start-Play $sender.Tag })
        [void]$row.Children.Add($button)
        $details = [Windows.Controls.StackPanel]::new()
        $title = [Windows.Controls.TextBlock]::new()
        $title.Text = $file.BaseName
        $title.ToolTip = $file.Name
        $title.TextTrimming = 'CharacterEllipsis'
        $title.FontWeight = 'SemiBold'
        $dateLabel = [Windows.Controls.TextBlock]::new()
        $dateLabel.Text = $lastPlayed.ToString('g', $culture)
        $dateLabel.Foreground = $brushes.textSub
        $dateLabel.Margin = '0,4,0,0'
        [void]$details.Children.Add($title)
        [void]$details.Children.Add($dateLabel)
        [void]$row.Children.Add($details)
        $card.Child = $row
        [void]$ui.ViewingRecent.Children.Add($card)
        if (++$count -ge 6) { break }
    }
    $ui.ViewingRecentEmpty.Visibility = if ($count) { 'Collapsed' } else { 'Visible' }
}
