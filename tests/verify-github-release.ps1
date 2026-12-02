param(
    [ValidatePattern('^v\d+\.\d+\.\d+$')][string]$PublishedTag,
    [string]$CandidateZip,
    [string]$CandidateSetup,
    [switch]$ExpectBundledTmdb,
    [switch]$ExpectPlayerUpgrade,
    [switch]$ExpectFoundationSignature
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
if ([bool]$PublishedTag -eq [bool]$CandidateZip) { throw 'Choose a published release tag or a local candidate ZIP.' }
if ($ExpectFoundationSignature -and -not ($PublishedTag -or $CandidateSetup)) { throw 'A signed EXE is required.' }
$work = Join-Path ([IO.Path]::GetTempPath()) ('67Cinema-github-test-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($work)
$base = 'https://github.com/hjl20080421/67Cinema/releases/download'

function Receive-Asset([String]$Tag, [String]$Name) {
    $path = Join-Path $work $Name
    Invoke-WebRequest -Uri "$base/$Tag/$Name" -UseBasicParsing -TimeoutSec 150 -OutFile $path
    return $path
}

try {
    $legacy = Receive-Asset 'v0.1.0' '67Cinema-Windows-Setup-Shared-TMDB.zip'
    if ((Get-FileHash -LiteralPath $legacy).Hash -ne 'A50AAE679B7A9873D41FD93685C13AB5B682DA6F817A91ADBD8B0318A26FD9F2') {
        throw 'The published legacy test fixture differs from the expected ZIP.'
    }
    'PASS downloaded and verified the published legacy installer.'

    if ($PublishedTag) {
        $offlineName = "67Cinema-Windows-x64-Offline-$PublishedTag"
        $setupName = "67Cinema-Windows-x64-Setup-$PublishedTag"
        $CandidateZip = Receive-Asset $PublishedTag ($offlineName + '.zip')
        $null = Receive-Asset $PublishedTag ($offlineName + '-SHA256.txt')
        $CandidateSetup = Receive-Asset $PublishedTag ($setupName + '.exe')
        $setupHash = Receive-Asset $PublishedTag ($setupName + '-SHA256.txt')
        if (([IO.File]::ReadAllText($setupHash) -split '\s+')[0] -ne (Get-FileHash -LiteralPath $CandidateSetup).Hash) {
            throw 'The published signed installer checksum does not match.'
        }
    }
    if ($PublishedTag -or $ExpectFoundationSignature) {
        $signature = Get-AuthenticodeSignature -LiteralPath $CandidateSetup
        if ($signature.Status -ne 'Valid' -or -not $signature.TimeStamperCertificate) {
            throw 'The installer does not have a trusted, timestamped signature.'
        }
        if ($ExpectFoundationSignature -and
            $signature.SignerCertificate.GetNameInfo([Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false) -ne 'SignPath Foundation') {
            throw 'The installer signer is not SignPath Foundation.'
        }
        'PASS the EXE has a trusted Authenticode signature and timestamp.'
    }
    if ($CandidateSetup) {
        $setup = (Resolve-Path -LiteralPath $CandidateSetup).ProviderPath
        $payloadHash = (Get-FileHash -LiteralPath $CandidateZip).Hash
        $probe = Start-Process -FilePath $setup -ArgumentList @('--verify-payload',$payloadHash) -Wait -WindowStyle Hidden -PassThru
        try { if ($probe.ExitCode -ne 0) { throw 'The executable installer failed its embedded payload check.' } }
        finally { $probe.Dispose() }
    }
    & (Join-Path $PSScriptRoot 'verify.ps1') -ReleaseZip $CandidateZip -LegacyZip $legacy -ExpectBundledTmdb:$ExpectBundledTmdb -ExpectPlayerUpgrade:$ExpectPlayerUpgrade
    'PASS candidate installation and in-place upgrade from the GitHub legacy release.'
} finally {
    if ([IO.Directory]::Exists($work)) {
        foreach ($file in Get-ChildItem -LiteralPath $work -File) { [IO.File]::Delete($file.FullName) }
        [IO.Directory]::Delete($work)
    }
}
