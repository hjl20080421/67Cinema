$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$root = Join-Path ([IO.Path]::GetTempPath()) ('67Cinema-launch-test-' + [guid]::NewGuid().ToString('N'))
$fixture = Join-Path $root 'fixture'
$payload = Join-Path $fixture '67Cinema-Windows'
$marker = Join-Path $root 'started.txt'
$zip = Join-Path $root '67Cinema-Windows-x64-Offline-v0.0.0.zip'
foreach ($directory in $payload,(Join-Path $payload 'app'),(Join-Path $payload 'dependencies')) {
    [void][IO.Directory]::CreateDirectory($directory)
}
foreach ($item in 'Install-67CinemaFiles.ps1','app\version.txt','dependencies\mpv.7z','dependencies\aria2.zip','dependencies\python.zip') {
    [IO.File]::WriteAllText((Join-Path $payload $item), 'fixture')
}
[IO.File]::WriteAllText((Join-Path $payload 'Setup-67Cinema.ps1'),
    '[IO.File]::WriteAllText($env:CINEMA_LAUNCH_TEST_MARKER, $PSScriptRoot)')
[IO.Compression.ZipFile]::CreateFromDirectory($fixture, $zip)
[IO.File]::WriteAllText((Join-Path $root '67Cinema-Windows-x64-Offline-v0.0.0-SHA256.txt'),
    ((Get-FileHash -LiteralPath $zip).Hash + '  ' + [IO.Path]::GetFileName($zip)))
$build = Join-Path (Split-Path $PSScriptRoot -Parent) 'setup\build-exe.ps1'
$exe = & $build -ReleaseZip $zip
$env:CINEMA_LAUNCH_TEST_MARKER = $marker
try {
    $process = Start-Process -FilePath $exe -Wait -PassThru -WindowStyle Hidden
    try { if ($process.ExitCode) { throw 'Double-click entry failed to start its embedded setup script.' } }
    finally { $process.Dispose() }
    $launchedFrom = [IO.File]::ReadAllText($marker)
    if (-not $launchedFrom.EndsWith('\67Cinema-Windows') -or (Test-Path -LiteralPath $launchedFrom)) {
        throw 'The setup script did not run from temporary extraction or left temporary files.'
    }
} finally { Remove-Item Env:\CINEMA_LAUNCH_TEST_MARKER -ErrorAction SilentlyContinue }
'PASS executable normal startup runs the embedded setup script and removes its temporary data.'
