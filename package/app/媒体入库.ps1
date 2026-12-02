function Read-ImportedTasks {
    $path = Join-Path $MediaCoreDir 'imported.json'
    $records = @{}
    if ([IO.File]::Exists($path)) {
        $saved = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($saved -isnot [pscustomobject]) { throw '入库记录应为 JSON 对象' }
        foreach ($property in $saved.PSObject.Properties) {
            if ($property.Value -eq $true) { $records[$property.Name] = $true }
        }
    }
    return $records
}

function Move-LibraryFiles {
    param([object[]]$Plan, [string]$Library, [string]$TaskId)

    $destinations = @{}
    foreach ($entry in $Plan) {
        $destination = Resolve-DownloadPath -Root $Library -Path $entry.Destination
        if ($destinations.ContainsKey($destination) -or
            [IO.File]::Exists($destination) -or [IO.Directory]::Exists($destination)) {
            throw "媒体库里已存在同名文件：$destination"
        }
        if (-not [IO.File]::Exists($entry.Source)) { throw "找不到源文件：$($entry.Source)" }
        $destinations[$destination] = $true
    }

    $moved = [Collections.Generic.List[object]]::new()
    try {
        foreach ($entry in $Plan) {
            $destination = Resolve-DownloadPath -Root $Library -Path $entry.Destination
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination))
            [IO.File]::Move($entry.Source, $destination)
            if ([IO.File]::Exists($entry.Source)) {
                [IO.File]::Delete($destination)
                throw "源文件无法移走：$($entry.Source)"
            }
            $moved.Add($entry)
        }
        if ($TaskId) {
            $records = Read-ImportedTasks
            $records[$TaskId] = $true
            Write-AtomicJson -Path (Join-Path $MediaCoreDir 'imported.json') -Value $records
        }
    } catch {
        $moveError = $_.Exception.Message
        $rollbackErrors = @()
        for ($index = $moved.Count - 1; $index -ge 0; $index--) {
            $entry = $moved[$index]
            try { [IO.File]::Move($entry.Destination, $entry.Source) } catch { $rollbackErrors += $entry.Source }
        }
        if ($rollbackErrors.Count) { throw "$moveError。下列文件回退失败：$($rollbackErrors -join '，')" }
        throw
    }
}

function Get-SubtitleMoves {
    param([IO.FileInfo]$Video, [string[]]$AllowedSubtitles, [string]$DestinationStem)

    foreach ($subtitle in $AllowedSubtitles) {
        if ([IO.Path]::GetDirectoryName($subtitle) -ne $Video.DirectoryName) { continue }
        $baseName = [IO.Path]::GetFileNameWithoutExtension($subtitle)
        $suffix = ''
        if ($baseName.StartsWith($Video.BaseName + '.', [StringComparison]::OrdinalIgnoreCase)) {
            $suffix = $baseName.Substring($Video.BaseName.Length)
        } elseif ($baseName -ne $Video.BaseName) {
            continue
        }
        [pscustomobject]@{
            Source = $subtitle
            Destination = $DestinationStem + $suffix + [IO.Path]::GetExtension($subtitle).ToLowerInvariant()
        }
    }
}

function Import-IntoLibrary {
    param([string]$ShowFolderName, [int]$Season, [string]$Library,
        [IO.FileInfo[]]$Files, [string[]]$AllowedSubtitles, [string]$TaskId, [switch]$PassThru)

    $plan = @(New-EpisodeImportPlan -Files $Files -AllowedSubtitles $AllowedSubtitles -ShowFolderName $ShowFolderName -Season $Season -Library $Library)
    if ($plan.Count) { Move-LibraryFiles -Plan $plan -Library $Library -TaskId $TaskId }
    if ($PassThru) { return $plan }
    return @($plan | Where-Object IsVideo).Count
}

function New-EpisodeImportPlan {
    param([string]$ShowFolderName, [int]$Season, [string]$Library,
        [IO.FileInfo[]]$Files, [string[]]$AllowedSubtitles, [switch]$OnlySeason)
    $episodes = @(foreach ($file in $Files) {
        $info = Get-EpisodeInfo -Name $file.Name
        if ($null -eq $info.Episode) { continue }
        $fileSeason = if ($null -ne $info.Season) { $info.Season } else { $Season }
        if ($OnlySeason -and $fileSeason -ne $Season) { continue }
        [pscustomobject]@{ File = $file; Season = $fileSeason; Episode = $info.Episode; Title = $info.Title }
    })
    if (-not $episodes.Count) { return }
    $episodes = @($episodes | Group-Object { '{0}-{1}' -f $_.Season, $_.Episode } | ForEach-Object {
        $_.Group | Sort-Object { $_.File.Length } -Descending | Select-Object -First 1
    } | Sort-Object Season, Episode)

    $safeShow = ($ShowFolderName -replace '[\\/:*?"<>|]', ' ').Trim(' ', '.')
    if (-not $safeShow) { throw '剧集目录名为空' }
    $bare = ($safeShow -replace '\s*\(\d{4}\)\s*', '').Trim()
    foreach ($episode in $episodes) {
        $seasonDir = Join-Path (Join-Path $Library $safeShow) ('Season {0:D2}' -f $episode.Season)
        $identifier = 'S{0:D2}E{1:D2}' -f $episode.Season, $episode.Episode
        $titleText = $episode.Title -replace '[\\/:*?"<>|]', ' '
        $titleText = $titleText -replace '(?i)\b(RARBG|YIFY|YTS|EVO|NTb|FLUX|CMRG|MeGusta|Tigole)\b', ''
        if ($bare) { $titleText = $titleText -replace [regex]::Escape($bare), '' }
        $titleText = $titleText.Trim(' ', '-', '_', '·', '.')
        $newBase = "$safeShow - $identifier"
        if ($titleText) { $newBase += " - $titleText" }
        $stem = Join-Path $seasonDir $newBase
        [pscustomobject]@{ Source = $episode.File.FullName; Destination = $stem + $episode.File.Extension.ToLowerInvariant(); IsVideo = $true; Season = $episode.Season }
        Get-SubtitleMoves -Video $episode.File -AllowedSubtitles $AllowedSubtitles -DestinationStem $stem
    }
}
