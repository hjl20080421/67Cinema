[CmdletBinding()]
param(
    [string]$ShowName,
    [int]$Season = 0,
    [int]$Year = 0,
    [ValidatePattern('^[a-f0-9]{16}$')][string]$Gid,
    [ValidateSet('movie', 'tv', 'anime')][string]$Kind,
    [switch]$NoWait,
    [switch]$NoSub,
    [switch]$NoScan, # 兼容旧命令行参数
    [switch]$KeepJunk,
    [switch]$NonInteractive
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
. (Join-Path $PSScriptRoot '影视核心.ps1')
. (Join-Path $PSScriptRoot '字幕结果.ps1')
$cfg = Load-Config

function Invoke-ImportedSubtitleChecks {
    param([string]$ShowName, [string]$ShowDir, [string]$Kind, [object[]]$Plan)

    $worker = Join-Path $PSScriptRoot 'subhd字幕.ps1'
    $covered = 0
    $total = 0
    $seasons = @($Plan | Where-Object IsVideo | Group-Object Season | Sort-Object { [int]$_.Name })
    foreach ($season in $seasons) {
        $paths = @($season.Group.Destination)
        $total += $paths.Count
        $result = $null
        try {
            & $worker -ShowName $ShowName -ShowDir $ShowDir -Season ([int]$season.Name) -Kind $Kind -VideoPaths $paths -NonInteractive 6>&1 |
                ForEach-Object {
                    $line = $_.ToString()
                    if ($line.StartsWith('67CINEMA_SUBTITLES ', [StringComparison]::Ordinal)) { $result = Get-SubtitleTaskResult $line }
                    else { Write-Host $line }
                }
        } catch {
            Write-Warn2 ('字幕处理失败：' + $_.Exception.Message)
        }
        if ($result -and $result.Total -eq $paths.Count) { $covered += $result.Covered }
    }
    Write-SubtitleTaskResult -Covered $covered -Total $total
}

function Get-MediaKind {
    param([IO.FileInfo[]]$Videos, [string]$TorrentName)

    $animeMarker = '(?i)字幕组|简繁日|简日|中日双语|动漫|动画|新番|喵萌|桜都|SweetSub|LoliHouse|Nekomoe|Airota|Lilith|\bANi\b|VCB-Studio|\bRaws\b|ReinForce|Moozzi2|Ohys|Sakurato|千夏|星空|\bDMG\b|\bUHA\b'
    $isAnime = (@($TorrentName) + @($Videos.Name) -join ' ') -match $animeMarker
    $episodePattern = '(?i)S\d{1,2}[\s._-]*EP?\d{1,3}\b|(?<!\d)\d{1,2}x\d{1,3}(?!\d)|第\s*\d{1,3}\s*[集话話回]|(?:^|[\s._\-\[])EP?\d{1,3}(?:[\s._\-\]]|$)|[#＃]\s*\d{1,3}(?!\d)'
    $hasEpisode = @($Videos | Where-Object { $_.BaseName -match $episodePattern }).Count -gt 0
    $hasSeason = $TorrentName -match '(?i)(?:^|[\s._\-\[])S\d{1,2}(?:[\s._\-\]]|$)|\bSeason[\s._-]*\d{1,2}\b'
    if ($isAnime -and ($hasEpisode -or $hasSeason -or $Videos.Count -gt 1 -or
        $Videos[0].BaseName -match '(?i)(?:^|\s)[-–—]\s+\d{1,3}(?:v\d)?(?:\s|$)|\[\d{1,3}(?:v\d)?\]')) { return 'anime' }
    if ($hasEpisode -or ($hasSeason -and $Videos.Count -gt 1)) { return 'tv' }
    return 'movie'
}

function Get-InferredName {
    param([string]$Label)

    $name = $Label
    if ($VideoExt -contains [IO.Path]::GetExtension($name)) { $name = [IO.Path]::GetFileNameWithoutExtension($name) }
    $name = $name -replace '\[[^\]]{1,40}\]', ' '
    $name = $name -replace '(?i)\([^)]*(?:1080p|2160p|720p|WEB|HEVC|x26)[^)]*\)', ' '
    $name = $name -replace '[._]', ' '
    $name = $name -replace '(?i)\s*\b(?:S\d{1,2}(?:EP?\d{1,3})?|Season\s*\d{1,2}|2160p|1080p|720p|480p|WEB-?DL|WEBRip|BluRay|BDRip|HDTV|x265|x264|HEVC)\b.*$', ''
    $name = $name -replace '(?i)\s*(?:[#＃]|[-–—]\s+)\d{1,3}(?:v\d)?\s*$', ''
    $name = $name -replace '\s{2,}', ' '
    return $name.Trim(' ', '.', '-', '_')
}

function Get-TaskForImport {
    param([string]$TaskId)

    $lastProgress = Get-Date
    $lastBytes = -1L
    $failedQueries = 0
    $seenIds = @{}
    while ($true) {
        try {
            $status = Invoke-Aria2 -Config $cfg 'aria2.tellStatus' @($TaskId)
            $failedQueries = 0
        } catch {
            if ($NoWait -or ++$failedQueries -ge 5) { throw "无法读取下载任务 $TaskId。$($_.Exception.Message)" }
            Start-Sleep -Seconds 1
            continue
        }
        if ($status.followedBy) {
            $nextId = @($status.followedBy)[0]
            if ($seenIds.ContainsKey($nextId)) { throw 'aria2 返回了无效的元数据任务链' }
            $seenIds[$TaskId] = $true
            $TaskId = $nextId
            $lastProgress = Get-Date
            continue
        }

        $total = [long]$status.totalLength
        $completed = [long]$status.completedLength
        $percent = if ($total -gt 0) { [math]::Min(100, 100.0 * $completed / $total) } else { 0 }
        if ($NoWait) {
            Write-Info ('任务 {0} · 状态 {1} · {2:N1}%' -f $TaskId, $status.status, $percent)
            return
        }
        if ($status.status -eq 'complete') {
            Write-Progress -Id 1 -Activity '下载中' -Completed
            if ($total -le 0 -or $completed -lt $total) { throw '任务的下载字节数不完整' }
            return $status
        }
        if ($status.status -in @('error', 'removed')) { throw "下载任务已结束（$($status.status)）。$($status.errorMessage)" }
        if ($completed -ne $lastBytes) { $lastProgress = Get-Date; $lastBytes = $completed }
        if (((Get-Date) - $lastProgress).TotalMinutes -ge 15) { throw '任务连续 15 分钟无进度，已停止等待，可稍后继续接手' }
        $speed = [double]$status.downloadSpeed
        Write-Progress -Id 1 -Activity '下载中' -Status ('{0:N1}% · {1:N2}/{2:N2} GB · {3:N2} MB/s' -f $percent, ($completed / 1GB), ($total / 1GB), ($speed / 1MB)) -PercentComplete ([int]$percent)
        Start-Sleep -Seconds 1
    }
}

function Get-OfflineImportPaths {
    $files = @(Get-ChildItem -LiteralPath $cfg.download_dir -File -Recurse -ErrorAction Stop)
    $videos = @($files | Where-Object { $VideoExt -contains $_.Extension })
    if (-not $videos) { throw '下载目录里没有可接手的视频' }
    $root = [IO.Path]::GetFullPath($cfg.download_dir).TrimEnd('\', '/')
    $groups = @($videos | Group-Object {
        $parts = $_.FullName.Substring($root.Length + 1) -split '[\\/]'
        if ($parts.Count -eq 1) { $_.FullName } else { Join-Path $root $parts[0] }
    })
    if ($groups.Count -ne 1) { throw '下载目录里有多个独立资源，请启动下载引擎后在界面选择具体任务' }
    $groupPath = $groups[0].Name
    $associated = if ([IO.Directory]::Exists($groupPath)) {
        $prefix = $groupPath.TrimEnd('\') + '\'
        @($files | Where-Object { $_.FullName.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) })
    } else {
        $groups[0].Group
        foreach ($file in $files) {
            if ($file.DirectoryName -eq $root -and $SubExt -contains $file.Extension -and
                ($file.BaseName -eq $videos[0].BaseName -or
                    $file.BaseName.StartsWith($videos[0].BaseName + '.', [StringComparison]::OrdinalIgnoreCase))) { $file }
        }
    }
    if ([IO.File]::Exists($groupPath + '.aria2') -or @($associated | Where-Object Extension -eq '.aria2').Count) {
        throw '这个资源仍有下载控制文件，请先完成下载'
    }
    foreach ($file in $associated) { Resolve-DownloadPath -Root $root -Path $file.FullName }
}

Write-Head '接手下载并导入媒体库'
$task = $null
$torrentName = ''
if ($Gid) {
    $task = Get-TaskForImport -TaskId $Gid
} else {
    $connected = $true
    try { Invoke-Aria2 -Config $cfg 'aria2.getVersion' | Out-Null } catch { $connected = $false }
    if ($connected) {
        $candidates = @(Get-AriaTasks -Config $cfg | Where-Object { $_.status -in @('active', 'waiting', 'paused', 'complete') -and -not $_.followedBy })
        if ($NoWait) {
            foreach ($candidate in $candidates) { Get-TaskForImport -TaskId $candidate.gid }
            if (-not $candidates.Count) { Write-Info '当前没有可接手的任务' }
            return
        }
        if (-not $candidates.Count) { throw '下载引擎里没有可接手的任务' }
        if ($candidates.Count -ne 1) { throw '下载引擎里有多个候选任务，请在界面选择要入库的一项' }
        $task = Get-TaskForImport -TaskId $candidates[0].gid
    }
}
if ($NoWait) {
    if (-not $Gid -and -not $connected) { Write-Info 'aria2 未运行' }
    return
}

$mutex = [Threading.Mutex]::new($false, "Local\KPSQ-Import-$(Get-AriaPort -Config $cfg)")
$locked = $false
try {
    try { $locked = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $locked = $true }
    if (-not $locked) { throw '另一个任务正在入库，请等它完成后重试' }
    $lengths = @{}
    $imported = Read-ImportedTasks
    if ($task) {
        if ($imported[$task.gid]) { Write-Ok '该任务已入库'; return }
        $downloadRoot = Get-AriaTaskDownloadRoot -Config $cfg -Task $task
        $paths = @(Get-AriaFilePaths -Task $task -Root $downloadRoot -SelectedOnly | Select-Object -Unique)
        foreach ($file in @($task.files)) {
            if ($file.path -and "$($file.selected)" -ne 'false') {
                $lengths[[IO.Path]::GetFullPath($file.path)] = [long]$file.length
            }
        }
        $torrentName = "$($task.bittorrent.info.name)"
        if ($torrentName -and [IO.Path]::GetFileName($torrentName) -eq $torrentName -and $task.dir) {
            $control = Resolve-DownloadPath -Root $downloadRoot -Path (Join-Path $task.dir ($torrentName + '.aria2'))
            if ([IO.File]::Exists($control)) { throw '任务仍有下载控制文件，请先完成下载' }
        }
        $pathIndex = @{}
        foreach ($path in $paths) { $pathIndex[$path] = $true }
        foreach ($other in @(Get-AriaTasks -Config $cfg | Where-Object { $_.gid -ne $task.gid -and $_.status -in @('active', 'waiting', 'paused') })) {
            foreach ($file in @($other.files | Where-Object path)) {
                if ($pathIndex.ContainsKey([IO.Path]::GetFullPath($file.path))) {
                    throw "另一个下载任务也在使用文件：$($file.path)"
                }
            }
        }
    } else {
        $paths = @(Get-OfflineImportPaths)
    }

    $videos = @(foreach ($path in $paths) {
        if ($VideoExt -notcontains [IO.Path]::GetExtension($path)) { continue }
        if ([IO.File]::Exists($path + '.aria2')) { throw "视频仍未下完：$path" }
        $file = Get-Item -LiteralPath $path -ErrorAction Stop
        if ($file.PSIsContainer -or $file.Length -le 0) { throw "视频文件无效：$path" }
        if ($lengths[$path] -gt 0 -and $file.Length -ne $lengths[$path]) { throw "视频文件大小与任务记录不符：$path" }
        $file
    })
    if (-not $videos.Count) { throw '这个任务的文件清单里没有视频' }
    if ($videos.Count -gt 1) {
        $main = @($videos | Where-Object { $_.BaseName -notmatch '(?i)(?:^|[. _\-\[])(?:sample|NCOP|NCED|preview|预告|特典)(?:$|[. _\-\]])' })
        if ($main.Count) { $videos = $main }
    }
    $subs = @($paths | Where-Object { ($SubExt -contains [IO.Path]::GetExtension($_)) -and [IO.File]::Exists($_) })
    $video = $videos | Sort-Object Length -Descending | Select-Object -First 1
    if (-not $Kind) { $Kind = Get-MediaKind -Videos $videos -TorrentName $torrentName }
    if (-not $ShowName) {
        $ShowName = Get-InferredName $(if ($torrentName -and $Kind -ne 'movie') { $torrentName } else { $video.Name })
        if (-not $ShowName -and -not $NonInteractive) { $ShowName = Read-Host '片名' }
    }
    if ([string]::IsNullOrWhiteSpace($ShowName)) { throw '无法识别片名，请指定片名后重试' }
    if ($Year -le 0 -and $ShowName -match '(?<=\S)(?:\s+|\s*\()(19\d{2}|20\d{2})\)?(?:$|\s+(?:REMASTERED|EXTENDED|DIRECTORS|UNCUT|THEATRICAL)\b.*$)') {
        $Year = [int]$Matches[1]
        $ShowName = $ShowName.Substring(0, $ShowName.Length - $Matches[0].Length)
    }
    if ($Season -le 0) {
        $episodeInfo = Get-EpisodeInfo -Name $video.Name
        if ($null -ne $episodeInfo.Season) { $Season = $episodeInfo.Season }
        elseif ($torrentName -match '(?i)(?:^|[. _\-\[])S(?:eason[. _-]*)?(\d{1,2})(?!\d)') { $Season = [int]$Matches[1] }
        else { $Season = 1 }
    }
    $folderName = ($ShowName -replace '[\\/:*?"<>|]', ' ').Trim(' ', '.')
    if (-not $folderName) { throw '媒体目录名为空' }
    if ($Year -gt 0) { $folderName += " ($Year)" }
    $categoryRoot = Join-Path $cfg.library_root (@{ movie = '电影'; tv = '美剧'; anime = '番剧' }[$Kind])
    if ($Year -le 0 -and [IO.Directory]::Exists($categoryRoot) -and -not [IO.Directory]::Exists((Join-Path $categoryRoot $folderName))) {
        $existing = @(Get-ChildItem -LiteralPath $categoryRoot -Directory | Where-Object {
            $_.Name -match ('^' + [regex]::Escape($folderName) + ' \(\d{4}\)$')
        })
        if ($existing.Count -eq 1) { $folderName = $existing[0].Name }
    }
    $showDir = Join-Path $categoryRoot $folderName
    [void](Resolve-DownloadPath -Root $cfg.library_root -Path $showDir)
    if ($Kind -eq 'movie') {
        $stem = Join-Path $showDir $video.BaseName
        $plan = @([pscustomobject]@{ Source = $video.FullName; Destination = $stem + $video.Extension; IsVideo = $true; Season = $Season })
        $plan += @(Get-SubtitleMoves -Video $video -AllowedSubtitles $subs -DestinationStem $stem)
        Move-LibraryFiles -Plan $plan -Library $cfg.library_root -TaskId $task.gid
        $count = 1
    } else {
        $plan = @(Import-IntoLibrary -Files $videos -AllowedSubtitles $subs -ShowFolderName $folderName -Season $Season -Library $categoryRoot -TaskId $task.gid -PassThru)
        $count = @($plan | Where-Object IsVideo).Count
        if (-not $count) { throw '没有集号匹配的视频可入库' }
    }
    Write-Ok "接手完成：$count 个视频已入库"
    Write-Info "位置：$showDir"
} finally {
    if ($locked) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}

if ($Kind -ne 'movie') { Invoke-MakeNfo -ShowDir $showDir | Out-Null }
if (-not $NoSub -and $cfg.auto_subtitle) {
    Invoke-ImportedSubtitleChecks -ShowName $ShowName -ShowDir $showDir -Kind $Kind -Plan $plan
}
