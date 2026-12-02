$script:VideoExtensions = @('.mkv', '.mp4', '.avi', '.ts', '.m2ts', '.mov', '.wmv', '.flv', '.webm', '.rmvb')

function Get-VideoExtensions { return $script:VideoExtensions }

function Get-EpisodeInfo {
    param([string]$Name)

    $base = [System.IO.Path]::GetFileNameWithoutExtension($Name)
    $season = $null
    $ep = $null

    $m = [regex]::Match($base, '(?i)S(\d{1,2})[\s._-]*E(?:P)?(\d{1,3})')
    if ($m.Success) { $season = [int]$m.Groups[1].Value; $ep = [int]$m.Groups[2].Value }
    else {
        $m = [regex]::Match($base, '(?i)\b(\d{1,2})x(\d{1,3})\b')
        if ($m.Success) { $season = [int]$m.Groups[1].Value; $ep = [int]$m.Groups[2].Value }
        else {
            $m = [regex]::Match($base, '第\s*(\d{1,3})\s*[集话話回]')
            if ($m.Success) { $ep = [int]$m.Groups[1].Value }
            else {
                $m = [regex]::Match($base, '(?i)(?:^|[\s._\-\[])E(?:P)?(\d{1,3})(?:[\s._\-\]]|$)')
                if ($m.Success) { $ep = [int]$m.Groups[1].Value }
            }
        }
    }

    # 番剧常见写法：#01 / [01] / (01) / " - 01"
    if ($null -eq $ep) {
        $m = [regex]::Match($base, '[#＃]\s*(\d{1,3})(?!\d)')
        if ($m.Success) { $ep = [int]$m.Groups[1].Value }
    }
    if ($null -eq $ep) {
        $m = [regex]::Match($base, '[\[\(]\s*(\d{1,3})(?:\s*v\d)?\s*[\]\)]')
        if ($m.Success) { $ep = [int]$m.Groups[1].Value }
    }
    if ($null -eq $ep) {
        $m = [regex]::Match($base, '[-–—]\s*(\d{1,3})(?:\s*v\d)?(?:\s|\[|\(|$)')
        if ($m.Success) { $ep = [int]$m.Groups[1].Value }
    }
    if ($null -eq $ep) {
        # 兜底：独立数字（先剔掉分辨率/声道/编码/年份，免得把 1080 / 5.1 当集号）
        $clean = [regex]::Replace($base, '(?i)\b\d{3,4}x\d{3,4}\b|\b\d{1,2}\.\d\b|\b\d{3,4}p\b|x26[45]|h\.?26[45]|\b10bit\b|\bbit\b|\b(19|20)\d{2}\b', ' ')
        $m = [regex]::Match($clean, '(?:^|[\s._\-])(\d{1,2})(?:v\d)?(?:[\s._\-]|$)')
        if ($m.Success) { $ep = [int]$m.Groups[1].Value }
    }

    if ($null -ne $ep -and @(2160, 1080, 720, 480, 265, 264) -contains $ep) { $ep = $null }

    $title = ''
    if ($null -ne $ep) {
        $t = $base
        $t = [regex]::Replace($t, '(?i)S\d{1,2}[\s._-]*E(?:P)?\d{1,3}', '')
        $t = [regex]::Replace($t, '(?i)\b\d{1,2}x\d{1,3}\b', '')
        $t = [regex]::Replace($t, '第\s*\d{1,3}\s*[集话話]', '')
        $t = [regex]::Replace($t, '(?i)\bEP?\d{1,3}\b', '')
        $t = [regex]::Replace($t, '[#＃]\s*\d{1,3}', '')
        $t = [regex]::Replace($t, '[\[\(]\s*\d{1,3}(?:\s*v\d)?\s*[\]\)]', ' ')
        $t = [regex]::Replace($t, '[-–—]\s*\d{1,3}(?:v\d)?(?:\s|$)', ' ')
        $t = [regex]::Replace($t, '(?i)\b(2160p|1080p|720p|480p|WEB-?DL|WEBRip|BluRay|BDRip|HDTV|HEVC|H\.?265|H\.?264|x265|x264|HDR10\+?|DV|AAC|DDP?5\.?1|DTS|TrueHD|Atmos|10bit|8bit|REPACK|PROPER|MULTi|CHS|CHT|ENG|iNTERNAL)\b', '')
        $t = $t -replace '[\[\]\(\)\{\}]', ' '
        $t = $t -replace '[._]', ' '
        $t = $t -replace '\s{2,}', ' '
        $title = $t.Trim(' ', '-', '_')
        if ($title.Length -gt 60) { $title = $title.Substring(0, 60).Trim() }
    }

    [pscustomobject]@{ Season = $season; Episode = $ep; Title = $title }
}

function Get-LibraryShows {
    param([Parameter(Mandatory)][string]$Root)

    $shows = foreach ($category in @('美剧', '电影', '番剧', '动漫')) {
        $path = Join-Path $Root $category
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
        if ($script:VideoExtensions -notcontains $file.Extension) { continue }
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
    param([Parameter(Mandatory)][string]$Root, [string[]]$LinkedFolders = @())

    $entries = @{}
    $shows = @(foreach ($show in (Get-LibraryShows -Root $Root)) {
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
    foreach ($path in @($LinkedFolders | Where-Object { $_ } | Select-Object -Unique)) {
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

Export-ModuleMember -Function Get-VideoExtensions, Get-EpisodeInfo, Get-EpisodeFolderSeason, Get-LibraryShows,
    Get-ShowEpisodes, Read-LibraryIndex
