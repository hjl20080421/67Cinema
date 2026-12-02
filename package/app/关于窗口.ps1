function Set-AboutStatus([string]$Text) {
    $ui.AboutStatus.Text = Get-UiText $Text
}

$script:tmdbNoticesShown = @{}
function Show-TmdbCredentialIssue([string]$Source) {
    if ($script:tmdbNoticesShown[$Source] -or $script:mpv -or
        $ui.CookieOverlay.Visibility -eq 'Visible' -or $ui.ConfirmOverlay.Visibility -eq 'Visible') { return }

    $message = if ($Source -eq 'bundled') {
        '内置 TMDB Key 已失效。当前可用公共目录继续搜索，建议创建自己的 TMDB 账号并申请 API Key。'
    } else {
        '你保存的 TMDB 凭据已失效。当前可用公共目录继续搜索，可申请或填写新的 API Key。'
    }
    $script:tmdbNoticesShown[$Source] = $true
    $ui.AboutTmdbWarning.Text = Get-UiText $message
    $ui.AboutTmdbWarning.Visibility = 'Visible'
    Show-About -FocusCredential
}

$script:aboutJob = $null
$script:closeAfterReleaseDownload = $false
$aboutTimer = [Windows.Threading.DispatcherTimer]::new()
$aboutTimer.Interval = [timespan]::FromMilliseconds(150)
$aboutTimer.Add_Tick({
    $job = $script:aboutJob
    if (-not $job) { return }
    if (-not $job.Handle.IsCompleted) {
        if ($job.Kind -eq 'download') { Update-AboutDownloadProgress $job.Transfer }
        return
    }
    $script:aboutJob = $null
    $aboutTimer.Stop()
    $ui.AboutCheckUpdate.IsEnabled = $true
    $ui.AboutDownload.IsEnabled = $true
    $ui.AboutTmdbSave.IsEnabled = $true
    $ui.AboutDownloadProgress.Visibility = 'Collapsed'
    $ui.AboutDownloadCancel.Visibility = 'Collapsed'
    try {
        $result = Receive-UiWorker $job | Select-Object -First 1
        if ($job.Kind -eq 'download') {
            Set-AboutStatus '下载并校验完成。解压 ZIP 后运行 Setup-67Cinema.cmd 即可升级。'
        } elseif ($job.Kind -in @('update', 'prepare-download')) {
            $release = Compare-DesktopRelease -Current $script:desktopVersion -Tag $result
            if ($release.HasUpdate) {
                Add-DesktopDiagnostic 'update.available'
                $ui.AboutStatus.Text = (Get-UiText '发现新版 v{0}，可点「下载最新版」。') -f $release.Version
                if ($job.Kind -eq 'prepare-download') { Start-AboutReleaseDownload $result }
            } else {
                Add-DesktopDiagnostic 'update.current'
                Set-AboutStatus '当前已是最新版本。'
            }
        } elseif ($result) {
            $latest = Load-Config
            $latest.tmdb_api_key = $job.Key
            $latest.tmdb_read_token = $job.Token
            Save-Config $latest
            $script:cfg = $latest
            $ui.AboutTmdbCredential.Clear()
            $ui.AboutTmdbWarning.Visibility = 'Collapsed'
            $script:tmdbNoticesShown.Remove('local')
            Add-DesktopDiagnostic 'tmdb.saved'
            Set-AboutStatus 'TMDB 已保存。下次搜索时生效。'
        } else {
            Add-DesktopDiagnostic 'tmdb.rejected'
            Set-AboutStatus 'TMDB 验证失败，请检查凭据和网络。'
        }
    } catch {
        if ($job.Kind -eq 'download') {
            $reason = $_.Exception.GetBaseException().Data['ReleaseDownload']
            if ($job.Transfer.Cancellation.IsCancellationRequested) {
                Set-AboutStatus '已取消下载，可以重试。'
            } elseif ($reason -eq 'unavailable') {
                Set-AboutStatus '该版本的安装包或校验文件尚未上传，可打开发布页查看。'
            } elseif ($reason -eq 'checksum') {
                Set-AboutStatus '下载文件校验失败，请重试。'
            } else {
                Set-AboutStatus '下载失败，请检查网络、磁盘空间和保存位置后重试。'
            }
        } elseif ($job.Kind -in @('update', 'prepare-download')) {
            Add-DesktopDiagnostic 'update.error'
            Set-AboutStatus '暂时无法检查更新，可打开发布页查看。'
        } else {
            Add-DesktopDiagnostic 'tmdb.rejected'
            Set-AboutStatus '未能保存 TMDB 设置，请重试。'
        }
    } finally {
        if ($job.Transfer) { $job.Transfer.Cancellation.Dispose() }
        if ($script:closeAfterReleaseDownload) { $win.Close() }
    }
})

function Start-AboutJob([string]$Kind, [string]$Body, [hashtable]$Arguments) {
    if ($script:aboutJob) { return }
    try {
        $job = Start-UiWorker -Body $Body -Arguments $Arguments
        $job.Kind = $Kind
        $job.Key = $Arguments.Key
        $job.Token = $Arguments.Token
        $job.Transfer = $Arguments.Transfer
        $script:aboutJob = $job
        $ui.AboutCheckUpdate.IsEnabled = $false
        $ui.AboutDownload.IsEnabled = $false
        $ui.AboutTmdbSave.IsEnabled = $false
        $aboutTimer.Start()
    } catch {
        if ($Arguments.Transfer) { $Arguments.Transfer.Cancellation.Dispose() }
        Set-AboutStatus '暂时无法开始，请重试。'
    }
}

function Start-AboutVersionCheck([string]$Kind) {
    Set-AboutStatus '正在检查更新…'
    Start-AboutJob -Kind $Kind -Arguments @{ VersionScript = (Join-Path $ScriptDir '桌面版本.ps1') } -Body @'
param([string]$VersionScript)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
. $VersionScript
Get-LatestDesktopTag
'@
}

function Start-AboutReleaseDownload([string]$Tag) {
    $assets = Get-DesktopReleaseAssets $Tag
    $dialog = [Microsoft.Win32.SaveFileDialog]::new()
    $dialog.Filter = 'ZIP (*.zip)|*.zip'
    $dialog.FileName = $assets.FileName
    $dialog.DefaultExt = '.zip'
    $dialog.OverwritePrompt = $false
    if (-not $dialog.ShowDialog($win)) { return }
    if ([IO.File]::Exists($dialog.FileName)) {
        Set-AboutStatus '所选位置已有同名文件，请选择其他位置或文件名。'
        return
    }
    $transfer = [hashtable]::Synchronized(@{
        Total = -1L; Received = 0L; Verifying = $false
        Cancellation = [Threading.CancellationTokenSource]::new()
    })
    Start-AboutJob -Kind 'download' -Arguments @{
        VersionScript = (Join-Path $ScriptDir '桌面版本.ps1'); Tag = $Tag
        Destination = $dialog.FileName; Transfer = $transfer
    } -Body @'
param([string]$VersionScript, [string]$Tag, [string]$Destination, [hashtable]$Transfer)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
. $VersionScript
Save-DesktopRelease -Tag $Tag -Destination $Destination -Transfer $Transfer
'@
    if ($script:aboutJob) {
        $ui.AboutDownloadProgress.Value = 0
        $ui.AboutDownloadProgress.Visibility = 'Visible'
        $ui.AboutDownloadCancel.IsEnabled = $true
        $ui.AboutDownloadCancel.Visibility = 'Visible'
        Update-AboutDownloadProgress $transfer
    }
}

function Update-AboutDownloadProgress($Transfer) {
    if ($Transfer.Cancellation.IsCancellationRequested) { return }
    $received = $Transfer.Received
    $total = $Transfer.Total
    $ui.AboutDownloadProgress.IsIndeterminate = ($total -le 0 -or $Transfer.Verifying)
    if ($Transfer.Verifying) {
        Set-AboutStatus '正在校验安装包…'
    } elseif ($total -gt 0) {
        $ui.AboutDownloadProgress.Value = [Math]::Min(100, $received * 100.0 / $total)
        $ui.AboutStatus.Text = (Get-UiText '正在下载新版（{0} / {1}）') -f (Format-Size $received), (Format-Size $total)
    } else {
        $ui.AboutStatus.Text = (Get-UiText '正在下载新版（{0}）') -f (Format-Size $received)
    }
}

function Request-AboutDownloadCancel {
    if ($script:aboutJob.Kind -ne 'download') { return }
    $script:aboutJob.Transfer.Cancellation.Cancel()
    $ui.AboutDownloadCancel.IsEnabled = $false
    Set-AboutStatus '正在取消下载…'
}

$ui.AboutVersion.Text = 'v' + $script:desktopVersion.ToString()
$ui.AboutCheckUpdate.Add_Click({ Start-AboutVersionCheck 'update' })
$ui.AboutDownload.Add_Click({ Start-AboutVersionCheck 'prepare-download' })
$ui.AboutDownloadCancel.Add_Click({ Request-AboutDownloadCancel })
$ui.AboutReleasePage.Add_Click({ Start-Process $script:releasePage })
$ui.AboutTmdbSetup.Add_Click({ Start-Process 'https://www.themoviedb.org/settings/api' })
$ui.AboutTmdbSave.Add_Click({
    $credential = $ui.AboutTmdbCredential.Password.Trim()
    $key = ''
    $token = ''
    if ($credential -match '^[0-9a-fA-F]{32}$') { $key = $credential }
    elseif ($credential -match '^[A-Za-z0-9_.-]{50,4096}$') { $token = $credential }
    else { Set-AboutStatus '请输入 TMDB API Key 或 API 读取令牌。'; return }
    Set-AboutStatus '正在验证 TMDB…'
    Start-AboutJob -Kind 'tmdb' -Arguments @{ Lib = $LibScript; Key = $key; Token = $token } -Body @'
param([string]$Lib, [string]$Key, [string]$Token)
. $Lib
Test-TmdbCredential -Key $Key -Token $Token
'@
})
$ui.AboutExportLog.Add_Click({
    $dialog = [Microsoft.Win32.SaveFileDialog]::new()
    $dialog.Filter = 'JSON (*.json)|*.json'
    $dialog.FileName = '67Cinema-diagnostics.json'
    if (-not $dialog.ShowDialog($win)) { return }
    try {
        Export-DesktopDiagnostics -Path $dialog.FileName
        Set-AboutStatus '已导出本次运行的诊断记录。'
    } catch { Set-AboutStatus '无法写入诊断文件，请选择其他位置。' }
})
$ui.AboutOverlay.Add_IsVisibleChanged({
    if (-not $ui.AboutOverlay.IsVisible) { $ui.AboutTmdbCredential.Clear() }
})
$win.Add_Closing({
    param($sender, $eventArgs)
    if ($script:aboutJob.Kind -eq 'download') {
        $eventArgs.Cancel = $true
        $script:closeAfterReleaseDownload = $true
        Request-AboutDownloadCancel
    }
})
$win.Add_Closed({
    $aboutTimer.Stop()
    if ($script:aboutJob -and $script:aboutJob.Handle.IsCompleted) { $script:aboutJob.PS.Dispose() }
    elseif ($script:aboutJob) { [void]$script:aboutJob.PS.BeginStop($null, $null) }
})
