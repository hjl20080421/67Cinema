[CmdletBinding()]
param(
    [string]$ShowName,
    [Parameter(Mandatory)][string]$ShowDir,
    [int]$Season = 1,
    [switch]$LibrarySeason,
    [ValidateSet('movie','tv','anime')][string]$Kind = 'tv',
    [ValidateSet('zh','bilingual','en')][string]$SubtitleMode,
    [string]$AudioLanguage,
    [string[]]$VideoPaths,
    [switch]$NonInteractive
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '影视核心.ps1')
Import-Module (Join-Path $PSScriptRoot 'SubtitlePreferences.psm1') -Scope Local
$cfg = Load-Config
$python = Find-Python
if (-not $python) { throw '本机字幕校验工具不可用，需要 Python。' }
$root = (Get-Item -LiteralPath $ShowDir -ErrorAction Stop).FullName
if (-not $VideoPaths.Count) {
    $VideoPaths = @(Get-ShowEpisodes -ShowDir $root -GroupSeasons:($Kind -ne 'movie') |
        Where-Object { $Kind -eq 'movie' -or $_.Season -eq $Season } | ForEach-Object { $_.File.FullName })
}
$files = @(foreach ($path in ($VideoPaths | Select-Object -Unique)) {
    $safe = Resolve-DownloadPath -Root $root -Path $path
    $item = Get-Item -LiteralPath $safe -ErrorAction Stop
    if ($item -isnot [IO.FileInfo] -or $item.Extension -notin $VideoExt) { throw '不是支持的视频' }
    $item
})
if (-not $files.Count) { throw '未找到所选视频' }

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('67-assrt-job-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($scratch)
$request = Join-Path $scratch 'request.json'
$stdout = Join-Path $scratch 'audio.txt'
$stderr = Join-Path $scratch 'audio-error.txt'
try {
    if (-not $SubtitleMode -and -not $AudioLanguage) {
        $mpv = Find-DesktopExecutable -Name 'mpv.exe' -Configured $cfg.mpv_exe -ToolFolder 'mpv'
        if ($mpv) {
            $argsList = @('--no-config','--no-sub-auto','--sid=no','--vo=null','--ao=null','--hwdec=no',
                '--frames=1','--length=1','--term-playing-msg=67CINEMA_AUDIO=${current-tracks/audio/lang}','--',('"' + $files[0].FullName + '"'))
            $options = @{ FilePath = $mpv; ArgumentList = $argsList; WindowStyle = 'Hidden'; PassThru = $true
                RedirectStandardOutput = $stdout; RedirectStandardError = $stderr }
            $process = $null
            try {
                $process = Start-Process @options
                if ($process.WaitForExit(6500)) {
                    $line = Get-Content -LiteralPath $stdout | Where-Object { $_ -match '^67CINEMA_AUDIO=[a-zA-Z_-]+$' } | Select-Object -First 1
                    if ($line) { $AudioLanguage = $line.Substring('67CINEMA_AUDIO='.Length) }
                }
            } catch [System.ComponentModel.Win32Exception] {
                Write-Verbose 'mpv audio probing is unavailable; use the standard Chinese subtitle preference.'
            } finally {
                if ($process) {
                    if (-not $process.HasExited) { $process.Kill(); [void]$process.WaitForExit(3000) }
                    $process.Dispose()
                }
            }
        }
    }
    $mode = $SubtitleMode
    if (-not $mode) {
        $mode = if ((Get-PreferredSubtitleMode $AudioLanguage) -eq 'bilingual') { 'auto-en' } else { 'zh' }
    }
    $folder = Split-Path $root -Leaf
    $parts = Split-CatalogQuery $(if ($ShowName) { $ShowName } else { $folder })
    if (-not $parts.Year) { $parts.Year = (Split-CatalogQuery $folder).Year }
    $targets = @(foreach ($file in $files) {
        $info = Get-EpisodeInfo -Name $file.Name
        @{ path = $file.FullName; episode = $info.Episode; mode = $mode }
    })
    $payload = @{ config = $ConfigPath; title = $parts.Title; year = $parts.Year; kind = $Kind
        season = $Season; single = ($files.Count -eq 1); videos = $targets }
    [IO.File]::WriteAllText($request, ($payload | ConvertTo-Json -Compress -Depth 6), [Text.UTF8Encoding]::new($false))
    $encoding = [Console]::OutputEncoding
    try {
        [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
        $lines = @(& $python (Join-Path $PSScriptRoot 'assrt_subtitles.py') $request 2>$null)
        $code = $LASTEXITCODE
    } finally { [Console]::OutputEncoding = $encoding }
    foreach ($line in $lines) { Write-Host $line }
    if ($code -ne 0) { throw 'Assrt 字幕查找未完成，请查看字幕状态。' }
} finally {
    foreach ($file in $request, $stdout, $stderr) { [IO.File]::Delete($file) }
    [IO.Directory]::Delete($scratch)
}
