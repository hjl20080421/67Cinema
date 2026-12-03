. (Join-Path $ScriptDir '字幕结果.ps1')

$script:imp = $null
$script:impQueue = New-Object System.Collections.ArrayList
$script:imported = @{}
try {
    foreach ($gid in (Read-ImportedTasks).Keys) { $script:imported[$gid] = 'done' }
} catch { Set-UiNotice (Get-UiText '无法读取入库记录，请检查 imported.json') 'warn' }
$script:subt = $null

function Start-ImportTask {
    param([string]$Gid, [switch]$Silent)
    if (-not $Gid -or $Gid -notmatch '^[a-f0-9]{16}$') { return }
    if ($script:imported[$Gid] -in @('done', 'running', 'queued')) { return }
    if ($script:imp -or $script:subt) {
        [void]$script:impQueue.Add($Gid)
        $script:imported[$Gid] = 'queued'
        Set-UiNotice ((Get-UiText '已加入入库队列（{0} 个任务）') -f $script:impQueue.Count) 'accent'
        if (-not $Silent) { Show-Log (Get-UiText '入库进度') }
        return
    }
    try {
        $job = Start-LoggedScript -Path (Join-Path $ScriptDir '接手.ps1') -Arguments @{ Gid = $Gid; NonInteractive = $true }
        $job.Gid = $Gid
        $job.AssrtRevision = $script:assrtRevision
        $script:imp = $job
        $script:imported[$Gid] = 'running'
        if (-not $Silent -and -not $script:subt) { $ui.LogBox.Clear() }
        Append-Log ($(if ($script:uiLanguage -eq 'en') { "`r`n==== Import started " } else { "`r`n==== 开始入库 " }) + (Get-Date -Format 'HH:mm:ss') + " ====`r`n")
        if (-not $Silent) { Show-Log (Get-UiText '入库进度') }
        if (-not $Silent -or (Get-Date) -ge $script:noticeUntil) {
            Set-UiNotice (Get-UiText '正在入库…（点「日志」看进度）') 'accent'
        }
    } catch {
        $script:imported[$Gid] = 'failed'
        Add-DesktopDiagnostic 'library.import-error' -ThrottleSeconds 60
        Set-UiNotice ((Get-UiText '启动入库失败：') + $_.Exception.Message) 'danger'
    }
}

function Read-TaskLog {
    param($Job, [switch]$Final)
    $outText = Get-LoggedScriptText $Job.Out -Final:$Final
    $errText = Get-LoggedScriptText $Job.Err -Final:$Final
    if ($outText.Length -gt $Job.PosO) {
        Append-Log ($outText.Substring($Job.PosO) -replace '(?m)^67CINEMA_SUBTITLE_(?:FILE|SITE) [^\r\n]*\r?\n?', '')
        $Job.PosO = $outText.Length
    }
    if ($errText.Length -gt $Job.PosE) { Append-Log $errText.Substring($Job.PosE); $Job.PosE = $errText.Length }
    return $outText
}

function Check-ImportTask {
    if ($script:imp) {
        $job = $script:imp
        $exited = $job.Proc.HasExited
        $text = Read-TaskLog $job -Final:$exited
        if (-not $exited) { return }
        $code = $job.Proc.ExitCode
        Update-AssrtSiteState -Text $text -Revision $job.AssrtRevision
        $script:imp = $null
        Close-LoggedScript $job
        $done = $false
        try { $done = (Read-ImportedTasks).ContainsKey($job.Gid) }
        catch { Append-Log ($(if ($script:uiLanguage -eq 'en') { "`r`nCould not read import records: " } else { "`r`n读取入库记录失败：" }) + $_.Exception.Message + "`r`n") }
        if ($done) {
            $script:imported[$job.Gid] = 'done'
            Save-SubtitleFileResults -Text $text
            $subtitle = Get-SubtitleTaskResult $text
            if ($code -eq 0 -and $subtitle.Status -eq 'complete') {
                Set-UiNotice (Get-UiText '已入库，字幕已校验') 'success'
            } elseif ($subtitle.Total -gt $subtitle.Covered) {
                Set-UiNotice ((Get-UiText '已入库，仍有 {0} 个视频待补字幕，点「日志」看原因') -f ($subtitle.Total - $subtitle.Covered)) 'warn' -Seconds 25
            } elseif ($subtitle -or $code -ne 0 -or $text -match '字幕处理失败：') {
                Set-UiNotice (Get-UiText '已入库，字幕未能确认，点「日志」看原因') 'warn' -Seconds 25
            } else { Set-UiNotice (Get-UiText '已入库') 'success' }
            Invalidate-LibraryIndex
            if ($script:currentTab -eq 'lib') { Render-Library }
        } else {
            $script:imported[$job.Gid] = 'failed'
            Set-UiNotice (Get-UiText '入库未完成，点「日志」看原因') 'danger'
        }
        Append-Log ($(if ($script:uiLanguage -eq 'en') { "`r`n==== Import finished (exit code $code) ====`r`n" } else { "`r`n==== 入库任务结束（退出码 $code） ====`r`n" }))
    }
    if ($script:impQueue.Count -gt 0 -and -not $script:subt) {
        $next = $script:impQueue[0]
        $script:impQueue.RemoveAt(0)
        $script:imported.Remove($next)
        Start-ImportTask -Gid $next -Silent
    }
}

# ---------------- 补字幕（电影 / 番剧 / 剧集都能补）----------------
function Get-KindFromCategory {
    param([string]$Category)
    switch ($Category) {
        '电影' { return 'movie' }
        '番剧' { return 'anime' }
        '动漫' { return 'anime' }
        default { return 'tv' }
    }
}

function Start-SubTask {
    param([string]$ShowDir, [string]$Category, [int]$Season = -1, [string[]]$VideoPaths,
        [ValidateSet('zh','bilingual','en')][string]$SubtitleMode, [string]$AudioLanguage, [switch]$FromPlayer)

    if (-not $ShowDir -or -not (Test-Path -LiteralPath $ShowDir -PathType Container)) { return }
    if ($script:subt -or $script:imp) {
        Set-UiNotice (Get-UiText '已有入库或配字幕任务在运行，请稍后重试') 'warn'
        return
    }
    $kind = Get-KindFromCategory $Category
    if ($kind -ne 'movie' -and $Season -lt 0) {
        Set-UiNotice (Get-UiText '识别季号后才能按季匹配字幕') 'warn'
        return
    }
    $name = Split-Path $ShowDir -Leaf
    try {
        $arguments = @{ ShowName = $name; ShowDir = $ShowDir; Kind = $kind; NonInteractive = $true }
        if ($VideoPaths.Count) { $arguments.VideoPaths = $VideoPaths }
        if ($SubtitleMode) { $arguments.SubtitleMode = $SubtitleMode }
        if ($AudioLanguage) { $arguments.AudioLanguage = $AudioLanguage }
        if ($kind -ne 'movie') {
            $arguments.Season = $Season
            $arguments.LibrarySeason = $true
        }
        $script:subt = Start-LoggedScript -Path (Join-Path $ScriptDir 'assrt字幕.ps1') -Arguments $arguments
        $script:subt.VideoPaths = $VideoPaths
        $script:subt.FromPlayer = [bool]$FromPlayer
        $script:subt.Mode = $SubtitleMode
        $script:subt.AssrtRevision = $script:assrtRevision
        $ui.LogBox.Clear()
        Append-Log ($(if ($script:uiLanguage -eq 'en') { "==== Finding subtitles for $name ====`r`n" } else { "==== 补字幕 $name ====`r`n" }))
        if (-not $FromPlayer) { Show-Log (Get-UiText '字幕设置') }
        Set-UiNotice (Get-UiText '正在匹配字幕…（点「日志」看进度）') 'accent'
    } catch {
        Add-DesktopDiagnostic 'subtitle.job-error' -ThrottleSeconds 30
        Save-SubtitleFileResults -FallbackPaths $VideoPaths -FallbackReason '字幕任务启动失败，请查看日志'
        Append-Log ($_.Exception.Message + "`r`n")
        Set-UiNotice ((Get-UiText '启动字幕任务失败：') + $_.Exception.Message) 'danger'
        if ($script:currentTab -eq 'lib') { Render-Library }
    }
}

function Check-SubTask {
    if (-not $script:subt) { return }
    $job = $script:subt
    $exited = $job.Proc.HasExited
    $text = Read-TaskLog $job -Final:$exited
    if (-not $exited) { return }
    $code = $job.Proc.ExitCode
    Update-AssrtSiteState -Text $text -Revision $job.AssrtRevision
    $errorText = Get-LoggedScriptText $job.Err -Final
    $script:subt = $null
    Close-LoggedScript $job
    $subtitle = Get-SubtitleTaskResult $text
    if ($code -ne 0) { Add-DesktopDiagnostic 'subtitle.job-error' -ThrottleSeconds 30 }
    $reason = if ($code -eq 0 -and $subtitle.Status -eq 'complete') { '' } else { Get-SubtitleMissingReason $errorText }
    Save-SubtitleFileResults -Text $text -FallbackPaths $job.VideoPaths -FallbackReason $reason
    if ($script:currentTab -eq 'lib') { Render-Library }
    if ($code -eq 0 -and $subtitle.Status -eq 'complete') {
        if ($job.FromPlayer -and $script:mpv -and $script:mpv.File.FullName -in $job.VideoPaths) {
            Add-MatchedPlayerSubtitle -Mode $job.Mode
        }
        Set-UiNotice ((Get-UiText '已配好 {0} 个视频的字幕') -f $subtitle.Covered) 'success'
    } elseif ($subtitle.Status -eq 'partial') {
        Set-UiNotice ((Get-UiText '已配字幕 {0}/{1}，还有视频待补，点「日志」看原因') -f $subtitle.Covered, $subtitle.Total) 'warn' -Seconds 25
    } else {
        Set-UiNotice (Get-UiText '这次没有配上字幕，点「日志」看原因') 'warn' -Seconds 25
    }
}
