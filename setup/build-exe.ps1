param(
    [Parameter(Mandatory)][string]$ReleaseZip,
    [string]$OutputDirectory,
    [string]$SignTool,
    [ValidatePattern('^[0-9a-fA-F]{40}$')][string]$CertificateThumbprint
)

$ErrorActionPreference = 'Stop'
$zip = (Resolve-Path -LiteralPath $ReleaseZip).ProviderPath
$name = [IO.Path]::GetFileNameWithoutExtension($zip)
if ($name -notmatch '^67Cinema-Windows-x64-Offline-v(\d+\.\d+\.\d+)$') { throw 'Unexpected installer ZIP name.' }
$version = $Matches[1]
$checksum = [IO.Path]::Combine([IO.Path]::GetDirectoryName($zip), $name + '-SHA256.txt')
$payloadHash = (Get-FileHash -LiteralPath $zip).Hash
if (([IO.File]::ReadAllText($checksum) -split '\s+')[0] -ne $payloadHash) {
    throw 'Installer ZIP checksum mismatch.'
}
if (-not $OutputDirectory) { $OutputDirectory = [IO.Path]::GetDirectoryName($zip) }
[void][IO.Directory]::CreateDirectory($OutputDirectory)
$output = (Resolve-Path -LiteralPath $OutputDirectory).ProviderPath

$compiler = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not [IO.File]::Exists($compiler)) { throw '.NET Framework C# compiler not found.' }
if ($CertificateThumbprint -and -not $SignTool) { throw 'Pass the installed Windows SDK SignTool path.' }
$targetName = "67Cinema-Windows-x64-Setup-v$version"
if (-not $CertificateThumbprint) { $targetName += '-UNSIGNED' }
$target = Join-Path $output ($targetName + '.exe')
$stage = Join-Path $output ('.setup-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($stage)
$versionFile = Join-Path $stage 'Version.cs'
$exe = Join-Path $stage ($targetName + '.exe')
try {
    $versionSource = @"
using System.Reflection;
[assembly: AssemblyTitle("67 Cinema Setup")]
[assembly: AssemblyProduct("67 Cinema")]
[assembly: AssemblyDescription("67 Cinema offline setup")]
[assembly: AssemblyVersion("$version.0")]
[assembly: AssemblyFileVersion("$version.0")]
"@
    [IO.File]::WriteAllText($versionFile, $versionSource)
    $icon = Join-Path (Split-Path $PSScriptRoot -Parent) 'package\app\品牌67-金色.ico'
    & $compiler /nologo /target:winexe /platform:x64 /optimize+ /codepage:65001 "/out:$exe" "/win32icon:$icon" `
        "/win32manifest:$(Join-Path $PSScriptRoot 'as-invoker.manifest')" "/resource:$zip,67CinemaOffline.zip" `
        /reference:System.Windows.Forms.dll /reference:System.IO.Compression.dll /reference:System.IO.Compression.FileSystem.dll `
        (Join-Path $PSScriptRoot 'SetupLauncher.cs') $versionFile
    if ($LASTEXITCODE) { throw 'Could not build the setup launcher.' }
    $probe = Start-Process -FilePath $exe -ArgumentList @('--verify-payload', $payloadHash) -WindowStyle Hidden -PassThru -Wait
    try { if ($probe.ExitCode -ne 0) { throw 'The built installer could not extract its embedded payload.' } }
    finally { $probe.Dispose() }
    if ($CertificateThumbprint) {
        $signer = (Resolve-Path -LiteralPath $SignTool).ProviderPath
        & $signer sign /sha1 $CertificateThumbprint /fd SHA256 /tr 'https://timestamp.digicert.com' /td SHA256 $exe
        if ($LASTEXITCODE) { throw 'Code signing failed.' }
        & $signer verify /pa /tw $exe
        if ($LASTEXITCODE) { throw 'Windows signature or timestamp verification failed.' }
        $signature = Get-AuthenticodeSignature -LiteralPath $exe
        if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Thumbprint -ne $CertificateThumbprint -or
            -not $signature.TimeStamperCertificate) { throw 'Unexpected signer or missing timestamp.' }
    }
    for ($attempt = 1; ; $attempt++) {
        try {
            if ([IO.File]::Exists($target)) { [IO.File]::Replace($exe, $target, [NullString]::Value) }
            else { [IO.File]::Move($exe, $target) }
            break
        } catch [IO.IOException] {
            if ($attempt -ge 6) { throw }
            Start-Sleep -Milliseconds 300
        }
    }
    [IO.File]::WriteAllText((Join-Path $output ($targetName + '-SHA256.txt')),
        ((Get-FileHash -LiteralPath $target).Hash.ToLowerInvariant() + '  ' + [IO.Path]::GetFileName($target) + "`n"))
    $target
} finally {
    [IO.File]::Delete($versionFile)
    [IO.File]::Delete($exe)
    [IO.Directory]::Delete($stage)
}
