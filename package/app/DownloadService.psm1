Import-Module (Join-Path $PSScriptRoot 'FilePaths.psm1') -Scope Local

function New-Magnet {
    param($Item)
    if ($Item.Hash -notmatch '^(?:[a-f0-9]{40}|[a-z2-7]{32})$') { throw '片源磁力标识无效' }
    $dn = $Item.PackName
    if (-not $dn) { $dn = $Item.FileName }
    if (-not $dn) { $dn = 'video' }
    $trackers = @(
        'udp://tracker.opentrackr.org:1337/announce',
        'udp://open.tracker.cl:1337/announce',
        'udp://tracker.openbittorrent.com:6969/announce',
        'udp://tracker.torrent.eu.org:451/announce',
        'udp://exodus.desync.com:6969/announce',
        'udp://open.stealth.si:80/announce'
    )
    $tr = ($trackers | ForEach-Object { '&tr=' + [uri]::EscapeDataString($_) }) -join ''
    return 'magnet:?xt=urn:btih:' + $Item.Hash + '&dn=' + [uri]::EscapeDataString($dn) + $tr
}

function Get-AriaSecret {
    param([Parameter(Mandatory)]$Config)

    if (-not $Config.aria2_rpc_secret) { throw '缺少本机下载引擎设置，请使用 67影院安装程序初始化。' }
    return [string]$Config.aria2_rpc_secret
}

function Get-AriaPort {
    param([Parameter(Mandatory)]$Config)

    if ($Config -and $Config.aria2_rpc_port) {
        $port = [int]$Config.aria2_rpc_port
        if ($port -lt 1 -or $port -gt 65535) { throw 'aria2_rpc_port 无效' }
        return $port
    }
    return 6800
}

function Test-AriaListening {
    param([Parameter(Mandatory)]$Config)

    $port = Get-AriaPort -Config $Config
    foreach ($endpoint in [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners()) {
        if ($endpoint.Port -eq $port -and
            $endpoint.Address -in @([Net.IPAddress]::Loopback, [Net.IPAddress]::Any)) { return $true }
    }
    return $false
}

function Invoke-Aria2 {
    param([string]$Method, [object[]]$Params = @(), [int]$TimeoutMs = 2000, [Parameter(Mandatory)]$Config)

    $body = @{ jsonrpc = '2.0'; id = 'media'; method = $Method; params = @("token:$(Get-AriaSecret -Config $Config)") + $Params } |
        ConvertTo-Json -Compress -Depth 12
    $data = [Text.Encoding]::UTF8.GetBytes($body)
    $request = [Net.HttpWebRequest]::Create("http://127.0.0.1:$(Get-AriaPort -Config $Config)/jsonrpc")
    $request.Proxy = $null
    $request.Method = 'POST'
    $request.ContentType = 'application/json; charset=utf-8'
    $request.Timeout = $TimeoutMs
    $request.ReadWriteTimeout = $TimeoutMs
    $request.ContentLength = $data.Length
    $stream = $request.GetRequestStream()
    try { $stream.Write($data, 0, $data.Length) } finally { $stream.Dispose() }
    try { $response = $request.GetResponse() } catch [Net.WebException] {
        $response = $_.Exception.Response
        if (-not $response) { throw }
    }
    try {
        $reader = [IO.StreamReader]::new($response.GetResponseStream(), [Text.Encoding]::UTF8)
        try { $reply = $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() }
        if ($reply.error) { throw $reply.error.message }
        if ($response.StatusCode -ne [Net.HttpStatusCode]::OK -or
            $reply.id -ne 'media' -or -not $reply.PSObject.Properties['result']) {
            throw 'aria2 返回了无效的 RPC 响应'
        }
        $result = $reply.result
    } finally {
        $response.Dispose()
    }
    if ($Method -in @('aria2.addUri', 'aria2.addTorrent', 'aria2.addMetalink', 'aria2.pause', 'aria2.forcePause',
            'aria2.unpause', 'aria2.remove', 'aria2.forceRemove')) {
        try { $null = Invoke-Aria2 -Config $Config 'aria2.saveSession' -TimeoutMs 1200 }
        catch { Write-Verbose ('下载队列暂时无法保存，将由下载引擎重试：' + $_.Exception.Message) }
    }
    return $result
}

function Get-AriaTasks {
    param([Parameter(Mandatory)]$Config)

    $keys = @('gid', 'status', 'totalLength', 'completedLength', 'downloadSpeed', 'connections',
        'numSeeders', 'dir', 'files', 'bittorrent', 'errorMessage', 'errorCode', 'infoHash', 'followedBy')
    $seen = @{}
    foreach ($method in @('aria2.tellActive', 'aria2.tellWaiting', 'aria2.tellStopped')) {
        $offset = 0
        do {
            if ($method -eq 'aria2.tellActive') { $rpcArgs = ,$keys }
            else { $rpcArgs = @($offset, 100, $keys) }
            $page = @(Invoke-Aria2 -Config $Config $method $rpcArgs)
            foreach ($task in $page) {
                if ($task -and $task.gid -and -not $seen.ContainsKey($task.gid)) {
                    $seen[$task.gid] = $true
                    $task
                }
            }
            $offset += 100
        } while ($method -ne 'aria2.tellActive' -and $page.Count -eq 100)
    }
}

function Read-DownloadSnapshot {
    param([switch]$CheckPipeline, [switch]$RestoreQueue, [Parameter(Mandatory)]$Config)

    $snapshot = @{ Status = 'idle'; Tasks = @(); Message = ''; PipelineRunning = $null }
    if ($CheckPipeline) {
        try {
            $processes = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction Stop
            $snapshot.PipelineRunning = [bool]($processes | Where-Object { $_.CommandLine -like '*一键追剧.ps1*' } | Select-Object -First 1)
        } catch { }
    }
    try {
        if ($RestoreQueue -and -not (Test-AriaListening -Config $Config) -and (Test-AriaSavedQueue (Get-AriaSessionDirectory -Config $Config))) {
            Start-AriaEngine -Config $Config -Directory $Config.download_dir -Executable $Config.aria2c
        }
        if (Test-AriaListening -Config $Config) {
            $snapshot.Tasks = @(Get-AriaTasks -Config $Config)
            $snapshot.Status = 'ok'
        }
    } catch {
        $snapshot.Status = 'error'
        $failure = $_.Exception
        while ($failure.InnerException) { $failure = $failure.InnerException }
        $snapshot.Message = $failure.Message
    }
    return $snapshot
}

function Get-AriaSessionDirectory {
    param([string]$DownloadDirectory, [Parameter(Mandatory)]$Config)

    if ($Config.aria2_session_dir) { return [string]$Config.aria2_session_dir }
    if ($PSBoundParameters.ContainsKey('DownloadDirectory')) { return $DownloadDirectory }
    return [string]$Config.download_dir
}

function Get-AriaSessionPath {
    param([string]$Directory)
    return (Join-Path ([IO.Path]::GetFullPath($Directory)) '.看片神器-aria2.session')
}

function Test-AriaSavedQueue {
    param([string]$Directory)
    if ([string]::IsNullOrWhiteSpace($Directory)) { return $false }
    $path = Get-AriaSessionPath $Directory
    if (-not [IO.File]::Exists($path)) { return $false }
    foreach ($line in [IO.File]::ReadAllLines($path)) {
        if ($line -match '^[^\s#]') { return $true }
    }
    return $false
}

function Start-AriaEngine {
    param([string]$Directory, [string]$Executable, [Parameter(Mandatory)]$Config)

    if (Test-AriaListening -Config $Config) { try { Invoke-Aria2 -Config $Config 'aria2.getVersion' -TimeoutMs 500 | Out-Null; return } catch { } }
    $port = Get-AriaPort -Config $Config
    $mutex = [Threading.Mutex]::new($false, "Local\KPSQ-Aria-$port")
    $locked = $false
    try {
        try { $locked = $mutex.WaitOne(8000) } catch [Threading.AbandonedMutexException] { $locked = $true }
        if (-not $locked) { throw '等待下载引擎启动超时' }
        if (Test-AriaListening -Config $Config) { try { Invoke-Aria2 -Config $Config 'aria2.getVersion' -TimeoutMs 500 | Out-Null; return } catch { } }

        $Executable = Find-DesktopExecutable -Name 'aria2c.exe' -Configured $Executable -ToolFolder 'aria2'
        if (-not $Executable) { throw '找不到 aria2c.exe。安装方法见安装说明。' }
        # 已有会话及其缺省任务路径随原始目录保留。添加任务时单独传入目标目录。
        $directoryPath = [IO.Path]::GetFullPath((Get-AriaSessionDirectory -Config $Config -DownloadDirectory $Directory))
        [void][IO.Directory]::CreateDirectory($directoryPath)
        $sessionPath = Get-AriaSessionPath $directoryPath
        if (-not [IO.File]::Exists($sessionPath)) {
            $session = [IO.File]::Open($sessionPath, [IO.FileMode]::OpenOrCreate)
            $session.Dispose()
        }
        $ariaArguments = @(
            '--enable-rpc=true', "--rpc-listen-port=$port", '--rpc-listen-all=false', "--rpc-secret=$(Get-AriaSecret -Config $Config)",
            "--dir=`"$directoryPath`"", "--input-file=`"$sessionPath`"", "--save-session=`"$sessionPath`"",
            '--save-session-interval=5', '--auto-save-interval=10', '--max-download-result=1000', '--seed-time=0',
            '--bt-save-metadata=true', '--bt-load-saved-metadata=true',
            '--enable-dht=true', '--enable-peer-exchange=true', '--bt-max-peers=100',
            '--max-concurrent-downloads=6', '--split=8', '--max-connection-per-server=16', '--file-allocation=none',
            '--auto-file-renaming=false', '--allow-overwrite=false', '--continue=true', '--summary-interval=0'
        )
        $process = Start-Process -FilePath $Executable -ArgumentList $ariaArguments -PassThru -WindowStyle Hidden
        try {
            for ($attempt = 0; $attempt -lt 30; $attempt++) {
                if ($process.HasExited) { throw "aria2c 启动失败（退出码 $($process.ExitCode)，RPC 端口 $port）" }
                if (Test-AriaListening -Config $Config) { try { Invoke-Aria2 -Config $Config 'aria2.getVersion' -TimeoutMs 500 | Out-Null; return } catch { } }
                Start-Sleep -Milliseconds 150
            }
            throw "aria2c 启动超时（RPC 端口 $port）"
        } finally {
            $process.Dispose()
        }
    } finally {
        if ($locked) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

function Get-AriaTaskDownloadRoot {
    param($Task, [Parameter(Mandatory)]$Config)

    $taskPath = $Task.dir
    if (-not $taskPath) { $taskPath = ($Task.files | Where-Object path | Select-Object -First 1).path }
    if (-not $taskPath) { return [string]$Config.download_dir }
    if ($taskPath -notmatch '^(?:[a-z]:[\\/]|[\\/]{2}[^\\/])') { throw '任务文件路径必须是绝对路径' }
    $taskPath = [IO.Path]::GetFullPath($taskPath).TrimEnd('\', '/')
    $roots = @($Config.download_dir, (Get-AriaSessionDirectory -Config $Config)) + @($Config.previous_download_dirs)
    foreach ($folder in ($roots | Where-Object { $_ } | Sort-Object Length -Descending)) {
        $root = [IO.Path]::GetFullPath($folder).TrimEnd('\', '/')
        if ($taskPath -eq $root -or $taskPath.StartsWith($root + '\', [StringComparison]::OrdinalIgnoreCase)) {
            return [IO.Path]::GetFullPath($folder)
        }
    }
    throw "路径不在允许的目录内：$taskPath"
}

function Get-AriaFilePaths {
    param($Task, [string]$Root, [switch]$SelectedOnly)

    foreach ($file in @($Task.files)) {
        if (-not $file.path -or ($SelectedOnly -and "$($file.selected)" -eq 'false')) { continue }
        Resolve-DownloadPath -Root $Root -Path $file.path
    }
}

function Restart-AriaDownload {
    param([ValidatePattern('^[a-f0-9]{16}$')][string]$Gid, [Parameter(Mandatory)]$Config)

    $task = Invoke-Aria2 -Config $Config 'aria2.tellStatus' @($Gid)
    if ($task.status -ne 'error') { throw '任务已不在下载失败列表' }
    $root = Get-AriaTaskDownloadRoot -Config $Config -Task $task
    $directory = if ($task.dir) { [IO.Path]::GetFullPath($task.dir) } else { $root }
    $null = Resolve-DownloadPath -Root $root -Path (Join-Path $directory '.retry-path-check')
    $paths = @(Get-AriaFilePaths -Task $task -Root $root -SelectedOnly)
    $hash = [string]$task.infoHash
    if ($hash -notmatch '^[a-fA-F0-9]{40}$') { $hash = '' }
    foreach ($other in (Get-AriaTasks -Config $Config)) {
        if ($other.gid -eq $Gid -or $other.status -notin @('active','waiting','paused','complete')) { continue }
        if ($hash -and $other.infoHash -eq $hash) { throw '同一个资源已在下载列表' }
        foreach ($file in $other.files) {
            if ($file.path -and "$($file.selected)" -ne 'false' -and $paths -contains $file.path) { throw '已有任务在使用这个下载文件' }
        }
    }

    $options = @{ dir = $directory; 'continue' = 'true'; 'allow-overwrite' = 'false'; 'auto-file-renaming' = 'false' }
    $uris = @($task.files | ForEach-Object { $_.uris } | ForEach-Object uri | Where-Object { $_ } | Select-Object -Unique)
    if ($hash) {
        $metadata = Resolve-DownloadPath -Root $root -Path (Join-Path $directory ($hash + '.torrent'))
        if ([IO.File]::Exists($metadata) -and ([IO.FileInfo]::new($metadata)).Length -le 16MB) {
            if (@($task.files | Where-Object { "$($_.selected)" -eq 'false' }).Count) {
                $indexes = @($task.files | Where-Object { "$($_.selected)" -ne 'false' } | ForEach-Object index)
                if (!$indexes.Count -or @($indexes | Where-Object { "$_" -notmatch '^[1-9][0-9]*$' }).Count) { throw '找不到原任务的文件选择' }
                $options['select-file'] = $indexes -join ','
            }
            $options['seed-time'] = '0'
            $contents = [Convert]::ToBase64String([IO.File]::ReadAllBytes($metadata))
            $newId = Invoke-Aria2 -Config $Config 'aria2.addTorrent' @($contents, @(), $options)
        } else {
            if (@($task.files | Where-Object { "$($_.selected)" -eq 'false' }).Count) { throw '找不到原任务的种子文件，请重新添加原资源并确认文件选择' }
            $options['seed-time'] = '0'
            $magnet = $uris | Where-Object { $_ -match ('^magnet:\?xt=urn:btih:' + $hash + '(?:&|$)') } | Select-Object -First 1
            if (!$magnet) { $magnet = New-Magnet @{ Hash = $hash; PackName = [string]$task.bittorrent.info.name } }
            $newId = Invoke-Aria2 -Config $Config 'aria2.addUri' @(@($magnet), $options)
        }
    } else {
        $links = @($uris | Where-Object { $_ -match '^https?://' })
        if ($paths.Count -ne 1 -or !$links.Count) { throw '找不到原下载地址，请重新添加原资源' }
        $options.dir = [IO.Path]::GetDirectoryName($paths[0])
        $options.out = [IO.Path]::GetFileName($paths[0])
        $newId = Invoke-Aria2 -Config $Config 'aria2.addUri' @($links, $options)
    }
    if ($newId -notmatch '^[a-f0-9]{16}$') { throw '下载引擎未返回任务' }
    try { $null = Invoke-Aria2 -Config $Config 'aria2.removeDownloadResult' @($Gid) } catch { Write-Verbose $_.Exception.Message }
    return $newId
}

function Resolve-AriaTask {
    param($Task, [Parameter(Mandatory)]$Config)

    $seen = @{}
    while ($Task.followedBy) {
        $children = @($Task.followedBy)
        if ($children.Count -ne 1 -or $seen.ContainsKey($Task.gid)) {
            throw '任务已分成多个子项，请从下载列表选择要删除的那一项'
        }
        $seen[$Task.gid] = $true
        $Task = Invoke-Aria2 -Config $Config 'aria2.tellStatus' @($children[0])
    }
    return $Task
}

function Get-DownloadTaskSidecars {
    param($Task, [string]$Root)

    if (-not $Task.dir) { return }
    $torrentName = "$($Task.bittorrent.info.name)"
    if ($torrentName -and [IO.Path]::GetFileName($torrentName) -eq $torrentName) {
        Resolve-DownloadPath -Root $Root -Path (Join-Path $Task.dir ($torrentName + '.aria2'))
    }
    if ($Task.infoHash -match '^[a-f0-9]{40}$') {
        Resolve-DownloadPath -Root $Root -Path (Join-Path $Task.dir ($Task.infoHash + '.torrent'))
    }
}

function Remove-DownloadFiles {
    param($Task, [string]$Root, [object[]]$OtherTasks, $PreviousTask)

    if ($PreviousTask -and $PreviousTask.gid -ne $Task.gid) { throw '下载任务的文件清单不一致' }
    # aria2 can return a reduced file list after forceRemove. Keep the verified pre-stop paths too.
    $paths = @(Get-AriaFilePaths -Task $Task -Root $Root)
    if ($PreviousTask) { $paths += @(Get-AriaFilePaths -Task $PreviousTask -Root $Root) }
    $paths = @($paths | Select-Object -Unique)
    if ($paths.Count -eq 0) {
        if ($Task.status -notin @('removed', 'error') -or [long]$Task.completedLength -gt 0 -or [long]$PreviousTask.completedLength -gt 0) {
            throw '任务没有可确认的文件清单，无法删除文件'
        }
    }
    $inUse = @{}
    foreach ($other in $OtherTasks) {
        if ($other.gid -eq $Task.gid -or @($other.followedBy) -contains $Task.gid) { continue }
        foreach ($file in @($other.files)) {
            if (-not $file.path) { continue }
            try { $key = [IO.Path]::GetFullPath($file.path) } catch { continue }
            foreach ($path in @($key, ($key + '.aria2'))) { $inUse[$path] = $true }
        }
        if ($other.infoHash -match '^[a-f0-9]{40}$' -and $other.dir) {
            $inUse[[IO.Path]::GetFullPath((Join-Path $other.dir ($other.infoHash + '.torrent')))] = $true
        }
        $otherName = "$($other.bittorrent.info.name)"
        if ($otherName -and $other.dir -and [IO.Path]::GetFileName($otherName) -eq $otherName) {
            $inUse[[IO.Path]::GetFullPath((Join-Path $other.dir ($otherName + '.aria2')))] = $true
        }
    }

    $owned = @(
        foreach ($path in $paths) { $path; $path + '.aria2' }
        Get-DownloadTaskSidecars -Task $Task -Root $Root
        if ($PreviousTask) { Get-DownloadTaskSidecars -Task $PreviousTask -Root $Root }
    ) | Select-Object -Unique
    foreach ($path in $owned) {
        if ($inUse.ContainsKey($path)) { throw "另一个任务也使用这个文件：$path" }
        if ([IO.Directory]::Exists($path)) { throw "文件清单中出现了目录：$path" }
        [void](Resolve-DownloadPath -Root $Root -Path $path)
    }

    $removed = 0
    $retryUntil = [datetime]::UtcNow.AddSeconds(2)
    foreach ($path in $owned) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf -ErrorAction Stop)) { continue }
        while ($true) {
            try {
                Remove-Item -LiteralPath $path -Force -ErrorAction Stop
                break
            } catch {
                $errorCode = $_.Exception.GetBaseException().HResult -band 0xFFFF
                if ($errorCode -notin @(32, 33) -or [datetime]::UtcNow -ge $retryUntil) { throw }
                Start-Sleep -Milliseconds 120
            }
        }
        if (Test-Path -LiteralPath $path -ErrorAction Stop) { throw "下载文件仍未删除：$path" }
        $removed++
    }
    Remove-EmptyMediaFolders -Root $Root -Paths $paths
    return $removed
}

Export-ModuleMember -Function Get-AriaPort, Test-AriaListening, Invoke-Aria2, Get-AriaTasks, Read-DownloadSnapshot,
    Get-AriaSessionDirectory, Get-AriaSessionPath, Start-AriaEngine, Get-AriaTaskDownloadRoot, Get-AriaFilePaths,
    Restart-AriaDownload, Resolve-AriaTask, Remove-DownloadFiles, New-Magnet
