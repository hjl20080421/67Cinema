$script:libFocusPath = $null
$script:libNext = $null
$script:libScrollRow = $null

function Get-LastSeasonEpisode {
    param($Entry)

    $recent = $null
    $latest = 0L
    foreach ($episode in $Entry.Episodes) {
        $record = Get-PlaybackRecord $episode.File
        if (!$record) { continue }
        $time = [long]$record.LastPlayedUtc
        if (!$recent -or $time -ge $latest) { $recent = $episode; $latest = $time }
    }
    return $recent
}

function Get-FollowingSeasonEpisodes {
    param($Entry, $Episode)

    $match = $false
    foreach ($candidate in $Entry.Episodes) {
        if ($match -and ($Episode.Episode -le 0 -or $candidate.Episode -gt $Episode.Episode)) { $candidate }
        if ($candidate.File.FullName -eq $Episode.File.FullName) { $match = $true }
    }
}

function Get-SeasonContinueEpisode {
    param($Entry)

    $recent = Get-LastSeasonEpisode $Entry
    if (!$recent) { return }
    if (!(Test-PlaybackCompleted $recent.File)) { return $recent }
    $following = Get-FollowingSeasonEpisodes $Entry $recent |
        Where-Object { !(Test-PlaybackCompleted $_.File) } | Select-Object -First 1
    return $following
}

function Get-NextLibraryEpisode {
    param([string]$Path)

    if (!$Path -or !$script:libraryIndex.ByPath) { return }
    $current = $script:libraryIndex.ByPath[$Path]
    if (!$current -or $null -eq $current.Entry.Season) { return }
    $entry = $current.Entry
    $episode = Get-FollowingSeasonEpisodes $entry $current.Episode |
        Where-Object { [IO.File]::Exists($_.File.FullName) } | Select-Object -First 1
    if (!$episode -and $entry.Season -gt 0) {
        $entry = $script:libraryIndex.Shows | Where-Object { $_.Dir.FullName -eq $entry.Dir.FullName -and $_.Season -gt $entry.Season } |
            Sort-Object Season | Select-Object -First 1
        if ($entry) { $episode = $entry.Episodes | Where-Object { [IO.File]::Exists($_.File.FullName) } | Select-Object -First 1 }
    }
    if ($episode) { return @{ Entry = $entry; Episode = $episode } }
}

function Get-EpisodeActionTitle {
    param($Episode)
    return ((Get-UiText '第 {0} 集') -f $Episode.Episode)
}

function Open-LibraryEntry {
    param([string]$Key, [string]$PlayPath)

    $entry = $script:libraryIndex.ByKey[$Key]
    if (!$entry) { return }
    $script:libShow = $Key
    $script:libNext = $null
    $script:libFocusPath = if ($PlayPath) { $PlayPath } else { (Get-LastSeasonEpisode $entry).File.FullName }
    $ui.ScrollLib.ScrollToTop()
    Render-Library
    if ($PlayPath) { Start-Play $PlayPath }
}

function Close-LibraryEntry {
    if (-not $script:libShow) { return $false }
    $script:libShow = $null
    $script:libFocusPath = $null
    $script:libNext = $null
    $script:libScrollRow = $null
    $ui.ScrollLib.ScrollToTop()
    Render-Library
    return $true
}

function Show-NextLibraryEpisode {
    param([string]$Path)

    $script:libNext = Get-NextLibraryEpisode $Path
    if ($script:libNext) {
        $script:libFocusPath = $script:libNext.Episode.File.FullName
        $script:libShow = $script:libNext.Entry.Key
    }
}

function Queue-LibraryScrollToEpisode {
    param($Row)

    $script:libScrollRow = $Row
    if (!$Row) { return }
    [void]$win.Dispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::Loaded, [action]{
        $element = $script:libScrollRow
        if (!$element -or $element.Parent -ne $ui.PanelLib -or !$ui.ScrollLib.IsVisible) { return }
        $script:libScrollRow = $null
        $offset = $element.TranslatePoint([Windows.Point]::new(0,0), $ui.PanelLib).Y
        $ui.ScrollLib.ScrollToVerticalOffset([math]::Max(0, $offset - 56))
    })
}
