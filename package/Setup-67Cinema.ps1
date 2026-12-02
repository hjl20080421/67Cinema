$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, System.Windows.Forms

[xml]$markup = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="67影院安装 / 67 Cinema Setup" Width="590" SizeToContent="Height"
        ResizeMode="NoResize" WindowStartupLocation="CenterScreen" Background="#17151D"
        Foreground="#F6F2E9" FontFamily="Microsoft YaHei UI" FontSize="13">
  <StackPanel Margin="25">
    <TextBlock Text="67影院 / 67 Cinema" Foreground="#FFD467" FontSize="24" FontWeight="Bold" Margin="0,0,0,16"/>
    <TextBlock Text="安装位置 / App folder"/>
    <DockPanel Margin="0,5,0,12">
      <Button x:Name="ChooseApp" DockPanel.Dock="Right" Content="浏览 / Browse" Padding="10,4" Margin="7,0,0,0"/>
      <TextBox x:Name="AppFolder" AutomationProperties.Name="App folder" Padding="5"/>
    </DockPanel>
    <TextBlock Text="媒体库 / Media library"/>
    <DockPanel Margin="0,5,0,12">
      <Button x:Name="ChooseLibrary" DockPanel.Dock="Right" Content="浏览 / Browse" Padding="10,4" Margin="7,0,0,0"/>
      <TextBox x:Name="LibraryFolder" AutomationProperties.Name="Media library" Padding="5"/>
    </DockPanel>
    <TextBlock Text="下载位置 / Downloads"/>
    <DockPanel Margin="0,5,0,16">
      <Button x:Name="ChooseDownload" DockPanel.Dock="Right" Content="浏览 / Browse" Padding="10,4" Margin="7,0,0,0"/>
      <TextBox x:Name="DownloadFolder" AutomationProperties.Name="Downloads" Padding="5"/>
    </DockPanel>
    <CheckBox x:Name="Shortcut" Content="创建桌面快捷方式 / Create desktop shortcut" IsChecked="True" Foreground="#F6F2E9"/>
    <TextBlock x:Name="InstallStatus" Text="安装包内含 mpv、aria2 和 Python，可离线安装。 / All tools included. Offline setup available." Foreground="#D5CDD9" Margin="0,13,0,0" TextWrapping="Wrap"/>
    <ProgressBar x:Name="InstallProgress" Height="5" Margin="0,7,0,0" Visibility="Collapsed" IsIndeterminate="True"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,20,0,0">
      <Button x:Name="Cancel" Content="取消 / Cancel" Padding="14,6" Margin="0,0,10,0"/>
      <Button x:Name="Install" Content="安装并打开 / Install and open" Padding="14,6" Background="#FFD467" FontWeight="SemiBold" IsDefault="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@
$window = [Windows.Markup.XamlReader]::Load([Xml.XmlNodeReader]::new($markup))
$appFolder = $window.FindName('AppFolder')
$libraryFolder = $window.FindName('LibraryFolder')
$downloadFolder = $window.FindName('DownloadFolder')
$shortcut = $window.FindName('Shortcut')
$install = $window.FindName('Install')
$cancel = $window.FindName('Cancel')
$status = $window.FindName('InstallStatus')
$progress = $window.FindName('InstallProgress')
$appFolder.Text = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) '67Cinema'
$videos = [Environment]::GetFolderPath('MyVideos')
if (-not $videos) { $videos = Join-Path $env:USERPROFILE 'Videos' }
$libraryFolder.Text = Join-Path $videos '67Cinema\Media'
$downloadFolder.Text = Join-Path $videos '67Cinema\Downloads'
$powershell = Join-Path $PSHOME 'powershell.exe'

function Select-Folder($field) {
    $dialog = [Windows.Forms.FolderBrowserDialog]::new()
    try {
        if ([IO.Directory]::Exists($field.Text)) { $dialog.SelectedPath = $field.Text }
        if ($dialog.ShowDialog() -eq [Windows.Forms.DialogResult]::OK) { $field.Text = $dialog.SelectedPath }
    } finally { $dialog.Dispose() }
}

function Get-AbsoluteDirectory([string]$text) {
    $value = [Environment]::ExpandEnvironmentVariables($text.Trim().Trim('"'))
    if ($value -notmatch '^(?:[a-z]:[\\/]|\\\\[^\\])') {
        throw '请输入完整的目录路径。 / Enter a full folder path.'
    }
    $full = [IO.Path]::GetFullPath($value)
    if ($full -ne [IO.Path]::GetPathRoot($full)) { return $full.TrimEnd('\', '/') }
    return $full
}

function Test-InstalledCopy([string]$Path) {
    foreach ($name in 'Start-67Cinema.cmd','Launch-67Cinema.ps1','看片神器.ps1','config.json') {
        if (-not [IO.File]::Exists((Join-Path $Path $name))) { return $false }
    }
    return $true
}

$script:setupUpgrade = $false
$script:freshLibrary = $libraryFolder.Text
$script:freshDownloads = $downloadFolder.Text
function Update-SetupMode {
    $upgrade = $false
    try {
        $destination = Get-AbsoluteDirectory $appFolder.Text
        $upgrade = Test-InstalledCopy $destination
    } catch { }
    if ($upgrade) {
        if (-not $script:setupUpgrade) {
            $script:freshLibrary = $libraryFolder.Text
            $script:freshDownloads = $downloadFolder.Text
        }
        try {
            $existing = [IO.File]::ReadAllText((Join-Path $destination 'config.json')) | ConvertFrom-Json
            $libraryFolder.Text = [string]$existing.library_root
            $downloadFolder.Text = [string]$existing.download_dir
        } catch { $libraryFolder.Text = ''; $downloadFolder.Text = '' }
        $install.Content = '升级并打开 / Upgrade and open'
        $status.Text = '保留原设置、媒体库、下载任务和播放记录。升级前请退出这一份 67影院。 / Keeps settings, library, downloads and history. Close this copy before upgrading.'
    } else {
        if ($script:setupUpgrade) {
            $libraryFolder.Text = $script:freshLibrary
            $downloadFolder.Text = $script:freshDownloads
        }
        $install.Content = '安装并打开 / Install and open'
        $status.Text = '安装包内含 mpv、aria2 和 Python，可离线安装。 / All tools included. Offline setup available.'
    }
    $script:setupUpgrade = $upgrade
    $libraryFolder.IsReadOnly = $upgrade
    $downloadFolder.IsReadOnly = $upgrade
    $window.FindName('ChooseLibrary').IsEnabled = -not $upgrade
    $window.FindName('ChooseDownload').IsEnabled = -not $upgrade
}

function Open-InstalledCinema([string]$destination, [bool]$createShortcut) {
    $launch = Join-Path $destination 'Launch-67Cinema.ps1'
    $arguments = '-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f $launch
    if ($createShortcut) {
        try {
            $desktop = [Environment]::GetFolderPath('DesktopDirectory')
            $link = Join-Path $desktop '67 Cinema.lnk'
            if (-not [IO.File]::Exists($link)) {
                $item = (New-Object -ComObject WScript.Shell).CreateShortcut($link)
                $item.TargetPath = $powershell
                $item.Arguments = $arguments
                $item.WorkingDirectory = $destination
                $item.IconLocation = (Join-Path $destination '品牌67-金色.ico') + ',0'
                $item.Save()
            }
        } catch {
            [void][Windows.MessageBox]::Show($window, '软件已安装。可用 Start-67Cinema.cmd 打开。 / Use Start-67Cinema.cmd to open the app.', $window.Title)
        }
    }
    try { Start-Process -FilePath $powershell -ArgumentList $arguments -WorkingDirectory $destination -WindowStyle Hidden }
    catch {
        [void][Windows.MessageBox]::Show($window, '软件已安装。请双击 Start-67Cinema.cmd。 / Open Start-67Cinema.cmd.', $window.Title)
    }
}

$script:installation = $null
$options = @($appFolder, $libraryFolder, $downloadFolder, $shortcut)
$options += foreach ($name in 'ChooseApp','ChooseLibrary','ChooseDownload') { $window.FindName($name) }

function Request-InstallCancel {
    $job = $script:installation
    if (-not $job) { return }
    $control = $job.Control
    [Threading.Monitor]::Enter($control)
    try {
        if ($control.Committing -or $job.Handle.IsCompleted) { return }
        $control.Cancellation.Cancel()
        $status.Text = '正在取消并清理临时文件… / Canceling and cleaning up…'
        $cancel.IsEnabled = $false
    } finally { [Threading.Monitor]::Exit($control) }
}

function Reset-SetupControls {
    foreach ($option in $options) { $option.IsEnabled = $true }
    $install.IsEnabled = $true
    $cancel.IsEnabled = $true
    Update-SetupMode
}

$timer = [Windows.Threading.DispatcherTimer]::new()
$timer.Interval = [TimeSpan]::FromMilliseconds(150)
$timer.Add_Tick({
    $job = $script:installation
    $canceled = $job.Control.Cancellation.IsCancellationRequested
    if (-not $canceled) {
        $records = $job.Worker.Streams.Progress
        if ($records.Count) {
            $last = $records[$records.Count - 1]
            if ($last.RecordType -ne 'Completed') {
                $status.Text = $last.StatusDescription
                if ($last.PercentComplete -ge 0) {
                    $progress.IsIndeterminate = $false
                    $progress.Value = $last.PercentComplete
                }
            }
        }
        if ($job.Control.Committing) { $cancel.IsEnabled = $false }
    }
    if (-not $job.Handle.IsCompleted) { return }
    $timer.Stop()
    $script:installation = $null
    $failure = $null
    try { $null = $job.Worker.EndInvoke($job.Handle) }
    catch {
        $errors = $job.Worker.Streams.Error
        $failure = if ($errors.Count) { $errors[0].Exception.Message } else { $_.Exception.GetBaseException().Message }
    } finally { $job.Worker.Dispose(); $job.Control.Cancellation.Dispose() }
    $progress.Visibility = 'Collapsed'
    if ($canceled -or $failure) {
        Reset-SetupControls
        if ($canceled) {
            $status.Text = '已取消安装，可以重试。 / Setup canceled. You can try again.'
        } else {
            $status.Text = '安装未完成，请重试。 / Installation incomplete. Try again.'
            [void][Windows.MessageBox]::Show($window, $failure, $window.Title, 'OK', 'Error')
        }
        return
    }
    Open-InstalledCinema -Destination $job.Destination -CreateShortcut $job.CreateShortcut
    $window.DialogResult = $true
})

$cancel.Add_Click({
    if ($script:installation) { Request-InstallCancel } else { $window.Close() }
})
$window.Add_Closing({
    param($sender, $eventArgs)
    if ($script:installation) { $eventArgs.Cancel = $true; Request-InstallCancel }
})
$window.Add_PreviewKeyDown({
    param($sender, $eventArgs)
    if ($eventArgs.Key -ne 'Escape') { return }
    $eventArgs.Handled = $true
    if ($script:installation) { Request-InstallCancel } else { $window.Close() }
})
$window.FindName('ChooseApp').Add_Click({ Select-Folder $appFolder })
$window.FindName('ChooseLibrary').Add_Click({ Select-Folder $libraryFolder })
$window.FindName('ChooseDownload').Add_Click({ Select-Folder $downloadFolder })
$appFolder.Add_TextChanged({ if (-not $script:installation) { Update-SetupMode } })
Update-SetupMode
$install.Add_Click({
    $worker = $null
    $source = $null
    try {
        $destination = Get-AbsoluteDirectory $appFolder.Text
        $upgrade = Test-InstalledCopy $destination
        if ($upgrade) {
            $library = $destination
            $downloads = $destination
        } else {
            $library = Get-AbsoluteDirectory $libraryFolder.Text
            $downloads = Get-AbsoluteDirectory $downloadFolder.Text
            if (-not [IO.Path]::GetDirectoryName($destination) -or $library -eq $downloads -or $destination -in @($library, $downloads)) {
                throw '请选择三个不同的目录。 / Select three distinct folders.'
            }
        }
        $worker = [PowerShell]::Create()
        $scriptPath = Join-Path $PSScriptRoot 'Install-67CinemaFiles.ps1'
        $null = $worker.AddCommand($scriptPath).AddParameter('Destination', $destination).AddParameter('Library', $library).AddParameter('Downloads', $downloads)
        if ($upgrade) { $null = $worker.AddParameter('Upgrade') }
        $source = [Threading.CancellationTokenSource]::new()
        $control = [hashtable]::Synchronized(@{ Cancellation = $source; Committing = $false })
        $null = $worker.AddParameter('SetupControl', $control)
        $script:installation = @{
            Worker = $worker; Handle = $worker.BeginInvoke(); Destination = $destination
            CreateShortcut = [bool]$shortcut.IsChecked; Control = $control
        }
        foreach ($option in $options) { $option.IsEnabled = $false }
        $install.IsEnabled = $false
        $progress.IsIndeterminate = $true
        $status.Text = '正在准备安装 / Preparing setup'
        $progress.Visibility = 'Visible'
        $timer.Start()
    } catch {
        if ($worker) { $worker.Dispose() }
        if ($source) { $source.Dispose() }
        $script:installation = $null
        Reset-SetupControls
        [void][Windows.MessageBox]::Show($window, $_.Exception.Message, $window.Title, 'OK', 'Error')
        $install.IsEnabled = $true
    }
})
[void]$window.ShowDialog()
