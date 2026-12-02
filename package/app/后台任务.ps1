function Start-UiWorker {
    param([string]$Body, [hashtable]$Arguments)

    $worker = [PowerShell]::Create()
    try {
        [void]$worker.AddScript($Body)
        foreach ($name in $Arguments.Keys) { [void]$worker.AddParameter($name, $Arguments[$name]) }
        return @{ PS = $worker; Handle = $worker.BeginInvoke() }
    } catch {
        $worker.Dispose()
        throw
    }
}

function Receive-UiWorker {
    param($Worker)

    try {
        $outputItems = @($Worker.PS.EndInvoke($Worker.Handle))
        if ($Worker.PS.Streams.Error.Count) { throw $Worker.PS.Streams.Error[0].Exception }
        return $outputItems
    } finally {
        $Worker.PS.Dispose()
    }
}

function Get-UiErrorMessage {
    param([Exception]$Exception)

    while ($Exception.InnerException -and $Exception -is [System.Management.Automation.MethodInvocationException]) {
        $Exception = $Exception.InnerException
    }
    return $Exception.Message
}

function Start-LoggedScript {
    param([string]$Path, [hashtable]$Arguments)

    # 把参数当作数据传进子进程，片名和路径不经过 cmd.exe。
    $payload = @{ scriptPath = $Path; arguments = $Arguments } | ConvertTo-Json -Compress -Depth 8
    $payloadBase64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($payload))
    $bootstrap = @'
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$jobData = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__PAYLOAD__')) | ConvertFrom-Json
$scriptArgs = @{}
foreach ($property in $jobData.arguments.PSObject.Properties) { $scriptArgs[$property.Name] = $property.Value }
try {
    & $jobData.scriptPath @scriptArgs *>&1 | ForEach-Object { [Console]::WriteLine($_.ToString()) }
    exit 0
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
'@
    $command = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($bootstrap.Replace('__PAYLOAD__', $payloadBase64)))
    $logBase = Join-Path $env:TEMP ('kpsq-' + [guid]::NewGuid().ToString('N'))
    $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $process = Start-Process -FilePath $exe -ArgumentList @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $command) `
        -RedirectStandardOutput ($logBase + '.out') -RedirectStandardError ($logBase + '.err') -WindowStyle Hidden -PassThru
    $null = $process.Handle
    return @{ Proc = $process; Out = $logBase + '.out'; Err = $logBase + '.err'; PosO = 0; PosE = 0 }
}

function Close-LoggedScript {
    param($Job)
    $Job.Proc.Dispose()
    Remove-Item -LiteralPath $Job.Out, $Job.Err -Force -ErrorAction SilentlyContinue
}

function Get-LoggedScriptText {
    param([string]$Path, [switch]$Final)

    if (-not $Path -or -not [IO.File]::Exists($Path)) { return '' }
    try {
        $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        $reader = $null
        try {
            $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8)
            $text = $reader.ReadToEnd()
        } finally {
            if ($reader) { $reader.Dispose() } else { $stream.Dispose() }
        }
        if ($Final) { return $text }
        # 等写入方提交完整一行，避免拆开 UTF-8 字符或提前读到任务结果。
        return $text.Substring(0, $text.LastIndexOf("`n") + 1)
    } catch [IO.IOException] { return '' }
}
