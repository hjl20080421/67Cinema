$script:subtitleStatusPath = Join-Path $ScriptDir 'subtitle-status.json'
$script:subtitleStatus = @{}
try {
    if ([IO.File]::Exists($script:subtitleStatusPath)) {
        $stored = [IO.File]::ReadAllText($script:subtitleStatusPath, [Text.Encoding]::UTF8) | ConvertFrom-Json -ErrorAction Stop
        foreach ($entry in $stored.PSObject.Properties) { $script:subtitleStatus[$entry.Name] = $entry.Value }
    }
} catch { Append-Log ("`r`n" + (Get-UiText '读取字幕状态失败：') + $_.Exception.Message + "`r`n") }

function Get-VideoSubtitleRecord {
    param([IO.FileInfo]$File)
    $record = $script:subtitleStatus[$File.FullName]
    if ($record -and "$($record.Length)" -eq "$($File.Length)" -and
        "$($record.Modified)" -eq "$($File.LastWriteTimeUtc.Ticks)") { return $record }
}

function Set-VideoSubtitleRecord {
    param([IO.FileInfo]$File, [string]$Reason, [string]$LocalFile, [bool]$Embedded, [string]$Mode)
    $old = Get-VideoSubtitleRecord $File
    $record = @{
        Length = "$($File.Length)"; Modified = "$($File.LastWriteTimeUtc.Ticks)"
        Reason = [string]$old.Reason; LocalFile = [string]$old.LocalFile; Embedded = $old.Embedded; Mode = [string]$old.Mode
    }
    if ($PSBoundParameters.ContainsKey('Reason')) { $record.Reason = $Reason }
    if ($PSBoundParameters.ContainsKey('LocalFile')) { $record.LocalFile = $LocalFile }
    if ($PSBoundParameters.ContainsKey('Mode')) { $record.Mode = $Mode }
    if ($PSBoundParameters.ContainsKey('Embedded')) { $record.Embedded = $Embedded }
    $script:subtitleStatus[$File.FullName] = $record
}

function Save-VideoSubtitleStatus {
    try { Write-AtomicJson -Path $script:subtitleStatusPath -Value $script:subtitleStatus }
    catch { Append-Log ("`r`n" + (Get-UiText '保存字幕状态失败：') + $_.Exception.Message + "`r`n") }
}

function Save-SubtitleFileResults {
    param([string]$Text, [string[]]$FallbackPaths, [string]$FallbackReason)
    $results = @{}
    foreach ($item in (Read-SubtitleFileResults $Text)) {
        if ($item.Path) { $results[[string]$item.Path] = [string]$item.Reason }
    }
    foreach ($path in $FallbackPaths) {
        if (!$results.ContainsKey($path)) { $results[$path] = $FallbackReason }
    }
    $changed = $false
    foreach ($path in $results.Keys) {
        try {
            $safePath = Resolve-DownloadPath -Root $cfg.library_root -Path $path
            $file = Get-Item -LiteralPath $safePath -ErrorAction Stop
            if ($file -isnot [IO.FileInfo] -or $VideoExt -notcontains $file.Extension) { continue }
            Set-VideoSubtitleRecord -File $file -Reason $results[$path]
            $changed = $true
        } catch { continue }
    }
    if ($changed) { Save-VideoSubtitleStatus }
}

function Get-SelectedSubtitlePath {
    param([IO.FileInfo]$Video)
    $path = (Get-VideoSubtitleRecord $Video).LocalFile
    if ($path -and [IO.File]::Exists($path)) { return $path }
}

function Get-EpisodeSubtitleStatus {
    param([IO.FileInfo]$Video, [IO.FileInfo[]]$Sidecars)
    $record = Get-VideoSubtitleRecord $Video
    if (Get-SelectedSubtitlePath $Video) { return @{ Text = '已选本地字幕'; Ready = $true } }
    if ($record.Reason -eq '已有中文字幕，仍缺中英双语') { return @{ Text = $record.Reason } }
    if ($record.Embedded -eq $true) { return @{ Text = '有内嵌字幕'; Ready = $true } }
    foreach ($sub in $Sidecars) {
        if ($sub.Length -gt 0 -and ($sub.BaseName -eq $Video.BaseName -or
                $sub.BaseName.StartsWith($Video.BaseName + '.', [StringComparison]::OrdinalIgnoreCase))) {
            return @{ Text = '有外挂字幕'; Ready = $true }
        }
    }
    if ($record.Reason) { return @{ Text = '缺字幕：{0}'; Reason = $record.Reason } }
    if ($record.Embedded -eq $false) { return @{ Text = '未发现内嵌或外挂字幕' } }
    return @{ Text = '未找到外挂字幕' }
}


$script:subtitleModeLabels = [ordered]@{
    zh = '中文字幕'; bilingual = '中英双语字幕'; en = '英语字幕'; original = '原片字幕'
}
$script:subtitleChoiceOptions = [ordered]@{
    auto = $ui.SubtitleChoiceAuto
    zh = $ui.SubtitleChoiceZh; bilingual = $ui.SubtitleChoiceBilingual
    en = $ui.SubtitleChoiceEn; original = $ui.SubtitleChoiceOriginal
}

function Get-SubtitleChoiceMode {
    foreach ($mode in $script:subtitleChoiceOptions.Keys) {
        if ($script:subtitleChoiceOptions[$mode].IsChecked) { return $mode }
    }
}

function Update-SubtitleChoice {
    $target = $script:subtitleChoice
    if (-not $target) { return }
    $mode = Get-SubtitleChoiceMode
    $canFind = -not $target.Entry.Linked -and ($null -eq $target.Entry.Season -or $target.Entry.Season -ge 0)
    $ui.SubtitleChoiceFind.IsEnabled = $canFind -and $mode -ne 'original'
    $hint = if ($mode -eq 'original') { '播放时优先使用影片内嵌的原片字幕。' }
        elseif ($target.Entry.Linked) { '本地文件夹可使用内嵌字幕或在播放器选择本地字幕。' }
        elseif (-not $canFind) { '识别季号后才能按季匹配字幕' }
        else { '设为优先后，下次播放会优先使用这种字幕。也可以立即查找。' }
    $ui.SubtitleChoiceHint.Text = Get-UiText $hint
}

function Show-SubtitleChoice {
    param($Entry, [IO.FileInfo]$File)

    $media = if ($File) { @($File) } else { @($Entry.Episodes.File) }
    if (-not $media.Count) { return }
    $lastMode = (Get-VideoSubtitleRecord $media[0]).Mode
    if ($lastMode -notin $script:subtitleChoiceOptions.Keys) { $lastMode = 'auto' }
    $script:subtitleChoice = @{ Entry = $Entry; Files = @($media) }
    $ui.SubtitleChoiceTitle.Text = if ($File) { $File.BaseName } else { Get-LibraryEntryTitle $Entry }
    $ui.SubtitleChoiceOverlay.Visibility = 'Visible'
    $script:subtitleChoiceOptions[$lastMode].IsChecked = $true
    Update-SubtitleChoice
    [void]$script:subtitleChoiceOptions[$lastMode].Focus()
}

function Close-SubtitleChoice {
    $ui.SubtitleChoiceOverlay.Visibility = 'Collapsed'
    $script:subtitleChoice = $null
}

function Apply-SubtitleChoice {
    param([switch]$Find)

    $target = $script:subtitleChoice
    $mode = Get-SubtitleChoiceMode
    if (-not $target -or -not $mode -or ($Find -and -not $ui.SubtitleChoiceFind.IsEnabled)) { return }
    $storedMode = if ($mode -eq 'auto') { '' } else { $mode }
    foreach ($file in $target.Files) {
        if ($mode -eq 'auto') { Set-VideoSubtitleRecord -File $file -Mode $storedMode }
        else { Set-VideoSubtitleRecord -File $file -Mode $storedMode -LocalFile '' }
    }
    Save-VideoSubtitleStatus
    Close-SubtitleChoice
    if ($Find) {
        $params = @{ ShowDir = $target.Entry.Dir.FullName; Category = $target.Entry.Category
            VideoPaths = @($target.Files.FullName) }
        if ($storedMode) { $params.SubtitleMode = $storedMode }
        if ($null -ne $target.Entry.Season) { $params.Season = $target.Entry.Season }
        Start-SubTask @params
    } else { Set-UiNotice (Get-UiText '已保存字幕偏好') 'success' }
}

foreach ($option in $script:subtitleChoiceOptions.Values) { $option.Add_Checked({ Update-SubtitleChoice }) }
$ui.SubtitleChoiceClose.Add_Click({ Close-SubtitleChoice })
$ui.SubtitleChoiceAssrt.Add_Click({ Show-AssrtPanel })
$ui.SubtitleChoiceApply.Add_Click({ Apply-SubtitleChoice })
$ui.SubtitleChoiceFind.Add_Click({ Apply-SubtitleChoice -Find })
