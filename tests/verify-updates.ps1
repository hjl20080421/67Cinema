$ErrorActionPreference = 'Stop'
$app = Join-Path (Split-Path $PSScriptRoot -Parent) 'package\app'
. (Join-Path $app '桌面版本.ps1')

$assets = Get-DesktopReleaseAssets 'v0.1.2'
if ($assets.Archive -ne 'https://github.com/hjl20080421/67Cinema/releases/download/v0.1.2/67Cinema-Windows-x64-Offline-v0.1.2.zip' -or
    -not $assets.Checksum.EndsWith('Offline-v0.1.2-SHA256.txt')) { throw 'Unexpected asset URLs' }

$script:data = [Text.Encoding]::ASCII.GetBytes('test archive payload')
$sha = [Security.Cryptography.SHA256]::Create()
try { $script:hash = [BitConverter]::ToString($sha.ComputeHash($script:data)).Replace('-','') }
finally { $sha.Dispose() }

function Open-DesktopReleaseResponse([uri]$Uri, [Threading.CancellationToken]$Cancellation) {
    $Cancellation.ThrowIfCancellationRequested()
    $content = $script:data
    if ($Uri.AbsolutePath.EndsWith('-SHA256.txt')) {
        $content = [Text.Encoding]::ASCII.GetBytes("$script:hash  $($assets.FileName)`n")
    }
    if ($script:cancelOnArchive -and $Uri.AbsolutePath.EndsWith('.zip')) { $source.Cancel() }
    $response = [pscustomobject]@{ ContentLength = $content.Length; Stream = [IO.MemoryStream]::new($content) }
    $response | Add-Member ScriptMethod GetResponseStream { return $this.Stream }
    $response | Add-Member ScriptMethod Dispose { $this.Stream.Dispose() }
    return $response
}

$folder = Join-Path ([IO.Path]::GetTempPath()) ('67Cinema-download-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($folder)
$target = Join-Path $folder $assets.FileName
foreach ($case in 'success', 'checksum', 'cancel', 'keep-existing') {
    $source = [Threading.CancellationTokenSource]::new()
    try {
        $transfer = @{Cancellation = $source; Total = -1L; Received = 0L; Verifying = $false}
        if ($case -eq 'checksum') { $script:hash = '0' * 64 }
        if ($case -eq 'cancel') { $script:cancelOnArchive = $true }
        if ($case -eq 'keep-existing') {
            $script:hash = $correctHash
            [IO.File]::WriteAllText($target, 'keep this file')
        }
        $errorCaught = $null
        try { Save-DesktopRelease -Tag 'v0.1.2' -Destination $target -Transfer $transfer }
        catch { $errorCaught = $_.Exception.GetBaseException() }
        switch ($case) {
            'success' {
                if ($errorCaught -or $transfer.Received -ne $script:data.Length -or
                    (Get-FileHash -LiteralPath $target).Hash -ne $script:hash) { throw 'Successful download was not committed' }
                $correctHash = $script:hash
            }
            'checksum' {
                if ($errorCaught.Data['ReleaseDownload'] -ne 'checksum' -or [IO.File]::Exists($target)) { throw 'Corrupt download was kept' }
            }
            'cancel' {
                if ($errorCaught -isnot [OperationCanceledException] -or [IO.File]::Exists($target)) { throw 'Canceled download was kept' }
            }
            'keep-existing' {
                if (-not $errorCaught -or [IO.File]::ReadAllText($target) -ne 'keep this file') { throw 'Existing file was overwritten' }
            }
        }
        if (Get-ChildItem -LiteralPath $folder -Filter '*.part') { throw 'Left a partial download' }
    } finally {
        $source.Dispose()
        $script:cancelOnArchive = $false
        [IO.File]::Delete($target)
    }
}
[IO.Directory]::Delete($folder)
'PASS ordered release assets, verified download, checksum error, cancellation, and existing file protection.'
