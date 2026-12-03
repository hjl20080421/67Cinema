function Get-PreferredSubtitleMode {
    param([string]$AudioLanguage)
    if ($AudioLanguage -match '^(en|eng|english)(?:[-_].+)?$') { return 'bilingual' }
    return 'zh'
}

function Get-SubtitleTrackForMode {
    param([object[]]$Tracks, [string]$Mode, [switch]$SimplifiedOnly)

    $candidates = @($Tracks | Where-Object { $_.type -eq 'sub' -and -not $_.forced })
    if ($Mode -eq 'original') {
        return $candidates | Where-Object { -not $_.external } |
            Sort-Object -Property @{ Expression = { [bool]$_.default }; Descending = $true }, id | Select-Object -First 1
    }
    $matching = foreach ($track in $candidates) {
        $lang = [string]$track.lang
        $title = [string]$track.title
        $stem = [IO.Path]::GetFileNameWithoutExtension([string]$track.'external-filename')
        $tags = "$lang $title $stem"
        $bilingual = $tags -match '(?i)zh-hans-en|chs-eng|chi-eng|zho-eng|bilingual|中英|简英|繁英|Chinese.*English|English.*Chinese|CHS.*ENG'
        $simplified = $tags -match '(?i)zh[-_](?:hans|cn)|\bchs\b|Simplified|简中|簡中|简体|簡體'
        $traditional = $tags -match '(?i)zh[-_](?:hant|tw|hk)|\bcht\b|Traditional|繁中|繁体|繁體'
        $chinese = $simplified -or $traditional -or $lang -match '^(zh|chi|zho|cmn)(?:[-_].*)?$' -or
            $title -match '(?i)Chinese|Mandarin|中文字幕' -or $stem -match '(?i)(?:^|[. _-])(?:zh|chi|zho)$'
        $english = $lang -match '^(en|eng)(?:[-_].*)?$' -or $title -match '(?i)\bEnglish\b' -or
            $stem -match '(?i)(?:^|[. _-])(?:en(?:-us|-gb)?|eng)$'
        if (($Mode -eq 'bilingual' -and $bilingual) -or
            ($Mode -eq 'zh' -and $chinese -and -not $bilingual -and (-not $SimplifiedOnly -or -not $traditional -or $simplified)) -or
            ($Mode -eq 'en' -and $english -and -not $bilingual -and -not $chinese)) {
            [pscustomobject]@{ Track = $track; LanguageScore = $(if ($simplified) { 2 } elseif ($traditional) { 0 } else { 1 }) }
        }
    }
    $matching | Sort-Object -Property @{Expression = {$_.LanguageScore}; Descending = $true},
        @{Expression = {[bool]$_.Track.external}; Descending = $true}, @{Expression = {$_.Track.id}} |
        Select-Object -First 1 | ForEach-Object Track
}

function Get-AutomaticSubtitleTrack {
    param([object[]]$Tracks)

    $audio = $Tracks | Where-Object { $_.type -eq 'audio' -and $_.selected } | Select-Object -First 1
    if (-not $audio) { $audio = $Tracks | Where-Object { $_.type -eq 'audio' -and $_.default } | Select-Object -First 1 }
    if ((Get-PreferredSubtitleMode $audio.lang) -eq 'bilingual') {
        $bilingual = Get-SubtitleTrackForMode -Tracks $Tracks -Mode 'bilingual'
        if ($bilingual) { return $bilingual }
    }
    Get-SubtitleTrackForMode -Tracks $Tracks -Mode 'zh' -SimplifiedOnly
}

Export-ModuleMember -Function Get-PreferredSubtitleMode, Get-SubtitleTrackForMode, Get-AutomaticSubtitleTrack
