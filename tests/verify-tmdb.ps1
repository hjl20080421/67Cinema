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
    if (([uri]$Url).Host -eq 'www.wikidata.org') {
        $script:wikidataCalls++
        if ($script:wikidataMode -ne 'title') { throw 'Synthetic Wikidata outage' }
        if ($Url -like '*action=wbsearchentities*') {
            return @{ search = @(@{id='Q1';match=@{text='空港试片'}}, @{id='Q2';match=@{text='空港试片'}}) }
        }
        return @'
{"entities":{"Q1":{"labels":{"zh":{"value":"空港试片"},"en":{"value":"Fixture Film"}},"claims":{
  "P31":[{"mainsnak":{"snaktype":"value","datavalue":{"value":{"id":"Q11424"}}}}],
  "P345":[{"mainsnak":{"snaktype":"value","datavalue":{"value":"tt0000002"}}}],
  "P577":[{"mainsnak":{"snaktype":"value","datavalue":{"value":{"time":"+2021-01-01T00:00:00Z","precision":11}}}}]
}},"Q2":{"labels":{"zh":{"value":"空港试片"}},"claims":{
  "P31":[{"mainsnak":{"snaktype":"value","datavalue":{"value":{"id":"Q5"}}}}],
  "P345":[{"mainsnak":{"snaktype":"value","datavalue":{"value":"tt0000003"}}}]
}}}}
'@ | ConvertFrom-Json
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

$script:tmdbCalls = 0
$script:wikidataCalls = 0
$script:publicOffline = $true
$titles = @(Search-CinemaMedia -Query '哪吒2025' -Cfg @{})
if ($titles.Count -lt 1 -or $titles[0].ImdbId -ne 'tt34956443' -or $titles[0].Name -ne '哪吒之魔童闹海') {
    throw 'Bundled aliases did not rank the requested year first.'
}
$titles = @(Search-CinemaMedia -Query '絕命毒師' -Cfg @{})
if ($titles.Count -ne 1 -or $titles[0].ImdbId -ne 'tt0903747' -or $titles[0].Kind -ne 'tv' -or
    $script:tmdbCalls -or $script:wikidataCalls) { throw 'Bundled Chinese aliases unexpectedly required a service or credential.' }
'PASS simplified and traditional aliases resolve without a network or TMDB key.'

$script:wikidataMode = 'title'
$titles = @(Search-CinemaMedia -Query '空港试片' -Cfg @{})
if ($titles.Count -ne 1 -or $titles[0].ImdbId -ne 'tt0000002' -or $titles[0].Source -ne 'Wikidata' -or
    $titles[0].Year -ne '2021' -or $script:wikidataCalls -ne 2) { throw 'Public title lookup accepted the wrong entity or year.' }
'PASS public Chinese metadata matches film claims and filters unrelated entities.'

$script:wikidataMode = 'offline'
$script:publicOffline = $false
$titles = @(Search-CinemaMedia -Query '找不到的测试片名' -Cfg @{})
if ($titles.Count) { throw 'Unrelated English public results were shown for a Chinese query.' }
'PASS an unknown Chinese query omits unrelated public results when Wikidata is unavailable.'

$script:catalogRoutes = @{}
$script:tmdbStatus = 503
$why = ''
$titles = @(Search-CinemaMedia -Query '哪吒2025' -Cfg $personal -FallbackReason ([ref]$why))
if ($why -ne 'network' -or $titles[0].ImdbId -ne 'tt34956443') { throw 'A TMDB outage did not fall back to localized results.' }
'PASS a temporary TMDB outage switches to localized results with a diagnostic reason.'
