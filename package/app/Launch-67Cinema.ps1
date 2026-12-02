$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
try {
    if (-not [IO.File]::Exists((Join-Path $PSScriptRoot 'config.json'))) {
        throw '请从解压目录运行 Setup-67Cinema.cmd / Run Setup-67Cinema.cmd from the extracted folder.'
    }
    & (Join-Path $PSScriptRoot '看片神器.ps1')
} catch {
    [void][Windows.MessageBox]::Show($_.Exception.Message, '67影院 / 67 Cinema', 'OK', 'Error')
    exit 1
}
