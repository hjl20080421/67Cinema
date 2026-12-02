function New-SearchSession {
    @{
        Stage = 'idle'; Query = ''; Show = $null; ImdbId = $null; Category = 'all'; LookupKind = 'shows'
        Seasons = @(); Season = 0; Streams = @(); Message = ''; Kind = 'tv'; Resolution = 'all'
        Results = @(); CredentialIssue = ''; FallbackReason = ''; Worker = $null; QueuedQuery = $null
        Cache = [ordered]@{}
        Routes = [hashtable]::Synchronized(@{})
        Languages = [hashtable]::Synchronized(@{})
    }
}

function Request-SearchQuery {
    param([Parameter(Mandatory)][hashtable]$Session, [AllowEmptyString()][string]$Query)

    $queryText = $Query.Trim()
    if (-not $queryText) { return 'empty' }
    $worker = $Session.Worker
    if ($worker) {
        if (-not $worker.IgnoreResult -and $worker.Kind -eq 'shows' -and $queryText -eq $Session.Query) {
            $Session.QueuedQuery = $null
            return 'running'
        }
        $Session.QueuedQuery = $queryText
        return 'queued'
    }

    $Session.Query = $queryText
    $Session.LookupKind = 'shows'
    $Session.Show = $null
    $Session.ImdbId = $null
    $Session.Season = 0
    $Session.Seasons = @()
    $Session.Streams = @()
    $Session.Kind = 'tv'
    $Session.Results = @()
    $Session.CredentialIssue = ''
    $Session.FallbackReason = ''
    return 'start'
}

function Move-SearchBack {
    param([Parameter(Mandatory)][hashtable]$Session)

    $sourceParent = if ($Session.Kind -ne 'movie' -and $Session.Seasons.Count) { 'seasons' } else { 'shows' }
    $target = switch ($Session.Stage) {
        'streams' { $sourceParent }
        'seasons' { 'shows' }
        'shows' { 'idle' }
        { $_ -in @('loading', 'error') } {
            switch ($Session.LookupKind) {
                'streams' { $sourceParent }
                'seasons' { 'shows' }
                default { 'idle' }
            }
        }
    }
    if (-not $target) { return }
    $Session.QueuedQuery = $null
    if ($Session.Worker) { $Session.Worker.IgnoreResult = $true }
    if ($target -eq 'idle') { $Session.Results = @() }
    return $target
}

function Set-SearchLookupResult {
    param([Parameter(Mandatory)][hashtable]$Session, [ValidateSet('seasons','streams')][string]$Kind, $Result)

    $Session.ImdbId = $Result.ImdbId
    if ($Result.ImdbId -and $Session.Show) { $Session.Show.ImdbId = $Result.ImdbId }
    if ($Kind -eq 'seasons') { $Session.Seasons = @($Result.Items | Where-Object { $_ }) }
    else { $Session.Streams = @($Result.Items | Where-Object { $_ }) }
}

function Get-SearchLookup {
    param([Parameter(Mandatory)][hashtable]$Session, [string]$Key, [datetime]$Now = [datetime]::UtcNow)

    if (-not $Key -or -not $Session.Cache.Contains($Key)) { return $null }
    $entry = $Session.Cache[$Key]
    if ($entry.Expires -gt $Now) { return $entry.Result }
    $Session.Cache.Remove($Key)
    return $null
}

function Save-SearchLookup {
    param([Parameter(Mandatory)][hashtable]$Session, [string]$Key,
        [ValidateSet('seasons','streams')][string]$Kind, $Result, [datetime]$Now = [datetime]::UtcNow)

    if (-not $Key) { return }
    if ($Session.Cache.Count -ge 40 -and -not $Session.Cache.Contains($Key)) { $Session.Cache.RemoveAt(0) }
    $seconds = if ($Kind -eq 'seasons') { 900 } elseif ($Result.Items.Count) { 120 } else { 15 }
    $Session.Cache[$Key] = @{ Result = $Result; Expires = $Now.AddSeconds($seconds) }
}

Export-ModuleMember -Function New-SearchSession, Request-SearchQuery, Move-SearchBack, Set-SearchLookupResult, Get-SearchLookup, Save-SearchLookup
