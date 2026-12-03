$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$app = Join-Path $root 'package\app'
$modules = 'SettingsStore', 'FilePaths', 'MediaLibrary', 'DownloadService', 'PlaybackHistory', 'SearchSession', 'TitleCatalog', 'SubtitlePreferences'
$appManifest = [IO.File]::ReadAllLines((Join-Path $root 'package\app-files.txt'), [Text.Encoding]::UTF8)
foreach ($name in $modules) {
    $file = "$name.psm1"
    if ($file -cnotin $appManifest) { throw "$file is missing from the installer manifest." }
    $path = Join-Path $app $file
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$errors)
    if ($errors.Count) { throw ($errors | Out-String) }
    $ambient = $ast.FindAll({
        param($node)
        $node -is [System.Management.Automation.Language.VariableExpressionAst] -and
        $node.VariablePath.UserPath -match '^(?:(?:script|global):)?(?:ui|win|cfg|ScriptDir|mpv|search|searchSession)$'
    }, $true)
    if ($ambient.Count) { throw "$file depends on shared desktop state." }
    Import-Module $path -Scope Local
}
'PASS eight packaged modules load without shared desktop state'
if ((Get-Command Get-EpisodeFolderSeason -ErrorAction Stop).ModuleName -ne 'MediaLibrary') {
    throw 'The season folder classifier must be available to the library view.'
}
'PASS the library view can access the exported season folder classifier'

function Assert-Architecture {
    param([bool]$Condition, [string]$Label)
    if (-not $Condition) { throw "FAIL $Label" }
    "PASS $Label"
}

$temp = (Get-Item -LiteralPath ([IO.Path]::GetTempPath())).FullName.TrimEnd('\')
$fixture = Join-Path $temp ('67Cinema-architecture-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($fixture)
try {
    $dirA = Join-Path $fixture '测试甲'
    $dirB = Join-Path $fixture '测试乙'
    $configA = Join-Path $dirA 'config.json'
    $configB = Join-Path $dirB 'config.json'
    foreach ($dir in $dirA, $dirB) { [void][IO.Directory]::CreateDirectory($dir) }
    Write-AtomicJson -Path $configA -Value @{ aria2_rpc_port = 58001; aria2_session_dir = (Join-Path $dirA '历史队列') }
    Write-AtomicJson -Path $configB -Value @{ aria2_rpc_port = 58002 }
    $first = Read-CinemaSettings -Path $configA -ApplicationDirectory $dirA
    $second = Read-CinemaSettings -Path $configB -ApplicationDirectory $dirB
    Assert-Architecture ((Get-AriaPort -Config $first) -eq 58001 -and
        (Get-AriaPort -Config $second) -eq 58002 -and
        (Get-AriaSessionDirectory -Config $first) -eq $first.aria2_session_dir -and
        (Get-AriaSessionDirectory -Config $second) -eq (Join-Path $dirB 'Downloads') -and
        (Get-AriaPort -Config $first) -eq 58001) 'Configuration and aria2 settings stay isolated by installation'

    $media = Join-Path $dirA '美剧\测试剧'
    $season1 = Join-Path $media '第一季'
    $season2 = Join-Path $media 'Season 02'
    $linked = Join-Path $dirB '手动选择'
    foreach ($dir in $season1, $season2, $linked) { [void][IO.Directory]::CreateDirectory($dir) }
    $video1 = Join-Path $season1 '第01集.mp4'
    $video2 = Join-Path $season2 'S02E01.mkv'
    $linkedVideo = Join-Path $linked '测试片.mp4'
    foreach ($file in $video1, $video2, $linkedVideo) { [IO.File]::WriteAllText($file, 'sample') }
    $index = Read-LibraryIndex -Root $dirA -LinkedFolders @($season1, $linked, $linked)
    $otherIndex = Read-LibraryIndex -Root $dirB
    Assert-Architecture ($index.Shows.Count -eq 3 -and $index.ByPath.Count -eq 3 -and
        $index.ByPath[$video1].Entry.Season -eq 1 -and $index.ByPath[$video2].Entry.Season -eq 2 -and
        $index.ByPath[$linkedVideo].Entry.Linked -and $otherIndex.Shows.Count -eq 0) 'Library scans use explicit roots, preserve seasons and de-duplicate linked files'

    $resumeA = Join-Path $dirA 'playback-progress.json'
    $resumeB = Join-Path $dirB 'playback-progress.json'
    $historyA = Open-PlaybackHistory -Path $resumeA
    $historyB = Open-PlaybackHistory -Path $resumeB
    $video = Get-Item -LiteralPath $video1
    Save-PlaybackHistoryRecord -History $historyA -File $video -Position 42 -Duration 100
    Save-PlaybackHistoryRecord -History $historyB -File $video -Duration 100 -Completed
    $historyReloaded = Open-PlaybackHistory -Path $resumeA
    Assert-Architecture ((Get-PlaybackHistoryResume -History $historyReloaded -File $video) -eq 42 -and
        (Test-PlaybackHistoryCompleted -History $historyB -File $video)) 'Playback stores can retain different states for the same video'
    $unwritable = @{ Path = $dirA; Records = $historyA.Records.Clone() }
    $rejected = $false
    try { Save-PlaybackHistoryRecord -History $unwritable -File $video -Position 90 -Duration 100 } catch { $rejected = $true }
    Assert-Architecture ($rejected -and (Get-PlaybackHistoryResume -History $unwritable -File $video) -eq 42) 'Failed writes restore the previous playback state'

    $search = New-SearchSession
    $otherSearch = New-SearchSession
    Assert-Architecture ((Request-SearchQuery -Session $search -Query ' 测试剧 ') -eq 'start' -and
        $search.Query -eq '测试剧' -and $otherSearch.Query -eq '') 'Search query and filters stay with the owning session'
    $search.Worker = @{ Kind = 'shows' }
    $search.Stage = 'loading'
    $null = Request-SearchQuery -Session $search -Query '第二次'
    $null = Request-SearchQuery -Session $search -Query '第三次'
    Assert-Architecture ($search.QueuedQuery -eq '第三次' -and (Move-SearchBack -Session $search) -eq 'idle' -and
        $search.Worker.IgnoreResult -and -not $search.QueuedQuery -and -not $otherSearch.Worker) 'Back clears the queued query and invalidates the running result'
    $search.Stage = 'streams'
    $search.Kind = 'tv'
    Set-SearchLookupResult -Session $search -Kind 'seasons' -Result @{ ImdbId = 'tt0000001'; Items = @(1, 2) }
    Assert-Architecture ((Move-SearchBack -Session $search) -eq 'seasons' -and
        -not $otherSearch.Seasons.Count) 'A series source page returns to the owning season list'
    $now = [datetime]::UtcNow
    $result = @{ ImdbId = 'tt0000001'; Items = @() }
    Save-SearchLookup -Session $search -Key 'streams:test' -Kind 'streams' -Result $result -Now $now
    Assert-Architecture ((Get-SearchLookup -Session $search -Key 'streams:test' -Now $now.AddSeconds(14)).ImdbId -eq 'tt0000001' -and
        -not (Get-SearchLookup -Session $otherSearch -Key 'streams:test' -Now $now) -and
        -not (Get-SearchLookup -Session $search -Key 'streams:test' -Now $now.AddSeconds(15))) 'Search cache respects session ownership and expiry'
} finally {
    $current = Get-Item -LiteralPath $fixture
    if ($current.Parent.FullName.TrimEnd('\') -eq $temp -and $current.Name -match '^67Cinema-architecture-[a-f0-9]{32}$') {
        [IO.Directory]::Delete($current.FullName, $true)
    }
}
