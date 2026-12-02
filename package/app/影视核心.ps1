$MediaCoreDir = $PSScriptRoot
. (Join-Path $MediaCoreDir '下载服务.ps1')

$ConfigPath = Join-Path $MediaCoreDir 'config.json'
$VideoExt = @('.mkv', '.mp4', '.avi', '.ts', '.m2ts', '.mov', '.wmv', '.flv', '.webm', '.rmvb')
$SubExt = @('.ass', '.srt', '.ssa', '.sub', '.vtt')

function New-DefaultConfig {
    [pscustomobject]@{
        config_version  = 1
        tmdb_api_key    = ''
        tmdb_read_token = ''
        tmdb_relay_url  = ''
        use_packaged_tmdb = $true
        subdl_api_key   = ''
        deepseek_api_key = ''
        quality         = '1080p'
        min_seeders     = 3
        allow_hdtv      = $false
        require_subs    = $false
        single_season_only = $true
        sub_quality     = 'normal'
        library_root    = $MediaCoreDir
        download_dir    = (Join-Path $MediaCoreDir 'Downloads')
        previous_download_dirs = @()
        linked_library_folders = @()
        aria2_session_dir = ''
        aria2c          = ''
        mpv_exe         = ''
        aria2_rpc_secret = ''
        python          = ''
        max_results     = 8
        auto_subtitle   = $true
        subhd_cookie    = ''
        subhd_cookie_date = ''
        aria2_rpc_port  = 6800
    }
}

function Load-Config {
    param([switch]$UseDefaults)

    $defaults = New-DefaultConfig
    if ($UseDefaults -or -not [IO.File]::Exists($ConfigPath)) { return $defaults }
    try {
        $config = [IO.File]::ReadAllText($ConfigPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($config -isnot [pscustomobject]) { throw '配置必须是 JSON 对象' }
    } catch {
        throw "无法读取配置文件：$ConfigPath"
    }
    foreach ($property in $defaults.PSObject.Properties) {
        if ($null -eq $config.PSObject.Properties[$property.Name]) {
            $config | Add-Member -NotePropertyName $property.Name -NotePropertyValue $property.Value
        }
    }
    return $config
}

function Write-AtomicJson {
    param([string]$Path, $Value)

    $temp = $Path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        [IO.File]::WriteAllText($temp, ($Value | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temp, $Path, [NullString]::Value) }
        else { [IO.File]::Move($temp, $Path) }
    } finally {
        if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
    }
}

function Save-Config($cfg) {
    Write-AtomicJson -Path $ConfigPath -Value $cfg
}

function Set-DownloadDirectory {
    param([Parameter(Mandatory)][string]$Directory)

    $folder = Get-Item -LiteralPath $Directory -ErrorAction Stop
    if ($folder -isnot [IO.DirectoryInfo]) { throw "找不到下载目录：$Directory" }
    $latest = Load-Config
    $previous = [IO.Path]::GetFullPath($latest.download_dir)
    if ($previous.TrimEnd('\', '/') -eq $folder.FullName.TrimEnd('\', '/')) { return $latest }
    if (-not $latest.aria2_session_dir) { $latest.aria2_session_dir = $previous }
    $latest.previous_download_dirs = @((@($latest.previous_download_dirs) + @($previous)) |
        Where-Object { $_ -and $_.TrimEnd('\', '/') -ne $folder.FullName.TrimEnd('\', '/') } |
        Select-Object -Unique)
    $latest.download_dir = $folder.FullName
    Save-Config $latest
    return $latest
}

function Set-LinkedLibraryFolder {
    param([string]$Path, [switch]$Remove)

    $folder = [IO.Path]::GetFullPath($Path)
    if ($folder -ne [IO.Path]::GetPathRoot($folder)) { $folder = $folder.TrimEnd('\','/') }
    if (-not $Remove -and -not [IO.Directory]::Exists($folder)) { throw '找不到该文件夹' }
    $settings = Load-Config
    $paths = @($settings.linked_library_folders | Where-Object { $_ -and $_ -ne $folder })
    if (-not $Remove) { $paths += $folder }
    $settings.linked_library_folders = $paths
    Save-Config $settings
    return $settings
}

function Set-SubtitleCookie {
    param([string]$Cookie)

    if ($Cookie -match '[\x00-\x1f\x7f]') {
        throw 'Cookie 格式不正确'
    }
    $value = ($Cookie.Trim() -replace '^Cookie: *', '').Trim()
    $parts = @($value -split ';' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if (!$parts.Count -or @($parts | Where-Object { $_ -notmatch '^[^=;:\s]+=[^;]*$' }).Count) { throw 'Cookie 格式不正确' }
    $value = $parts -join '; '
    $latest = Load-Config
    $latest.subhd_cookie = $value
    $latest.subhd_cookie_date = Get-Date -Format 'yyyy-MM-dd'
    Save-Config $latest
    return $latest
}

# ====================== 输出 ======================
function Write-Head($t) {
    Write-Host ''
    Write-Host ('-' * 66) -ForegroundColor DarkCyan
    Write-Host "  $t" -ForegroundColor Cyan
    Write-Host ('-' * 66) -ForegroundColor DarkCyan
}
function Write-Info($t) { Write-Host "  $t" -ForegroundColor Gray }
function Write-Warn2($t) { Write-Host "  $t" -ForegroundColor Yellow }
function Write-Err2($t) { Write-Host "  $t" -ForegroundColor Red }
function Write-Ok($t) { Write-Host "  $t" -ForegroundColor Green }

$script:catalogRoutes = @{}

function Invoke-CatalogRequest {
    param([string]$Url, [hashtable]$Headers = @{}, [int]$Timeout = 20, [int]$Retry = 1, [switch]$Image)

    Add-Type -AssemblyName System.Net.Http
    $uri = [uri]$Url
    $proxy = [Net.WebRequest]::DefaultWebProxy
    $routeKey = $uri.DnsSafeHost
    $directUntil = $script:catalogRoutes[$routeKey]
    $useSystemProxy = $proxy -and -not $proxy.IsBypassed($uri) -and
        (-not $directUntil -or [datetime]::UtcNow -ge $directUntil)
    $proxyFailed = $false
    $attempt = 0
    while ($true) {
        $handler = [Net.Http.HttpClientHandler]::new()
        $handler.UseProxy = $useSystemProxy
        if ($useSystemProxy) { $handler.Proxy = $proxy }
        if ($Image -or $uri.Host -eq 'api.themoviedb.org' -or $uri.AbsolutePath -like '/3/*') { $handler.AllowAutoRedirect = $false }
        $client = [Net.Http.HttpClient]::new($handler)
        if ($Image) { $client.MaxResponseContentBufferSize = 2MB }
        $client.Timeout = [timespan]::FromSeconds($(if ($useSystemProxy) { [Math]::Min($Timeout, 4) } else { $Timeout }))
        $request = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Get, $uri)
        $response = $null
        try {
            [void]$request.Headers.TryAddWithoutValidation('User-Agent', 'Mozilla/5.0')
            foreach ($name in $Headers.Keys) { [void]$request.Headers.TryAddWithoutValidation($name, [string]$Headers[$name]) }
            try {
                $response = $client.SendAsync($request).GetAwaiter().GetResult()
            } catch {
                if ($useSystemProxy) {
                    $useSystemProxy = $false
                    $proxyFailed = $true
                    continue
                }
                if ($attempt -ge $Retry) { throw '网络连接失败或响应超时' }
                $attempt++
                Start-Sleep -Milliseconds 300
                continue
            }
            if ($proxyFailed) { $script:catalogRoutes[$routeKey] = [datetime]::UtcNow.AddMinutes(2) }
            if (-not $response.IsSuccessStatusCode) {
                $statusCode = [int]$response.StatusCode
                $failure = [InvalidOperationException]::new(('服务返回 HTTP {0}' -f $statusCode))
                $failure.Data['HttpStatusCode'] = $statusCode
                $retryAfter = $response.Headers.RetryAfter
                if ($retryAfter) {
                    if ($retryAfter.Delta) { $failure.Data['RetryUntil'] = [datetime]::UtcNow.Add($retryAfter.Delta) }
                    elseif ($retryAfter.Date) { $failure.Data['RetryUntil'] = $retryAfter.Date.UtcDateTime }
                }
                throw $failure
            }
            if ($Image) {
                if ($response.Content.Headers.ContentType.MediaType -notin @('image/jpeg', 'image/png', 'image/webp')) {
                    throw '海报格式无效'
                }
                return ,($response.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult())
            }
            $content = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
            return ($content | ConvertFrom-Json -ErrorAction Stop)
        } finally {
            if ($response) { $response.Dispose() }
            $request.Dispose()
            $client.Dispose()
        }
    }
}

function Invoke-Json {
    param([string]$Url, [hashtable]$Headers = @{}, [int]$Timeout = 20, [int]$Retry = 1)
    Invoke-CatalogRequest -Url $Url -Headers $Headers -Timeout $Timeout -Retry $Retry
}

function Read-Choice {
    param([int]$Count, [int]$Default = 1)
    if ($Count -lt 1) { return $Default }
    while ($true) {
        $in = Read-Host ("  输入编号 [回车 = " + $Default + "]")
        if ([string]::IsNullOrWhiteSpace($in)) { return $Default }
        $n = 0
        if ([int]::TryParse($in.Trim(), [ref]$n) -and $n -ge 1 -and $n -le $Count) { return $n }
        Write-Warn2 "请输入 1 - $Count 之间的数字"
    }
}

# ====================== TMDB / Cinemeta ======================
function Read-PackagedTmdbKey {
    $path = Join-Path $MediaCoreDir 'tmdb-access.bin'
    try {
        $file = [IO.File]::OpenRead($path)
        try {
            if ($file.Length -gt 256) { return '' }
            $compressed = [IO.Compression.GZipStream]::new($file, [IO.Compression.CompressionMode]::Decompress)
            try {
                # Limit reads to one 32-character v3 API key and one extra byte.
                $bytes = New-Object byte[] 33
                $length = 0
                while ($length -lt $bytes.Length) {
                    $read = $compressed.Read($bytes, $length, $bytes.Length - $length)
                    if ($read -eq 0) { break }
                    $length += $read
                }
                if ($length -eq 32) {
                    $value = [Text.Encoding]::ASCII.GetString($bytes, 0, $length)
                    if ($value -cmatch '^[0-9a-fA-F]{32}$') { return $value }
                }
            } finally { $compressed.Dispose() }
        } finally { $file.Dispose() }
    } catch [IO.InvalidDataException] { }
      catch [IO.IOException] { }
      catch [UnauthorizedAccessException] { }
    return ''
}

function Get-TmdbAuth {
    param($Cfg)
    $h = @{}
    $suffix = ''
    $baseUrl = 'https://api.themoviedb.org/3'
    $enabled = $true
    $source = 'local'
    $key = [string]$Cfg.tmdb_api_key
    if ($key) {
        $suffix = '&api_key=' + [uri]::EscapeDataString($key)
    } elseif ($Cfg.tmdb_read_token) {
        $h['Authorization'] = 'Bearer ' + $Cfg.tmdb_read_token
        $h['accept'] = 'application/json'
    } else {
        $relay = $null
        $enabled = [uri]::TryCreate([string]$Cfg.tmdb_relay_url, [UriKind]::Absolute, [ref]$relay) -and
            $relay.Scheme -eq 'https' -and $relay.AbsolutePath -eq '/' -and
            -not ($relay.UserInfo -or $relay.Query -or $relay.Fragment)
        $source = ''
        if ($enabled) {
            $baseUrl = $relay.GetLeftPart([UriPartial]::Authority) + '/3'
            $source = 'relay'
        } elseif ($Cfg.use_packaged_tmdb) {
            $key = Read-PackagedTmdbKey
            if ($key) {
                $suffix = '&api_key=' + [uri]::EscapeDataString($key)
                $enabled = $true
                $source = 'bundled'
            }
        }
    }
    [pscustomobject]@{
        Headers   = $h
        KeySuffix = $suffix
        BaseUrl   = $baseUrl
        Enabled   = $enabled
        CredentialSource = $source
    }
}

function Test-TmdbCredential {
    param([string]$Key, [string]$Token)

    try {
        $auth = Get-TmdbAuth -Cfg @{ tmdb_api_key = $Key; tmdb_read_token = $Token }
        if (-not $auth.Enabled) { return $false }
        $url = 'https://api.themoviedb.org/3/configuration'
        if ($auth.KeySuffix) { $url += '?' + $auth.KeySuffix.TrimStart('&') }
        $result = Invoke-Json -Url $url -Headers $auth.Headers -Timeout 6 -Retry 0
        return [bool]($result.images -and $result.images.secure_base_url)
    } catch { return $false }
}

function Get-MediaKindLabel {
    param([string]$Kind)
    switch ($Kind) {
        'movie' { '电影' }
        'tv' { '电视剧' }
        'anime' { '番剧' }
        default { '全部' }
    }
}

function Get-CatalogKind {
    param([string]$Type, $Metadata)
    if ($Type -eq 'movie') { return 'movie' }
    $genres = @($Metadata.genres) + @($Metadata.genre)
    $animated = $Metadata.genre_ids -contains 16 -or $genres -contains 'Animation'
    $japanese = $Metadata.original_language -eq 'ja' -or $Metadata.origin_country -contains 'JP' -or
        "$($Metadata.country)" -match '(?i)(?:^|,\s*)Japan(?:,|$)'
    if ($genres -contains 'Anime' -or ($animated -and $japanese)) { return 'anime' }
    return 'tv'
}

function Search-MediaCatalog {
    param([string]$Query, $Cfg, [ValidateSet('tv', 'movie')][string]$Type, [switch]$CheckAnime, [switch]$RequireTmdb)

    $auth = Get-TmdbAuth -Cfg $Cfg
    $encoded = [uri]::EscapeDataString($Query)
    if ($RequireTmdb -and -not $auth.Enabled) { throw '请先配置 TMDB API。' }
    if ($auth.Enabled) {
        try {
            $url = "$($auth.BaseUrl)/search/${Type}?language=zh-CN" + $auth.KeySuffix + '&query=' + $encoded
            $data = Invoke-Json -Url $url -Headers $auth.Headers -Timeout 6 -Retry 0
            $results = @($data.results | Where-Object { $_ })
            if ($results.Count -or $RequireTmdb) {
                foreach ($entry in $results) {
                    if ($Type -eq 'movie') {
                        $name = $entry.title
                        $original = $entry.original_title
                        $date = $entry.release_date
                    } else {
                        $name = $entry.name
                        $original = $entry.original_name
                        $date = $entry.first_air_date
                    }
                    [pscustomobject]@{
                        Name = $name; Original = $original; Year = $(if ($date -match '^\d{4}') { $Matches[0] })
                        Kind = (Get-CatalogKind -Type $Type -Metadata $entry)
                        TmdbId = $entry.id; ImdbId = $null; Source = 'TMDB'
                        OriginalLanguage = $entry.original_language
                        Votes = [long]$entry.vote_count; Popularity = [double]$entry.popularity
                        Overview = $entry.overview
                        Poster = $(if ($entry.poster_path) { 'https://image.tmdb.org/t/p/w185' + $entry.poster_path })
                    }
                }
                return
            }
        } catch {
            if ($RequireTmdb) {
                if ($_.Exception.GetBaseException().Data['HttpStatusCode'] -in @(401, 403, 429)) { throw }
                throw 'TMDB 搜索失败，请稍后重试。'
            }
        }
    }

    $segment = if ($Type -eq 'movie') { 'movie' } else { 'series' }
    try {
        $data = Invoke-Json -Url ("https://v3-cinemeta.strem.io/catalog/$segment/top/search=$encoded.json") -Timeout 6 -Retry 0
    } catch {
        throw '片名搜索服务暂时无法访问，请稍后重试'
    }
    $checks = 0
    foreach ($entry in @($data.metas | Where-Object { $_ })) {
        $details = $entry
        if ($CheckAnime -and $Type -eq 'tv' -and $checks -lt 5 -and $entry.imdb_id -match '^tt\d+$') {
            $checks++
            try {
                $result = Invoke-Json -Url ("https://v3-cinemeta.strem.io/meta/series/$($entry.imdb_id).json") -Timeout 3 -Retry 0
                if ($result.meta) { $details = $result.meta }
            } catch { }
        }
        [pscustomobject]@{
            Name = $entry.name; Original = $entry.name; Year = $entry.releaseInfo
            Kind = (Get-CatalogKind -Type $Type -Metadata $details)
            TmdbId = $null; ImdbId = $entry.imdb_id; Source = 'Cinemeta'
            OriginalLanguage = $null
            Votes = 0; Popularity = 0.0
            Overview = $details.description
            Poster = $entry.poster
        }
    }
}

function Search-Show {
    param([string]$Query, $Cfg, [switch]$CheckAnime)
    Search-MediaCatalog -Query $Query -Cfg $Cfg -Type tv -CheckAnime:$CheckAnime
}

function Search-Movie {
    param([string]$Query, $Cfg)
    Search-MediaCatalog -Query $Query -Cfg $Cfg -Type movie
}

function ConvertTo-TitleKey {
    param([string]$Text)
    return ($Text.Normalize([Text.NormalizationForm]::FormKD).ToLowerInvariant() -replace '[^\p{L}\p{N}]', '')
}

function Sort-MediaMatches {
    param([object[]]$Items, [string]$Query, [string]$Title, [string]$Year)

    $queryKey = ConvertTo-TitleKey $Query
    $titleKey = ConvertTo-TitleKey $Title
    $ranked = @(foreach ($entry in $Items) {
        $names = @((ConvertTo-TitleKey $entry.Name), (ConvertTo-TitleKey $entry.Original)) | Where-Object { $_ }
        $yearMatch = [bool]($Year -and "$($entry.Year)" -match ('^' + $Year + '(?!\d)'))
        $rank = 0
        if ($queryKey -and $names -contains $queryKey) { $rank = 4 }
        elseif ($titleKey -and $names -contains $titleKey) { $rank = if ($yearMatch) { 4 } else { 3 } }
        elseif ($titleKey) {
            foreach ($name in $names) {
                if ($name.StartsWith($titleKey, [StringComparison]::Ordinal)) { $rank = 2; break }
                if ($name.Contains($titleKey)) { $rank = 1 }
            }
        }
        [pscustomobject]@{ Item = $entry; Rank = $rank; YearMatch = $yearMatch }
    })
    $ranked | Sort-Object -Property @{ Expression = { $_.Rank }; Descending = $true },
        @{ Expression = { $_.YearMatch }; Descending = $true },
        @{ Expression = { $_.Item.Votes }; Descending = $true },
        @{ Expression = { $_.Item.Popularity }; Descending = $true },
        @{ Expression = { $_.Item.Kind -eq 'movie' }; Descending = $true } | ForEach-Object Item
}

function Search-Media {
    param([string]$Query, $Cfg, [switch]$CheckAnime, [switch]$RequireTmdb)

    $title = $Query.Trim()
    $year = ''
    if ($title -match '^(.+?)(?:\s+((?:18|19|20)\d{2})|\s*[(（]((?:18|19|20)\d{2})[)）])$') {
        $title = $Matches[1].Trim()
        $year = if ($Matches[2]) { $Matches[2] } else { $Matches[3] }
    }
    $items = @()
    $failed = $false
    foreach ($kind in 'movie', 'tv') {
        try {
            $items += @(Search-MediaCatalog -Query $title -Cfg $Cfg -Type $kind -CheckAnime:($kind -eq 'tv' -and $CheckAnime) -RequireTmdb:$RequireTmdb)
        } catch {
            if ($RequireTmdb) { throw }
            $failed = $true
        }
    }
    if (-not $items.Count -and $failed) { throw '片名搜索服务暂时无法访问，请稍后重试' }
    Sort-MediaMatches -Items $items -Query $Query -Title $title -Year $year
}

function Search-CinemaMedia {
    param([string]$Query, $Cfg, [switch]$CheckAnime, [ref]$CredentialIssue)

    $primary = Get-TmdbAuth -Cfg $Cfg
    $cooldownKey = $primary.BaseUrl + '|429'
    $until = $script:catalogRoutes[$cooldownKey]
    $bundledIssue = $primary.CredentialSource -eq 'bundled' -and $script:catalogRoutes['tmdb|bundled-rejected']
    if ($bundledIssue -and $CredentialIssue) { $CredentialIssue.Value = 'bundled' }
    if ($primary.Enabled -and -not $bundledIssue -and (!$until -or [datetime]::UtcNow -ge $until)) {
        try { return @(Search-Media -Query $Query -Cfg $Cfg -CheckAnime:$CheckAnime -RequireTmdb) }
        catch {
            $failure = $_.Exception.GetBaseException()
            $status = $failure.Data['HttpStatusCode']
            if ($status -eq 429) {
                $retryUntil = $failure.Data['RetryUntil']
                if (-not $retryUntil -or $retryUntil -le [datetime]::UtcNow) { $retryUntil = [datetime]::UtcNow.AddSeconds(30) }
                $script:catalogRoutes[$cooldownKey] = $retryUntil
            } elseif ($status -in @(401, 403) -and $primary.CredentialSource -in @('local', 'bundled')) {
                if ($CredentialIssue) { $CredentialIssue.Value = $primary.CredentialSource }
                if ($primary.CredentialSource -eq 'bundled') { $script:catalogRoutes['tmdb|bundled-rejected'] = $true }
            } else { throw }
        }
    }
    Search-Media -Query $Query -Cfg @{} -CheckAnime:$CheckAnime
}

function Resolve-MovieImdbId {
    param($Show, $Cfg)
    if ($Show.ImdbId) { return $Show.ImdbId }
    $auth = Get-TmdbAuth -Cfg $Cfg
    if ($Show.TmdbId -and $auth.Enabled) {
        try {
            $u = ($auth.BaseUrl + '/movie/') + $Show.TmdbId + '/external_ids?language=zh-CN' + $auth.KeySuffix
            $j = Invoke-Json -Url $u -Headers $auth.Headers -Timeout 8 -Retry 0
            if ($j.imdb_id) { return $j.imdb_id }
        } catch { }
    }
    return $null
}

# 优先复用搜索结果里的原语言。只在缺少语言时用 IMDb 查 TMDB。
$script:langCache = @{}
function Get-OrigAudio {
    param([string]$ImdbId, [string]$Kind, $Cfg)

    if (-not $ImdbId) { return '' }
    $cacheKey = "${Kind}:$ImdbId"
    if ($script:langCache.ContainsKey($cacheKey)) { return $script:langCache[$cacheKey] }
    $auth = Get-TmdbAuth -Cfg $Cfg
    if (-not $auth.Enabled) { return '' }

    try {
        $findUrl = ($auth.BaseUrl + '/find/') + $ImdbId + '?external_source=imdb_id' + $auth.KeySuffix
        $response = Invoke-Json -Url $findUrl -Headers $auth.Headers -Timeout 6 -Retry 0
        $entry = if ($Kind -eq 'movie') { $response.movie_results | Select-Object -First 1 }
            else { $response.tv_results | Select-Object -First 1 }
        $lang = [string]$entry.original_language
        if (-not $lang -and $entry.id) {
            $detailUrl = "$($auth.BaseUrl)/${Kind}/$($entry.id)?language=zh-CN" + $auth.KeySuffix
            $details = Invoke-Json -Url $detailUrl -Headers $auth.Headers -Timeout 6 -Retry 0
            $lang = [string]$details.original_language
        }
        if ($lang) {
            $lang = $lang.ToLowerInvariant()
            $script:langCache[$cacheKey] = $lang
            return $lang
        }
    } catch { }
    return ''
}

function Get-StreamIndex {
    param([string]$Url)

    # 片源查询优先尝试 Windows 自带的 curl 直连。失败时仍可走应用的代理回退。
    $uri = [uri]$Url
    if ($uri.Scheme -ne 'https' -or $uri.Host -ne 'torrentio.strem.fun' -or
        $uri.AbsolutePath -notmatch '^/stream/(?:movie/tt\d+|series/tt\d+:\d+:\d+)\.json$' -or $uri.Query) {
        throw '片源查询地址无效'
    }
    $curl = Join-Path $env:SystemRoot 'System32\curl.exe'
    if ([IO.File]::Exists($curl)) {
        $tempFile = Join-Path $env:TEMP ('kpsq-sources-' + [guid]::NewGuid().ToString('N') + '.json')
        $process = $null
        try {
            $argsList = @('--noproxy', '*', '--connect-timeout', '5', '--max-time', '12', '--fail',
                '--silent', '--max-filesize', '4194304', '--output', ('"' + $tempFile + '"'), '--', $uri.AbsoluteUri)
            $process = Start-Process -FilePath $curl -ArgumentList $argsList -WindowStyle Hidden -PassThru
            $null = $process.Handle
            if ($process.WaitForExit(13000) -and $process.ExitCode -eq 0 -and [IO.File]::Exists($tempFile)) {
                $reply = [IO.File]::ReadAllText($tempFile, [Text.Encoding]::UTF8) | ConvertFrom-Json -ErrorAction Stop
                if ($reply.PSObject.Properties['streams']) { return $reply }
            }
        } catch { }
        finally {
            if ($process) {
                try { if (-not $process.HasExited) { $process.Kill() } } catch { }
                $process.Dispose()
            }
            Remove-Item -LiteralPath $tempFile -Force -ErrorAction SilentlyContinue
        }
    }
    $result = Invoke-Json -Url $Url -Timeout 8 -Retry 0
    if (-not $result.PSObject.Properties['streams']) { throw '片源服务的响应无效' }
    return $result
}

function Get-MovieStreams {
    param([string]$ImdbId)
    $u = 'https://torrentio.strem.fun/stream/movie/' + $ImdbId + '.json'
    try { return (Get-StreamIndex -Url $u).streams }
    catch { throw '片源服务暂时未返回结果，请重试片源' }
}

function Select-BestMovieSources {
    param([string]$ImdbId, $Cfg, [int]$MaxResults = 12, [string]$Title = '', [string]$OrigTitle = '', [string]$OriginalLanguage = '', [switch]$AllResults)

    Write-Info '正在检索电影片源...'
    $streams = Get-MovieStreams -ImdbId $ImdbId
    if (-not $streams -or $streams.Count -eq 0) { return @() }

    # 原语言：决定"哪条音轨算原声"，非原声的纯配音版会被剔除
    $origAudio = $OriginalLanguage.Trim().ToLowerInvariant()
    if (-not $origAudio) { $origAudio = Get-OrigAudio -ImdbId $ImdbId -Kind 'movie' -Cfg $Cfg }
    Write-Info ("原声音轨：{0}（只保留原声版本）" -f $(if ($origAudio) { $origAudio } else { '未知' }))

    # 片名规范化，用来剔除"Nolan 合集""IMDB TOP 100"这类不相干的合集包
    function Normalize-Title([string]$s) {
        if (-not $s) { return '' }
        $x = $s.ToLowerInvariant().Normalize([Text.NormalizationForm]::FormD) -replace '\p{Mn}', ''
        $x = [regex]::Replace($x, '[^\p{L}\p{N}]+', ' ')
        $x = $x -replace '\s+', ' '
        return $x.Trim()
    }
    $keys = @()
    foreach ($t in @($Title, $OrigTitle)) {
        $n = Normalize-Title $t
        if ($n.Length -ge 3) { $keys += $n }
    }

    $parsed = @()
    foreach ($s in $streams) {
        if (-not $s.infoHash) { continue }
        $p = Parse-Stream $s
        $p.IsPack = $false

        # 合集特征直接毙掉
        $blob = Normalize-Title ("$($p.PackName) $($p.FileName)")
        if ($blob -match '\b(?:collection|boxset|box set|trilogy|movie pack|movies to watch|imdb top|bundle|anthology|essential films|amazing films|epic films|movies\s*\d{1,3}|\d{1,3}\s*movies|films\s*\d+)\b') {
            $p.Blocked = '合集/套装（不是单片）'
            $parsed += $p
            continue
        }

        # 片名必须出现在发布名里（英文字幕组常写英文名，所以中英文都试）
        $mismatch = $false
        if ($keys.Count -gt 0) {
            $hit = $false
            foreach ($k in $keys) { if ($blob -like ('*' + $k + '*')) { $hit = $true; break } }
            if (-not $hit) { $mismatch = $true }
        }

        $p = Set-QualityScore -Item $p -Season 1 -Cfg $Cfg -OrigAudio $origAudio -Movie
        if ($mismatch) { $p.Score -= 60 }
        $parsed += $p
    }


    # 电影不放做种门槛（很多电影只有零星版本，卡门槛会全灭）；做种数已经在排序里体现
    $valid = @($parsed | Where-Object { $_.Blocked -eq '' })
    Write-Info ("候选 {0} 条 -> 合格 {1} 条" -f $parsed.Count, $valid.Count)
    if ($valid.Count -eq 0) { return @() }

    $ordered = @($valid | Group-Object Hash | ForEach-Object {
        $_.Group | Sort-Object -Property @{ Expression = { $_.Score }; Descending = $true },
            @{ Expression = { $_.SizeGB }; Descending = $true } | Select-Object -First 1
    } | Sort-Object -Property Score -Descending)
    if ($AllResults) { return $ordered }
    return @($ordered | Select-Object -First $MaxResults)
}

function Resolve-ImdbId {
    param($Show, $Cfg)
    if ($Show.ImdbId) { return $Show.ImdbId }
    $auth = Get-TmdbAuth -Cfg $Cfg
    if ($Show.TmdbId -and $auth.Enabled) {
        try {
            $u = ($auth.BaseUrl + '/tv/') + $Show.TmdbId + '/external_ids?language=zh-CN' + $auth.KeySuffix
            $j = Invoke-Json -Url $u -Headers $auth.Headers -Timeout 8 -Retry 0
            if ($j.imdb_id) { return $j.imdb_id }
        } catch { }
    }
    return $null
}

function Get-SeasonList {
    param([string]$ImdbId)
    $u = 'https://v3-cinemeta.strem.io/meta/series/' + $ImdbId + '.json'
    $j = Invoke-Json -Url $u -Timeout 12 -Retry 0
    if (-not $j.meta) { return @() }
    $groups = $j.meta.videos | Where-Object { $_.season -ge 1 } | Group-Object season | Sort-Object { [int]$_.Name }
    $list = @()
    foreach ($g in $groups) {
        $list += [pscustomobject]@{ Season = [int]$g.Name; Episodes = $g.Count; ShowName = $j.meta.name }
    }
    return $list
}

# ====================== 片源 ======================
function Get-Streams {
    param([string]$ImdbId, [int]$S, [int]$E = 1)
    $u = 'https://torrentio.strem.fun/stream/series/' + $ImdbId + ':' + $S + ':' + $E + '.json'
    try { return (Get-StreamIndex -Url $u).streams }
    catch { throw '片源服务暂时未返回结果，请重试片源' }
}

function Get-StreamResolution {
    param([string]$FileName, [string]$PackName, [string]$Label)

    # Explicit dimensions outrank source/remaster tags such as 4K or UHD.
    foreach ($text in @($FileName, $PackName, $Label)) {
        if ($text -match '(?i)(?<![a-z0-9])(?:\d{3,4}\s*[x×]\s*(2160|1440|1080|720|576|480|360)|(2160|1440|1080|720|576|480|360)[pi])(?![a-z0-9])') {
            $height = if ($Matches[1]) { $Matches[1] } else { $Matches[2] }
            return "${height}p"
        }
    }
    foreach ($text in @($FileName, $PackName, $Label)) {
        if ($text -match '(?i)(?<![a-z0-9])(?:4k|uhd)(?![a-z0-9])') { return '2160p' }
        if ($text -match '(?i)(?<![a-z0-9])(?:2k|qhd)(?![a-z0-9])') { return '1440p' }
        if ($text -match '(?i)(?<![a-z0-9])fhd(?![a-z0-9])') { return '1080p' }
        if ($text -match '(?i)(?<![a-z0-9])sd(?![a-z0-9])') { return 'SD' }
    }
    return $Label
}

function Parse-Stream {
    param($Stream)

    $lines = @("$($Stream.title)" -split '\r?\n' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $packName = if ($lines.Count) { $lines[0] } else { '' }
    $metadata = @($lines | Select-Object -Skip 1 | Where-Object { $_ -match '👤|💾|⚙|\b\d+(?:[.,]\d+)?\s*(?:[KMGT]i?B)\b' })
    $fileName = $lines | Select-Object -Skip 1 | Where-Object { $_ -notin $metadata } | Select-Object -First 1
    if (-not $fileName -and $Stream.behaviorHints.filename -and $packName -ne $Stream.behaviorHints.filename) {
        $fileName = $Stream.behaviorHints.filename
    }
    $metaText = $metadata -join ' '
    $seeders = 0
    if ($metaText -match '(?:👤|👥|\bseed(?:ers?)?\s*[:=]?)\s*(\d+)') {
        [void][int]::TryParse($Matches[1], [ref]$seeders)
    }
    $sizeGB = 0.0
    $sizePattern = '(\d+(?:[.,]\d+)?)\s*([KMGT]i?B)\b'
    if ($metaText -match ('💾\s*' + $sizePattern) -or $metaText -match $sizePattern) {
        $size = [double]::Parse($Matches[1].Replace(',', '.'), [Globalization.CultureInfo]::InvariantCulture)
        switch -Regex ($Matches[2]) {
            '^T' { $sizeGB = $size * 1024 }
            '^G' { $sizeGB = $size }
            '^M' { $sizeGB = $size / 1024 }
            '^K' { $sizeGB = $size / 1048576 }
        }
    }
    $provider = if ($metaText -match '⚙\uFE0F?\s+(\S+)') { $Matches[1] } else { '' }
    $quality = ("$($Stream.name)" -split '\r?\n' | Where-Object { $_ -and $_ -ne 'Torrentio' } | Select-Object -First 1)
    [pscustomobject]@{
        Hash = "$($Stream.infoHash)"; Name = $Stream.name
        Quality = Get-StreamResolution -FileName $fileName -PackName $packName -Label $quality
        PackName = $packName; FileName = "$fileName"; Seeders = $seeders
        SizeGB = $sizeGB; Provider = $provider
        IsPack = $false; Score = 0; Blocked = ''; HasSubs = $false; SubNote = ''; SubLevel = 0
    }
}

function Get-SourceEstimatedGB {
    param($Item, [int]$Season, [object[]]$Seasons)

    $size = [double]$Item.SizeGB
    if (-not $Item.IsPack -or $size -le 0) { return $size }
    if (-not $Item.FileName) { return 0.0 }
    $seasonEpisodes = @($Seasons | Where-Object { $_.Season -eq $Season } | Select-Object -First 1)
    if ($Item.PackName -match '(?i)\b(?:S|Season\s*)(\d{1,2})\s*[-~]\s*(?:S|Season\s*)?(\d{1,2})(?!\d)') {
        $first = [int]$Matches[1]
        $last = [int]$Matches[2]
        $seasonEpisodes = @($Seasons | Where-Object { $_.Season -ge $first -and $_.Season -le $last })
        if ($first -gt $last -or $seasonEpisodes.Count -ne ($last - $first + 1)) { return 0.0 }
    }
    if (-not $seasonEpisodes.Count) { return 0.0 }
    return $size * [double]($seasonEpisodes | Measure-Object -Property Episodes -Sum).Sum
}

function Get-SourceSizeText {
    param($Item, [int]$Season, [object[]]$Seasons, [switch]$Movie)

    if ([double]$Item.SizeGB -le 0) { return '大小未知' }
    $displaySize = if ($Item.SizeGB -lt 0.1) { '{0:N1} MB' -f ($Item.SizeGB * 1024) } else { '{0:N2} GB' -f $Item.SizeGB }
    if ($Movie -or -not $Item.IsPack) { return $displaySize }
    if (-not $Item.FileName) { return "片源报告 $displaySize" }
    $estimatedSize = Get-SourceEstimatedGB -Item $Item -Season $Season -Seasons $Seasons
    if ($estimatedSize -le 0) { return "$displaySize/集 · 总大小未知" }
    return '{0}/集 · 总计约 {1:N2} GB' -f $displaySize, $estimatedSize
}

function Set-QualityScore {
    param($Item, [int]$Season, $Cfg, [string]$OrigAudio = '', [switch]$Movie)

    $txt = ("$($Item.PackName) $($Item.FileName) $($Item.Quality)").ToLower()

    # 一票否决：枪版 / 盗录 / 假4K / 非原音
    foreach ($b in @('camrip', 'hdcam', 'tsrip', 'telesync', 'hdts', 'dvdscr', 'screener',
            'predvd', 'hqcam', 'newsource', 'ai upscale', 'ai-upscale', 'upscaled',
            'kubik', 'alexfilm', 'дубляж', 'лицензия')) {
        if ($txt -match [regex]::Escape($b)) { $Item.Blocked = '枪版/盗录/假4K/非原音'; return $Item }
    }

    # HDTV：电视台录制，带台标和插播广告
    if ($txt -match 'hdtv') {
        if (-not $Cfg.allow_hdtv) { $Item.Blocked = 'HDTV 录制（带台标/广告）'; return $Item }
    }

    # 俄语/外语配音版（西里尔标题、已知俄语配音组）——对中文用户没意义
    if (($OrigAudio -ne 'ru' -and $txt -match '[\u0400-\u04FF]') -or
        $txt -match '(?i)\b(lostfilm|selena|amedia|foxcrime|kubik|alexfilm|goblin|hdrezka)\b' -or
        $txt -match '(?i)\b(mvo|dvo|avo|dub)\s*\(') {
        $Item.Blocked = '外语配音版（非原音）'; return $Item
    }

    # 画质硬约束：只要 1080p / 2K
    if ($Cfg.quality -eq '1080p') {
        if ($Item.Quality -eq '2160p') { $Item.Blocked = '4K（配置只要 1080p/2K）'; return $Item }
        if ($Item.Quality -in @('720p', '576p', '480p', '360p', 'SD')) { $Item.Blocked = '低于 1080p'; return $Item }
    }

    # 整季包判定：只看包名（PackName），不看里面的文件名
    # 否则 S05 整季包会因为内含 S05E01 的文件名被误判成单集
    # 注意分隔符：S05.E01 / S05.EP01 / S05_E01 都算单集，别当成整季
    $packTxt = ("$($Item.PackName)").ToLower()
    $sep = '[\s._\-]*'
    $hasRange = ($packTxt -match ('s\d{1,2}' + $sep + 'e(?:p)?\d{1,3}' + $sep + '[-~至]' + $sep + 'e?(?:p)?\d{1,3}')) -or
                ($packTxt -match ('s\d{1,2}' + $sep + '[-~]' + $sep + 's?\d{1,2}(?!\d)')) -or
                ($packTxt -match '完整版|全集|全\d+集')
    $hasSeasonWord = ($packTxt -match ('season\s*0?' + $Season + '(?!\d)')) -or ($packTxt -match ('(^|[^a-z0-9])s0?' + $Season + '(?!\d)'))
    $hasSingleEp = $packTxt -match ('s0?' + $Season + $sep + 'e(?:p)?\d{1,3}')
    $Item.IsPack = -not $Movie -and ($hasRange -or ($hasSeasonWord -and -not $hasSingleEp))

    $score = 0

    # ---- 全原声：只留带原音轨的版本 ----
    # 多音轨（Dual Audio / MULTi）里原音轨都在，保留并加分；
    # 纯配音版（English Dub / 独语 ITA FRE GER …）按"这部片子的原语言"判定后直接毙掉，
    # 原语言查不到时才退回老办法：英语配音版 + 纯外语配音版一律不要
    $dualAudio = [bool]($txt -match '(?i)dual[\s._-]?audio|multi[\s._-]?audio|multi\s+audio|2audio|双音轨|\bmulti(?![\s._-]?subs?\b)\b')
    $dubMap = @(
        @{ L = 'en'; R = '(?i)english\s*dub|eng\s*dub|\bdubbed\b|\bdubs?\b|\(dub\)' },
        @{ L = 'it'; R = '(?i)\bita\b|\bitalian\b' },
        @{ L = 'fr'; R = '(?i)\bfre\b|\bfra\b|\bvff\b|\bvfq\b|truefrench|\bfrench\b' },
        @{ L = 'de'; R = '(?i)\bger\b|\bdeu\b|german|deutsch' },
        @{ L = 'es'; R = '(?i)\bspa\b|latino|spanish' },
        @{ L = 'ru'; R = '(?i)\brus\b|russian|дубляж' },
        @{ L = 'pt'; R = '(?i)\bpor\b|portuguese' },
        @{ L = 'pl'; R = '(?i)\bpol\b|polish' },
        @{ L = 'tr'; R = '(?i)\btur\b|turkish' },
        @{ L = 'ko'; R = '(?i)\bkor\b|korean\s*dub' },
        @{ L = 'zh'; R = '国语|国配|国粤|mandarin\s*dub' }
    )
    $origRes = @{
        'en' = '(?i)\beng\b|english';  'ja' = '(?i)\bjap\b|\bjpn\b|japanese'
        'ko' = '(?i)\bkor\b|korean';   'fr' = '(?i)\bfre\b|\bfra\b|\bvff\b|french'
        'de' = '(?i)\bger\b|\bdeu\b|german|deutsch'; 'es' = '(?i)\bspa\b|spanish|latino'
        'ru' = '(?i)\brus\b|russian';  'it' = '(?i)\bita\b|italian'
        'pt' = '(?i)\bpor\b|portuguese'; 'zh' = '(?i)\bchi\b|chinese|国语'
    }
    $dubLangs = @()
    foreach ($d in $dubMap) { if ($txt -match $d.R) { $dubLangs += $d.L } }
    $dubLangs = @($dubLangs | Select-Object -Unique)

    # 可接受的"原声"语种：TMDB 的 original_language + spoken_languages
    # （Léon 这种原语言标 fr、实际英语片，两种音轨都算原声）
    $allowed = @()
    if ($OrigAudio) {
        $allowed = @("$OrigAudio".ToLower() -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    }
    $hasOrigMark = $false
    foreach ($a in $allowed) {
        if ($origRes.ContainsKey($a) -and ($txt -match $origRes[$a])) { $hasOrigMark = $true; break }
    }

    if (-not $dualAudio -and $dubLangs.Count -gt 0) {
        if ($allowed.Count -gt 0) {
            $okLangs = @($dubLangs | Where-Object { $allowed -contains $_ })
            if ($okLangs.Count -eq 0 -and (-not $hasOrigMark)) {
                $Item.Blocked = '非原声（纯配音版：' + ($dubLangs -join '/') + '）'
                return $Item
            }
        } else {
            $hasJa = [bool]($txt -match '(?i)\bjap\b|\bjpn\b|japanese')
            $bad = @($dubLangs | Where-Object { $_ -ne 'ja' })
            if ((-not $hasJa) -and $bad.Count -gt 0) {
                $Item.Blocked = '非原声（纯配音版：' + ($bad -join '/') + '）'
                return $Item
            }
        }
    }
    if ($Item.Quality -eq '2160p') { $score += 110 }
    elseif ($Item.Quality -eq '1440p') { $score += 105 }
    elseif ($Item.Quality -eq '1080p') { $score += 100 }
    elseif ($Item.Quality -eq '720p') { $score += 25 }
    else { $score += 5 }

    if ($txt -match 'remux') { $score += 25 }
    elseif ($txt -match 'bluray|bdrip|blu-ray') { $score += 20 }
    elseif ($txt -match 'web-?dl') { $score += 18 }
    elseif ($txt -match 'webrip|\bweb\b') { $score += 12 }
    elseif ($txt -match 'hdtv') { $score += 2 }

    if ($txt -match 'x265|h\.?265|hevc') { $score += 8 }
    if ($txt -match 'hdr10|hdr|dolby\.?vision') { $score += 5 }
    if ($txt -match 'atmos|truehd|dts-hd') { $score += 3 }
    if ($txt -match 'repack|proper') { $score += 3 }
    if ($txt -match 'internal') { $score += 2 }
    if ($dualAudio) { $score += 8 }

    # 字幕只用于界面星级显示，不参与排序（做种数优先）

    # ---- 字幕分级 ----
    # 3 = 明确中文（CHS/CHT/中字/双语/MultiSub）
    # 2 = 流媒体原档（NF/AMZN 等，官方通常含中文轨）
    # 1 = 只标了 MULTi/SUBS，可能含字幕但不保证中文
    # 0 = 无任何字幕标记
    $Item.SubLevel = 0

    if ($txt -match '(?i)\b(chs|cht|chi|chinese|mandarin)\b|中字|简中|繁中|简体|繁体|双语|简繁') {
        $Item.SubLevel = 3
        $Item.SubNote = '明确中文标记'

    }
    if ($txt -match '(?i)multisub|multi-?sub|multisubs|multi\.sub') {
        if ($Item.SubLevel -lt 3) { $Item.SubLevel = 3; $Item.SubNote = '多语言字幕包' }

    }
    if ($txt -match '(?i)(^|[^a-z])(nf|netflix)([^a-z]|$)') {
        if ($Item.SubLevel -lt 2) {
            $Item.SubLevel = 2
            if (-not $Item.SubNote) { $Item.SubNote = 'Netflix 原档（含官方字幕）' }
        }

    } elseif ($txt -match '(?i)(^|[^a-z])(amzn|dsnp|atvp|hmax|pcok|hulu)([^a-z]|$)') {
        if ($Item.SubLevel -lt 2) {
            $Item.SubLevel = 2
            if (-not $Item.SubNote) { $Item.SubNote = '流媒体原档（含英文字幕）' }
        }

    }
    if ($txt -match '(?i)(^|[^a-z])(multi|subs|subbed)([^a-z]|$)') {
        if ($Item.SubLevel -lt 1) {
            $Item.SubLevel = 1
            if (-not $Item.SubNote) { $Item.SubNote = '标注含字幕（未注明中文）' }
        }

    }

    $Item.HasSubs = ($Item.SubLevel -ge 2)

    # ---- 硬性过滤：只要单季 ----
    if ($Cfg.single_season_only -and -not $Movie) {
        $multiSeason = ($txt -match '(?i)s\d{1,2}\s*[-~]\s*s?\d{1,2}\b') -or
                       ($txt -match '(?i)season\s*\d{1,2}\s*[-~]') -or
                       ($txt -match '(?i)seasons?\s*\d{1,2}\s*(to|thru|through)\s*\d{1,2}') -or
                       ($txt -match '(?i)\b(integrale|completa|integraal|komplett|saisons|stagioni|seasons)\b') -or
                       ($packTxt -match '全剧|全部季|\b(?:complete series|complete collection|series complete)\b')
        if ($multiSeason) { $Item.Blocked = '全剧合集（要求单季）'; return $Item }
    }

    # ---- 硬性过滤：必须有可信的中文字幕标记 ----
    if ($Cfg.require_subs) {
        $needLevel = 2
        if ($Cfg.sub_quality -eq 'strict') { $needLevel = 3 }
        if ($Item.SubLevel -lt $needLevel) {
            $Item.Blocked = '无可靠中文字幕标记'
            return $Item
        }
    }

    # 非原声语言的版本降权（原语言已知时以原语言为准，避免把法语片判成外语版）
    $langTags = '\b(ita|fre|vff|vfq|truefrench|ger|deutsch|spa|latino|rus|pol|cze|hun|tur|hin|kor|jpn|vostfr|italian|german|spanish|russian|french)\b'
    if (($txt -match $langTags) -and (-not $hasOrigMark) -and ($txt -notmatch '\b(eng|english)\b')) { $score -= 35 }

    # 做种数主导排序：每个做种 +1 分，最高 150 分（做种越多越靠前）
    $score += [Math]::Min(150, [int]$Item.Seeders)
    if ($Item.IsPack) { $score += 15 }

    $Item.Score = $score
    return $Item
}

function Select-BestSources {
    param([string]$ImdbId, [int]$Season, $Cfg, [int]$MaxResults = 8, [string]$OriginalLanguage = '', [switch]$AllResults)

    Write-Info "正在检索第 $Season 季片源..."
    $streams = Get-Streams -ImdbId $ImdbId -S $Season -E 1
    if (-not $streams -or $streams.Count -eq 0) { return @() }

    # 原语言：决定"哪条音轨算原声"，非原声的纯配音版会被剔除
    $origAudio = $OriginalLanguage.Trim().ToLowerInvariant()
    if (-not $origAudio) { $origAudio = Get-OrigAudio -ImdbId $ImdbId -Kind 'tv' -Cfg $Cfg }
    Write-Info ("原声音轨：{0}（只保留原声版本）" -f $(if ($origAudio) { $origAudio } else { '未知' }))

    $parsed = @()
    foreach ($s in $streams) {
        if (-not $s.infoHash) { continue }
        $p = Parse-Stream $s
        $p = Set-QualityScore -Item $p -Season $Season -Cfg $Cfg -OrigAudio $origAudio
        $parsed += $p
    }

    # 同一种子可能为正片、特典、附件各返回一条。优先选符合条件的正片。
    $parsed = @($parsed | Group-Object Hash | ForEach-Object {
        $_.Group | Where-Object {
            $_.FileName -notmatch '(?i)(?:^|[/\\\[ ])(?:menu|NCOP|NCED|sample|preview|预告|特典)(?:[. \]_/\\-]|$)|\.(?:jpg|png|txt|nfo|ass|srt|ssa|sup)$'
        } | Sort-Object -Property @{ Expression = { $_.Blocked -eq '' }; Descending = $true },
            @{ Expression = { $_.SizeGB }; Descending = $true } | Select-Object -First 1
    })

    $blocked = @($parsed | Where-Object { $_.Blocked -ne '' })
    $valid = @($parsed | Where-Object { $_.Blocked -eq '' -and $_.Seeders -ge $Cfg.min_seeders })

    Write-Info ("候选 {0} 条 -> 排除 {1} 条 -> 合格 {2} 条" -f $parsed.Count, $blocked.Count, $valid.Count)

    if ($valid.Count -eq 0) { return @() }

    $packs = @($valid | Where-Object { $_.IsPack } | Sort-Object -Property Score -Descending)
    $single = @($valid | Where-Object { -not $_.IsPack } | Sort-Object -Property Score -Descending)

    $ordered = @()
    $ordered += $packs
    $ordered += $single
    if ($AllResults) { return $ordered }
    return @($ordered | Select-Object -First $MaxResults)
}

# ====================== 下载（aria2 RPC + 实时进度）======================
function New-Magnet {
    param($Item)
    if ($Item.Hash -notmatch '^(?:[a-f0-9]{40}|[a-z2-7]{32})$') { throw '片源磁力标识无效' }
    $dn = $Item.PackName
    if (-not $dn) { $dn = $Item.FileName }
    if (-not $dn) { $dn = 'video' }
    $trackers = @(
        'udp://tracker.opentrackr.org:1337/announce',
        'udp://open.tracker.cl:1337/announce',
        'udp://tracker.openbittorrent.com:6969/announce',
        'udp://tracker.torrent.eu.org:451/announce',
        'udp://exodus.desync.com:6969/announce',
        'udp://open.stealth.si:80/announce'
    )
    $tr = ($trackers | ForEach-Object { '&tr=' + [uri]::EscapeDataString($_) }) -join ''
    return 'magnet:?xt=urn:btih:' + $Item.Hash + '&dn=' + [uri]::EscapeDataString($dn) + $tr
}

function Invoke-AriaDownload {
    param([string]$Magnet, [string]$Dir, [string]$AriaPath)

    Start-AriaEngine -Directory $Dir -Executable $AriaPath
    $options = @{ dir = $Dir; 'seed-time' = '0' }
    return (Invoke-Aria2 'aria2.addUri' @(@($Magnet), $options))
}

# ====================== 导入整理 ======================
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

. (Join-Path $MediaCoreDir '媒体入库.ps1')

# ====================== 离线元数据 ======================
function Find-DesktopExecutable {
    param([string]$Name, [string]$Configured, [string]$ToolFolder, [string[]]$Fallback)

    $localCopy = Join-Path $MediaCoreDir ("tools\{0}\{1}" -f $ToolFolder, $Name)
    foreach ($candidate in (@($Configured, $localCopy) + @($Fallback))) {
        if ($candidate -and [IO.File]::Exists($candidate)) { return $candidate }
    }
    $command = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue |
        Where-Object { $Name -ne 'python.exe' -or $_.Source -notlike '*\Microsoft\WindowsApps\*' } | Select-Object -First 1
    if ($command) { return $command.Source }
}

function Find-Python {
    $pathCandidates = @(
        Get-ChildItem -LiteralPath (Join-Path $env:LOCALAPPDATA 'Programs\Python') -Directory -Filter 'Python*' -ErrorAction SilentlyContinue |
            Sort-Object Name -Descending | ForEach-Object { Join-Path $_.FullName 'python.exe' }
    )
    Find-DesktopExecutable -Name 'python.exe' -Configured $cfg.python -ToolFolder 'python' -Fallback $pathCandidates
}

function Invoke-MakeNfo {
    param([string]$ShowDir)

    $script = Join-Path $MediaCoreDir 'make-nfo.py'
    if (-not (Test-Path $script)) { Write-Warn2 '缺少 make-nfo.py，跳过元数据生成'; return $false }
    $py = Find-Python
    if (-not $py) { Write-Warn2 '没找到 Python，跳过元数据生成'; return $false }

    try {
        $out = & $py -X utf8 $script $ShowDir 2>&1
        foreach ($l in $out) { Write-Host ("    " + $l) -ForegroundColor DarkGray }
        if ($LASTEXITCODE -ne 0) { throw "make-nfo.py 退出码 $LASTEXITCODE" }
        return $true
    } catch {
        Write-Warn2 ('生成元数据失败: ' + $_.Exception.Message)
        return $false
    }
}
