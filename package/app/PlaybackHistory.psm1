Import-Module (Join-Path $PSScriptRoot 'SettingsStore.psm1') -Scope Local

function Open-PlaybackHistory {
    param([Parameter(Mandatory)][string]$Path, [switch]$IgnoreExisting)

    $history = @{ Path = $Path; Records = @{} }
    if (-not $IgnoreExisting -and [IO.File]::Exists($Path)) {
        $stored = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8) | ConvertFrom-Json -ErrorAction Stop
        foreach ($entry in $stored.PSObject.Properties) { $history.Records[$entry.Name] = $entry.Value }
    }
    return $history
}

function Get-PlaybackHistoryRecord {
    param([Parameter(Mandatory)][hashtable]$History, [IO.FileInfo]$File)

    $saved = $History.Records[$File.FullName]
    if ($saved -and "$($saved.Length)" -eq "$($File.Length)" -and
        "$($saved.Modified)" -eq "$($File.LastWriteTimeUtc.Ticks)") { return $saved }
    return $null
}

function Test-WatchedThreshold {
    param([double]$Position, [double]$Duration)
    return $Duration -gt 0 -and $Position -ge ($Duration * 0.95)
}

function Test-PlaybackHistoryCompleted {
    param([Parameter(Mandatory)][hashtable]$History, [IO.FileInfo]$File)

    $saved = Get-PlaybackHistoryRecord -History $History -File $File
    return ($saved -and $saved.Completed -eq $true)
}

function Get-PlaybackHistoryResume {
    param([Parameter(Mandatory)][hashtable]$History, [IO.FileInfo]$File)

    $saved = Get-PlaybackHistoryRecord -History $History -File $File
    if (-not $saved -or $saved.Completed -eq $true) { return 0.0 }
    $position = 0.0
    if (-not [double]::TryParse([string]$saved.Seconds, [ref]$position) -or
        [double]::IsNaN($position) -or [double]::IsInfinity($position) -or $position -lt 1) { return 0.0 }
    return $position
}

function Get-PlaybackHistoryEntries {
    param([Parameter(Mandatory)][hashtable]$History)
    $History.Records.GetEnumerator()
}

function Remove-PlaybackHistoryRecords {
    param([Parameter(Mandatory)][hashtable]$History, [string[]]$Paths)

    $removed = @{}
    foreach ($path in $Paths) {
        if ($History.Records.ContainsKey($path)) {
            $removed[$path] = $History.Records[$path]
            $History.Records.Remove($path)
        }
    }
    if (-not $removed.Count) { return }
    try { Write-AtomicJson -Path $History.Path -Value $History.Records }
    catch {
        foreach ($path in $removed.Keys) { $History.Records[$path] = $removed[$path] }
        throw
    }
}

function Save-PlaybackHistoryRecord {
    param([Parameter(Mandatory)][hashtable]$History, [IO.FileInfo]$File, [double]$Position,
        [double]$Duration, [switch]$Completed, [switch]$KeepLastPlayed)

    $path = $File.FullName
    $before = $History.Records[$path]
    $History.Records[$path] = @{
        Seconds = $(if ($Completed) { 0.0 } else { [math]::Round($Position, 2) })
        Duration = $Duration; Completed = [bool]$Completed
        Length = "$($File.Length)"; Modified = "$($File.LastWriteTimeUtc.Ticks)"
        LastPlayedUtc = $(if ($KeepLastPlayed) { $before.LastPlayedUtc } else { [datetime]::UtcNow.Ticks })
    }
    try { Write-AtomicJson -Path $History.Path -Value $History.Records }
    catch {
        if ($null -eq $before) { $History.Records.Remove($path) }
        else { $History.Records[$path] = $before }
        throw
    }
}

Export-ModuleMember -Function Open-PlaybackHistory, Get-PlaybackHistoryRecord, Get-PlaybackHistoryResume,
    Get-PlaybackHistoryEntries, Test-PlaybackHistoryCompleted, Test-WatchedThreshold, Remove-PlaybackHistoryRecords,
    Save-PlaybackHistoryRecord
