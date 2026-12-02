function ConvertTo-TitleKey {
    param([string]$Text)

    return ($Text.Normalize([Text.NormalizationForm]::FormKD).ToLowerInvariant() -replace '[^\p{L}\p{N}]', '')
}

function Split-CatalogQuery {
    param([string]$Query)

    $title = $Query.Trim()
    $year = ''
    if ($title -match '^(.+?)(?:\s+((?:18|19|20)\d{2})|\s*[(（]((?:18|19|20)\d{2})[)）])$') {
        $title = $Matches[1].Trim()
        $year = if ($Matches[2]) { $Matches[2] } else { $Matches[3] }
    } elseif ($title -match '^(.+[\u3400-\u9fff])((?:18|19|20)\d{2})$') {
        $title = $Matches[1]
        $year = $Matches[2]
    }
    [pscustomobject]@{ Title = $title; Year = $year; HasHan = $title -match '[\u3400-\u9fff\uf900-\ufaff]' }
}

function Get-RankedMediaMatches {
    param([object[]]$Items, [string]$Query, [string]$Title, [string]$Year, [switch]$RelevantOnly)

    $queryKey = ConvertTo-TitleKey $Query
    $titleKey = ConvertTo-TitleKey $Title
    $ranked = @(foreach ($entry in $Items) {
        $names = @(@($entry.Name, $entry.Original) + @($entry.Aliases) | ForEach-Object { ConvertTo-TitleKey $_ } | Where-Object { $_ })
        $yearMatch = [bool]($Year -and "$($entry.Year)" -match ('^' + [regex]::Escape($Year) + '(?!\d)'))
        $rank = 0
        if ($queryKey -and $names -contains $queryKey) { $rank = 4 }
        elseif ($titleKey -and $names -contains $titleKey) { $rank = if ($yearMatch) { 4 } else { 3 } }
        elseif ($titleKey) {
            foreach ($name in $names) {
                if ($name.StartsWith($titleKey, [StringComparison]::Ordinal)) { $rank = 2; break }
                if ($name.Contains($titleKey)) { $rank = 1 }
            }
        }
        if (-not $RelevantOnly -or $rank) {
            [pscustomobject]@{ Item = $entry; Rank = $rank; YearMatch = $yearMatch }
        }
    })
    $ranked | Sort-Object -Property @{ Expression = { $_.Rank }; Descending = $true },
        @{ Expression = { $_.YearMatch }; Descending = $true },
        @{ Expression = { $_.Item.Votes }; Descending = $true },
        @{ Expression = { $_.Item.Popularity }; Descending = $true },
        @{ Expression = { $_.Item.Kind -eq 'movie' }; Descending = $true } | ForEach-Object Item
}

function Find-BundledTitles {
    param([string]$Query, [string]$Title, [string]$Year)

    $path = Join-Path $PSScriptRoot 'public-title-aliases.json'
    $items = foreach ($entry in ([IO.File]::ReadAllText($path, [Text.Encoding]::UTF8) | ConvertFrom-Json -ErrorAction Stop)) {
        [pscustomobject]@{
            Name = $entry.name; Original = $entry.original; Year = $entry.year; Kind = $entry.kind
            ImdbId = $entry.imdb; TmdbId = $null; Aliases = @($entry.aliases); Source = 'TitleAliases'
            Votes = 0; Popularity = 0.0
        }
    }
    Get-RankedMediaMatches -Items $items -Query $Query -Title $Title -Year $Year -RelevantOnly
}

function Get-WikidataClaimValues {
    param($Entity, [string]$Property)

    $p = $Entity.claims.PSObject.Properties[$Property]
    if ($p) {
        foreach ($claim in $p.Value) {
            if ($claim.rank -ne 'deprecated' -and $claim.mainsnak.snaktype -eq 'value') { $claim.mainsnak.datavalue.value }
        }
    }
}

function Find-WikidataTitles {
    param([string]$Title, [scriptblock]$Request)

    $endpoint = 'https://www.wikidata.org/w/api.php'
    $headers = @{ 'User-Agent' = '67Cinema (https://github.com/hjl20080421/67Cinema) Windows desktop' }
    $term = [uri]::EscapeDataString($Title)
    $matches = & $Request -Url "$($endpoint)?action=wbsearchentities&format=json&language=zh&uselang=zh&type=item&limit=12&search=$term" -Headers $headers -Timeout 3 -Retry 0
    if ($matches.error) { throw 'Wikidata title lookup failed' }
    $ids = @($matches.search | ForEach-Object id | Where-Object { $_ -cmatch '^Q[1-9][0-9]{0,11}$' } | Select-Object -Unique -First 12)
    if (-not $ids.Count) { return }
    $idQuery = [uri]::EscapeDataString(($ids -join '|'))
    $entities = & $Request -Url "$($endpoint)?action=wbgetentities&format=json&props=claims%7Clabels&languages=zh%7Czh-hans%7Czh-hant%7Cen&ids=$idQuery" -Headers $headers -Timeout 4 -Retry 0
    if ($entities.error) { throw 'Wikidata title details failed' }
    foreach ($id in $ids) {
        $entity = $entities.entities.$id
        if (-not $entity.claims) { continue }
        $type = @(Get-WikidataClaimValues $entity 'P31' | ForEach-Object id)
        $kind = if ($type -contains 'Q11424') { 'movie' }
            elseif ($type -contains 'Q5398426' -or $type -contains 'Q1259759') { 'tv' }
        if (-not $kind) { continue }
        $imdb = Get-WikidataClaimValues $entity 'P345' | Where-Object { $_ -cmatch '^tt[0-9]{7,11}$' } | Select-Object -First 1
        if (-not $imdb) { continue }
        $labels = $entity.labels
        $name = @($labels.'zh-hans'.value, $labels.zh.value, $labels.'zh-hant'.value, $labels.en.value) |
            Where-Object { $_ } | Select-Object -First 1
        if (-not $name) { continue }
        $dates = @(Get-WikidataClaimValues $entity 'P577')
        if (-not $dates.Count) { $dates = @(Get-WikidataClaimValues $entity 'P580') }
        $years = foreach ($date in $dates) {
            if ($date.time -match '^\+((?:18|19|20)[0-9]{2})-' -and $date.precision -ge 9) { $Matches[1] }
        }
        $match = $matches.search | Where-Object id -eq $id | Select-Object -First 1
        [pscustomobject]@{
            Name = $name; Original = $labels.en.value; Year = ($years | Sort-Object | Select-Object -First 1); Kind = $kind
            ImdbId = $imdb; TmdbId = $null; Aliases = @($labels.zh.value, $labels.'zh-hant'.value, $match.match.text)
            Source = 'Wikidata'; Votes = 0; Popularity = 0.0
        }
    }
}

Export-ModuleMember -Function ConvertTo-TitleKey, Split-CatalogQuery, Get-RankedMediaMatches, Find-BundledTitles, Find-WikidataTitles
