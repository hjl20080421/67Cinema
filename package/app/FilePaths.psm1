function Find-DesktopExecutable {
    param([string]$Name, [string]$Configured, [string]$ToolFolder, [string[]]$Fallback)

    $localCopy = Join-Path $PSScriptRoot ("tools\{0}\{1}" -f $ToolFolder, $Name)
    foreach ($candidate in (@($Configured, $localCopy) + @($Fallback))) {
        if ($candidate -and [IO.File]::Exists($candidate)) { return $candidate }
    }
    $command = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue |
        Where-Object { $Name -ne 'python.exe' -or $_.Source -notlike '*\Microsoft\WindowsApps\*' } | Select-Object -First 1
    if ($command) { return $command.Source }
}

function Resolve-DownloadPath {
    param([string]$Root, [string]$Path)

    if ([string]::IsNullOrWhiteSpace($Root) -or $Path -notmatch '^(?:[a-z]:[\\/]|[\\/]{2}[^\\/])') {
        throw '任务文件路径必须是绝对路径'
    }
    $rootPrefix = [IO.Path]::GetFullPath($Root).TrimEnd('\', '/') + '\'
    $fullPath = [IO.Path]::GetFullPath($Path)
    if (-not $fullPath.StartsWith($rootPrefix, [StringComparison]::OrdinalIgnoreCase) -or
        $fullPath.Length -le $rootPrefix.Length -or $fullPath.Substring($rootPrefix.Length) -match '[:*?]') {
        throw "路径不在允许的目录内：$Path"
    }
    $current = $fullPath
    while ($current) {
        try {
            if ([IO.File]::GetAttributes($current) -band [IO.FileAttributes]::ReparsePoint) {
                throw "拒绝操作链接或重解析点：$current"
            }
        } catch [IO.FileNotFoundException] {
        } catch [IO.DirectoryNotFoundException] {
        }
        $current = [IO.Path]::GetDirectoryName($current)
    }
    return $fullPath
}

function Remove-EmptyMediaFolders {
    param([string]$Root, [string[]]$Paths)

    $rootPath = [IO.Path]::GetFullPath($Root).TrimEnd('\', '/')
    foreach ($path in $Paths) {
        $folder = [IO.Path]::GetDirectoryName($path)
        while ($folder -and $folder.TrimEnd('\') -ne $rootPath) {
            [void](Resolve-DownloadPath -Root $Root -Path $folder)
            if ([IO.Directory]::Exists($folder)) {
                if (@(Get-ChildItem -LiteralPath $folder -Force -ErrorAction Stop).Count -gt 0) { break }
                try { [IO.Directory]::Delete($folder, $false) } catch [IO.IOException] { break }
            }
            $folder = [IO.Path]::GetDirectoryName($folder)
        }
    }
}

Export-ModuleMember -Function Find-DesktopExecutable, Resolve-DownloadPath, Remove-EmptyMediaFolders
