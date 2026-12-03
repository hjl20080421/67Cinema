function New-SubtitleTaskResult {
    param([int]$Covered, [int]$Total)

    $status = if ($Total -gt 0 -and $Covered -eq $Total) { 'complete' }
        elseif ($Covered -gt 0) { 'partial' } else { 'failed' }
    return [pscustomobject]@{ Status = $status; Covered = $Covered; Total = $Total }
}

function Write-SubtitleTaskResult {
    param([int]$Covered, [int]$Total)

    $result = New-SubtitleTaskResult -Covered $Covered -Total $Total
    Write-Host ('67CINEMA_SUBTITLES {0} {1} {2}' -f $result.Status, $result.Covered, $result.Total)
}

function Get-SubtitleTaskResult {
    param([string]$Text)

    $marker = [regex]::Matches($Text, '(?m)^67CINEMA_SUBTITLES (complete|partial|failed) (\d+) (\d+)\r?$') |
        Select-Object -Last 1
    if (-not $marker) { return }
    $covered = 0; $total = 0
    if (-not [int]::TryParse($marker.Groups[2].Value, [ref]$covered) -or
        -not [int]::TryParse($marker.Groups[3].Value, [ref]$total) -or $covered -gt $total) { return }
    $result = New-SubtitleTaskResult -Covered $covered -Total $total
    if ($result.Status -ceq $marker.Groups[1].Value) { return $result }
}

function Get-SubtitleMissingReason {
    param([string]$Message)
    switch -Regex ($Message) {
        'Assrt Token 无效' { return 'Assrt Token 无效，请重新配置' }
        '请配置 Assrt Token' { return '请配置 Assrt Token' }
        'Assrt 请求过于频繁' { return 'Assrt 请求过于频繁，请稍后重试' }
        '微信' { return '字幕站要求微信验证' }
        '访问被拒|HTTP 403' { return '字幕站拒绝访问，请在浏览器检查' }
        'Cookie|拒绝了登录' { return '字幕站需要更新登录 Cookie' }
        '超时|网络|连接|HTTP 0|HTTP 5[0-9]{2}|HTTP 429' { return '字幕站暂时无法连接' }
        '字幕站未确认|下载确认失败|未返回.*下载' { return '字幕站未确认下载，请在浏览器检查' }
        'Python|normalize_subs' { return '本机字幕校验工具不可用' }
        '媒体目录|未找到所选|不在允许|不是支持的视频' { return '找不到可核验的视频' }
        '候选|没.*搜到|没有.*匹配|版本|集号' { return '没有找到匹配此版本或集号的字幕' }
        default { return '字幕核验未完成，请查看日志' }
    }
}

function Get-SubtitleSiteState {
    param([int]$Status, [switch]$NetworkError, $Response)

    if ($NetworkError -or $Status -eq 0 -or $Status -ge 500 -or $Status -eq 429) { return 'connection' }
    if ($Response.wechatRequired -eq $true -or $Response.data.wechatRequired -eq $true) { return 'verification' }
    if ($Status -eq 401) { return 'login' }
    if ($Status -eq 403) { return 'blocked' }
    if ($Response.pass -eq $false) { return 'unconfirmed' }
}

function Write-SubtitleSiteState([string]$State) {
    if ($State) { Write-Host ('67CINEMA_SUBTITLE_SITE ' + $State) }
}

function Read-SubtitleSiteState([string]$Text) {
    $last = [regex]::Matches($Text, '(?m)^67CINEMA_SUBTITLE_SITE (ready|login|missing|limit|connection)\r?$') |
        Select-Object -Last 1
    if ($last) { return $last.Groups[1].Value }
}

function Read-SubtitleFileResults {
    param([string]$Text)
    foreach ($match in [regex]::Matches($Text, '(?m)^67CINEMA_SUBTITLE_FILE (\{[^\r\n]*\})\r?$')) {
        try { $match.Groups[1].Value | ConvertFrom-Json -ErrorAction Stop } catch { }
    }
}
