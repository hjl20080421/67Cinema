function Invalidate-LibraryIndex {
    $script:libraryIndexRevision++
    $script:libraryIndexExpires = [datetime]::MinValue
}

function Request-LibraryIndex {
    if ($script:libraryIndexJob -or [datetime]::UtcNow -lt $script:libraryIndexExpires) { return }
    $body = @'
param([string]$Library, [string]$Root, [string[]]$LinkedFolders)
$ErrorActionPreference = 'Stop'
Import-Module $Library -Scope Local
Read-LibraryIndex -Root $Root -LinkedFolders $LinkedFolders
'@
    try {
        $script:libraryIndexJob = Start-UiWorker -Body $body -Arguments @{
            Library = (Join-Path $ScriptDir 'MediaLibrary.psm1'); Root = $cfg.library_root
            LinkedFolders = @($cfg.linked_library_folders)
        }
        $script:libraryIndexJob.Revision = $script:libraryIndexRevision
        $libraryIndexTimer.Start()
    } catch {
        Add-DesktopDiagnostic 'library.index-error' -ThrottleSeconds 60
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
        catch {
            $index = $null
            $errorText = Get-UiErrorMessage $_.Exception
            Add-DesktopDiagnostic 'library.index-error' -ThrottleSeconds 60
        }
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
