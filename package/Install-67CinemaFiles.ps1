param(
    [Parameter(Mandatory)][string]$Destination,
    [Parameter(Mandatory)][string]$Library,
    [Parameter(Mandatory)][string]$Downloads,
    [switch]$Upgrade,
    [hashtable]$SetupControl
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$cancellation = [Threading.CancellationToken]::None
if ($SetupControl) { $cancellation = $SetupControl.Cancellation.Token }

function Start-InstallationCommit {
    if (-not $SetupControl) { return }
    [Threading.Monitor]::Enter($SetupControl)
    try {
        $cancellation.ThrowIfCancellationRequested()
        $SetupControl.Committing = $true
    } finally { [Threading.Monitor]::Exit($SetupControl) }
}

function Expand-MpvArchive([string]$Archive, [string]$OutputDirectory) {
    $tar = Join-Path $env:SystemRoot 'System32\tar.exe'
    if (-not [IO.File]::Exists($tar)) {
        throw '找不到 Windows 自带的 tar.exe，无法解压 mpv。 / Windows tar.exe is required to extract mpv.'
    }
    [void][IO.Directory]::CreateDirectory($OutputDirectory)
    $arguments = '-xf "{0}" -C "{1}"' -f $Archive, $OutputDirectory
    $process = Start-Process -FilePath $tar -ArgumentList $arguments -PassThru -WindowStyle Hidden
    try {
        while (-not $process.WaitForExit(100)) { $cancellation.ThrowIfCancellationRequested() }
        $cancellation.ThrowIfCancellationRequested()
        if ($process.ExitCode -ne 0) { throw 'mpv 解压失败。 / Could not extract mpv.' }
    } finally {
        if (-not $process.HasExited) { $process.Kill(); $process.WaitForExit() }
        $process.Dispose()
    }
}

function Assert-EmptyDestination {
    if ([IO.File]::Exists($Destination) -or
        ([IO.Directory]::Exists($Destination) -and [IO.Directory]::GetFileSystemEntries($Destination).Count)) {
        throw '安装目录已有文件。请选择空目录或新目录。 / Choose an empty or new app folder.'
    }
}

function Assert-UpgradeDestination {
    $item = Get-Item -LiteralPath $Destination
    if ($item -isnot [IO.DirectoryInfo] -or $item.FullName -ne $Destination -or
        ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw '请选择原版的实际安装目录。 / Select the existing installation directory.'
    }
    foreach ($name in 'Start-67Cinema.cmd','Launch-67Cinema.ps1','看片神器.ps1','config.json') {
        if (-not [IO.File]::Exists((Join-Path $Destination $name))) {
            throw '此目录不是安装版 67影院。 / No installed copy of 67 Cinema was found here.'
        }
    }
}

function New-UpgradeLock {
    $bytes = [Text.Encoding]::UTF8.GetBytes($Destination.ToUpperInvariant())
    $hasher = [Security.Cryptography.SHA256]::Create()
    try { $id = [BitConverter]::ToString($hasher.ComputeHash($bytes)).Replace('-', '') }
    finally { $hasher.Dispose() }
    $lock = [Threading.Mutex]::new($false, "Local\KPSQ67-$id")
    try {
        try { $acquired = $lock.WaitOne(0) } catch [Threading.AbandonedMutexException] { $acquired = $true }
        if (-not $acquired) { throw '请先退出这一份 67影院，再点击升级。 / Close this copy of 67 Cinema, then try again.' }
        return $lock
    } catch { $lock.Dispose(); throw }
}

function Install-Upgrade {
    $backup = Join-Path $Destination ('67影院更新备份-' + (Get-Date -Format 'yyyyMMdd-HHmmssfff'))
    [void][IO.Directory]::CreateDirectory($backup)
    $changes = [Collections.Generic.List[object]]::new()
    try {
        foreach ($file in Get-ChildItem -LiteralPath $stagedApp -File) {
            $target = Join-Path $Destination $file.Name
            $saved = Join-Path $backup $file.Name
            if ([IO.File]::Exists($target)) {
                if ([IO.File]::GetAttributes($target) -band [IO.FileAttributes]::ReparsePoint) {
                    throw '升级目标文件是链接。 / An upgrade target is a link.'
                }
                [IO.File]::Replace($file.FullName, $target, $saved)
            } else { [IO.File]::Move($file.FullName, $target) }
            $changes.Add(@{Target=$target; Backup=$saved; Directory=$false})
        }
        $tools = Join-Path $Destination 'tools'
        $existingTools = Get-Item -LiteralPath $tools -ErrorAction SilentlyContinue
        if ($existingTools -and ($existingTools.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw '工具目录是链接。 / The tools directory is a link.'
        }
        foreach ($tool in Get-ChildItem -LiteralPath $stagedTools -Directory) {
            $target = Join-Path $tools $tool.Name
            [void][IO.Directory]::CreateDirectory($tools)
            if ([IO.Directory]::Exists($target)) {
                $resolved = Get-Item -LiteralPath $target
                if ($resolved.FullName -ne $target -or ($resolved.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    throw '工具目录位置异常。 / Unexpected tool directory.'
                }
                $saved = Join-Path $backup ('tools-' + $tool.Name)
                [IO.Directory]::Move($target, $saved)
            } else { $saved = $null }
            $changes.Add(@{Target=$target; Backup=$saved; Directory=$true; Source=$tool.FullName})
            [IO.Directory]::Move($tool.FullName, $target)
        }
    } catch {
        for ($i = $changes.Count - 1; $i -ge 0; $i--) {
            $change = $changes[$i]
            if ($change.Directory) {
                if ([IO.Directory]::Exists($change.Target)) { [IO.Directory]::Move($change.Target, $change.Source) }
                if ($change.Backup) { [IO.Directory]::Move($change.Backup, $change.Target) }
            } elseif ([IO.File]::Exists($change.Backup)) { [IO.File]::Copy($change.Backup, $change.Target, $true) }
            else { [IO.File]::Delete($change.Target) }
        }
        throw
    }
}

function New-LocalRpcSettings {
    $bytes = New-Object byte[] 32
    $random = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $random.GetBytes($bytes) } finally { $random.Dispose() }
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    try {
        $listener.Start()
        [pscustomobject]@{
            Port = $listener.LocalEndpoint.Port
            Secret = [BitConverter]::ToString($bytes).Replace('-', '').ToLowerInvariant()
        }
    } finally { $listener.Stop() }
}

function Get-BundledToolArchive($Package) {
    $archive = Join-Path (Join-Path $PSScriptRoot 'dependencies') $Package.Archive
    if (-not [IO.File]::Exists($archive) -or
        (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $Package.Hash) {
        throw ('{0} 安装文件缺失或损坏。请重新下载并完整解压 ZIP 后再安装。 / The {0} archive is missing or corrupt. Download and extract the entire ZIP again.' -f $Package.Name)
    }
    return $archive
}

$architecture = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
if ($architecture -ne 'AMD64') { throw '此安装包适用于 Windows x64。 / This installer requires Windows x64.' }

$playerArchiveHash = 'F259B5FD4B5C395617C948A4FADCDF55BBA1C5282FB7C13E88626B3F71072BAF'
$replacePlayerOnUpgrade = $false
$packages = @(
    @{
        Name = 'mpv'; Folder = 'mpv'; Archive = 'mpv.7z'; Nested = ''; Executable = 'mpv.exe'
        Hash = $playerArchiveHash; ReplaceOnUpgrade = $replacePlayerOnUpgrade
    },
    @{
        Name = 'aria2'; Folder = 'aria2'; Archive = 'aria2.zip'; Nested = 'aria2-1.37.0-win-64bit-build1'; Executable = 'aria2c.exe'
        Hash = '67D015301EEF0B612191212D564C5BB0A14B5B9C4796B76454276A4D28D9B288'
    },
    @{
        Name = 'Python'; Folder = 'python'; Archive = 'python.zip'; Nested = ''; Executable = 'python.exe'
        Hash = '90905E64A840557D8C1BC4F5B74DB3D7EE85E3FFB217611CAC1C7813ACEA4159'
    }
)

$Destination = [IO.Path]::GetFullPath($Destination)
if (-not [IO.Path]::GetDirectoryName($Destination)) { throw '请选择应用文件夹。 / Select an app folder.' }
$Destination = $Destination.TrimEnd('\','/')
if ($Upgrade) { Assert-UpgradeDestination } else { Assert-EmptyDestination }
$parent = [IO.Path]::GetDirectoryName($Destination)
$stage = Join-Path $parent ('.67Cinema-setup-' + [guid]::NewGuid().ToString('N'))
$stagedApp = Join-Path $stage 'application'
$stagedTools = Join-Path $stagedApp 'tools'
$payload = Join-Path $PSScriptRoot 'app'
$moved = [Collections.Generic.List[object]]::new()
$upgradeLock = $null

try {
    $cancellation.ThrowIfCancellationRequested()
    if ($Upgrade) { $upgradeLock = New-UpgradeLock }
    [void][IO.Directory]::CreateDirectory($stagedTools)
    $index = 0
    foreach ($package in $packages) {
        $cancellation.ThrowIfCancellationRequested()
        $index++
        if ($Upgrade -and -not $package.ReplaceOnUpgrade -and
            [IO.File]::Exists((Join-Path $Destination ('tools\' + $package.Folder + '\' + $package.Executable)))) {
            continue
        }
        $description = '正在校验 {0}（{1}/{2}） / Checking {0} ({1}/{2})' -f $package.Name, $index, $packages.Count
        Write-Progress -Activity '67 Cinema Setup' -Status $description -PercentComplete (($index - 1) * 25 + 5)
        $archive = Get-BundledToolArchive $package
        $cancellation.ThrowIfCancellationRequested()

        $description = '正在解压 {0}（{1}/{2}） / Extracting {0} ({1}/{2})' -f $package.Name, $index, $packages.Count
        Write-Progress -Activity '67 Cinema Setup' -Status $description -PercentComplete (($index - 1) * 25 + 15)
        $unpacked = Join-Path $stage ($package.Folder + '-unpacked')
        if ($package.Archive.EndsWith('.7z')) {
            Expand-MpvArchive $archive $unpacked
        } else {
            [IO.Compression.ZipFile]::ExtractToDirectory($archive, $unpacked)
        }
        $cancellation.ThrowIfCancellationRequested()
        $toolDirectory = if ($package.Nested) { Join-Path $unpacked $package.Nested } else { $unpacked }
        if (-not [IO.File]::Exists((Join-Path $toolDirectory $package.Executable))) {
            throw ("{0} 安装文件不完整。 / Missing {0} executable." -f $package.Name)
        }
        [IO.Directory]::Move($toolDirectory, (Join-Path $stagedTools $package.Folder))
    }

    Write-Progress -Activity '67 Cinema Setup' -Status '正在准备 67影院文件 / Preparing application files' -PercentComplete 80
    $required = @('SettingsStore.psm1','FilePaths.psm1','MediaLibrary.psm1','DownloadService.psm1','PlaybackHistory.psm1',
        'SearchSession.psm1','TitleCatalog.psm1','SubtitlePreferences.psm1','public-title-aliases.json')
    foreach ($name in $required) {
        if (-not [IO.File]::Exists((Join-Path $payload $name))) {
            throw "安装包缺少程序模块或数据。 / Missing application module: $name"
        }
    }
    $manifestFile = [IO.FileInfo]::new((Join-Path $PSScriptRoot 'AppPayload-SHA256.json'))
    if (-not $manifestFile.Exists -or $manifestFile.Length -gt 64KB -or
        ($manifestFile.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw '安装包校验清单缺失或损坏。 / Invalid application checksum manifest.'
    }
    $manifest = [IO.File]::ReadAllText($manifestFile.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json -ErrorAction Stop
    $files = @(Get-ChildItem -LiteralPath $payload -Force -File)
    if ($manifest -isnot [pscustomobject] -or @($manifest.PSObject.Properties).Count -ne $files.Count) {
        throw '安装包程序文件不完整。 / Application payload does not match its manifest.'
    }
    foreach ($file in $files) {
        $cancellation.ThrowIfCancellationRequested()
        if ($file.Extension -notin @('.ps1','.py','.xaml','.lua','.cs','.conf','.cmd','.mp4','.ico','.png','.txt') -and
            $file.Name -notin $required -and
            $file.Name -notin @('config.example.json','desktop-en.json','tmdb-access.bin')) {
            throw "安装包包含非程序文件。 / Unexpected payload file: $($file.Name)"
        }
        $hash = $manifest.PSObject.Properties[$file.Name].Value
        if ($hash -cnotmatch '^[0-9a-f]{64}$' -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "安装包校验清单无效。 / Invalid application checksum entry: $($file.Name)"
        }
        $destinationFile = Join-Path $stagedApp $file.Name
        [IO.File]::Copy($file.FullName, $destinationFile)
        if ((Get-FileHash -LiteralPath $destinationFile -Algorithm SHA256).Hash -ne $hash) {
            throw "程序文件校验失败。请重新下载并解压安装包。 / Application checksum mismatch: $($file.Name)"
        }
    }
    if ($Upgrade) {
        Start-InstallationCommit
        Write-Progress -Activity '67 Cinema Setup' -Status '正在写入安装目录 / Saving installation' -PercentComplete 95
        Install-Upgrade
        return
    }
    $config = [IO.File]::ReadAllText((Join-Path $payload 'config.example.json')) | ConvertFrom-Json
    $rpc = New-LocalRpcSettings
    $config.library_root = $Library
    $config.download_dir = $Downloads
    $config.aria2_session_dir = Join-Path $Destination 'data'
    $config.aria2_rpc_port = $rpc.Port
    $config.aria2_rpc_secret = $rpc.Secret
    [IO.File]::WriteAllText((Join-Path $stagedApp 'config.json'), ($config | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))

    Start-InstallationCommit
    Write-Progress -Activity '67 Cinema Setup' -Status '正在写入安装目录 / Saving installation' -PercentComplete 95
    Assert-EmptyDestination
    [void][IO.Directory]::CreateDirectory($Destination)
    foreach ($entry in (Get-ChildItem -LiteralPath $stagedApp -Force)) {
        $target = Join-Path $Destination $entry.Name
        if ($entry.PSIsContainer) { [IO.Directory]::Move($entry.FullName, $target) }
        else { [IO.File]::Move($entry.FullName, $target) }
        $moved.Add(@{ Source = $entry.FullName; Target = $target; IsDirectory = $entry.PSIsContainer })
    }
    foreach ($dir in @($Library, $Downloads, $config.aria2_session_dir, (Join-Path $Library '电影'), (Join-Path $Library '美剧'))) {
        [void][IO.Directory]::CreateDirectory($dir)
    }
} catch {
    foreach ($entry in $moved) {
        if ($entry.IsDirectory) { [IO.Directory]::Move($entry.Target, $entry.Source) }
        else { [IO.File]::Move($entry.Target, $entry.Source) }
    }
    throw
} finally {
    if ($upgradeLock) { $upgradeLock.ReleaseMutex(); $upgradeLock.Dispose() }
    if ([IO.Directory]::Exists($stage)) {
        $resolved = (Resolve-Path -LiteralPath $stage).ProviderPath
        if ($resolved -eq $stage -and [IO.Path]::GetDirectoryName($resolved) -eq $parent) {
            Remove-Item -LiteralPath $resolved -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    Write-Progress -Activity '67 Cinema Setup' -Completed
}
