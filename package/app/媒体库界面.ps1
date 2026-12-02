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
    $poster = $null
    if (-not $Show.Linked) {
        try { $poster = New-LibraryPoster -Show $Show -VideoBaseName $Episodes[0].File.BaseName }
        catch { Add-DesktopDiagnostic 'library.poster-error' -ThrottleSeconds 60 }
    }
    if (-not $poster) {
        $poster = [Windows.Controls.Border]::new()
        $poster.Width = 46; $poster.Height = 52; $poster.Margin = '0,0,12,0'
        $poster.Background = $brushes.track
        $poster.CornerRadius = '8'
        $poster.Child = New-UiGlyph 'Library' $brushes.accent 20
    }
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
