$script:releasePage = 'https://github.com/hjl20080421/67Cinema/releases'
$script:desktopVersion = [version]([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'version.txt')).Trim())
$script:diagnosticEvents = [Collections.Generic.Queue[object]]::new()
$script:diagnosticPath = $null
$script:diagnosticLimit = 100
$script:lastDiagnosticTime = @{}
$script:diagnosticKinds = @(
    'app.open', 'config.error', 'ui.error', 'ui.asset-error', 'ui.startup-error', 'search.error', 'update.available',
    'update.current', 'update.error', 'tmdb.saved', 'tmdb.rejected',
    'search.tmdb-credential', 'search.tmdb-limited', 'search.tmdb-network',
    'library.index-error', 'library.poster-error', 'library.import-error',
    'download.connection-error', 'download.action-error', 'subtitle.job-error',
    'player.start-error', 'player.progress-error'
)

function Compare-DesktopRelease {
    param([version]$Current, [string]$Tag)

    if ($Tag -cnotmatch '^v[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5}$') {
        throw 'GitHub returned an unsupported release version.'
    }
    $latest = [version]$Tag.Substring(1)
    [pscustomobject]@{ Version = $latest; HasUpdate = $latest -gt $Current }
}

function Get-LatestDesktopTag {
    $request = [Net.WebRequest]::Create("$script:releasePage/latest")
    $request.Method = 'HEAD'
    $request.UserAgent = '67Cinema'
    $request.Timeout = 8000
    $request.AllowAutoRedirect = $false
    $response = $request.GetResponse()
    try {
        $location = [uri]::new($request.RequestUri, [string]$response.Headers['Location'])
        $tag = [regex]::Match($location.AbsoluteUri, ('^' + [regex]::Escape("$script:releasePage/tag/") + '(v[0-9.]+)$'))
        if ([int]$response.StatusCode -ne 302 -or -not $tag.Success) {
            throw 'GitHub did not return a release tag.'
        }
        return $tag.Groups[1].Value
    } finally { $response.Dispose() }
}

function Get-DesktopReleaseAssets([string]$Tag) {
    $release = Compare-DesktopRelease -Current $script:desktopVersion -Tag $Tag
    $name = "67Cinema-Windows-x64-Offline-v$($release.Version)"
    $base = "$script:releasePage/download/$Tag"
    [pscustomobject]@{
        FileName = "$name.zip"
        Archive = "$base/$name.zip"
        Checksum = "$base/$name-SHA256.txt"
    }
}

function Open-DesktopReleaseResponse([uri]$Uri, [Threading.CancellationToken]$Cancellation) {
    for ($redirect = 0; $redirect -lt 5; $redirect++) {
        $Cancellation.ThrowIfCancellationRequested()
        if ($Uri.Scheme -ne 'https' -or -not $Uri.IsDefaultPort -or $Uri.UserInfo -or
            ($Uri.Host -ne 'github.com' -and -not $Uri.Host.EndsWith('.githubusercontent.com', [StringComparison]::OrdinalIgnoreCase))) {
            throw 'Unexpected release download host.'
        }
        $request = [Net.WebRequest]::Create($Uri)
        $request.AllowAutoRedirect = $false
        $request.UserAgent = '67Cinema'
        $request.Timeout = 8000
        $request.ReadWriteTimeout = 12000
        try { $response = $request.GetResponse() }
        catch [Net.WebException] {
            if ($_.Exception.Response) {
                $status = [int]$_.Exception.Response.StatusCode
                $_.Exception.Response.Dispose()
                if ($status -eq 404) {
                    $failure = [InvalidOperationException]::new('Release asset unavailable.')
                    $failure.Data['ReleaseDownload'] = 'unavailable'
                    throw $failure
                }
            }
            throw
        }
        if ([int]$response.StatusCode -eq 200) { return $response }
        try {
            if ([int]$response.StatusCode -notin 301, 302, 303, 307, 308 -or -not $response.Headers['Location']) {
                throw 'Unexpected release download response.'
            }
            $Uri = [uri]::new($Uri, [string]$response.Headers['Location'])
        } finally { $response.Dispose() }
    }
    throw 'Too many release download redirects.'
}

function Save-DesktopRelease {
    param([string]$Tag, [string]$Destination, [hashtable]$Transfer)

    $cancellation = $Transfer.Cancellation.Token
    $assets = Get-DesktopReleaseAssets $Tag
    $response = Open-DesktopReleaseResponse $assets.Checksum $cancellation
    try {
        $stream = $response.GetResponseStream()
        $buffer = New-Object byte[] 513
        $count = 0
        while ($count -lt $buffer.Length) {
            $cancellation.ThrowIfCancellationRequested()
            $read = $stream.Read($buffer, $count, $buffer.Length - $count)
            if ($read -eq 0) { break }
            $count += $read
        }
        $checksum = [Text.Encoding]::ASCII.GetString($buffer, 0, $count).Trim()
        if ($count -eq $buffer.Length -or $checksum -notmatch ('^([a-f0-9]{64})[ \t]+\*?' + [regex]::Escape($assets.FileName) + '$')) {
            $failure = [InvalidOperationException]::new('Invalid release checksum.')
            $failure.Data['ReleaseDownload'] = 'checksum'
            throw $failure
        }
        $expected = $Matches[1]
    } finally { $response.Dispose() }

    $temporary = $Destination + '.' + [guid]::NewGuid().ToString('N') + '.part'
    try {
        $response = Open-DesktopReleaseResponse $assets.Archive $cancellation
        try {
            $limit = 512MB
            if ($response.ContentLength -gt $limit) { throw 'Release download exceeds the supported size.' }
            $Transfer.Total = $response.ContentLength
            $stream = $response.GetResponseStream()
            $file = [IO.File]::Open($temporary, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write)
            try {
                $buffer = New-Object byte[] 131072
                $received = 0L
                while ($true) {
                    $cancellation.ThrowIfCancellationRequested()
                    $read = $stream.Read($buffer, 0, $buffer.Length)
                    if ($read -eq 0) { break }
                    $received += $read
                    if ($received -gt $limit) { throw 'Release download exceeds the supported size.' }
                    $file.Write($buffer, 0, $read)
                    $Transfer.Received = $received
                }
            } finally { $file.Dispose() }
        } finally { $response.Dispose() }
        $cancellation.ThrowIfCancellationRequested()
        $Transfer.Verifying = $true
        if ((Get-FileHash -LiteralPath $temporary -Algorithm SHA256).Hash -ne $expected) {
            $failure = [InvalidOperationException]::new('Release checksum mismatch.')
            $failure.Data['ReleaseDownload'] = 'checksum'
            throw $failure
        }
        $cancellation.ThrowIfCancellationRequested()
        [IO.File]::Move($temporary, $Destination)
    } finally { [IO.File]::Delete($temporary) }
}

function Initialize-DesktopDiagnostics {
    param([string]$Path)

    $script:diagnosticPath = $Path
    $script:diagnosticEvents.Clear()
    $script:lastDiagnosticTime.Clear()
    try {
        $file = [IO.FileInfo]::new($Path)
        if (-not $file.Exists -or $file.Length -gt 64KB) { return }
        $report = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8) | ConvertFrom-Json -ErrorAction Stop
        foreach ($row in $report.events) {
            if ($row.event -isnot [string] -or $row.event -cnotin $script:diagnosticKinds) { continue }
            $time = $row.time_utc
            if ($time -isnot [datetime]) {
                $parsed = [datetimeoffset]::MinValue
                if ($time -isnot [string] -or -not [datetimeoffset]::TryParseExact($time, 'o',
                        [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$parsed)) { continue }
                $time = $parsed.UtcDateTime
            }
            Add-DesktopDiagnosticEvent -Event $row.event -Time $time
        }
    } catch {
        # A damaged or inaccessible diagnostic file must not block startup.
    }
}

function Add-DesktopDiagnosticEvent {
    param([string]$Event, [datetime]$Time)

    if ($script:diagnosticEvents.Count -ge $script:diagnosticLimit) { [void]$script:diagnosticEvents.Dequeue() }
    $script:lastDiagnosticTime[$Event] = $Time.ToUniversalTime()
    $script:diagnosticEvents.Enqueue([pscustomobject]@{
        time_utc = $Time.ToUniversalTime().ToString('o', [Globalization.CultureInfo]::InvariantCulture)
        event = $Event
    })
}

function Add-DesktopDiagnostic {
    param([string]$Event, [ValidateRange(0, 3600)][int]$ThrottleSeconds = 0)

    if ($Event -cnotin $script:diagnosticKinds) { throw 'Unknown desktop diagnostic event.' }
    $now = [datetime]::UtcNow
    $previous = $script:lastDiagnosticTime[$Event]
    if ($ThrottleSeconds -and $previous -and $now -ge $previous -and
        ($now - $previous).TotalSeconds -lt $ThrottleSeconds) { return }
    Add-DesktopDiagnosticEvent -Event $Event -Time $now
    if ($script:diagnosticPath) {
        try { Export-DesktopDiagnostics -Path $script:diagnosticPath }
        catch {
            # Keep the in-memory report available if the local snapshot cannot be saved.
        }
    }
}

function Export-DesktopDiagnostics {
    param([string]$Path)

    $report = [ordered]@{ version = $script:desktopVersion.ToString(); events = @($script:diagnosticEvents.ToArray()) }
    Write-AtomicJson -Path $Path -Value $report
}
