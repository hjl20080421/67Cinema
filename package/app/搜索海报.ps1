$script:posterTargets = [ordered]@{}
$script:posterJobs = @{}
$script:posterCache = [ordered]@{}
$script:posterRetry = @{}

function Add-SearchPoster {
    param($Container, [string]$Url)

    $uri = $null
    if (-not [uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$uri) -or
        $uri.Scheme -ne 'https' -or -not $uri.IsDefaultPort -or
        $uri.Host -notin @('image.tmdb.org', 'images.metahub.space')) { return }

    $imageControl = [Windows.Controls.Image]::new()
    $imageControl.Stretch = 'UniformToFill'
    $imageControl.IsHitTestVisible = $false
    $imageControl.Tag = $Url
    $Container.Children.Add($imageControl) | Out-Null
    if ($script:posterCache.Contains($Url)) {
        $imageControl.Source = $script:posterCache[$Url]
    } else {
        if (-not $script:posterTargets.Contains($Url)) { $script:posterTargets[$Url] = @() }
        $script:posterTargets[$Url] += $imageControl
    }
}

function Update-SearchPosters {
    foreach ($url in @($script:posterJobs.Keys)) {
        $job = $script:posterJobs[$url]
        if (-not $job.Handle.IsCompleted) { continue }
        $script:posterJobs.Remove($url)
        try {
            $result = Receive-UiWorker $job | Select-Object -First 1
            if (-not $result.Bytes) { throw '海报没有内容' }
            $stream = [IO.MemoryStream]::new([byte[]]$result.Bytes)
            try {
                $bitmap = [Windows.Media.Imaging.BitmapImage]::new()
                $bitmap.BeginInit()
                $bitmap.CacheOption = 'OnLoad'
                $bitmap.DecodePixelWidth = 144
                $bitmap.StreamSource = $stream
                $bitmap.EndInit()
                $bitmap.Freeze()
            } finally { $stream.Dispose() }
            if ($script:posterCache.Count -ge 72) { $script:posterCache.RemoveAt(0) }
            $script:posterCache[$url] = $bitmap
            foreach ($imageControl in $script:posterTargets[$url]) { $imageControl.Source = $bitmap }
            $script:posterTargets.Remove($url)
        } catch {
            $script:posterRetry[$url] = (Get-Date).AddMinutes(1)
        }
    }

    $now = Get-Date
    foreach ($url in @($script:posterRetry.Keys)) {
        if ($script:posterRetry[$url] -le $now) { $script:posterRetry.Remove($url) }
    }
    foreach ($url in @($script:posterTargets.Keys)) {
        if ($script:posterJobs.Count -ge 3) { break }
        if ($script:posterJobs.ContainsKey($url) -or $script:posterRetry.ContainsKey($url)) { continue }
        $body = @'
param([string]$Url, [string]$Lib)
$ErrorActionPreference = 'Stop'
. $Lib
$bytes = Invoke-CatalogRequest -Url $Url -Timeout 5 -Retry 0 -Image
[pscustomobject]@{ Bytes = $bytes }
'@
        try { $script:posterJobs[$url] = Start-UiWorker -Body $body -Arguments @{ Url = $url; Lib = $LibScript } }
        catch { $script:posterRetry[$url] = $now.AddMinutes(1) }
    }
    if (-not $script:posterJobs.Count) { $posterTimer.Stop() }
}

$posterTimer = [Windows.Threading.DispatcherTimer]::new()
$posterTimer.Interval = [timespan]::FromMilliseconds(180)
$posterTimer.Add_Tick({ Update-SearchPosters })
$win.Add_Closed({
    $posterTimer.Stop()
    foreach ($job in $script:posterJobs.Values) {
        if ($job.Handle.IsCompleted) { $job.PS.Dispose() }
        else { [void]$job.PS.BeginStop($null, $null) }
    }
})

