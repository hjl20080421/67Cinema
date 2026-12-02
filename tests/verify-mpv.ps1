param([Parameter(Mandatory)][string]$PlayerArchive)

$ErrorActionPreference = 'Stop'
$archive = (Resolve-Path -LiteralPath $PlayerArchive).ProviderPath
$tempRoot = (Resolve-Path -LiteralPath ([IO.Path]::GetTempPath())).ProviderPath.TrimEnd('\')
$temp = Join-Path $tempRoot ('67Cinema-mpv-test-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($temp)
try {
    & tar.exe -xf $archive -C $temp
    if ($LASTEXITCODE) { throw 'The checked player archive could not be extracted.' }
    $player = Join-Path $temp 'mpv.com'
    if (-not [IO.File]::Exists((Join-Path $temp 'mpv.exe')) -or
        -not [IO.Directory]::Exists((Join-Path $temp 'licenses')) -or
        @(Get-ChildItem -LiteralPath $temp -Filter 'd3dcompiler*.dll').Count) {
        throw 'The player bundle has an unexpected runtime or missing licenses.'
    }
    $contexts = & $player --no-config --gpu-context=help
    if ($LASTEXITCODE -or -not ($contexts -match '\bd3d11\b')) { throw 'The player lacks the D3D11 video context.' }

    $video = Join-Path $temp 'fixture.y4m'
    $stream = [IO.File]::Create($video)
    try {
        $header = [Text.Encoding]::ASCII.GetBytes("YUV4MPEG2 W16 H16 F25:1 Ip A1:1 C420jpeg`n")
        $frame = [Text.Encoding]::ASCII.GetBytes("FRAME`n")
        $pixels = [byte[]]::new(384)
        $stream.Write($header, 0, $header.Length)
        for ($n = 0; $n -lt 25; $n++) {
            $stream.Write($frame, 0, $frame.Length)
            $stream.Write($pixels, 0, $pixels.Length)
        }
    } finally { $stream.Dispose() }
    $lua = Join-Path $temp 'verify.lua'
    [IO.File]::WriteAllText($lua, 'mp.register_event("file-loaded", function() mp.msg.info("CINEMA_LUA_PLAYBACK_OK") end)')
    $result = & $player --no-config --load-scripts=no --terminal=yes --vo=null --ao=null "--script=$lua" $video
    if ($LASTEXITCODE -or -not ($result -match 'CINEMA_LUA_PLAYBACK_OK')) {
        throw 'The Windows player could not decode the test video and run its Lua callback.'
    }
    'PASS bundled Windows player decodes a local video and runs Lua, with D3D11 available.'
} finally {
    $resolved = (Resolve-Path -LiteralPath $temp).ProviderPath
    if ([IO.Path]::GetDirectoryName($resolved) -eq $tempRoot) { [IO.Directory]::Delete($resolved, $true) }
}
