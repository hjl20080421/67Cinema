function New-CinemaSettings {
    param([Parameter(Mandatory)][string]$ApplicationDirectory)

    [pscustomobject]@{
        config_version  = 1
        tmdb_api_key    = ''
        tmdb_read_token = ''
        tmdb_relay_url  = ''
        use_packaged_tmdb = $true
        subdl_api_key   = ''
        deepseek_api_key = ''
        quality         = '1080p'
        min_seeders     = 3
        allow_hdtv      = $false
        require_subs    = $false
        single_season_only = $true
        sub_quality     = 'normal'
        library_root    = $ApplicationDirectory
        download_dir    = (Join-Path $ApplicationDirectory 'Downloads')
        previous_download_dirs = @()
        linked_library_folders = @()
        aria2_session_dir = ''
        aria2c          = ''
        mpv_exe         = ''
        aria2_rpc_secret = ''
        python          = ''
        max_results     = 8
        auto_subtitle   = $true
        subhd_cookie    = ''
        subhd_cookie_date = ''
        aria2_rpc_port  = 6800
    }
}

function Read-CinemaSettings {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$ApplicationDirectory, [switch]$UseDefaults)

    $defaults = New-CinemaSettings -ApplicationDirectory $ApplicationDirectory
    if ($UseDefaults -or -not [IO.File]::Exists($Path)) { return $defaults }
    try {
        $config = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($config -isnot [pscustomobject]) { throw '配置必须是 JSON 对象' }
    } catch {
        throw "无法读取配置文件：$Path"
    }
    foreach ($property in $defaults.PSObject.Properties) {
        if ($null -eq $config.PSObject.Properties[$property.Name]) {
            $config | Add-Member -NotePropertyName $property.Name -NotePropertyValue $property.Value
        }
    }
    return $config
}

function Write-AtomicJson {
    param([string]$Path, $Value)

    $temp = $Path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        [IO.File]::WriteAllText($temp, ($Value | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temp, $Path, [NullString]::Value) }
        else { [IO.File]::Move($temp, $Path) }
    } finally {
        if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
    }
}

Export-ModuleMember -Function New-CinemaSettings, Read-CinemaSettings, Write-AtomicJson
