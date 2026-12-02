# =====================================================================
#  subhd 字幕自动下载  ——  用登录 cookie 走完整 API 流程
#
#  用法：
#    powershell -ExecutionPolicy Bypass -File subhd字幕.ps1 `
#      -SubPage "https://subhd.tv/a/N2S13z" `
#      -ShowDir "C:\Media\Example Series" `
#      -Season 5
#
#  -Kind tv|anime|movie 决定挑片名、挑字幕的规则
#  -Lang en|ja 决定字幕语言：英语片 → 中英双语都留；其它语言（日语番剧等）→ 只留简体中文行
#
#  cookie 存在 config.json 的 subhd_cookie 字段，首次运行会提示粘贴。
# =====================================================================

[CmdletBinding()]
param(
    [string]$SubPage,
    [string]$ShowName,
    [string]$ShowDir,
    [int]$Season = 1,
    [switch]$LibrarySeason,
    [string]$Cookie,
    [switch]$SaveCookieOnly,
    [switch]$PreferBilingual,
    [ValidateSet('zh','bilingual','en')][string]$SubtitleMode,
    [switch]$Movie,
    [ValidateSet('', 'tv', 'anime', 'movie')][string]$Kind = '',
    [string]$Lang = '',
    [switch]$DryRun,
    [switch]$NonInteractive,
    [string[]]$VideoPaths
)

# Kind 是统一入口：tv = 电视剧，anime = 番剧，movie = 电影
# -Movie 保留给老调用方（接手.ps1 旧版本、手动命令行）
if (-not $Kind) { if ($Movie) { $Kind = 'movie' } else { $Kind = 'tv' } }
$Movie = ($Kind -eq 'movie')

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$ScriptDir = $PSScriptRoot
. (Join-Path $ScriptDir '影视核心.ps1')
. (Join-Path $ScriptDir '字幕结果.ps1')
$UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120.0'
$SubExt = @('.ass', '.srt', '.ssa', '.vtt')

$cfg = Load-Config
$updatedCookie = -not [string]::IsNullOrWhiteSpace($Cookie)
if (-not $updatedCookie) { $Cookie = $cfg.subhd_cookie }
if (-not $Cookie -and -not $NonInteractive) {
    Write-Head '需要 SubHD 登录 Cookie'
    Write-Host '  请在 SubHD 登录后，从浏览器复制该站点的 Cookie。'
    $Cookie = Read-Host '  粘贴 Cookie'
    $updatedCookie = -not [string]::IsNullOrWhiteSpace($Cookie)
}
if ($Cookie -match '[\r\n]') { throw 'Cookie 格式不正确' }
if ($updatedCookie -and -not $DryRun) {
    $cfg = Set-SubtitleCookie $Cookie
    $Cookie = $cfg.subhd_cookie
    Write-Host '  已保存新的 Cookie' -ForegroundColor Green
}
if ($SaveCookieOnly) {
    if (-not $Cookie) { throw '尚未设置 SubHD Cookie' }
    return
}

$isEn = if ($Lang) { $Lang -eq 'en' } else { [bool]$PreferBilingual }

if ($SubPage -and $DryRun) { Write-Host "  DryRun：已指定字幕条目"; return }

$tmpDir = Join-Path $env:TEMP ('subhd-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($tmpDir)
$targets = @()
$covered = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$failureMessage = ''
try {
    $cookieHeader = Join-Path $tmpDir 'cookie-header.txt'

    function Assert-SubhdReply {
        param([int]$Status, [int]$Transport, $Response)
        $state = Get-SubtitleSiteState -Status $Status -NetworkError:($Transport -ne 0) -Response $Response
        if (!$state) { return }
        Write-SubtitleSiteState $state
        $message = switch ($state) {
            'verification' { 'SubHD 要求微信验证，请在网站完成验证后重试' }
            'login' { 'SubHD 要求重新登录，请更新字幕 Cookie' }
            'blocked' { 'SubHD 访问被拒（HTTP 403），请在浏览器检查' }
            'connection' { 'SubHD 暂时无法连接或请求受限，请稍后重试' }
            default { '字幕站未确认下载，请在浏览器检查' }
        }
        if ($state -in @('verification','login','blocked')) { throw [UnauthorizedAccessException]::new($message) }
        throw $message
    }

    # ---------- 下载字幕 ----------
    Write-Head '下载字幕'

    # 没给 SubPage 但有 ShowName 时，自动搜索并挑「双语」条目
    function Search-SubhdEntries {
        param([string]$Name)
        $q = [uri]::EscapeDataString($Name)
        $url = "https://subhd.tv/search/$q"
        $tmpf = Join-Path $tmpDir ('search-' + [guid]::NewGuid().ToString('N') + '.html')
        $status = & curl.exe -q --silent -A $UA -H "@$cookieHeader" -o $tmpf --max-time 25 -w '%{http_code}' -- $url
        Assert-SubhdReply -Status $status -Transport $LASTEXITCODE
        if ($LASTEXITCODE -ne 0 -or $status -ne '200' -or -not [IO.File]::Exists($tmpf)) {
            throw "SubHD 搜索暂时无法访问（HTTP $status）"
        }
        $html = [IO.File]::ReadAllText($tmpf, [Text.Encoding]::UTF8)

        $entries = @()
        # 每个条目通常有两个链接文本：剧名（短）和 release 名（长）
        # 收集同一 id 的所有文本，取最长的那个作为标题
        $ms = [regex]::Matches($html, "href='/a/([A-Za-z0-9]+)'[^>]*>\s*([^<]{2,250})</a>")
        $byId = @{}
        foreach ($m in $ms) {
            $id = $m.Groups[1].Value
            $txt = [Net.WebUtility]::HtmlDecode(($m.Groups[2].Value -replace '\s+', ' ').Trim())
            if (-not $txt) { continue }
            if (-not $byId.ContainsKey($id)) { $byId[$id] = @() }
            $byId[$id] += $txt
        }

        # 从页面里找每个 id 附近的双语/官方标签
        foreach ($id in $byId.Keys) {
            $texts = $byId[$id] | Sort-Object Length -Descending
            $title = $texts[0]                              # 最长的 = release 名
            # 在页面里定位该 id 附近 1500 字符内的标签
            $pos = $html.IndexOf("/a/$id")
            $seg = ''
            if ($pos -ge 0) {
                $seg = $html.Substring($pos, [Math]::Min(1500, $html.Length - $pos))
            }
            $entries += [pscustomobject]@{
                Id        = $id
                Title     = $title
                Names     = $texts
                Bilingual = ($seg -match '双语')
                Official  = ($seg -match '官方字幕')
            }
        }
        return $entries
    }

    # ---------- 落地目录 / 视频清单（提前算，选字幕要看片源分辨率与片源类型） ----------
    $seasonDir = $null
    $vids = @()
    if ($VideoPaths.Count) {
        if (-not $ShowDir -or -not [IO.Directory]::Exists($ShowDir)) { throw '未找到指定的视频目录' }
        $vids = @(foreach ($path in ($VideoPaths | Select-Object -Unique)) {
            $safePath = Resolve-DownloadPath -Root $ShowDir -Path $path
            $video = Get-Item -LiteralPath $safePath -ErrorAction Stop
            if ($video -isnot [IO.FileInfo] -or $VideoExt -notcontains $video.Extension) { throw "不是支持的视频：$safePath" }
            $video
        })
    } elseif ($LibrarySeason -and -not $Movie) {
        if (-not $ShowDir -or -not [IO.Directory]::Exists($ShowDir) -or $Season -lt 0) { throw '未找到所选季的视频' }
        . (Join-Path $ScriptDir '媒体库索引.ps1')
        $seasonDir = $ShowDir
        $vids = @(Get-ShowEpisodes $ShowDir -GroupSeasons | Where-Object Season -EQ $Season | ForEach-Object File)
        if (-not $vids.Count) { throw '未找到所选季的视频' }
    } elseif ($ShowDir -and (Test-Path -LiteralPath $ShowDir)) {
        $seasonDir = $ShowDir
        if (-not $Movie) {
            $cand = Join-Path $ShowDir ('Season {0:D2}' -f $Season)
            if (Test-Path -LiteralPath $cand) {
                $seasonDir = $cand
            } else {
                $alt = Get-ChildItem -LiteralPath $ShowDir -Directory -ErrorAction SilentlyContinue |
                    Where-Object { $_.Name -match "Season\s*0?$Season$" } | Select-Object -First 1
                if ($alt) {
                    $seasonDir = $alt.FullName
                } else {
                    # 番剧 / 手动整理的目录常常是平铺的，没有 Season 子目录
                    $flat = @(Get-ChildItem -LiteralPath $ShowDir -File -ErrorAction SilentlyContinue |
                        Where-Object { $VideoExt -contains $_.Extension.ToLower() })
                    if ($flat.Count -gt 0) { $seasonDir = $ShowDir }
                }
            }
        }
        $vids = @(Get-ChildItem -LiteralPath $seasonDir -File -ErrorAction SilentlyContinue |
            Where-Object { $VideoExt -contains $_.Extension.ToLower() })
    }

    if ($ShowDir) {
        $targets = @(if ($Movie -and -not $VideoPaths.Count) { $vids | Sort-Object Length -Descending | Select-Object -First 1 } else { $vids })
        if (-not $targets.Count) { throw '媒体目录中未找到可配字幕的视频' }
    }

    # ---------- 片名 → 搜索候选项（TMDB 中文名命中率最高） ----------
    function Invoke-SubHttp {
        param([string]$Url, [hashtable]$Headers = @{})
        $h = @{ 'User-Agent' = $UA }
        foreach ($k in $Headers.Keys) { $h[$k] = $Headers[$k] }
        try {
            $r = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 18 -Headers $h
            return ($r.Content | ConvertFrom-Json)
        } catch { return $null }
    }

    function Get-TitleCandidates {
        param([string]$Name, [string]$Kind, $Cfg)

        $list = New-Object System.Collections.Generic.List[string]
        function Add-Name([string]$v) {
            $v = "$v".Trim()
            if ($v -and -not $script:candList.Contains($v)) { $script:candList.Add($v) }
        }
        $script:candList = $list

        $raw = "$Name".Trim()

        # 清理发布名：[组名]、分辨率/编码尾巴、集号、年份之后
        $clean = $raw
        $clean = [regex]::Replace($clean, '\[[^\]]{1,40}\]', ' ')
        $clean = [regex]::Replace($clean, '(?i)\b(2160p|1080p|720p|480p|4k|uhd|bluray|blu-ray|bdrip|remux|web-?dl|webrip|hdtv|x264|x265|h\.?264|h\.?265|hevc|av1|aac|ac3|dts|flac|ddp?5\.?1|truehd|atmos|10bit|8bit|ma|repack|proper)\b.*$', ' ')
        $clean = [regex]::Replace($clean, '(?i)\bS\d{1,2}([\s._-]*E\d{1,3})?\b.*$', ' ')
        $clean = [regex]::Replace($clean, '[#＃]\s*\d{1,3}.*$', ' ')
        $clean = [regex]::Replace($clean, '[-–—]\s*\d{1,3}(v\d)?\s*$', ' ')
        $clean = [regex]::Replace($clean, '[\._]', ' ')
        $clean = [regex]::Replace($clean, '(?i)\s*\b(19|20)\d{2}\b\s*$', ' ')
        $clean = [regex]::Replace($clean, '\s{2,}', ' ').Trim(' ', '-', '_', '·')

        Add-Name $clean

        # TMDB：中文名 / 原名都进候选
        $auth = Get-TmdbAuth -Cfg $Cfg
        if ($auth.Enabled) {
            $ep = 'search/tv'
            if ($Kind -eq 'movie') { $ep = 'search/movie' }
            foreach ($q in @($clean, $raw)) {
                if (-not $q) { continue }
                $u = "$($auth.BaseUrl)/${ep}?language=zh-CN" + $auth.KeySuffix + '&query=' + [uri]::EscapeDataString($q)
                $j = Invoke-SubHttp -Url $u -Headers $auth.Headers
                if (-not $j -or -not $j.results) { continue }
                foreach ($r in @($j.results | Select-Object -First 3)) {
                    $localized = if ($Kind -eq 'movie') { $r.title } else { $r.name }
                    $original = if ($Kind -eq 'movie') { $r.original_title } else { $r.original_name }
                    if ($Kind -eq 'movie' -and
                        ((ConvertTo-TitleKey $localized) -ne (ConvertTo-TitleKey $clean) -and
                         (ConvertTo-TitleKey $original) -ne (ConvertTo-TitleKey $clean))) { continue }
                    if ($Kind -eq 'movie' -and $videoYear -and $r.release_date -notlike "$videoYear-*") { continue }
                    $cleanKey = ConvertTo-TitleKey $clean
                    if (-not $script:origLang -and $cleanKey -and
                        ((ConvertTo-TitleKey $localized) -eq $cleanKey -or (ConvertTo-TitleKey $original) -eq $cleanKey)) {
                        $script:origLang = $r.original_language
                    }
                    if ($Kind -eq 'movie') { Add-Name $r.title; Add-Name $r.original_title }
                    else { Add-Name $r.name; Add-Name $r.original_name }
                }
                if ($script:origLang) { break }
            }
        }

        # 原始发布名放最后：里面带组名和参数，subhd 上很少能直接命中
        Add-Name $raw

        $script:candList = $null
        return @($list | Where-Object { $_ })
    }

    function Receive-SubtitleCandidate {
        param([string]$SubPage, [string]$candidateDirectory)

        [void][IO.Directory]::CreateDirectory($candidateDirectory)
        # 从 URL 提取 sid
        $sid = $null
        if ($SubPage -match '^(?:https://subhd\.tv)?/a/([A-Za-z0-9]+)(?:[/?#].*)?$') { $sid = $Matches[1] }
        if (-not $sid) { throw '字幕链接格式无效' }
        $base = 'https://subhd.tv'
        $pageUrl = "$base/a/$sid"
        Write-Host ("  字幕条目: $sid") -ForegroundColor Gray

        $ckFile = Join-Path $candidateDirectory 'ck.txt'

        # 步骤1：访问详情页建立会话
        $r = & curl.exe -q -s -c $ckFile -A $UA -H "@$cookieHeader" -o (Join-Path $candidateDirectory 'p1.html') --max-time 25 -w "%{http_code}" $pageUrl
        Assert-SubhdReply -Status $r -Transport $LASTEXITCODE
        if ($r -ne '200') { throw "无法打开 SubHD 字幕详情（HTTP $r）" }

        # 步骤2：POST prepare-download
        $json = '{"sid":"' + $sid + '"}'
        $jsonFile = Join-Path $candidateDirectory 'req.json'
        [System.IO.File]::WriteAllText($jsonFile, $json, (New-Object System.Text.UTF8Encoding($false)))
        $prepStatus = & curl.exe -q -s -b $ckFile -c $ckFile -X POST "$base/api/sub/prepare-download" `
            -H "Content-Type: application/json" -H "@$cookieHeader" -H "Referer: $pageUrl" `
            -H "X-Requested-With: XMLHttpRequest" -A $UA `
            --data-binary "@$jsonFile" -o (Join-Path $candidateDirectory 'p2.json') --max-time 25 -w '%{http_code}'
        $prepTransport = $LASTEXITCODE
        $prepResponse = $null
        try { $prepResponse = [IO.File]::ReadAllText((Join-Path $candidateDirectory 'p2.json')) | ConvertFrom-Json -ErrorAction Stop } catch { }
        Assert-SubhdReply -Status $prepStatus -Transport $prepTransport -Response $prepResponse
        if ($prepStatus -ne '200') { throw "SubHD 无法准备字幕下载（HTTP $prepStatus）" }

        $downPath = $null
        $downPath = $prepResponse.url
        if ($downPath -notmatch '^/(?!/)[^\\\s]+$') { throw 'SubHD 未返回可用的下载路径' }

        # 步骤3：GET 临时下载页（必须先访问）
        $r3 = & curl.exe -q -s -b $ckFile -c $ckFile -A $UA -H "@$cookieHeader" -H "Referer: $pageUrl" -o (Join-Path $candidateDirectory 'p3.html') --max-time 25 -w "%{http_code}" "$base$downPath"
        Assert-SubhdReply -Status $r3 -Transport $LASTEXITCODE
        if ($r3 -ne '200') { throw "SubHD 下载页不可访问（HTTP $r3）" }

        # 步骤4：POST /api/sub/down
        $json2 = '{"sid":"' + $sid + '","cap":""}'
        $jsonFile2 = Join-Path $candidateDirectory 'req2.json'
        [System.IO.File]::WriteAllText($jsonFile2, $json2, (New-Object System.Text.UTF8Encoding($false)))
        $downloadStatus = & curl.exe -q -s -b $ckFile -c $ckFile -X POST "$base/api/sub/down" `
            -H "Content-Type: application/json" -H "@$cookieHeader" -H "Referer: $base$downPath" `
            -H "X-Requested-With: XMLHttpRequest" -A $UA `
            --data-binary "@$jsonFile2" -o (Join-Path $candidateDirectory 'p4.json') --max-time 30 -w '%{http_code}'
        $downloadTransport = $LASTEXITCODE
        $dj = $null
        try { $dj = [IO.File]::ReadAllText((Join-Path $candidateDirectory 'p4.json')) | ConvertFrom-Json -ErrorAction Stop } catch { }
        Assert-SubhdReply -Status $downloadStatus -Transport $downloadTransport -Response $dj
        if ($downloadStatus -ne '200') { throw "SubHD 下载确认失败（HTTP $downloadStatus）" }

        $dlUrl = $null
        if (!$dj) { throw 'SubHD 未返回有效的字幕下载信息' }
        if ($dj.url) { $dlUrl = $dj.url }
        elseif ($dj.data -and $dj.data.url) { $dlUrl = $dj.data.url }

        if (-not $dlUrl) { throw 'SubHD 没有提供可用的字幕下载地址' }
        if ($dlUrl -match '^/(?!/)') { $dlUrl = $base + $dlUrl }
        $uri = $null
        if (-not [uri]::TryCreate($dlUrl, [UriKind]::Absolute, [ref]$uri) -or $uri.Scheme -ne 'https') {
            throw '字幕下载地址无效'
        }
        $dlExt = [IO.Path]::GetExtension($uri.AbsolutePath).ToLowerInvariant()
        if ($dlExt -notin (@('.zip', '.rar', '.7z') + $SubExt)) { $dlExt = '.bin' }
        $zip = Join-Path $candidateDirectory ('payload' + $dlExt)
        $downloadHeaders = @()
        if ($uri.Host -eq 'subhd.tv') { $downloadHeaders = @('-b', $ckFile, '-H', "@$cookieHeader", '-H', "Referer: $pageUrl") }
        $rc = & curl.exe -q --silent --max-time 180 --max-filesize 52428800 -A $UA @downloadHeaders -o $zip -w '%{http_code}' -- $uri.AbsoluteUri
        if ($uri.Host -eq 'subhd.tv') { Assert-SubhdReply -Status $rc -Transport $LASTEXITCODE }
        if ($LASTEXITCODE -ne 0 -or $rc -ne '200' -or -not [IO.File]::Exists($zip) -or (Get-Item -LiteralPath $zip).Length -eq 0) {
            throw "字幕下载失败（HTTP $rc）"
        }
        if ($dlExt -eq '.bin') {
            $stream = [IO.File]::OpenRead($zip)
            try {
                $signature = [byte[]]::new(6)
                [void]$stream.Read($signature, 0, $signature.Length)
            } finally { $stream.Dispose() }
            switch -Regex ([BitConverter]::ToString($signature)) {
                '^50-4B-' { $dlExt = '.zip' }
                '^52-61-72-21-' { $dlExt = '.rar' }
                '^37-7A-BC-AF-27-1C' { $dlExt = '.7z' }
                default { throw '字幕下载响应的文件格式无法识别' }
            }
            $payload = Join-Path $candidateDirectory ('payload' + $dlExt)
            [IO.File]::Move($zip, $payload)
            $zip = $payload
        }

        # ---------- 解压并匹配 ----------
        if (-not $ShowDir) {
            $export = Join-Path $env:TEMP ("subtitle-$sid-" + [guid]::NewGuid().ToString('N') + $dlExt)
            [IO.File]::Move($zip, $export)
            Write-Info ("字幕已保存：$export")
            return
        }

        # 每个候选独立解包，失败包的文件不会参与下一项匹配。

        $unzip = Join-Path $candidateDirectory 'unzip'
        New-Item -ItemType Directory -Force -Path $unzip | Out-Null

        # 单个字幕文件直接搬进来；压缩包走解压
        $isDirectSub = ($SubExt -contains $dlExt)
        if ($isDirectSub) {
            Copy-Item $zip (Join-Path $unzip ('single' + $dlExt)) -Force
            Write-Host ("  下载到的是单个字幕文件（$dlExt），直接使用") -ForegroundColor DarkGray
        } else {
            # subhd 的字幕包常是 .rar/.7z，需要 7-Zip；zip 用自带 Expand-Archive
            $sevenZip = @("$env:ProgramFiles\7-Zip\7z.exe", "${env:ProgramFiles(x86)}\7-Zip\7z.exe",
                          "$env:LOCALAPPDATA\Programs\7-Zip\7z.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1

            if ($dlExt -eq '.zip') {
                Expand-Archive -LiteralPath $zip -DestinationPath $unzip -Force
                Write-Host '  用 Expand-Archive 解压 zip' -ForegroundColor DarkGray
            } elseif ($sevenZip) {
                & $sevenZip x $zip ("-o" + $unzip) -y -bso0 -bsp0 | Out-Null
                if ($LASTEXITCODE -ne 0) { throw "字幕压缩包解压失败（$LASTEXITCODE）" }
                Write-Host ("  用 7-Zip 解压 $dlExt") -ForegroundColor DarkGray
            } else {
                throw "解压 $dlExt 字幕包需要安装 7-Zip"
            }
        }

        $subs = @(Get-ChildItem -LiteralPath $unzip -Recurse -File | Where-Object { $SubExt -contains $_.Extension })
        if (-not $subs.Count) {
            if (Get-ChildItem -LiteralPath $unzip -Recurse -File | Where-Object Extension -In '.sup','.idx','.sub' | Select-Object -First 1) {
                throw '字幕包是 SUP 或 VobSub 图形字幕，未找到可配的文本字幕'
            }
            throw '压缩包里没有可用的文本字幕'
        }
        foreach ($subtitle in $subs) { [void](Resolve-DownloadPath -Root $unzip -Path $subtitle.FullName) }

        Write-SubtitleSiteState 'ready'
        return $subs
    }

    function Get-EpNum {
        param([string]$Name)
        $b = [System.IO.Path]::GetFileNameWithoutExtension($Name)

        # 1) SxxExx / 1x01
        $m = [regex]::Match($b, '(?i)S\d{1,2}[\s._-]*E(?:P)?(\d{1,3})')
        if ($m.Success) { return [int]$m.Groups[1].Value }
        $m = [regex]::Match($b, '(?i)\b\d{1,2}x(\d{1,3})\b')
        if ($m.Success) { return [int]$m.Groups[1].Value }

        # 2) 第01集 / 第01话 / 第01回
        $m = [regex]::Match($b, '第\s*(\d{1,3})\s*[集话話回]')
        if ($m.Success) { return [int]$m.Groups[1].Value }

        # 3) 番剧发布名：#01 [01] (01) - 01 EP01
        $m = [regex]::Match($b, '[#＃]\s*(\d{1,3})(?!\d)')
        if ($m.Success) { return [int]$m.Groups[1].Value }
        $m = [regex]::Match($b, '(?i)(?:^|[\s._\-\[\]\(])(?:EP?|Episode)[\s._-]*(\d{1,3})(?!\d)')
        if ($m.Success) { return [int]$m.Groups[1].Value }
        $m = [regex]::Match($b, '[\[\(]\s*(\d{1,3})(?:\s*v\d)?\s*[\]\)]')
        if ($m.Success) { return [int]$m.Groups[1].Value }

        # 4) 兜底：独立的 1-2 位数字（先剔掉分辨率/声道/编码/年份，免得把 1080 / 5.1 当集号）
        $s = [regex]::Replace($b, '(?i)\b\d{3,4}x\d{3,4}\b|\b\d{1,2}\.\d\b|\b\d{3,4}p\b|x26[45]|h\.?26[45]|\b10bit\b|\bbit\b|\b(19|20)\d{2}\b', ' ')
        $m = [regex]::Match($s, '(?:^|[\s._\-])(\d{1,2})(?:v\d)?(?:[\s._\-]|$)')
        if ($m.Success) {
            $n = [int]$m.Groups[1].Value
            if ($n -ge 1 -and $n -le 99) { return $n }
        }
        return $null
    }

    function Sort-Subtitles {
        param($Candidates, [string]$Mode)
        $Candidates | Sort-Object -Property @{
            Expression = {
                if ($Mode -eq 'en') {
                    if ($_.BaseName -match '(?i)(?:^|[. _-])(?:en|eng|English)(?:[. _-]|$)|英文|英语') { 3 }
                    elseif ($_.BaseName -match '(?i)(?:^|[. _-])(?:chs|cht|chi|zho)(?:[. _-]|$)|中文') { 0 }
                    else { 1 }
                } elseif ($_.BaseName -match '(?i)(?:^|[. _\-\[])(?:chs|sc|gb)(?:jp|en|eng)?\b|简体|简中') { 2 }
                elseif ($_.BaseName -match '(?i)\b(?:cht|tc|big5)\b|繁体') { 0 }
                else { 1 }
            }
            Descending = $true
        }, @{ Expression = { $_.Extension -in @('.ass', '.ssa') }; Descending = $true },
            @{ Expression = { $_.Length }; Descending = $true }
    }

    function Get-SubtitleAssignments {
        param([IO.FileInfo[]]$Subs)

        if ($Movie) { return @{ Movie = $Subs } }
        $byEp = @{}
        foreach ($s in $subs) {
            if ($s.BaseName -match '(?i)(?:^|[. _\-\[])S(\d{1,2})[. _-]*EP?\d{1,3}' -and [int]$Matches[1] -ne $Season) { continue }
            $n = Get-EpNum $s.Name
            if ($null -ne $n) {
                if (-not $byEp.ContainsKey($n)) { $byEp[$n] = @() }
                $byEp[$n] += $s
            }
        }
        Write-Host ("  匹配到 {0} 个集号" -f $byEp.Count) -ForegroundColor Gray

        # ---------- 识别"全剧顺序编号"字幕包 ----------
        # subhd 的全剧合集常是 01.srt ~ 62.srt（按整部剧的顺序编号，不分季）
        # 这种情况下集号必须按偏移量换算，否则会把 S01E01 的字幕配给 S05E01
        $numericFiles = @($subs | Where-Object { $_.BaseName -match '^\d{1,3}$' })
        $isSequential = (-not $Movie) -and ($numericFiles.Count -eq $subs.Count) -and ($numericFiles.Count -gt $vids.Count)

        $epOffset = 0
        if ($isSequential) {
            Write-Host ''
            Write-Host ("  检测到顺序编号字幕包（{0} 个文件，本季只有 {1} 集）" -f $numericFiles.Count, $vids.Count) -ForegroundColor Yellow
            Write-Host '  这是全剧合集，需要按季换算集号...' -ForegroundColor Gray

            # 从剧集文件夹名里的 imdb / 或者 config 里找 imdb 拿季集信息
            $imdbId = $null
            if ("$ShowDir" -match 'tt\d+') { $imdbId = $Matches[0] }
            if (-not $imdbId) {
                # 尝试从已下载的 nfo 文件里读
                $nfo = Join-Path $ShowDir 'tvshow.nfo'
                if (Test-Path $nfo) {
                    $x = [System.IO.File]::ReadAllText($nfo, [System.Text.Encoding]::UTF8)
                    $m = [regex]::Match($x, '(tt\d{6,9})')
                    if ($m.Success) { $imdbId = $m.Groups[1].Value }
                }
            }

            if ($imdbId) {
                try {
                    $q = "https://v3-cinemeta.strem.io/meta/series/$imdbId.json"
                    $j = (& curl.exe -s --max-time 20 -A $UA $q) | ConvertFrom-Json
                    if ($j.meta -and $j.meta.videos) {
                        $groups = $j.meta.videos | Where-Object { $_.season -ge 1 } | Group-Object season
                        $offsetSum = 0
                        foreach ($g in ($groups | Sort-Object { [int]$_.Name })) {
                            $sn = [int]$g.Name
                            if ($sn -lt $Season) { $offsetSum += $g.Count; continue }
                            if ($sn -eq $Season) { break }
                        }
                        $epOffset = $offsetSum
                        Write-Host ("  按 imdb 数据换算：第 {0} 季前面有 {1} 集，本季字幕从 {2}.srt 开始" -f $Season, $epOffset, ($epOffset + 1)) -ForegroundColor Green
                    }
                } catch {
                    Write-Host '  拿不到季集信息' -ForegroundColor Yellow
                }
            }

            if ($epOffset -eq 0 -and $Season -gt 1) {
                throw '字幕包按全剧编号，未能确认本季的集号偏移'
            }

            # 重建集号映射：offset+1 -> E01, offset+2 -> E02 ...
            $byEp = @{}
            $sortedNumeric = $numericFiles | Sort-Object { [int]$_.BaseName }
            for ($i = 0; $i -lt $vids.Count; $i++) {
                $idx = $epOffset + $i
                if ($idx -ge $sortedNumeric.Count) { break }
                $byEp[$i + 1] = @($sortedNumeric[$idx])
            }
            Write-Host ("  重新映射：{0} 集" -f $byEp.Count) -ForegroundColor Green
        }

        return $byEp
    }

    function Test-TextSubtitle {
        param([IO.FileInfo]$File, [string]$OutputPath, [string]$Mode = 'zh', [switch]$CheckOnly)

        $flag = switch ($Mode) { 'bilingual' { '--require-bilingual' }; 'en' { '--en-only' }; default { '--zh-only' } }
        $argsForPython = @('-X','utf8',$normalizer,'--file',$File.FullName,'--output',$OutputPath,$flag)
        if ($CheckOnly) { $argsForPython += '--check' }
        $output = & $py @argsForPython
        if ($LASTEXITCODE -eq 0 -and ($CheckOnly -or (Test-Path -LiteralPath $OutputPath -PathType Leaf))) { return $true }
        foreach ($line in $output) { Write-Info $line }
        return $false
    }

    function Test-MovieSubtitleEdition {
        param([string]$SubtitleName, [string]$VideoName)

        $alternateCuts = @('\bextended\b|加长版', '\bfan[ ._-]+cut\b', '\bdirector.?s[ ._-]+cut\b|导演剪辑',
            '\bunrated\b', '\bopen[ ._-]*matte\b')
        foreach ($cut in $alternateCuts) {
            if ($SubtitleName -match $cut -and $VideoName -notmatch $cut) { return $false }
        }
        $partPattern = '(?i)(?:^|[\s._\-\[(])(?:part|cd|disc|disk)[\s._-]*0?([1-9]\d?)(?!\d)'
        $part = [regex]::Match($SubtitleName, $partPattern)
        if ($part.Success -and $part.Groups[1].Value -ne ([regex]::Match($VideoName, $partPattern)).Groups[1].Value) { return $false }
        return $true
    }

    function Get-NormalizedSubtitlePath {
        param([IO.FileInfo]$Video, [string]$Mode)
        $languageTag = switch ($Mode) { 'bilingual' { 'zh-Hans-en' }; 'en' { 'en' }; default { 'zh-Hans' } }
        Resolve-DownloadPath -Root $ShowDir -Path (Join-Path $Video.DirectoryName ($Video.BaseName + '.' + $languageTag + '.srt'))
    }

    function Save-NormalizedSubtitle {
        param([IO.FileInfo]$File, [string]$Path, [string]$Mode)

        $normalized = Join-Path $tmpDir ('normalized-' + [guid]::NewGuid().ToString('N') + '.srt')
        if (-not (Test-TextSubtitle -File $File -OutputPath $normalized -Mode $Mode)) { return $false }
        if ([IO.File]::Exists($Path)) {
            if (-not (Test-TextSubtitle -File ([IO.FileInfo]::new($Path)) -OutputPath $normalized -Mode $Mode -CheckOnly)) {
                $pending = $Path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
                try {
                    [IO.File]::Copy($normalized,$pending,$false)
                    [IO.File]::Replace($pending,$Path,($Path + '.' + [guid]::NewGuid().ToString('N') + '.bak'))
                } finally { if ([IO.File]::Exists($pending)) { [IO.File]::Delete($pending) } }
            }
        } else { [IO.File]::Copy($normalized,$Path,$false) }
        return $true
    }

    function Add-SubtitleCoverage {
        param([hashtable]$Assignments, [string]$Mode = 'zh', [switch]$ChineseFallback)

        foreach ($video in $targets) {
            if ($covered.Contains($video.FullName) -or
                ($ChineseFallback -and $chineseFallback.Contains($video.FullName))) { continue }
            $key = if ($Movie) { 'Movie' } else { Get-EpNum $video.Name }
            if ($null -eq $key -or -not $Assignments.ContainsKey($key)) { continue }
            $path = Get-NormalizedSubtitlePath -Video $video -Mode $Mode
            foreach ($file in @(Sort-Subtitles $Assignments[$key] -Mode $Mode)) {
                if ($Movie -and -not (Test-MovieSubtitleEdition $file.BaseName $video.BaseName)) { continue }
                if (-not (Save-NormalizedSubtitle -File $file -Path $path -Mode $Mode)) { continue }
                if ($ChineseFallback) { [void]$chineseFallback.Add($video.FullName) }
                else { [void]$covered.Add($video.FullName) }
                Write-Ok ('已配字幕 ' + [IO.Path]::GetFileName($path))
                break
            }
        }
    }

    $videoYear = ''
    if ($Movie -and (("$($targets[0].Name) $ShowDir $ShowName") -match '(?<!\d)(19|20)\d{2}(?!\d)')) { $videoYear = $Matches[0] }
    $script:origLang = ''
    $names = @()
    if ($ShowName -and (-not $SubPage -or -not $Lang)) {
        $names = @(Get-TitleCandidates -Name $ShowName -Kind $Kind -Cfg $cfg)
        if (-not $Lang -and -not $PreferBilingual) { $isEn = -not $script:origLang -or $script:origLang -eq 'en' }
    }

    $mode = if ($SubtitleMode) { $SubtitleMode } elseif ($isEn) { 'bilingual' } else { 'zh' }
    $chineseFallback = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    if ($ShowDir -and -not $DryRun) {
        $normalizer = Join-Path $ScriptDir 'normalize_subs.py'
        $py = Find-Python
        if (-not $py -or -not [IO.File]::Exists($normalizer)) { throw '需要 Python 和 normalize_subs.py 才能校验并保存字幕' }
        $existingByFolder = @{}
        foreach ($video in $targets) {
            if (-not $existingByFolder.ContainsKey($video.DirectoryName)) {
                $existingByFolder[$video.DirectoryName] = @(Get-ChildItem -LiteralPath $video.DirectoryName -File |
                    Where-Object { $_.Extension -in $SubExt -and $_.Length -gt 0 -and $_.BaseName -notmatch '(?i)[. _-]forced(?:[. _-]|$)' })
            }
            foreach ($file in $existingByFolder[$video.DirectoryName]) {
                if ($file.BaseName -ne $video.BaseName -and -not $file.BaseName.StartsWith($video.BaseName + '.', [StringComparison]::OrdinalIgnoreCase)) { continue }
                $null = Resolve-DownloadPath -Root $ShowDir -Path $file.FullName
                $checkPath = Join-Path $tmpDir 'check.srt'
                if (Test-TextSubtitle -File $file -OutputPath $checkPath -CheckOnly -Mode $mode) {
                    if ($SubtitleMode) {
                        $path = Get-NormalizedSubtitlePath -Video $video -Mode $mode
                        if ($path -ne $file.FullName -and -not (Save-NormalizedSubtitle -File $file -Path $path -Mode $mode)) { continue }
                    }
                    [void]$covered.Add($video.FullName)
                    Write-Info ('已校验现有字幕 ' + $file.Name)
                    break
                }
                if ($mode -eq 'bilingual' -and -not $chineseFallback.Contains($video.FullName) -and
                    (Test-TextSubtitle -File $file -OutputPath $checkPath -CheckOnly)) {
                    [void]$chineseFallback.Add($video.FullName)
                    Write-Info ('已有中文字幕，继续寻找中英双语：' + $file.Name)
                }
            }
        }
        if ($covered.Count -eq $targets.Count) {
            Write-Host ("  共配好 {0} 集字幕" -f $covered.Count) -ForegroundColor Cyan
            return
        }
    }
    if (-not $Cookie) { throw '尚未设置 SubHD Cookie' }
    [IO.File]::WriteAllText($cookieHeader, ('Cookie: ' + $Cookie + "`n"), [Text.UTF8Encoding]::new($false))

    if (-not $SubPage) {
        if (-not $ShowName) { throw '需要字幕条目链接或片名' }

        $cnMap = @{ 1 = '一'; 2 = '二'; 3 = '三'; 4 = '四'; 5 = '五'; 6 = '六'; 7 = '七'; 8 = '八'; 9 = '九'; 10 = '十' }
        $cnSeason = $cnMap[$Season]
        if (-not $cnSeason) { $cnSeason = "$Season" }

        Write-Host ("  原语言：" + $(if ($script:origLang) { $script:origLang } else { "未知" }) + "  → 字幕 " + $(switch ($mode) { 'bilingual' { '中英双语' }; 'en' { '英语' }; default { '简体中文' } })) -ForegroundColor DarkGray
        Write-Host ("  候选片名：" + ($names -join ' / ')) -ForegroundColor DarkGray

        # 排除纪录片 / 花絮 / 预告片
        $junkPattern = '制作记录|花絮|幕后|特辑|预告|拍摄|访谈|Behind|Extras|Featurette|Documentary|Making|Bloopers|Deleted|NCOP|NCED|Creditless'
        $seasonPat = "(?i)(S0?$Season\b|S0?$Season\s*E|Season\s*0?$Season\b|第\s*$Season\s*季|第\s*$cnSeason\s*季|S01\s*[-~]\s*S?0?$Season\b)"

        $entries = @()
        $usedName = $null
        $matchedSearches = 0
        foreach ($nm in $names) {
            $tries = New-Object System.Collections.Generic.List[string]
            # 剧集先用「名字 第N季」最聚焦；电影和番剧通常没有季标题，直接搜名字
            if ($Kind -in @('tv', 'anime') -and $Season -gt 0) { $tries.Add("$nm 第${cnSeason}季") }
            $tries.Add($nm)
            foreach ($t in $tries) {
                Write-Host ("  搜索：" + $t) -ForegroundColor Gray
                $raw = @(Search-SubhdEntries -Name $t)
                if ($raw.Count -eq 0) { continue }
                $clean = @($raw | Where-Object { $_.Title -notmatch $junkPattern })
                if ($clean.Count -eq 0) { continue }
                if (-not $Movie) {
                    $seasonEntries = @($clean | Where-Object { $_.Title -match $seasonPat })
                    $unlabeled = @($clean | Where-Object {
                        $_.Title -notmatch '(?i)(?:^|[. _\-\[])S\d{1,2}(?:E\d|\b)|第\s*(?:\d+|[一二三四五六七八九十]+)\s*季|\bSeason[. _-]*\d'
                    })
                    if ($seasonEntries.Count) { $clean = $seasonEntries }
                    elseif ($Season -eq 1 -or $Kind -eq 'anime') { $clean = $unlabeled }
                    else { $clean = @() }
                }
                if (-not $clean.Count) { continue }
                if (-not $usedName) { $usedName = $t }
                $entries += $clean
                $matchedSearches++
                break
            }
            if ($matchedSearches -ge 2 -or ($DryRun -and $matchedSearches)) { break }
        }

        if ($entries.Count -eq 0) {
            throw 'SubHD 没有搜到可用字幕条目'
        }
        $entries = @($entries | Sort-Object Id -Unique)
        Write-Host ("  命中 {0} 个不同条目（首个搜索词：{1}）" -f $entries.Count, $usedName) -ForegroundColor Gray

        # ---------- 打分：片源对得上，时间轴才不会漂 ----------
        $v0name = ''
        if ($vids.Count -gt 0) { $v0name = $vids[0].BaseName }
        $vres = ''
        if ($v0name -match '(?i)2160p|4k|uhd') { $vres = '2160p' }
        elseif ($v0name -match '(?i)1080p') { $vres = '1080p' }
        elseif ($v0name -match '(?i)720p') { $vres = '720p' }
        $vsrc = ''
        if ($v0name -match '(?i)WEB-?DL|WEBRip|WEB') { $vsrc = 'web' }
        elseif ($v0name -match '(?i)Blu-?Ray|BDRip|REMUX|BD') { $vsrc = 'bd' }
        elseif ($v0name -match '(?i)HDTV') { $vsrc = 'hdtv' }
        $vyear = $videoYear
        if ($v0name -match '(?<!\d)(19|20)\d{2}(?!\d)') { $vyear = $Matches[0] }

        $scored = @()
        $titleKeys = @($names | ForEach-Object { ConvertTo-TitleKey $_ } | Where-Object { $_ })
        foreach ($e in $entries) {
            $s = 0
            $t = $e.Title
            if ($Movie) {
                $exact = @($e.Names | Where-Object { (ConvertTo-TitleKey $_) -in $titleKeys }).Count -gt 0
                if (-not $exact -and $vyear) {
                    $releaseKey = ConvertTo-TitleKey $t
                    $exact = @($titleKeys | Where-Object { $releaseKey.StartsWith($_ + $vyear, [StringComparison]::OrdinalIgnoreCase) }).Count -gt 0
                }
                if (-not $exact) { continue }
                $releaseYear = [regex]::Match($t, '(?<!\d)(19|20)\d{2}(?!\d)')
                if ($vyear -and $releaseYear.Success -and $releaseYear.Value -ne $vyear) { continue }
                if (-not (Test-MovieSubtitleEdition $t $v0name)) { continue }
            }
            # 片名命中（去掉标点/空格再比，发布名里全是 . 和 _）
            $tn = $t -replace '[^\p{L}\p{N}]', ''
            foreach ($nm in $names) {
                $core = $nm -replace '[^\p{L}\p{N}]', ''
                if ($core.Length -ge 2 -and $tn.IndexOf($core, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $s += 40; break }
            }
            if ($Kind -eq 'movie') {
                if ($t -match '(?i)2160p|4K|UHD') { if ($vres -eq '2160p') { $s += 60 } else { $s -= 35 } }
                elseif ($t -match '(?i)1080p') { if ($vres -eq '1080p') { $s += 60 } elseif ($vres) { $s -= 15 } }
                elseif ($t -match '(?i)720p') { if ($vres -eq '720p') { $s += 40 } else { $s -= 35 } }
                if ($vsrc -eq 'bd' -and $t -match '(?i)Blu-?Ray|BDRip|REMUX') { $s += 25 }
                if ($vsrc -eq 'web' -and $t -match '(?i)WEB') { $s += 25 }
                if ($vyear -and $t.Contains($vyear)) { $s += 15 }
                elseif ($vyear -and ($t -match '(?<!\d)(19|20)\d{2}(?!\d)') -and $Matches[0] -ne $vyear) { $s -= 45 }
            } else {
                # 番剧/剧集：片源与分辨率对得上最重要，其次是简体与双语
                if ($vsrc -eq 'bd' -and $t -match '(?i)BDRip|Blu-?Ray|BDMV|BD\b') { $s += 30 }
                if ($vsrc -eq 'web' -and $t -match '(?i)WEB') { $s += 30 }
                if ($vsrc -eq 'bd' -and $t -match '(?i)WEB') { $s -= 25 }
                if ($vsrc -eq 'web' -and $t -match '(?i)BDRip|BDMV') { $s -= 25 }
                if ($vres -and $t.Contains($vres)) { $s += 15 }
                if ($vres -eq '1080p' -and $t -match '(?i)2160p|4K') { $s -= 10 }
                if (-not $vres) {
                    # 库里的文件名被改名后常常没有分辨率信息：按惯例偏好 1080p
                    if ($t -match '(?i)2160p|4K') { $s += 18 }
                    elseif ($t -match '(?i)1080p') { $s += 22 }
                    elseif ($t -match '(?i)720p') { $s += 6 }
                }
                if ($t -match '简|CHS|GB') { $s += 12 }
                if ($t -match '(?i)CHT|繁体|CHT&' -and $t -notmatch '简') { $s -= 20 }
                if ($t -match '(?i)双语|简繁') { $s += 10 }
                if ($t -match '(?i)全集|合集|全\s*\d+|01\s*-\s*\d+|\d+\s*集') { $s += 8 }
            }
            if ($e.Official) { $s += 12 }
            if ($e.Bilingual) { $s += 10 }
            if ($mode -eq 'en') {
                if ($t -match '(?i)英文|英语|English|\bENG\b|中英|双语') { $s += 35 }
            } elseif ($mode -eq 'bilingual') {
                if ($t -match '(?i)双语|中英|chs.?&.?eng|chseng|简英|eng.?chs|中英字幕') { $s += 40 }
            } else {
                if ($t -match '简体|简中|简日|简繁') { $s += 10 }
                if ($t -match '(?i)\bchs\b|\bsc\b') { $s += 6 }
            }
            $scored += [pscustomobject]@{ Entry = $e; Score = $s }
        }
        $scored = @($scored | Sort-Object Score -Descending)
        if (-not $scored.Count) { throw '没有能确认片名和版本的字幕候选' }
        Write-Host '  候选打分（前 3）：' -ForegroundColor DarkGray
        $scored | Select-Object -First 3 | ForEach-Object {
            Write-Host ("    {0,4}  {1}" -f $_.Score, $_.Entry.Title) -ForegroundColor DarkGray
        }

        if ($DryRun) {
            Write-Host '  （DryRun：只选不下载）' -ForegroundColor Yellow
            return
        }
        $choices = @($scored | Select-Object -First 6 | ForEach-Object {
            [pscustomobject]@{ Url = "https://subhd.tv/a/$($_.Entry.Id)"; Title = $_.Entry.Title }
        })
    }

    if ($SubPage) { $choices = @([pscustomobject]@{ Url = $SubPage; Title = $SubPage }) }
    if (-not $ShowDir) {
        $null = Receive-SubtitleCandidate -SubPage $choices[0].Url -CandidateDirectory (Join-Path $tmpDir 'export')
        return
    }
    $fallbackAssignments = [Collections.Generic.List[hashtable]]::new()
    $lastProblem = '没有为视频匹配到符合语言与集号要求的字幕'
    for ($attempt = 0; $attempt -lt $choices.Count -and $covered.Count -lt $targets.Count; $attempt++) {
        $choice = $choices[$attempt]
        Write-Info ("尝试字幕候选 {0}/{1} · {2}" -f ($attempt + 1), $choices.Count, $choice.Title)
        try {
            $subs = @(Receive-SubtitleCandidate -SubPage $choice.Url -CandidateDirectory (Join-Path $tmpDir ('candidate-' + $attempt)))
            $assignments = Get-SubtitleAssignments -Subs $subs
            if ($mode -eq 'bilingual' -and -not $SubtitleMode) { $fallbackAssignments.Add($assignments) }
            Add-SubtitleCoverage -Assignments $assignments -Mode $mode
        } catch [UnauthorizedAccessException] {
            $lastProblem = $_.Exception.Message
            Write-Warn2 $lastProblem
            break
        } catch {
            $lastProblem = $_.Exception.Message
            Write-Warn2 ("该候选不可用：{0}" -f $lastProblem)
        }
    }
    if ($mode -eq 'bilingual' -and -not $SubtitleMode -and -not $Lang -and $covered.Count -lt $targets.Count -and $fallbackAssignments.Count -gt 0) {
        Write-Info '部分视频缺中英双语字幕，继续检查可用的简体中文字幕。'
        foreach ($assignments in $fallbackAssignments) {
            Add-SubtitleCoverage -Assignments $assignments -ChineseFallback
        }
    }
    if ($covered.Count -lt $targets.Count) {
        foreach ($video in $targets) {
            if ($chineseFallback.Contains($video.FullName) -and -not $covered.Contains($video.FullName)) {
                Write-Warn2 ("已有中文字幕，仍缺中英双语：{0}" -f $video.Name)
            } elseif (-not $covered.Contains($video.FullName)) { Write-Warn2 ("缺字幕：{0}" -f $video.Name) }
        }
        throw "字幕覆盖 $($covered.Count)/$($targets.Count)。$lastProblem"
    }
    Write-Host ("  共配好 {0} 集字幕" -f $covered.Count) -ForegroundColor Cyan

} catch {
    $failureMessage = $_.Exception.Message
    throw
} finally {
    if ($ShowDir -and -not $DryRun) {
        $paths = if ($targets.Count) { $targets.FullName } else { $VideoPaths }
        foreach ($path in $paths) {
            $reason = if ($covered.Contains($path)) { '' }
                elseif ($chineseFallback -and $chineseFallback.Contains($path)) { '已有中文字幕，仍缺中英双语' }
                else { Get-SubtitleMissingReason $failureMessage }
            Write-Host ('67CINEMA_SUBTITLE_FILE ' + (@{ Path = $path; Reason = $reason } | ConvertTo-Json -Compress))
        }
        Write-SubtitleTaskResult -Covered $covered.Count -Total $targets.Count
    }
    $scratchRoot = [IO.Path]::GetFullPath($env:TEMP).TrimEnd('\') + '\'
    $scratch = [IO.Path]::GetFullPath($tmpDir)
    if ($scratch.StartsWith($scratchRoot, [StringComparison]::OrdinalIgnoreCase) -and [IO.Path]::GetFileName($scratch) -match '^subhd-[0-9a-f]{32}$') {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}
