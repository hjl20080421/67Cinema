function Get-LibraryShows {
    $shows = foreach ($category in @('美剧', '电影', '番剧', '动漫')) {
        $path = Join-Path $cfg.library_root $category
        if (-not [IO.Directory]::Exists($path)) { continue }
        foreach ($dir in (Get-ChildItem -LiteralPath $path -Directory -ErrorAction SilentlyContinue)) {
            [pscustomobject]@{ Dir = $dir; Category = $category }
        }
    }
    $shows | Sort-Object { $_.Dir.Name }
}

function Get-EpisodeFolderSeason {
    param([IO.DirectoryInfo]$Directory, [string]$ShowDir)

    for ($folder = $Directory; $folder -and $folder.FullName -ne $ShowDir; $folder = $folder.Parent) {
        $name = $folder.Name
        if ($name -match '^(?i:Specials?|特别篇|特別篇)$') { return 0 }
        if ($name -match '(?i)(?:^|[\s._-])(?:Season[\s._-]*|S)([0-9]{1,3})(?:$|[\s._-])|第\s*([0-9]{1,3})\s*[季部]') {
            if ($Matches[1]) { return [int]$Matches[1] }
            return [int]$Matches[2]
        }
        if ($name -match '第\s*([零〇一二三四五六七八九十两兩]{1,3})\s*[季部]') {
            $numeral = $Matches[1].Replace('〇','零').Replace('两','二').Replace('兩','二')
            $digits = '零一二三四五六七八九'
            if ($numeral.Length -eq 1 -and $numeral -ne '十') { return $digits.IndexOf($numeral) }
            if ($numeral -match '^([一二三四五六七八九]?)十([一二三四五六七八九]?)$') {
                $tens = if ($Matches[1]) { $digits.IndexOf($Matches[1]) } else { 1 }
                $ones = if ($Matches[2]) { $digits.IndexOf($Matches[2]) } else { 0 }
                return $tens * 10 + $ones
            }
        }
    }
    return -1
}

function Get-ShowEpisodes {
    param([string]$ShowDir, [switch]$GroupSeasons)

    $root = [IO.Path]::GetFullPath($ShowDir)
    if ($root -ne [IO.Path]::GetPathRoot($root)) { $root = $root.TrimEnd('\','/') }
    $list = @(foreach ($file in (Get-ChildItem -LiteralPath $root -Recurse -File -ErrorAction SilentlyContinue)) {
        if ($VideoExt -notcontains $file.Extension) { continue }
        $info = Get-EpisodeInfo -Name $file.Name
        $season = if ($null -ne $info.Season) { [int]$info.Season }
            elseif ($GroupSeasons) { Get-EpisodeFolderSeason -Directory $file.Directory -ShowDir $root }
            else { -1 }
        [pscustomobject]@{ File = $file; Season = $season; Episode = [int]$info.Episode; Title = $info.Title }
    })
    if ($GroupSeasons -and -not ($list | Where-Object Season -GE 0 | Select-Object -First 1)) {
        foreach ($episode in $list) { $episode.Season = 1 }
    }
    $list | Sort-Object Season, Episode, @{ Expression = { $_.File.FullName } }
}

# 索引按季保存媒体文件，文件路径仍用于播放、续播和删除。
function Read-LibraryIndex {
    $entries = @{}
    $shows = @(foreach ($show in (Get-LibraryShows)) {
        $series = $show.Category -ne '电影'
        $files = @(Get-ShowEpisodes $show.Dir.FullName -GroupSeasons:$series)
        if (-not $files.Count) { continue }
        if (-not $series) {
            $entry = [pscustomobject]@{ Dir = $show.Dir; Category = $show.Category; Season = $null; Key = $show.Dir.FullName; Episodes = $files }
            $entries[$entry.Key] = $entry
            $entry
            continue
        }
        foreach ($group in ($files | Group-Object Season | Sort-Object { [int]$_.Name })) {
            $season = [int]$group.Name
            $entry = [pscustomobject]@{
                Dir = $show.Dir; Category = $show.Category; Season = $season
                Key = $show.Dir.FullName + '|' + $season; Episodes = @($group.Group)
            }
            $entries[$entry.Key] = $entry
            $entry
        }
    })
    $byPath = @{}
    foreach ($entry in $shows) {
        foreach ($episode in $entry.Episodes) {
            $byPath[$episode.File.FullName] = @{ Entry = $entry; Episode = $episode }
        }
    }
    foreach ($path in @($cfg.linked_library_folders | Where-Object { $_ } | Select-Object -Unique)) {
        try {
            $dir = [IO.DirectoryInfo]::new($path)
            if (-not $dir.Exists) { continue }
            $episodes = @(Get-ShowEpisodes $dir.FullName | Where-Object { -not $byPath.ContainsKey($_.File.FullName) })
        } catch { continue }
        if (-not $episodes.Count) { continue }
        $entry = [pscustomobject]@{
            Dir=$dir; Category='本地文件夹'; Season=$null; Key=('linked|' + $dir.FullName)
            Episodes=$episodes; Linked=$true
        }
        $entries[$entry.Key] = $entry
        $shows += $entry
        foreach ($episode in $episodes) {
            $byPath[$episode.File.FullName] = @{ Entry=$entry; Episode=$episode }
        }
    }
    return @{ Shows = $shows; ByKey = $entries; ByPath = $byPath }
}

function Invalidate-LibraryIndex {
    $script:libraryIndexRevision++
    $script:libraryIndexExpires = [datetime]::MinValue
}

function Request-LibraryIndex {
    if ($script:libraryIndexJob -or [datetime]::UtcNow -lt $script:libraryIndexExpires) { return }
    $body = @'
param($Core, $Library, [string]$Root, [string[]]$LinkedFolders)
$ErrorActionPreference = 'Stop'
. $Core
. $Library
$cfg = @{ library_root = $Root; linked_library_folders = $LinkedFolders }
Read-LibraryIndex
'@
    try {
        $script:libraryIndexJob = Start-UiWorker -Body $body -Arguments @{
            Core = $LibScript; Library = (Join-Path $ScriptDir '媒体库索引.ps1'); Root = $cfg.library_root
            LinkedFolders = @($cfg.linked_library_folders)
        }
        $script:libraryIndexJob.Revision = $script:libraryIndexRevision
        $libraryIndexTimer.Start()
    } catch {
        $script:libraryIndexError = Get-UiErrorMessage $_.Exception
        $script:libraryIndexExpires = [datetime]::UtcNow.AddSeconds(5)
    }
}

function Initialize-LibraryIndex {
    $script:libraryIndex = $null
    $script:libraryIndexRevision = 0
    $script:libraryIndexExpires = [datetime]::MinValue
    $script:libraryIndexJob = $null
    $script:libraryIndexError = ''
    $script:libraryIndexTimer = [Windows.Threading.DispatcherTimer]::new()
    $libraryIndexTimer.Interval = [timespan]::FromMilliseconds(120)
    $libraryIndexTimer.Add_Tick({
        if (-not $script:libraryIndexJob.Handle.IsCompleted) { return }
        $job = $script:libraryIndexJob
        $script:libraryIndexJob = $null
        $libraryIndexTimer.Stop()
        try { $index = Receive-UiWorker $job | Select-Object -First 1; $errorText = '' }
        catch { $index = $null; $errorText = Get-UiErrorMessage $_.Exception }
        if ($job.Revision -eq $script:libraryIndexRevision) {
            if ($index) { $script:libraryIndex = $index }
            $script:libraryIndexError = $errorText
            $script:libraryIndexExpires = [datetime]::UtcNow.AddSeconds($(if ($errorText) { 5 } else { 20 }))
            if ($script:manualLibraryRefresh) {
                $script:manualLibraryRefresh = $false
                if ($errorText) { Set-UiNotice ((Get-UiText '媒体库刷新失败：') + $errorText) 'warn' }
                else { Set-UiNotice (Get-UiText '媒体库已刷新') 'success' }
            }
        }
        if ($script:currentTab -eq 'lib') { Render-Library }
    })
    $win.Add_Closed({
        $libraryIndexTimer.Stop()
        $job = $script:libraryIndexJob
        if ($job -and $job.Handle.IsCompleted) { $job.PS.Dispose() }
        elseif ($job) { [void]$job.PS.BeginStop($null, $null) }
    })
}
