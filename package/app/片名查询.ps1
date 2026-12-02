param(
    [Parameter(Mandatory)][string]$Query,
    [switch]$CheckAnime,
    [Parameter(Mandatory)][hashtable]$Routes
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '影视核心.ps1')
Set-CatalogCaches -Routes $Routes
$credentialIssue = ''
$fallbackReason = ''
$items = @()
$failure = ''
try {
    $items = @(Search-CinemaMedia -Query $Query -Cfg (Load-Config) -CheckAnime:$CheckAnime -CredentialIssue ([ref]$credentialIssue) -FallbackReason ([ref]$fallbackReason))
} catch {
    $failure = $_.Exception.Message
}
[pscustomobject]@{ Items = $items; CredentialIssue = $credentialIssue; FallbackReason = $fallbackReason; Error = $failure }
