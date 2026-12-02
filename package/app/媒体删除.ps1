function Get-LibraryDeletePlan {
    param([string]$Target, [switch]$WholeTitle, [Nullable[int]]$Season)

    $root = $cfg.library_root
    $path = Resolve-DownloadPath -Root $root -Path $Target
    $relative = $path.Substring([IO.Path]::GetFullPath($root).TrimEnd('\', '/').Length + 1)
    $parts = @($relative -split '\\')
    if ($parts[0] -notin @('美剧', '电影', '番剧', '动漫') -or
        ($WholeTitle -and $parts.Count -ne 2) -or (-not $WholeTitle -and $parts.Count -lt 3)) {
        throw (Get-UiText '请选择媒体库里的影片或剧集')
    }

    $item = Get-Item -LiteralPath $path -ErrorAction Stop
    if ($WholeTitle) {
        if (-not $item.PSIsContainer) { throw (Get-UiText '找不到该影片目录') }
        $episodes = @(Get-ShowEpisodes $path -GroupSeasons:($null -ne $Season))
        if ($null -ne $Season) { $episodes = @($episodes | Where-Object Season -EQ $Season) }
        $videos = @($episodes | ForEach-Object File)
    } else {
        if ($item.PSIsContainer -or $VideoExt -notcontains $item.Extension) { throw (Get-UiText '请选择要删除的视频文件') }
        $videos = @($item)
    }
    if (-not $videos.Count) { throw (Get-UiText '目录中没有可删除的视频') }

    $videoIndex = @{}
    foreach ($video in $videos) {
        $safePath = Resolve-DownloadPath -Root $root -Path $video.FullName
        $videoIndex[$safePath] = $true
    }
    $sidecars = @(foreach ($group in ($videos | Group-Object DirectoryName)) {
        $files = @(Get-ChildItem -LiteralPath $group.Name -File -Force -ErrorAction Stop)
        $siblings = @($files | Where-Object { $VideoExt -contains $_.Extension } |
            Sort-Object { $_.BaseName.Length } -Descending)
        foreach ($file in $files) {
            if ($SubExt -notcontains $file.Extension -and $file.Extension -ne '.idx') { continue }
            $owner = $siblings | Where-Object {
                $file.BaseName -eq $_.BaseName -or
                $file.BaseName.StartsWith($_.BaseName + '.', [StringComparison]::OrdinalIgnoreCase)
            } | Select-Object -First 1
            if (-not $owner -or -not $videoIndex.ContainsKey($owner.FullName)) { continue }
            $otherVersion = @($siblings | Where-Object {
                $_.BaseName -eq $owner.BaseName -and -not $videoIndex.ContainsKey($_.FullName)
            })
            if (-not $otherVersion.Count) { Resolve-DownloadPath -Root $root -Path $file.FullName }
        }
    })
    $title = if ($null -ne $Season) { Get-LibraryEntryTitle @{ Dir = $item; Season = $Season } } else { $item.Name }
    return @{ Title = $title; Videos = $videos; Sidecars = $sidecars; Target = $path }
}

function Invoke-LibraryDeleteConfirm {
    param([string]$Target, [switch]$WholeTitle, [Nullable[int]]$Season)

    try {
        $plan = Get-LibraryDeletePlan -Target $Target -WholeTitle:$WholeTitle -Season $Season
        $bytes = ($plan.Videos | Measure-Object Length -Sum).Sum
        $label = if ($null -ne $Season) { Get-UiText '删除这一季？' } elseif ($WholeTitle) { (Get-UiText '删除这部作品？') } else { (Get-UiText '删除这个视频？') }
        $text = (Get-UiText "{0}`n`n将永久删除 {1} 个视频（{2}）和 {3} 个配套字幕文件，并清除对应播放进度。") -f
            $plan.Title, $plan.Videos.Count, (Format-Size $bytes), $plan.Sidecars.Count
        Show-Confirm -Title $label -Text $text -Action 'delete-library' -Target $plan
    } catch { Set-UiNotice ((Get-UiText '无法删除：') + $_.Exception.Message) 'danger' }
}

function Invoke-LibraryDelete {
    param([hashtable]$Plan)

    if (-not $Plan) { return }
    if ($script:imp -or $script:subt) {
        Set-UiNotice (Get-UiText '正在入库或补字幕，请等当前任务完成再删除') 'warn'
        return
    }
    $gone = @()
    try {
        $videoPaths = @($Plan.Videos.FullName)
        if ($script:mpv -and $videoPaths -contains $script:mpv.File.FullName) { Stop-Mpv -SkipLibraryRefresh }
        foreach ($video in $Plan.Videos) {
            $path = Resolve-DownloadPath -Root $cfg.library_root -Path $video.FullName
            if (-not [IO.File]::Exists($path)) { continue }
            $current = [IO.FileInfo]::new($path)
            if ($current.Length -ne $video.Length -or $current.LastWriteTimeUtc -ne $video.LastWriteTimeUtc) {
                throw (Get-UiText '视频已发生变化，请重新确认后再删除')
            }
        }
        foreach ($video in $Plan.Videos) {
            $path = Resolve-DownloadPath -Root $cfg.library_root -Path $video.FullName
            if ([IO.File]::Exists($path)) { [IO.File]::Delete($path) }
            $gone += $path
        }
        foreach ($file in $Plan.Sidecars) {
            $path = Resolve-DownloadPath -Root $cfg.library_root -Path $file
            if ([IO.File]::Exists($path)) { [IO.File]::Delete($path) }
        }
        Remove-EmptyMediaFolders -Root $cfg.library_root -Paths $gone
        Set-UiNotice ((Get-UiText '已删除 {0} 个视频') -f $gone.Count) 'success'
    } catch {
        Set-UiNotice ((Get-UiText '删除未完成：') + $_.Exception.Message) 'danger'
    } finally {
        $null = Update-DiskFreeSpace
        if ($gone.Count) { $null = Remove-PlaybackProgress -Paths $gone }
        Render-Library -Refresh
    }
}

