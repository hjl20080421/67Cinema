$script:lookupCache = [ordered]@{}
$script:catalogRoutes = [hashtable]::Synchronized(@{})
$script:langCache = [hashtable]::Synchronized(@{})

function Get-LookupKey {
    param($Show)
    $type = if ($Show.Kind -eq 'movie') { 'movie' } else { 'tv' }
    if ($Show.TmdbId) { return "${type}:tmdb:$($Show.TmdbId)" }
    if ($Show.ImdbId) { return "${type}:imdb:$($Show.ImdbId)" }
    return $null
}

function Get-LookupCache {
    param([string]$Key)

    if (-not $Key -or -not $script:lookupCache.Contains($Key)) { return $null }
    $entry = $script:lookupCache[$Key]
    if ($entry.Expires -gt [datetime]::UtcNow) { return $entry.Result }
    $script:lookupCache.Remove($Key)
    return $null
}

function Set-LookupResult {
    param([string]$Kind, $Result)

    $script:search.ImdbId = $Result.ImdbId
    if ($Result.ImdbId -and $script:search.Show) { $script:search.Show.ImdbId = $Result.ImdbId }
    if ($Kind -eq 'seasons') {
        $script:search.Seasons = @($Result.Items | Where-Object { $_ })
        Set-SearchStage 'seasons'
    } else {
        $script:search.Streams = @($Result.Items | Where-Object { $_ })
        Set-SearchStage 'streams'
    }
}

function Retry-MediaLookup {
    switch ($script:search.LookupKind) {
        'seasons' { Start-SeasonLoad -Show $script:search.Show -Reload }
        'streams' { Start-StreamLoad -Season $script:search.Season -Reload }
        default { Start-ShowSearch }
    }
}

function Start-SeasonLoad {
    param($Show, [switch]$Reload)
    if (-not $Show -or $script:job) { return }
    $script:search.Show = $Show
    $script:search.Kind = $Show.Kind
    $script:search.ImdbId = $Show.ImdbId
    $script:search.Seasons = @()
    $script:search.LookupKind = 'seasons'
    $identity = Get-LookupKey $Show
    $cacheKey = if ($identity) { "seasons:$identity" }
    if (-not $Reload) {
        $saved = Get-LookupCache $cacheKey
        if ($saved) { Set-LookupResult -Kind 'seasons' -Result $saved; return }
    }
    Set-SearchStage 'loading' ((Get-UiText '正在读取「{0}」的季列表…') -f $Show.Name)
    $body = @'
param($Show, [string]$Lib, [hashtable]$Routes)
$ErrorActionPreference = 'Stop'
. $Lib
$script:catalogRoutes = $Routes
$cfg = Load-Config
$imdb = Resolve-ImdbId -Show $Show -Cfg $cfg
if (-not $imdb) { throw '无法获取这部剧的 IMDb 编号，请重试' }
$seasons = @(Get-SeasonList -ImdbId $imdb)
if (-not $seasons.Count) { throw '这部剧在 Cinemeta 上还没有季集数据' }
[pscustomobject]@{ ImdbId = $imdb; Items = $seasons }
'@
    Start-BgJob -Kind 'seasons' -Body $body -ArgMap @{ Show = $Show; Lib = $LibScript; Routes = $script:catalogRoutes } -CacheKey $cacheKey
}

function Start-MovieLoad {
    param($Show)
    if (-not $Show -or $script:job) { return }
    $script:search.Show = $Show
    $script:search.Kind = 'movie'
    $script:search.ImdbId = $Show.ImdbId
    $script:search.Seasons = @()
    Start-StreamLoad -Season 1
}

function Start-StreamLoad {
    param([int]$Season, [switch]$Reload)
    $show = $script:search.Show
    if ($script:job -or -not $show -or $Season -lt 1) { return }
    $movie = $script:search.Kind -eq 'movie'
    if (-not $movie -and -not $script:search.ImdbId) { return }
    $script:search.LookupKind = 'streams'
    $script:search.Season = $Season
    if (-not $Reload) { $ui.ResolutionAll.IsChecked = $true }
    $identity = Get-LookupKey $show
    $cacheKey = if ($identity) {
        $settingsStamp = [IO.File]::GetLastWriteTimeUtc($ConfigPath).Ticks
        "streams:${identity}:${Season}:$settingsStamp"
    }
    if (-not $Reload) {
        $saved = Get-LookupCache $cacheKey
        if ($saved) { Set-LookupResult -Kind 'streams' -Result $saved; return }
    }
    $message = if ($movie) { (Get-UiText '正在检索「{0}」的片源…') -f $show.Name } else { (Get-UiText '正在检索第 {0} 季的片源…') -f $Season }
    Set-SearchStage 'loading' $message
    $body = @'
param($Show, [string]$ImdbId, [int]$Season, [bool]$Movie, [string]$Lib, [hashtable]$Routes, [hashtable]$Languages)
$ErrorActionPreference = 'Stop'
. $Lib
$script:catalogRoutes = $Routes
$script:langCache = $Languages
$cfg = Load-Config
# Load every eligible resolution so the desktop filter can switch without refetching.
$cfg.quality = 'auto'
if ($Movie) {
    if (-not $ImdbId) { $ImdbId = Resolve-MovieImdbId -Show $Show -Cfg $cfg }
    if (-not $ImdbId) { throw '无法获取这部电影的 IMDb 编号，请重试' }
    $items = @(Select-BestMovieSources -ImdbId $ImdbId -Cfg $cfg -AllResults -Title $Show.Name -OrigTitle $Show.Original -OriginalLanguage $Show.OriginalLanguage)
} else {
    $items = @(Select-BestSources -ImdbId $ImdbId -Season $Season -Cfg $cfg -AllResults -OriginalLanguage $Show.OriginalLanguage)
}
[pscustomobject]@{ ImdbId = $ImdbId; Items = $items }
'@
    Start-BgJob -Kind 'streams' -Body $body -ArgMap @{
        Show = $show; ImdbId = $script:search.ImdbId; Season = $Season; Movie = $movie
        Lib = $LibScript; Routes = $script:catalogRoutes; Languages = $script:langCache
    } -CacheKey $cacheKey
}
