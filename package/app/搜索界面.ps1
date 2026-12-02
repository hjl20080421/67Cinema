Import-Module (Join-Path $ScriptDir 'SearchSession.psm1') -Scope Local
$searchSession = New-SearchSession
Set-CatalogCaches -Routes $searchSession.Routes -Languages $searchSession.Languages
. (Join-Path $ScriptDir '搜索海报.ps1')

function Get-TileBrush {
    param([string]$Seed)
    $palette = @('#302346', '#233239', '#32351E', '#392638', '#2B2C49')
    if (-not $Seed) { $Seed = 'x' }
    $h = 0
    foreach ($ch in $Seed.ToCharArray()) { $h = ($h * 31 + [int]$ch) % 100000 }
    return $palette[$h % $palette.Count]
}

function New-SearchPoster {
    param([string]$Name, [string]$PosterUrl = '')

    $wrap = New-Object Windows.Controls.Grid
    $wrap.Width = 72
    $wrap.Height = 106
    $wrap.ClipToBounds = $true
    $wrap.Margin = '0,0,13,0'

    $tile = New-Object Windows.Controls.Border
    $tile.CornerRadius = [Windows.CornerRadius]::new(7)
    $tile.Background = [Windows.Media.BrushConverter]::new().ConvertFromString((Get-TileBrush $Name))

    $ch = '?'
    if ($Name) { $ch = $Name.Substring(0, 1) }
    $tb = New-Object Windows.Controls.TextBlock
    $tb.Text = $ch
    $tb.FontSize = 23
    $tb.FontWeight = 'SemiBold'
    $tb.Foreground = $brushes.textMain
    $tb.HorizontalAlignment = 'Center'
    $tb.VerticalAlignment = 'Center'
    $tile.Child = $tb
    $wrap.Children.Add($tile) | Out-Null
    Add-SearchPoster -Container $wrap -Url $PosterUrl
    $wrap.Clip = [Windows.Media.RectangleGeometry]::new([Windows.Rect]::new(0, 0, $wrap.Width, $wrap.Height), 7, 7)
    $wrap.VerticalAlignment = 'Center'
    return $wrap
}

function New-SearchCard {
    param($Show)

    $card = [Windows.Controls.Border]::new()
    $card.Style = $win.FindResource('Row')
    $card.Margin = '0,0,9,9'
    $card.Padding = '12,12'
    $layout = [Windows.Controls.DockPanel]::new()
    $poster = New-SearchPoster -Name $Show.Name -PosterUrl $Show.Poster
    [Windows.Controls.DockPanel]::SetDock($poster, 'Left')
    [void]$layout.Children.Add($poster)

    $info = [Windows.Controls.Grid]::new()
    $info.RowDefinitions.Add([Windows.Controls.RowDefinition]::new())
    $actions = [Windows.Controls.RowDefinition]::new(); $actions.Height = 'Auto'
    $info.RowDefinitions.Add($actions)

    $copy = [Windows.Controls.StackPanel]::new()
    $title = [Windows.Controls.TextBlock]::new()
    $title.Text = $Show.Name
    $title.ToolTip = $Show.Name
    $title.FontSize = 15; $title.FontWeight = 'Bold'
    $title.TextTrimming = 'CharacterEllipsis'
    [void]$copy.Children.Add($title)

    $meta = [Windows.Controls.StackPanel]::new()
    $meta.Margin = '0,5,0,0'; $meta.Orientation = 'Horizontal'
    [void]$meta.Children.Add((New-UiBadge (Get-UiText (Get-MediaKindLabel $Show.Kind)) -Accent:($Show.Kind -eq 'movie')))
    if ($Show.Year) {
        $year = [Windows.Controls.TextBlock]::new()
        $year.Text = $Show.Year; $year.Foreground = $brushes.textSub
        $year.FontFamily = [Windows.Media.FontFamily]::new('Segoe UI')
        $year.FontSize = 12; $year.Margin = '8,0,0,0'; $year.VerticalAlignment = 'Center'
        [void]$meta.Children.Add($year)
    }
    [void]$copy.Children.Add($meta)

    $summaryText = if ($Show.Original -and $Show.Original -ne $Show.Name) { $Show.Original } else { $Show.Overview }
    if ($summaryText) {
        $summary = [Windows.Controls.TextBlock]::new()
        $summary.Text = ($summaryText -replace '\s+', ' ').Trim()
        $summary.TextTrimming = 'CharacterEllipsis'; $summary.Foreground = $brushes.textSub
        $summary.FontSize = 11; $summary.Margin = '0,5,0,0'
        $summary.ToolTip = if ($Show.Overview) { $Show.Overview } else { $summary.Text }
        [void]$copy.Children.Add($summary)
    }
    [void]$info.Children.Add($copy)

    $btn = New-Btn -Text $(if ($Show.Kind -eq 'movie') { (Get-UiText '查看片源') } else { (Get-UiText '查看季') }) -Fg $brushes.accent
    $btn.Tag = $Show; $btn.HorizontalAlignment = 'Right'; $btn.Margin = '0,5,0,0'
    $btn.Add_Click({ param($s, $e) if ($s.Tag.Kind -eq 'movie') { Start-MovieLoad $s.Tag } else { Start-SeasonLoad $s.Tag } })
    [Windows.Controls.Grid]::SetRow($btn, 1)
    [void]$info.Children.Add($btn)
    [void]$layout.Children.Add($info)
    $card.Child = $layout
    return $card
}


function New-StreamCard {
    param($Item)

    $card = New-Object Windows.Controls.Border
    $card.Style = $win.FindResource('Row')

    $g = New-Object Windows.Controls.Grid
    $r2 = New-Object Windows.Controls.RowDefinition; $r2.Height = 'Auto'
    $g.RowDefinitions.Add((New-Object Windows.Controls.RowDefinition))
    $g.RowDefinitions.Add($r2)
    $c1 = New-Object Windows.Controls.ColumnDefinition
    $c2 = New-Object Windows.Controls.ColumnDefinition; $c2.Width = 'Auto'
    $g.ColumnDefinitions.Add($c1); $g.ColumnDefinitions.Add($c2)

    $title = New-Object Windows.Controls.TextBlock
    $title.Text = $Item.PackName
    if (-not $title.Text) { $title.Text = $Item.FileName }
    if (-not $title.Text) { $title.Text = $Item.Name }
    $title.FontSize = 13
    $title.FontWeight = 'SemiBold'
    $title.Foreground = $brushes.textMain
    $title.TextTrimming = 'CharacterEllipsis'
    [Windows.Controls.Grid]::SetColumn($title, 0)
    $g.Children.Add($title) | Out-Null

    $size = New-Object Windows.Controls.TextBlock
    $size.Text = Get-SourceSizeText -Item $Item -Season $searchSession.Season -Seasons $searchSession.Seasons -Movie:($searchSession.Kind -eq 'movie')
    $size.MinWidth = 176
    $size.TextAlignment = 'Right'
    $size.TextTrimming = 'None'
    $size.FontSize = 12
    $size.Foreground = $brushes.textSub
    $size.HorizontalAlignment = 'Right'
    [Windows.Controls.Grid]::SetColumn($size, 1)
    $g.Children.Add($size) | Out-Null

    $sub = New-Object Windows.Controls.Grid
    $sub.Margin = '0,7,0,0'
    $sc1 = New-Object Windows.Controls.ColumnDefinition
    $sc2 = New-Object Windows.Controls.ColumnDefinition; $sc2.Width = 'Auto'
    $sub.ColumnDefinitions.Add($sc1); $sub.ColumnDefinitions.Add($sc2)
    [Windows.Controls.Grid]::SetRow($sub, 1)
    [Windows.Controls.Grid]::SetColumnSpan($sub, 2)
    $g.Children.Add($sub) | Out-Null

    $meta = New-Object Windows.Controls.TextBlock
    $meta.FontSize = 11.5
    $meta.Foreground = $brushes.textSub
    $meta.TextTrimming = 'CharacterEllipsis'
    $meta.VerticalAlignment = 'Center'
    $bits = @()
    if ($Item.Quality) { $bits += $(if ($Item.Quality -eq '2160p') { '4K' } else { $Item.Quality }) }
    switch ([int]$Item.SubLevel) {
        3 { $bits += (Get-UiText '★★★ 明确中文') }
        2 { $bits += (Get-UiText '★★ 官方字幕') }
        1 { $bits += (Get-UiText '★ 可能含字幕') }
    }
    $bits += ((Get-UiText '{0} 做种') -f $Item.Seeders)
    if ($multiSeason) { $bits += (Get-UiText '多季合集') }
    elseif ($Item.IsPack) { $bits += (Get-UiText '整季包') }
    $meta.Text = ($bits -join '   ·   ')
    [Windows.Controls.Grid]::SetColumn($meta, 0)
    $sub.Children.Add($meta) | Out-Null

    $btn = New-AccentBtn (Get-UiText '下载')
    $btn.Tag = $Item
    $btn.Add_Click({ param($s, $e) Start-Download $s.Tag })
    [Windows.Controls.Grid]::SetColumn($btn, 1)
    $sub.Children.Add($btn) | Out-Null

    $card.Child = $g
    return $card
}

function New-SearchToast {
    param([string]$Text, $Color)
    $card = [Windows.Controls.Border]::new()
    $card.Style = $win.FindResource('Card')
    $card.Padding = '15,12'
    $row = [Windows.Controls.DockPanel]::new()
    $marker = [Windows.Controls.Border]::new()
    $marker.Width = 3; $marker.Background = $Color
    $marker.CornerRadius = [Windows.CornerRadius]::new(2)
    $marker.Margin = '0,0,11,0'
    [void]$row.Children.Add($marker)
    $label = [Windows.Controls.TextBlock]::new()
    $label.Text = $Text; $label.TextWrapping = 'Wrap'
    [void]$row.Children.Add($label)
    $card.Child = $row
    return $card
}

function Render-Search {
    $panel = $ui.PanelSearch
    $script:posterTargets = [ordered]@{}
    $panel.Children.Clear()
    $s = $searchSession
    $sources = @($searchSession.Results | ForEach-Object Source | Where-Object { $_ } | Select-Object -Unique)
    $tmdb = Get-TmdbAuth -Cfg $cfg
    $until = $searchSession.Routes[$tmdb.BaseUrl + '|429']
    $usingPublic = @($sources | Where-Object { $_ -in @('Cinemeta','TitleAliases','Wikidata') }).Count -gt 0 -or
        $searchSession.FallbackReason -or $searchSession.CredentialIssue -or -not $tmdb.Enabled -or
        ($sources.Count -eq 0 -and $until -and [datetime]::UtcNow -lt $until)
    $sourceLabel = if ($usingPublic) { '搜索源：公共目录' } else { '搜索源：TMDB' }
    $ui.SearchSourceText.Text = Get-UiText $sourceLabel
    $ui.SourceResolutionBar.Visibility = if ($s.Stage -eq 'streams') { 'Visible' } else { 'Collapsed' }

    switch ($s.Stage) {
        'idle' {
            [void]$panel.Children.Add((New-EmptyCard 'Search' (Get-UiText '按片名找片源') (Get-UiText '同名作品可以加上发行年份，也可以先选电影、电视剧或番剧。')))
        }
        'loading' {
            $panel.Children.Add((New-SearchToast $s.Message $brushes.accent)) | Out-Null
        }
        'error' {
            $panel.Children.Add((New-SearchToast $s.Message $brushes.danger)) | Out-Null
            $label = switch ($s.LookupKind) { 'streams' { (Get-UiText '重试片源') }; 'seasons' { (Get-UiText '重试季列表') }; default { (Get-UiText '重试搜索') } }
            $retry = New-AccentBtn $label
            $retry.Margin = '2,16,0,0'
            $retry.HorizontalAlignment = 'Left'
            $retry.Add_Click({ Retry-MediaLookup })
            $panel.Children.Add($retry) | Out-Null
            if ($searchSession.Results.Count) {
                $back = New-AccentBtn (Get-UiText '返回')
                $back.Margin = '2,8,0,0'
                $back.HorizontalAlignment = 'Left'
                $back.Add_Click({ [void](Back-SearchPage) })
                $panel.Children.Add($back) | Out-Null
            }
        }
        'shows' {
            $matchesForCategory = @($searchSession.Results | Where-Object {
                $s.Category -eq 'all' -or $_.Kind -eq $s.Category
            } | Select-Object -First 18)
            if (-not $matchesForCategory.Count) {
                $message = if ($s.Category -eq 'all') { (Get-UiText '未找到匹配影片，可换个片名或加上年份。') }
                    else { (Get-UiText '「{0}」分类下没有匹配影片。') -f (Get-UiText (Get-MediaKindLabel $s.Category)) }
                $panel.Children.Add((New-SearchToast $message $brushes.warn)) | Out-Null
            } else {
                $results = [Windows.Controls.Primitives.UniformGrid]::new()
                $results.Columns = 2
                foreach ($show in $matchesForCategory) { [void]$results.Children.Add((New-SearchCard $show)) }
                [void]$panel.Children.Add($results)
                if ($script:posterTargets.Count) { $posterTimer.Start(); Update-SearchPosters }
            }
        }
        'seasons' {
            $crumb = [Windows.Controls.DockPanel]::new()
            $crumb.Margin = '2,0,0,12'
            $bk = New-Btn -Text (Get-UiText '返回') -Bg $brushes.track
            $bk.Padding = '12,4'
            $bk.Margin = '0,0,10,0'
            $bk.Add_Click({ [void](Back-SearchPage) })
            $crumb.Children.Add($bk) | Out-Null
            $lb = New-Object Windows.Controls.TextBlock
            $nm = $s.Show.Name
            if ($s.Show.Original -and $s.Show.Original -ne $s.Show.Name) { $nm = $nm + ' / ' + $s.Show.Original }
            $lb.Text = $nm + (Get-UiText '   ·   选择要下载哪一季')
            $lb.TextTrimming = 'CharacterEllipsis'
            $lb.ToolTip = $lb.Text
            $lb.FontSize = 12.5
            $lb.Foreground = $brushes.textSub
            $lb.VerticalAlignment = 'Center'
            $crumb.Children.Add($lb) | Out-Null
            $panel.Children.Add($crumb) | Out-Null

            $wrap = New-Object Windows.Controls.WrapPanel
            foreach ($se in $s.Seasons) {
                $btn = New-Btn -Text ((Get-UiText '第 {0} 季 · {1} 集') -f $se.Season, $se.Episodes) -Bg $brushes.track
                $btn.Padding = '15,9'
                $btn.Margin = '0,0,8,8'
                $btn.FontSize = 12.5
                $btn.Tag = [int]$se.Season
                $btn.Add_Click({ param($x, $e) Start-StreamLoad ([int]$x.Tag) })
                $wrap.Children.Add($btn) | Out-Null
            }
            $panel.Children.Add($wrap) | Out-Null
        }
        'streams' {
            $limit = if ($s.Kind -eq 'movie') { 14 } else { 12 }
            $streams = @($s.Streams | Where-Object {
                $s.Resolution -eq 'all' -or $_.Quality -eq $s.Resolution
            } | Select-Object -First $limit)

            $crumb = [Windows.Controls.DockPanel]::new()
            $crumb.Margin = '2,0,0,12'
            $bk = New-Btn -Text (Get-UiText '返回') -Bg $brushes.track
            $bk.Padding = '12,4'
            $bk.Margin = '0,0,10,0'
            $bk.Add_Click({ [void](Back-SearchPage) })
            $crumb.Children.Add($bk) | Out-Null
            $refresh = New-Btn -Text (Get-UiText '刷新片源') -Bg $brushes.track -Tip (Get-UiText '重新查询片源和做种数')
            $refresh.Add_Click({ Start-StreamLoad -Season $searchSession.Season -Reload })
            [Windows.Controls.DockPanel]::SetDock($refresh, 'Right')
            $crumb.Children.Add($refresh) | Out-Null
            $lb = New-Object Windows.Controls.TextBlock
            $nm = $s.Show.Name
            if ($s.Kind -eq 'movie') { $lb.Text = ((Get-UiText '{0}   ·   电影   ·   {1} 个片源') -f $nm, $streams.Count) } else { $lb.Text = ((Get-UiText '{0}   ·   第 {1} 季   ·   {2} 个候选片源') -f $nm, $s.Season, $streams.Count) }
            $lb.FontSize = 12.5
            $lb.Foreground = $brushes.textSub
            $lb.VerticalAlignment = 'Center'
            $lb.TextTrimming = 'CharacterEllipsis'
            $crumb.Children.Add($lb) | Out-Null
            $panel.Children.Add($crumb) | Out-Null

            if ($streams.Count -eq 0) {
                $panel.Children.Add((New-SearchToast (Get-UiText '没有符合当前筛选条件的片源。') $brushes.warn)) | Out-Null
            } else {
                foreach ($st in $streams) { $panel.Children.Add((New-StreamCard $st)) | Out-Null }
            }
        }
    }
}

function Set-SearchStage {
    param([string]$Stage, [string]$Message = '')
    $searchSession.Stage = $Stage
    $searchSession.Message = $Message
    if ($Stage -in @('idle', 'shows', 'seasons')) { $ui.ScrollSearch.ScrollToTop() }
    Render-Search
}

function Back-SearchPage {
    $worker = $searchSession.Worker
    $needStop = $worker -and -not $worker.IgnoreResult -and -not $worker.Handle.IsCompleted
    $target = Move-SearchBack -Session $searchSession
    if (-not $target) { return $false }
    if ($needStop) {
        try { [void]$worker.PS.BeginStop($null, $null) } catch { }
    }
    Set-SearchStage $target
    return $true
}

# ---------------- 后台任务 ----------------
function Start-BgJob {
    param([string]$Kind, [string]$Body, [hashtable]$ArgMap, [string]$CacheKey)
    if ($searchSession.Worker) { return }
    try {
        $searchSession.Worker = Start-UiWorker -Body $Body -Arguments $ArgMap
        $searchSession.Worker.Kind = $Kind
        $searchSession.Worker.CacheKey = $CacheKey
        $lookupTimer.Start()
    } catch { Set-SearchStage 'error' (Get-UiErrorMessage $_.Exception) }
}

function Check-BgJob {
    if (-not $searchSession.Worker) { return }
    $j = $searchSession.Worker
    if (-not $j.Handle.IsCompleted) { return }
    $searchSession.Worker = $null
    $lookupTimer.Stop()
    $failure = ''
    try { $result = @(Receive-UiWorker $j) }
    catch { $failure = Get-UiErrorMessage $_.Exception }
    if ($searchSession.QueuedQuery) {
        $next = $searchSession.QueuedQuery
        $searchSession.QueuedQuery = $null
        Start-ShowSearch -Query $next
        return
    }
    if ($j.IgnoreResult) { return }
    if ($failure) {
        Add-DesktopDiagnostic 'search.error'
        Set-SearchStage 'error' (Get-UiText $failure)
        return
    }

    if ($j.Kind -eq 'shows') {
        $response = $result | Select-Object -First 1
        $searchSession.CredentialIssue = $response.CredentialIssue
        $searchSession.FallbackReason = $response.FallbackReason
        switch ($response.FallbackReason) {
            'credential' { Add-DesktopDiagnostic 'search.tmdb-credential' -ThrottleSeconds 60 }
            'limit' { Add-DesktopDiagnostic 'search.tmdb-limited' -ThrottleSeconds 60 }
            'network' { Add-DesktopDiagnostic 'search.tmdb-network' -ThrottleSeconds 60 }
        }
        $searchSession.Results = @($response.Items | Where-Object { $_ })
        if ($response.Error) {
            Add-DesktopDiagnostic 'search.error'
            Set-SearchStage 'error' (Get-UiText $response.Error)
        } else { Set-SearchStage 'shows' }
        if ($searchSession.CredentialIssue -and $script:currentTab -eq 'search') {
            Show-TmdbCredentialIssue $searchSession.CredentialIssue
        }
        return
    }
    $payload = $result | Select-Object -First 1
    if (-not $payload) { Set-SearchStage 'error' (Get-UiText '检索没有返回结果，请重试'); return }
    Save-SearchLookup -Session $searchSession -Key $j.CacheKey -Kind $j.Kind -Result $payload
    Set-SearchLookupResult -Session $searchSession -Kind $j.Kind -Result $payload
    Set-SearchStage $j.Kind
}

$lookupTimer = [Windows.Threading.DispatcherTimer]::new()
$lookupTimer.Interval = [timespan]::FromMilliseconds(150)
$lookupTimer.Add_Tick({ Check-BgJob })
$win.Add_Closed({
    $lookupTimer.Stop()
    $worker = $searchSession.Worker
    if ($worker -and $worker.Handle.IsCompleted) { $worker.PS.Dispose() }
    elseif ($worker) { [void]$worker.PS.BeginStop($null, $null) }
})

# ---------------- 三个动作 ----------------
function Start-ShowSearch {
    param([string]$Query = $ui.SearchBox.Text)

    $q = $Query.Trim()
    switch (Request-SearchQuery -Session $searchSession -Query $q) {
        'empty' { return }
        'running' {
            Set-SearchStage 'loading' ((Get-UiText '正在搜索「{0}」…') -f $q)
            return
        }
        'queued' {
            Set-SearchStage 'loading' ((Get-UiText '已排队搜索「{0}」…') -f $q)
            return
        }
    }
    Set-SearchStage 'loading' ((Get-UiText '正在搜索「{0}」…') -f $q)

    $body = @'
param([string]$Query, [string]$Service, [bool]$CheckAnime, [hashtable]$Routes)
$ErrorActionPreference = 'Stop'
& $Service -Query $Query -CheckAnime:$CheckAnime -Routes $Routes
'@
    Start-BgJob -Kind 'shows' -Body $body -ArgMap @{ Query = $q; Service = (Join-Path $ScriptDir '片名查询.ps1'); CheckAnime = ($searchSession.Category -eq 'anime'); Routes = $searchSession.Routes }
}

function Get-LookupKey {
    param($Show)
    $type = if ($Show.Kind -eq 'movie') { 'movie' } else { 'tv' }
    if ($Show.TmdbId) { return "${type}:tmdb:$($Show.TmdbId)" }
    if ($Show.ImdbId) { return "${type}:imdb:$($Show.ImdbId)" }
    return $null
}

function Retry-MediaLookup {
    switch ($searchSession.LookupKind) {
        'seasons' { Start-SeasonLoad -Show $searchSession.Show -Reload }
        'streams' { Start-StreamLoad -Season $searchSession.Season -Reload }
        default { Start-ShowSearch }
    }
}

function Start-SeasonLoad {
    param($Show, [switch]$Reload)
    if (-not $Show -or $searchSession.Worker) { return }
    $searchSession.Show = $Show
    $searchSession.Kind = $Show.Kind
    $searchSession.ImdbId = $Show.ImdbId
    $searchSession.Seasons = @()
    $searchSession.LookupKind = 'seasons'
    $identity = Get-LookupKey $Show
    $cacheKey = if ($identity) { "seasons:$identity" }
    if (-not $Reload) {
        $saved = Get-SearchLookup -Session $searchSession -Key $cacheKey
        if ($saved) {
            Set-SearchLookupResult -Session $searchSession -Kind 'seasons' -Result $saved
            Set-SearchStage 'seasons'
            return
        }
    }
    Set-SearchStage 'loading' ((Get-UiText '正在读取「{0}」的季列表…') -f $Show.Name)
    $body = @'
param($Show, [string]$Lib, [hashtable]$Routes)
$ErrorActionPreference = 'Stop'
. $Lib
Set-CatalogCaches -Routes $Routes
$cfg = Load-Config
$imdb = Resolve-ImdbId -Show $Show -Cfg $cfg
if (-not $imdb) { throw '无法获取这部剧的 IMDb 编号，请重试' }
$seasons = @(Get-SeasonList -ImdbId $imdb)
if (-not $seasons.Count) { throw '这部剧在 Cinemeta 上还没有季集数据' }
[pscustomobject]@{ ImdbId = $imdb; Items = $seasons }
'@
    Start-BgJob -Kind 'seasons' -Body $body -ArgMap @{ Show = $Show; Lib = $LibScript; Routes = $searchSession.Routes } -CacheKey $cacheKey
}

function Start-MovieLoad {
    param($Show)
    if (-not $Show -or $searchSession.Worker) { return }
    $searchSession.Show = $Show
    $searchSession.Kind = 'movie'
    $searchSession.ImdbId = $Show.ImdbId
    $searchSession.Seasons = @()
    Start-StreamLoad -Season 1
}

function Start-StreamLoad {
    param([int]$Season, [switch]$Reload)
    $show = $searchSession.Show
    if ($searchSession.Worker -or -not $show -or $Season -lt 1) { return }
    $movie = $searchSession.Kind -eq 'movie'
    if (-not $movie -and -not $searchSession.ImdbId) { return }
    $searchSession.LookupKind = 'streams'
    $searchSession.Season = $Season
    if (-not $Reload) { $ui.ResolutionAll.IsChecked = $true }
    $identity = Get-LookupKey $show
    $cacheKey = if ($identity) {
        $settingsStamp = [IO.File]::GetLastWriteTimeUtc($ConfigPath).Ticks
        "streams:${identity}:${Season}:$settingsStamp"
    }
    if (-not $Reload) {
        $saved = Get-SearchLookup -Session $searchSession -Key $cacheKey
        if ($saved) {
            Set-SearchLookupResult -Session $searchSession -Kind 'streams' -Result $saved
            Set-SearchStage 'streams'
            return
        }
    }
    $message = if ($movie) { (Get-UiText '正在检索「{0}」的片源…') -f $show.Name } else { (Get-UiText '正在检索第 {0} 季的片源…') -f $Season }
    Set-SearchStage 'loading' $message
    $body = @'
param($Show, [string]$ImdbId, [int]$Season, [bool]$Movie, [string]$Lib, [hashtable]$Routes, [hashtable]$Languages)
$ErrorActionPreference = 'Stop'
. $Lib
Set-CatalogCaches -Routes $Routes -Languages $Languages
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
        Show = $show; ImdbId = $searchSession.ImdbId; Season = $Season; Movie = $movie
        Lib = $LibScript; Routes = $searchSession.Routes; Languages = $searchSession.Languages
    } -CacheKey $cacheKey
}

foreach ($filter in @($ui.ResolutionAll, $ui.Resolution1080, $ui.Resolution4k)) {
    $filter.Add_Checked({
        param($sender, $event)
        $searchSession.Resolution = [string]$sender.Tag
        if ($searchSession.Stage -eq 'streams') {
            $ui.ScrollSearch.ScrollToTop()
            Render-Search
        }
    })
}
foreach ($filter in @($ui.SearchAll, $ui.SearchMovies, $ui.SearchSeries, $ui.SearchAnime)) {
    $filter.Add_Checked({
        param($sender, $event)
        $searchSession.Category = [string]$sender.Tag
        if (-not $searchSession.Worker -and $searchSession.Stage -in @('shows', 'seasons', 'streams')) { Set-SearchStage 'shows' }
    })
}
$ui.SearchGo.Add_Click({ Start-ShowSearch })
$ui.SearchBox.Add_PreviewKeyDown({
    param($sender, $event)
    if ($event.Key -ne [Windows.Input.Key]::Return) { return }
    $event.Handled = $true
    if (-not $event.IsRepeat) { Start-ShowSearch -Query $sender.Text }
})
$ui.SearchBox.Add_TextChanged({ $ui.SearchHint.Visibility = if ("$($ui.SearchBox.Text)".Length -gt 0) { 'Collapsed' } else { 'Visible' } })
