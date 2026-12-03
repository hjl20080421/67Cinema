param(
    [string]$ReleaseZip,
    [string]$LegacyZip,
    [switch]$ExpectBundledTmdb,
    [switch]$ExpectPlayerUpgrade
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$root = Join-Path ([IO.Path]::GetTempPath()) ('67Cinema-tests-' + [guid]::NewGuid().ToString('N'))
$extract = Join-Path $root 'extracted'
$package = Join-Path $extract '67Cinema-Windows'
if (-not $ReleaseZip) {
    $ReleaseZip = (Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot '..\dist') -Filter '*-Offline-v*.zip' | Select-Object -First 1).FullName
}
$archive = (Resolve-Path -LiteralPath $ReleaseZip).Path
$sumPath = [IO.Path]::Combine([IO.Path]::GetDirectoryName($archive), [IO.Path]::GetFileNameWithoutExtension($archive) + '-SHA256.txt')
if (([IO.File]::ReadAllText($sumPath) -split '\s+')[0] -ne (Get-FileHash -LiteralPath $archive).Hash) { throw 'ZIP SHA-256 mismatch' }
[IO.Compression.ZipFile]::ExtractToDirectory((Resolve-Path -LiteralPath $archive).Path,$extract)
$worker = Join-Path $package 'Install-67CinemaFiles.ps1'

function New-InstallPaths([string]$Name) {
    $base = Join-Path $root $Name
    [void][IO.Directory]::CreateDirectory($base)
    @{
        Destination = Join-Path $base 'App'
        Library = Join-Path $base 'Media'
        Downloads = Join-Path $base 'Downloads'
    }
}

function Assert-NoIncompleteInstall($Paths) {
    $parent = [IO.Path]::GetDirectoryName($Paths.Destination)
    if ((Test-Path -LiteralPath $Paths.Destination) -or
        (Get-ChildItem -LiteralPath $parent -Force -Filter '.67Cinema-setup-*')) {
        throw 'Installation left app or staging files behind'
    }
}

$paths = New-InstallPaths ' canceled'
$source = [Threading.CancellationTokenSource]::new()
$control = [hashtable]::Synchronized(@{Cancellation=$source;Committing=$false})
$pipeline = [PowerShell]::Create()
try {
    $null = $pipeline.AddCommand($worker).AddParameter('SetupControl',$control)
    foreach ($parameter in $paths.GetEnumerator()) { $null = $pipeline.AddParameter($parameter.Key,$parameter.Value) }
    $handle = $pipeline.BeginInvoke()
    $deadline = [DateTime]::UtcNow.AddSeconds(15)
    do {
        $stage = $pipeline.Streams.Progress | Where-Object StatusDescription -like '*Extracting mpv*' | Select-Object -First 1
        if ($stage -or $handle.IsCompleted) { break }
        Start-Sleep -Milliseconds 10
    } while ([DateTime]::UtcNow -lt $deadline)
    if (-not $stage) { throw 'The install did not reach mpv extraction' }
    [Threading.Monitor]::Enter($control)
    try {
        if ($control.Committing) { throw 'Cancellation arrived after commit' }
        $source.Cancel()
    } finally { [Threading.Monitor]::Exit($control) }
    try {
        $null = $pipeline.EndInvoke($handle)
        throw 'The installation ignored cancellation'
    } catch {
        if ($_.Exception.GetBaseException() -isnot [OperationCanceledException]) { throw }
    }
} finally {
    $pipeline.Dispose()
    $source.Dispose()
}
Assert-NoIncompleteInstall $paths
'PASS cancel during mpv extraction leaves no staged or installed files.'

$paths = New-InstallPaths 'missing mpv'
$badPackage = Join-Path $root 'incomplete package'
[void][IO.Directory]::CreateDirectory($badPackage)
$badWorker = Join-Path $badPackage 'Install-67CinemaFiles.ps1'
[IO.File]::Copy($worker,$badWorker)
try {
    & $badWorker @paths
    throw 'Installer accepted missing bundle'
} catch {
    if ($_.Exception.Message -notlike '*mpv archive is missing or corrupt*') { throw }
}
Assert-NoIncompleteInstall $paths
'PASS incomplete ZIP explains the missing component and leaves no partial installation.'

$paths = New-InstallPaths 'missing module'
$packagedModule = Join-Path $package 'app\PlaybackHistory.psm1'
$savedModule = Join-Path $root 'PlaybackHistory.psm1'
[IO.File]::Move($packagedModule, $savedModule)
try {
    & $worker @paths
    throw 'Installer accepted a missing required module'
} catch {
    if ($_.Exception.Message -notlike '*Missing application module: PlaybackHistory.psm1') { throw }
} finally {
    [IO.File]::Move($savedModule, $packagedModule)
}
Assert-NoIncompleteInstall $paths
'PASS a missing module is detected before replacing app files.'

$paths = New-InstallPaths 'damaged application'
$damagedFile = Join-Path $package 'app\version.txt'
$savedVersion = [IO.File]::ReadAllBytes($damagedFile)
[IO.File]::AppendAllText($damagedFile, 'damage fixture')
try {
    & $worker @paths
    throw 'Installer accepted a damaged application file'
} catch {
    if ($_.Exception.Message -notlike '*Application checksum mismatch: version.txt') { throw }
} finally {
    [IO.File]::WriteAllBytes($damagedFile, $savedVersion)
}
Assert-NoIncompleteInstall $paths
'PASS a damaged program file fails checksum verification before installation.'

$paths = New-InstallPaths 'first install'
& $worker @paths
$entry = '看片神器.ps1'
if ((Get-FileHash -LiteralPath (Join-Path $paths.Destination $entry)).Hash -ne
    (Get-FileHash -LiteralPath (Join-Path $package "app\$entry")).Hash) { throw 'Installed app differs from ZIP' }
foreach($name in 'mpv\mpv.exe','aria2\aria2c.exe','python\python.exe') {
    $exe = Join-Path (Join-Path $paths.Destination 'tools') $name
    $process = Start-Process -FilePath $exe -ArgumentList '--version' -Wait -PassThru -WindowStyle Hidden
    try { if ($process.ExitCode -ne 0) { throw "Tool failed: $name" } } finally { $process.Dispose() }
}
$configPath = Join-Path $paths.Destination 'config.json'
$config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
if ($config.library_root -ne $paths.Library -or $config.download_dir -ne $paths.Downloads -or $config.assrt_token -or $config.subhd_cookie) {
    throw 'Local defaults were not generated correctly'
}
'PASS empty-folder offline install, app hash, folders, and all three installed executables.'

if ((Test-Path -LiteralPath (Join-Path $paths.Destination 'tmdb-access.bin')) -ne [bool]$ExpectBundledTmdb) {
    throw 'Unexpected bundled TMDB presence'
}
. (Join-Path $paths.Destination '影视核心.ps1')
. (Join-Path $paths.Destination '桌面版本.ps1')
if ((Get-TmdbAuth -Cfg (Load-Config)).Enabled -ne [bool]$ExpectBundledTmdb) {
    throw 'Unexpected default TMDB state'
}
if (-not (Compare-DesktopRelease -Current '0.1.1' -Tag 'v0.2.0').HasUpdate -or
    (Compare-DesktopRelease -Current '0.1.1' -Tag 'v0.1.0').HasUpdate -or
    (Compare-DesktopRelease -Current '0.1.1' -Tag 'v0.1.1').HasUpdate) {
    throw 'Release comparison failed'
}
try {
    Compare-DesktopRelease -Current '0.1.1' -Tag 'v0.2.0-rc1'
    throw 'Malformed version was accepted'
} catch {
    if ($_.Exception.Message -notlike '*unsupported release version*') { throw }
}
Add-DesktopDiagnostic 'app.open'
Add-DesktopDiagnostic 'search.error'
$diagnostics = Join-Path $root 'diagnostics.json'
Export-DesktopDiagnostics $diagnostics
$report = Get-Content -LiteralPath $diagnostics -Raw | ConvertFrom-Json
$builtVersion = [IO.File]::ReadAllText((Join-Path $package 'app\version.txt')).Trim()
if ($report.version -ne $builtVersion -or $report.events.Count -ne 2 -or
    @($report.events | Where-Object { @($_.PSObject.Properties).Count -ne 2 }).Count) {
    throw 'Unexpected diagnostics data'
}
'PASS release comparison, expected TMDB default and allowlisted diagnostics.'

$session = Join-Path $config.aria2_session_dir 'aria2.session'
$oldEntryHash = $null
if ($LegacyZip) {
    $oldFolder = Join-Path $root 'legacy-public'
    [IO.Compression.ZipFile]::ExtractToDirectory((Resolve-Path -LiteralPath $LegacyZip).Path,$oldFolder)
    $legacyApp = Join-Path $oldFolder '67Cinema-Windows\app'
    $oldEntryHash = (Get-FileHash -LiteralPath (Join-Path $legacyApp $entry)).Hash
    foreach ($file in Get-ChildItem -LiteralPath (Join-Path $package 'app') -File) {
        if (-not [IO.File]::Exists((Join-Path $legacyApp $file.Name))) {
            [IO.File]::Delete((Join-Path $paths.Destination $file.Name))
        }
    }
    foreach ($file in Get-ChildItem -LiteralPath $legacyApp -File) {
        if ($file.Name -ne 'tmdb-access.bin') { [IO.File]::Copy($file.FullName,(Join-Path $paths.Destination $file.Name),$true) }
    }
}
$config.PSObject.Properties.Remove('config_version')
$config | Add-Member -NotePropertyName legacy_extra_setting -NotePropertyValue 'keep'
[IO.File]::WriteAllText($configPath, ($config | ConvertTo-Json -Depth 8))
[IO.File]::WriteAllText($session, 'fixture download session')
$dataFiles = @($configPath,$session)
foreach ($name in 'viewing-stats.json','playback-progress.json','subtitle-status.json','desktop-diagnostics.json') {
    $file = Join-Path $paths.Destination $name
    [IO.File]::WriteAllText($file,'{}')
    $dataFiles += $file
}
$before = @{}
foreach ($file in $dataFiles) { $before[$file] = (Get-FileHash -LiteralPath $file).Hash }
$playerMarker = Join-Path $paths.Destination 'tools\mpv\previous-player-marker.txt'
if ($ExpectPlayerUpgrade) { [IO.File]::WriteAllText($playerMarker, 'previous player') }
& $worker @paths -Upgrade
foreach ($file in $dataFiles) {
    if ((Get-FileHash -LiteralPath $file).Hash -ne $before[$file]) { throw 'Upgrade modified existing user data' }
}
$backup = Get-ChildItem -LiteralPath $paths.Destination -Directory -Filter '67影院更新备份-*' | Select-Object -First 1
if (-not $backup -or ($oldEntryHash -and
    (Get-FileHash -LiteralPath (Join-Path $backup.FullName $entry)).Hash -ne $oldEntryHash)) {
    throw 'Installer did not back up the existing application'
}
if ($ExpectPlayerUpgrade) {
    if ([IO.File]::Exists($playerMarker) -or
        -not [IO.File]::Exists((Join-Path $backup.FullName 'tools-mpv\previous-player-marker.txt'))) {
        throw 'Upgrade did not replace and back up the existing player.'
    }
    'PASS in-place upgrade replaces mpv and backs up the previous player.'
}
$upgraded = Load-Config
if ($upgraded.config_version -ne 1 -or $upgraded.legacy_extra_setting -ne 'keep') { throw 'Config compatibility failed' }
'PASS in-place upgrade preserves configuration, download session and viewing records.'

$entryPath = Join-Path $paths.Destination $entry
$movie = Join-Path $paths.Library '电影\测试电影'
$season = Join-Path $paths.Library '美剧\测试剧\Season 01'
[void][IO.Directory]::CreateDirectory($movie)
[void][IO.Directory]::CreateDirectory($season)
[IO.File]::WriteAllText((Join-Path $movie 'fixture.mp4'), 'fixture')
[IO.File]::WriteAllText((Join-Path $season 'fixture.S01E01.mp4'), 'fixture')
$engine = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$application = & $engine -NoProfile -STA -ExecutionPolicy Bypass -File $entryPath -SelfTest
if ($LASTEXITCODE -or -not ($application -match 'SelfTest:.*\[\]') -or -not ($application -match 'Render-Search OK') -or
    $application -notcontains 'SelfTest: Library cards = 2') {
    throw 'Application smoke test failed'
}
'PASS application XAML, search screen, movie card, and season card render after upgrade.'

foreach ($name in '主窗口.xaml','播放控制条.xaml') {
    $asset = Join-Path $paths.Destination $name
    $previous = [IO.File]::ReadAllBytes($asset)
    $stderr = Join-Path $root 'asset-error.txt'
    try {
        [IO.File]::WriteAllBytes($asset, [byte[]]@())
        $process = Start-Process -FilePath $engine -WindowStyle Hidden -Wait -PassThru -RedirectStandardError $stderr `
            -ArgumentList @('-NoProfile','-STA','-ExecutionPolicy','Bypass','-File',('"'+$entryPath+'"'),'-SelfTest')
        try {
            if ($process.ExitCode -eq 0 -or (Get-Content -LiteralPath $stderr -Raw) -notmatch '\bInvalidDataException\b') {
                throw "The startup check did not identify the damaged $name asset."
            }
        } finally { $process.Dispose() }
    } finally { [IO.File]::WriteAllBytes($asset, $previous) }
}
'PASS startup distinguishes missing markup roots from errors in library rendering.'
