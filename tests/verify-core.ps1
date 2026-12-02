param([string]$DiagnosticWorkerPath)

$ErrorActionPreference = 'Stop'
$app = Join-Path $PSScriptRoot '..\package\app'
. (Join-Path $app '影视核心.ps1')
. (Join-Path $app '桌面版本.ps1')

if ($DiagnosticWorkerPath) {
    Initialize-DesktopDiagnostics -Path $DiagnosticWorkerPath
    Add-DesktopDiagnostic 'search.error'
    [IO.File]::WriteAllText($DiagnosticWorkerPath + '.ready', 'ready')
    Start-Sleep -Seconds 30
    return
}

function Assert-Check {
    param([bool]$Condition, [string]$Name)

    if (-not $Condition) { throw "FAIL $Name" }
    $script:checkCount++
    Write-Output "PASS $Name"
}

$script:checkCount = 0
$temp = (Get-Item -LiteralPath ([IO.Path]::GetTempPath())).FullName.TrimEnd('\')
$ScriptDir = Join-Path $temp ('67Cinema-core-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($ScriptDir)
$ConfigPath = Join-Path $ScriptDir 'config.json'

try {
    $defaults = Load-Config
    Assert-Check ($defaults.config_version -eq 1 -and -not [IO.File]::Exists($ConfigPath)) 'Missing config loads defaults without writing a file'
    $originalDownloads = Join-Path $ScriptDir '原下载'
    $newDownloads = Join-Path $ScriptDir '新下载'
    [void][IO.Directory]::CreateDirectory($originalDownloads)
    [void][IO.Directory]::CreateDirectory($newDownloads)
    $legacy = @{ download_dir = $originalDownloads; legacy_extra = @{ keep = 'fixture' }; ui_language = 'en' }
    Write-AtomicJson -Path $ConfigPath -Value $legacy
    $legacyHash = (Get-FileHash -LiteralPath $ConfigPath).Hash
    $cfg = Load-Config
    Assert-Check ($cfg.config_version -eq 1 -and $cfg.ui_language -eq 'en' -and
        $cfg.legacy_extra.keep -eq 'fixture' -and (Get-FileHash -LiteralPath $ConfigPath).Hash -eq $legacyHash) 'Legacy config adds defaults in memory and retains unknown settings'

    $session = Get-AriaSessionPath (Get-AriaSessionDirectory -Config $cfg)
    [IO.File]::WriteAllText($session, 'fixture download session')
    $cfg = Set-DownloadDirectory $newDownloads
    Assert-Check ($cfg.download_dir -eq $newDownloads -and @($cfg.previous_download_dirs).Count -eq 1 -and
        $cfg.previous_download_dirs[0] -eq $originalDownloads -and
        (Get-AriaSessionPath (Get-AriaSessionDirectory -Config $cfg)) -eq $session -and
        [IO.File]::ReadAllText($session) -eq 'fixture download session') 'Changing download location preserves the original session'
    $cfg = Set-DownloadDirectory $originalDownloads
    $cfg = Set-DownloadDirectory $newDownloads
    $changedHash = (Get-FileHash -LiteralPath $ConfigPath).Hash
    $cfg = Set-DownloadDirectory ($newDownloads + '\')
    Assert-Check (@($cfg.previous_download_dirs).Count -eq 1 -and $cfg.previous_download_dirs[0] -eq $originalDownloads -and
        $cfg.legacy_extra.keep -eq 'fixture' -and (Get-FileHash -LiteralPath $ConfigPath).Hash -eq $changedHash) 'Repeated location changes keep unique roots and unchanged config'

    $mainFile = Join-Path $originalDownloads '已选.mp4'
    $extraFile = Join-Path $originalDownloads '未选.mp4'
    [IO.File]::WriteAllText($mainFile, 'fixture video')
    [IO.File]::WriteAllText($extraFile, 'fixture extra')
    $task = @{ dir = $originalDownloads; files = @(
        @{ path = $mainFile; selected = 'true' }
        @{ path = $extraFile; selected = 'false' }
    ) }
    $taskRoot = Get-AriaTaskDownloadRoot -Config $cfg $task
    $selected = @(Get-AriaFilePaths -Task $task -Root $taskRoot -SelectedOnly)
    Assert-Check ($taskRoot -eq $originalDownloads -and $selected.Count -eq 1 -and $selected[0] -eq $mainFile) 'Existing download resolves in former folder and selects only chosen files'
    $outside = Join-Path $ScriptDir '独立目录'
    [void][IO.Directory]::CreateDirectory($outside)
    $rejected = $false
    try { $null = Get-AriaTaskDownloadRoot -Config $cfg @{ dir = $outside } } catch { $rejected = $true }
    Assert-Check $rejected 'An unconfigured download folder is rejected'

    $invalid = '{"download_dir":'
    [IO.File]::WriteAllText($ConfigPath, $invalid)
    $rejected = $false
    try { $null = Load-Config } catch { $rejected = $true }
    Assert-Check ($rejected -and [IO.File]::ReadAllText($ConfigPath) -ceq $invalid) 'Malformed config reports an error without replacing the file'

    Add-Type -AssemblyName PresentationFramework
    $win = [Windows.Window]::new()
    function Append-Log([string]$Message) { Write-Verbose $Message }
    . (Join-Path $app '播放进度.ps1')
    $file = Get-Item -LiteralPath $mainFile
    Assert-Check ((Test-WatchedThreshold 95 100) -and -not (Test-WatchedThreshold 94.99 100) -and
        -not (Test-WatchedThreshold 95 0)) 'Playback completes at 95 percent with a known duration'
    Assert-Check ((Set-PlaybackRecord -File $file -Position 0.5 -Duration 100) -and
        (Get-PlaybackResume $file) -eq 0) 'Half a second is below the resume threshold'
    Assert-Check ((Set-PlaybackRecord -File $file -Duration 100 -Completed) -and
        (Test-PlaybackCompleted $file) -and (Get-PlaybackResume $file) -eq 0) 'Completed file starts from the beginning'
    $playback = @{
        File = $file; Position = 12.75; Duration = 100; ReplayingCompleted = $true
        Completed = $false; NextSave = [datetime]::MinValue
    }
    Save-PlaybackCheckpoint -Playback $playback
    . (Join-Path $app '播放进度.ps1')
    Assert-Check ((Get-PlaybackResume $file) -eq 12.75 -and -not (Test-PlaybackCompleted $file)) 'A replay below 95 percent survives reload as the current position'
    [IO.File]::AppendAllText($file.FullName, ' replaced')
    $file.Refresh()
    Assert-Check ((Get-PlaybackResume $file) -eq 0) 'Replacing a file invalidates its old playback checkpoint'

    $log = Join-Path $ScriptDir 'desktop-diagnostics.json'
    Initialize-DesktopDiagnostics -Path $log
    Add-DesktopDiagnostic 'app.open'
    $workerArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $PSCommandPath + '"'),
        '-DiagnosticWorkerPath', ('"' + $log + '"'))
    $worker = Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -PassThru -ArgumentList $workerArgs
    try {
        $deadline = [datetime]::UtcNow.AddSeconds(15)
        while (-not [IO.File]::Exists($log + '.ready') -and -not $worker.HasExited -and [datetime]::UtcNow -lt $deadline) {
            Start-Sleep -Milliseconds 100
        }
        Assert-Check ([IO.File]::Exists($log + '.ready') -and -not $worker.HasExited) 'Diagnostic worker wrote its snapshot before termination'
        $worker.Kill()
        Assert-Check ($worker.WaitForExit(5000)) 'Diagnostic worker terminated without a normal shutdown'
    } finally {
        if (-not $worker.HasExited) { $worker.Kill(); [void]$worker.WaitForExit(5000) }
        $worker.Dispose()
    }
    Initialize-DesktopDiagnostics -Path $log
    $snapshot = Join-Path $ScriptDir 'export.json'
    Export-DesktopDiagnostics -Path $snapshot
    $report = [IO.File]::ReadAllText($snapshot) | ConvertFrom-Json
    Assert-Check (($report.events.event -join ',') -ceq 'app.open,search.error') 'Both sessions are recovered after sudden process termination'

    $time = '2025-11-30T00:00:00.0000000Z'
    $rows = @(@{ time_utc = $time; event = 'tmdb.saved' })
    $rows += @(1..100 | ForEach-Object { @{ time_utc = $time; event = 'ui.error'; extra = 'fixture confidential field' } })
    $rows += @(@{time_utc = 'invalid'; event = 'tmdb.saved'}, @{time_utc = $time; event = 'unknown'})
    Write-AtomicJson -Path $log -Value @{ events = $rows; extra = 'fixture confidential field' }
    Initialize-DesktopDiagnostics -Path $log
    Add-DesktopDiagnostic 'app.open'
    $report = [IO.File]::ReadAllText($log) | ConvertFrom-Json
    Assert-Check ($report.events.Count -eq 100 -and $report.events[0].event -eq 'ui.error' -and
        $report.events[-1].event -eq 'app.open' -and @($report.events | Where-Object { $_.event -notin @('app.open','ui.error') }).Count -eq 0) 'Only the newest 100 valid events remain'
    Assert-Check (($report.PSObject.Properties.Name -join ',') -ceq 'version,events' -and
        @($report.events | Where-Object { ($_.PSObject.Properties.Name -join ',') -cne 'time_utc,event' }).Count -eq 0 -and
        [IO.File]::ReadAllText($log) -notmatch 'fixture confidential field') 'Recovered and persisted diagnostics contain only allowed fields'

    [IO.File]::WriteAllText($log, '{broken')
    Initialize-DesktopDiagnostics -Path $log
    Add-DesktopDiagnostic 'app.open'
    $report = [IO.File]::ReadAllText($log) | ConvertFrom-Json
    Assert-Check ($report.events.Count -eq 1 -and $report.events[0].event -eq 'app.open') 'Damaged diagnostics recover on the next event'
    Add-DesktopDiagnostic 'download.connection-error' -ThrottleSeconds 60
    Initialize-DesktopDiagnostics -Path $log
    Add-DesktopDiagnostic 'download.connection-error' -ThrottleSeconds 60
    Add-DesktopDiagnostic 'library.poster-error' -ThrottleSeconds 60
    $report = [IO.File]::ReadAllText($log) | ConvertFrom-Json
    Assert-Check (($report.events.event -join ',') -ceq 'app.open,download.connection-error,library.poster-error') 'Repeated failures are throttled across restarts without hiding other failures'
    Initialize-DesktopDiagnostics -Path $newDownloads
    Add-DesktopDiagnostic 'app.open'
    Export-DesktopDiagnostics -Path $snapshot
    $report = [IO.File]::ReadAllText($snapshot) | ConvertFrom-Json
    Assert-Check ($report.events.Count -eq 1 -and $report.events[0].event -eq 'app.open') 'Export remains available when the local diagnostic path cannot be written'
    Write-Output "Passed $script:checkCount core regression checks."
} finally {
    $fixture = Get-Item -LiteralPath $ScriptDir
    if ($fixture.Parent.FullName.TrimEnd('\') -eq $temp -and $fixture.Name -match '^67Cinema-core-[a-f0-9]{32}$') {
        [IO.Directory]::Delete($fixture.FullName, $true)
    }
}
