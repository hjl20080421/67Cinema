# 海报解码在后台完成，冻结后的图像可在界面线程上使用。
function Read-LibraryPoster {
    param([string]$Path, [byte[]]$Bytes)

    try {
        if ($Path) {
            $file = [IO.FileInfo]::new($Path)
            if (-not $file.Exists -or $file.Length -gt 12MB) { return }
            $Bytes = [IO.File]::ReadAllBytes($file.FullName)
        }
        if (-not $Bytes -or $Bytes.Length -lt 8) { return }
        $stream = [IO.MemoryStream]::new($Bytes)
        try {
            $bitmap = [Windows.Media.Imaging.BitmapImage]::new()
            $bitmap.BeginInit()
            $bitmap.CacheOption = 'OnLoad'
            $bitmap.DecodePixelWidth = 180
            $bitmap.StreamSource = $stream
            $bitmap.EndInit()
            $bitmap.Freeze()
            return $bitmap
        } finally { $stream.Dispose() }
    } catch { return }
}

function Read-LibraryPosterNfo {
    param([string]$Path)

    try {
        $file = [IO.FileInfo]::new($Path)
        if (-not $file.Exists -or $file.Length -gt 256KB) { return }
        $options = [Xml.XmlReaderSettings]::new()
        $options.DtdProcessing = 'Prohibit'
        $options.XmlResolver = $null
        $reader = [Xml.XmlReader]::Create($file.FullName, $options)
        try {
            $doc = [Xml.XmlDocument]::new()
            $doc.XmlResolver = $null
            $doc.Load($reader)
            return $doc.DocumentElement
        } finally { $reader.Dispose() }
    } catch { return }
}

function Find-LibraryPosterCatalogMatch {
    param([string]$Title, [string]$Year, [string]$Kind, $Config)

    $key = ConvertTo-TitleKey $Title
    if (-not $key) { return }
    $matching = @(Search-MediaCatalog -Query $Title -Cfg $Config -Type $Kind | Where-Object {
        ((ConvertTo-TitleKey $_.Name) -eq $key -or (ConvertTo-TitleKey $_.Original) -eq $key) -and
        (-not $Year -or [string]$_.Year -match ('^' + $Year + '(?!\d)'))
    })
    if ($matching.Count -eq 1) { return $matching[0] }
}

function Find-LibraryPosterUrl {
    param([string]$Title, [string]$Year, [string]$Kind, [string]$Imdb, [string]$Tmdb, $Config)

    $auth = Get-TmdbAuth -Cfg $Config
    if ($Tmdb -match '^\d+$' -and $auth.Enabled) {
        try {
            $url = "$($auth.BaseUrl)/$Kind/${Tmdb}?language=zh-CN" + $auth.KeySuffix
            $detail = Invoke-Json -Url $url -Headers $auth.Headers -Timeout 5 -Retry 0
            if ($detail.poster_path) { return ('https://image.tmdb.org/t/p/w185' + $detail.poster_path) }
        } catch { }
    }
    if ($Imdb -match '^tt\d+$') {
        try {
            $segment = if ($Kind -eq 'movie') { 'movie' } else { 'series' }
            $detail = Invoke-Json -Url "https://v3-cinemeta.strem.io/meta/$segment/$Imdb.json" -Timeout 5 -Retry 0
            if ($detail.meta.poster) { return [string]$detail.meta.poster }
        } catch { }
    }
    if ($Title) { return [string](Find-LibraryPosterCatalogMatch -Title $Title -Year $Year -Kind $Kind -Config $Config).Poster }
}

function Find-LibrarySeasonPosterUrl {
    param([int]$Season, [string]$Title, [string]$Year, [string]$Imdb, [string]$Tmdb, $Config)

    $auth = Get-TmdbAuth -Cfg $Config
    if (-not $auth.Enabled) { return }
    if ($Tmdb -notmatch '^\d+$' -and $Imdb -match '^tt\d+$') {
        try {
            $url = "$($auth.BaseUrl)/find/${Imdb}?external_source=imdb_id" + $auth.KeySuffix
            $results = @((Invoke-Json -Url $url -Headers $auth.Headers -Timeout 5 -Retry 0).tv_results | Where-Object id)
            if ($results.Count -eq 1) { $Tmdb = [string]$results[0].id }
        } catch { }
    }
    if ($Tmdb -notmatch '^\d+$') {
        $match = Find-LibraryPosterCatalogMatch -Title $Title -Year $Year -Kind 'tv' -Config $Config
        $Tmdb = [string]$match.TmdbId
    }
    if ($Tmdb -notmatch '^\d+$') { return }
    $url = "$($auth.BaseUrl)/tv/$Tmdb/season/${Season}?language=zh-CN" + $auth.KeySuffix
    $detail = Invoke-Json -Url $url -Headers $auth.Headers -Timeout 5 -Retry 0
    if ($detail.poster_path) { return ('https://image.tmdb.org/t/p/w185' + $detail.poster_path) }
    $url = "$($auth.BaseUrl)/tv/$Tmdb/season/$Season/images?include_image_language=zh,en,null" + $auth.KeySuffix
    $posters = (Invoke-Json -Url $url -Headers $auth.Headers -Timeout 5 -Retry 0).posters
    $poster = $posters | Where-Object file_path | Sort-Object vote_count,vote_average -Descending | Select-Object -First 1
    if ($poster) { return ('https://image.tmdb.org/t/p/w185' + $poster.file_path) }
}

function Get-LibraryPosterCachePath {
    param([string]$CacheDirectory, [string]$Identity)

    $sha = [Security.Cryptography.SHA256]::Create()
    try { $key = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Identity))).Replace('-', '') }
    finally { $sha.Dispose() }
    return (Join-Path $CacheDirectory ($key + '.img'))
}

function Get-RemoteLibraryPoster {
    param([uri]$Uri, [string]$CachedPath)

    $bytes = Invoke-CatalogRequest -Url $Uri.AbsoluteUri -Timeout 5 -Retry 0 -Image
    $bitmap = Read-LibraryPoster -Bytes $bytes
    if (-not $bitmap) { return }
    try {
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($CachedPath))
        $temp = $CachedPath + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
        try {
            [IO.File]::WriteAllBytes($temp, $bytes)
            if ([IO.File]::Exists($CachedPath)) { [IO.File]::Replace($temp, $CachedPath, [NullString]::Value) }
            else { [IO.File]::Move($temp, $CachedPath) }
        } finally { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
    } catch { }
    return $bitmap
}

function Find-LibraryPoster {
    param([string]$Directory, [string]$Kind, [string]$VideoBaseName, [string]$CacheDirectory, $Config,
          [Nullable[int]]$Season, [string[]]$SeasonDirectories, [switch]$LocalOnly)

    Add-Type -AssemblyName PresentationCore
    $nfo = Read-LibraryPosterNfo (Join-Path $Directory $(if ($Kind -eq 'movie') { 'movie.nfo' } else { 'tvshow.nfo' }))
    if (-not $nfo -and $Kind -eq 'movie' -and $VideoBaseName) {
        $nfo = Read-LibraryPosterNfo (Join-Path $Directory ($VideoBaseName + '.nfo'))
    }
    $title = Split-Path $Directory -Leaf
    $year = ''
    if ($title -match '^(.+?)(?:\s*[(（]((?:18|19|20|21)\d{2})[)）]|[. ]+((?:18|19|20|21)\d{2})(?:[. ]+(?:4K|\d{3,4}p|HC|HDR|WEB[- ]?DL|BluRay))*)$') {
        $title = $Matches[1].Trim()
        $year = if ($Matches[2]) { $Matches[2] } else { $Matches[3] }
    }
    if ($nfo.originaltitle) { $title = [string]$nfo.originaltitle }
    elseif ($nfo.title) { $title = [string]$nfo.title }
    if ([string]$nfo.year -match '^\d{4}$') { $year = [string]$nfo.year }

    $imdb = [string]$nfo.imdbid
    $tmdb = [string]$nfo.tmdbid
    foreach ($id in @($nfo.uniqueid)) {
        if ($id.type -eq 'imdb') { $imdb = $id.InnerText }
        if ($id.type -eq 'tmdb') { $tmdb = $id.InnerText }
    }
    $extensions = @('.jpg', '.jpeg', '.png', '.webp')
    $identity = "v1|$Kind|$title|$year|$imdb|$tmdb"
    $retrySeason = $false
    if ($Kind -eq 'tv' -and $null -ne $Season -and $Season -ge 0) {
        $localNames = @(Join-Path $Directory ('season{0:D2}-poster' -f $Season))
        if ($Season -lt 10) { $localNames += Join-Path $Directory ('season{0}-poster' -f $Season) }
        if ($Season -eq 0) { $localNames += Join-Path $Directory 'season-specials-poster' }
        foreach ($folder in $SeasonDirectories) {
            foreach ($name in @('cover','poster','folder')) { $localNames += Join-Path $folder $name }
        }
        foreach ($name in $localNames) {
            foreach ($extension in $extensions) {
                $bitmap = Read-LibraryPoster -Path ($name + $extension)
                if ($bitmap) { return [pscustomobject]@{ Bitmap = $bitmap; IsSeasonPoster = $true; Retry = $false } }
            }
        }
        $seasonCache = Get-LibraryPosterCachePath $CacheDirectory "$identity|season:$Season"
        $bitmap = Read-LibraryPoster -Path $seasonCache
        if ($bitmap) { return [pscustomobject]@{ Bitmap = $bitmap; IsSeasonPoster = $true; Retry = $false } }
        $retrySeason = (Get-TmdbAuth -Cfg $Config).Enabled
        if ($retrySeason -and -not $LocalOnly) {
            try {
                $url = Find-LibrarySeasonPosterUrl -Season $Season -Title $title -Year $year -Imdb $imdb -Tmdb $tmdb -Config $Config
                if ($url -match '^https://image\.tmdb\.org/t/p/w185/[a-zA-Z0-9_.-]+$') {
                    $bitmap = Get-RemoteLibraryPoster -Uri $url -CachedPath $seasonCache
                    if ($bitmap) { return [pscustomobject]@{ Bitmap = $bitmap; IsSeasonPoster = $true; Retry = $false } }
                }
            } catch { }
        }
    }

    # 旧脚本会同时写入两张 680×1000 的同内容文字海报，保留它作为联网失败时的备用图。
    $legacy = $false
    $posterPath = Join-Path $Directory 'poster.jpg'
    $folderPath = Join-Path $Directory 'folder.jpg'
    if ([string]$nfo.studio -eq 'Local' -and [string]$nfo.plot -like '*（本地元数据生成）' -and
        [IO.File]::Exists($posterPath) -and [IO.File]::Exists($folderPath)) {
        $posterInfo = [IO.FileInfo]::new($posterPath)
        $folderInfo = [IO.FileInfo]::new($folderPath)
        if ($posterInfo.Length -le 512KB -and $posterInfo.Length -eq $folderInfo.Length) {
            try {
                $decoder = [Windows.Media.Imaging.BitmapDecoder]::Create([uri]$posterPath, 'DelayCreation', 'OnLoad')
                $frame = $decoder.Frames[0]
                $legacy = $frame.PixelWidth -eq 680 -and $frame.PixelHeight -eq 1000 -and
                    (Get-FileHash -LiteralPath $posterPath).Hash -eq (Get-FileHash -LiteralPath $folderPath).Hash
            } catch { }
        }
    }
    $fallback = $null
    $names = @('cover', 'poster', 'folder')
    if ($Kind -eq 'movie' -and $VideoBaseName) { $names += $VideoBaseName + '-poster' }
    foreach ($name in $names) {
        foreach ($extension in $extensions) {
            $path = Join-Path $Directory ($name + $extension)
            $bitmap = Read-LibraryPoster -Path $path
            if (-not $bitmap) { continue }
            if ($legacy -and $path -in @($posterPath, $folderPath)) { $fallback = $bitmap; continue }
            return [pscustomobject]@{ Bitmap = $bitmap; Retry = $retrySeason }
        }
    }

    $cachedPath = Get-LibraryPosterCachePath $CacheDirectory $identity
    $cached = Read-LibraryPoster -Path $cachedPath
    if ($cached) { return [pscustomobject]@{ Bitmap = $cached; Retry = $retrySeason } }
    if ($LocalOnly) { return [pscustomobject]@{ Bitmap = $fallback; Retry = $true } }

    $lookups = @()
    if ($tmdb) { $lookups += @{ Tmdb = $tmdb; Config = $Config } }
    if ($imdb) { $lookups += @{ Imdb = $imdb; Config = $Config } }
    $lookups += @{ Title = $title; Year = $year; Config = $Config }
    if ((Get-TmdbAuth -Cfg $Config).Enabled) {
        $lookups += @{ Title = $title; Year = $year; Config = $null }
    }
    $tried = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($lookup in $lookups) {
        try {
            $url = Find-LibraryPosterUrl -Kind $Kind @lookup
            $uri = $null
            if (-not [uri]::TryCreate($url, [UriKind]::Absolute, [ref]$uri) -or $uri.Scheme -ne 'https' -or
                -not $uri.IsDefaultPort -or $uri.Host -notin @('image.tmdb.org', 'images.metahub.space') -or
                -not $tried.Add($uri.AbsoluteUri)) { continue }
            $bitmap = Get-RemoteLibraryPoster -Uri $uri -CachedPath $cachedPath
            if ($bitmap) { return [pscustomobject]@{ Bitmap = $bitmap; Retry = $retrySeason } }
        } catch { }
    }
    return [pscustomobject]@{ Bitmap = $fallback; Retry = $true }
}

function Initialize-LibraryPosters {
    $script:libraryPosterTargets = [ordered]@{}
    $script:libraryPosterJobs = @{}
    $script:libraryPosterRetry = @{}
    $script:libraryPosterCache = Join-Path $ScriptDir '封面缓存'
    $script:libraryPosterTimer = [Windows.Threading.DispatcherTimer]::new()
    $script:libraryPosterTimer.Interval = [timespan]::FromMilliseconds(180)
    $script:libraryPosterTimer.Add_Tick({ Update-LibraryPosters })
    $win.Add_Closed({
        $script:libraryPosterTimer.Stop()
        foreach ($job in $script:libraryPosterJobs.Values) {
            if ($job.Handle.IsCompleted) { $job.PS.Dispose() }
            else { [void]$job.PS.BeginStop($null, $null) }
        }
    })
}

function New-LibraryPoster {
    param($Show, [string]$VideoBaseName)

    $poster = [Windows.Controls.Grid]::new()
    $poster.Width = 65; $poster.Height = 96
    $poster.Margin = '0,0,12,0'
    $poster.Clip = [Windows.Media.RectangleGeometry]::new([Windows.Rect]::new(0, 0, $poster.Width, $poster.Height), 8, 8)
    $poster.Background = $brushes.track
    [void]$poster.Children.Add((New-UiGlyph 'Film' $brushes.accentAlt 24))
    $image = [Windows.Controls.Image]::new()
    $image.Stretch = 'UniformToFill'
    $image.IsHitTestVisible = $false
    [void]$poster.Children.Add($image)

    $badge = $null
    if ($null -ne $Show.Season) {
        $badge = [Windows.Controls.Border]::new()
        $badge.Background = $brushes.warn
        $badge.CornerRadius = [Windows.CornerRadius]::new(4)
        $badge.HorizontalAlignment = 'Right'
        $badge.VerticalAlignment = 'Bottom'
        $badge.IsHitTestVisible = $false
        $badge.Margin = '0,0,4,4'
        $badge.Padding = '4,1'
        $label = [Windows.Controls.TextBlock]::new()
        $label.Foreground = $win.FindResource('Base')
        $label.FontSize = 10
        $label.FontWeight = 'Bold'
        $label.Text = switch ($Show.Season) {
            -1 { '?' }
            0 { 'SP' }
            default { 'S{0:D2}' -f $Show.Season }
        }
        $badge.Child = $label
        [void]$poster.Children.Add($badge)
    }

    $dir = $Show.Dir.FullName
    $key = $Show.Key
    if (-not $script:libraryPosterTargets.Contains($key)) {
        $seasonDirectories = @(if ($null -ne $Show.Season -and $Show.Season -ge 0) {
            $episodeFolders = $Show.Episodes | ForEach-Object { $_.File.Directory } | Sort-Object FullName -Unique
            foreach ($episodeFolder in $episodeFolders) {
                for ($folder = $episodeFolder; $folder -and $folder.FullName -ne $dir; $folder = $folder.Parent) {
                    if ((Get-EpisodeFolderSeason -Directory $folder -ShowDir $folder.Parent.FullName) -eq $Show.Season) {
                        $folder.FullName
                        break
                    }
                }
            }
        })
        $script:libraryPosterTargets[$key] = @{
            Views = [Collections.Generic.List[object]]::new()
            Directory = $dir; Season = $Show.Season; SeasonDirectories = @($seasonDirectories | Select-Object -Unique)
            Kind = $(if ($Show.Category -eq '电影') { 'movie' } else { 'tv' }); VideoBaseName = $VideoBaseName
        }
    }
    $script:libraryPosterTargets[$key].Views.Add(@{ Image = $image; Badge = $badge })
    return $poster
}

function Update-LibraryPosters {
    foreach ($key in @($script:libraryPosterJobs.Keys)) {
        $job = $script:libraryPosterJobs[$key]
        if (-not $job.Handle.IsCompleted) { continue }
        $script:libraryPosterJobs.Remove($key)
        $target = $script:libraryPosterTargets[$key]
        try {
            $result = Receive-UiWorker $job | Select-Object -First 1
            if ($result.Retry) {
                if (-not $job.LocalOnly) { $script:libraryPosterRetry[$key] = [datetime]::UtcNow.AddMinutes(3) }
            } else { $script:libraryPosterRetry.Remove($key) }
            if ($target -and $result.Bitmap) {
                foreach ($view in $target.Views) {
                    $view.Image.Source = $result.Bitmap
                    if ($view.Badge -and $result.IsSeasonPoster) { $view.Badge.Visibility = 'Collapsed' }
                }
            }
        } catch { $script:libraryPosterRetry[$key] = [datetime]::UtcNow.AddMinutes(3) }
        $script:libraryPosterTargets.Remove($key)
    }

    if ($script:currentTab -eq 'lib' -and -not $script:libShow) {
        foreach ($key in @($script:libraryPosterTargets.Keys)) {
            if ($script:libraryPosterJobs.Count -ge 2) { break }
            if ($script:libraryPosterJobs.ContainsKey($key)) { continue }
            $target = $script:libraryPosterTargets[$key]
            $localOnly = $script:libraryPosterRetry.ContainsKey($key) -and [datetime]::UtcNow -lt $script:libraryPosterRetry[$key]
            $body = @'
param($Core, $Cover, $Directory, $Kind, $VideoBaseName, $CacheDirectory, $LocalOnly, $Season, $SeasonDirectories)
$ErrorActionPreference = 'Stop'
. $Core
. $Cover
Find-LibraryPoster -Directory $Directory -Kind $Kind -VideoBaseName $VideoBaseName -CacheDirectory $CacheDirectory -Config (Load-Config) -Season $Season -SeasonDirectories $SeasonDirectories -LocalOnly:$LocalOnly
'@
            try {
                $job = Start-UiWorker -Body $body -Arguments @{
                    Core = $LibScript; Cover = (Join-Path $ScriptDir '媒体库封面.ps1'); Directory = $target.Directory
                    Kind = $target.Kind; VideoBaseName = $target.VideoBaseName; CacheDirectory = $script:libraryPosterCache
                    LocalOnly = $localOnly; Season = $target.Season; SeasonDirectories = $target.SeasonDirectories
                }
                $job.LocalOnly = $localOnly
                $script:libraryPosterJobs[$key] = $job
            } catch {
                $script:libraryPosterRetry[$key] = [datetime]::UtcNow.AddMinutes(3)
                $script:libraryPosterTargets.Remove($key)
            }
        }
    }
    if (-not $script:libraryPosterJobs.Count -and
        (-not $script:libraryPosterTargets.Count -or $script:currentTab -ne 'lib' -or $script:libShow)) {
        $script:libraryPosterTimer.Stop()
    }
}
