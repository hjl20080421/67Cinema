$ErrorActionPreference = 'Stop'
$app = Join-Path (Split-Path $PSScriptRoot -Parent) 'package\app'
. (Join-Path $app '影视核心.ps1')

function Read-PackagedTmdbKey { return ('a' * 32) }
function Invoke-Json {
    param([string]$Url, [hashtable]$Headers, [int]$Timeout, [int]$Retry)

    if (([uri]$Url).Host -eq 'api.themoviedb.org') {
        $script:tmdbCalls++
        if ($script:tmdbStatus) {
            $failure = [InvalidOperationException]::new('Synthetic TMDB response')
            $failure.Data['HttpStatusCode'] = $script:tmdbStatus
            throw $failure
        }
        return @{ results = @(@{ id = 11; title = 'Example'; name = 'Example'; release_date = '2024-01-01' }) }
    }
    if ($script:publicOffline) { throw 'Synthetic catalog outage' }
    return @{ metas = @(@{ name = 'Example'; imdb_id = 'tt0000001'; releaseInfo = '2024' }) }
}

$default = New-DefaultConfig
if ((Get-TmdbAuth -Cfg $default).CredentialSource -ne 'bundled') { throw 'Bundle was not selected' }
$personal = New-DefaultConfig
$personal.tmdb_api_key = 'b' * 32
if ((Get-TmdbAuth -Cfg $personal).CredentialSource -ne 'local') { throw 'Local credential did not take precedence' }

foreach ($status in 0, 401, 403, 429) {
    $script:catalogRoutes = @{}
    $script:tmdbCalls = 0
    $script:tmdbStatus = $status
    $issue = ''
    $results = @(Search-CinemaMedia -Query 'Example' -Cfg $default -CredentialIssue ([ref]$issue))
    $expectedSource = if ($status) { 'Cinemeta' } else { 'TMDB' }
    $expectedIssue = if ($status -in @(401, 403)) { 'bundled' } else { '' }
    if (-not $results.Count -or $results.Source -notcontains $expectedSource -or $issue -ne $expectedIssue) {
        throw "Unexpected result for TMDB HTTP status $status"
    }
    if ($expectedIssue) {
        $before = $script:tmdbCalls
        $issue = ''
        $null = Search-CinemaMedia -Query 'Example' -Cfg $default -CredentialIssue ([ref]$issue)
        if ($script:tmdbCalls -ne $before -or $issue -ne 'bundled') { throw 'Rejected bundled key was retried' }
    }
}

$script:catalogRoutes = @{}
$script:tmdbStatus = 401
$issue = ''
$null = Search-CinemaMedia -Query 'Example' -Cfg $personal -CredentialIssue ([ref]$issue)
if ($issue -ne 'local') { throw 'Wrong warning for personal credentials' }
$script:publicOffline = $true
$issue = ''
try {
    $null = Search-CinemaMedia -Query 'Example' -Cfg $default -CredentialIssue ([ref]$issue)
    throw 'Expected public catalog failure'
} catch {
    if ($issue -ne 'bundled' -or $_.Exception.Message -notlike '*片名搜索服务*') { throw }
}
'PASS bundled default, local priority, explicit auth failures, rate limiting and public catalog fallback.'
