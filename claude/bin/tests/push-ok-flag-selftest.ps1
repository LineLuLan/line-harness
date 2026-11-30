# Exercise the prompt hook in Windows PowerShell with a disposable approval flag.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\..')).ProviderPath
$hook = Join-Path $repoRoot 'claude\hooks\push-ok-flag.ps1'
$testDir = Join-Path $repoRoot '.tmp-push-ok-test'
$stateDir = Join-Path $testDir 'state'
$flag = Join-Path $stateDir 'allow-push-once'
$utf8 = [Text.UTF8Encoding]::new($false, $true)
$approvalLine = '\A\[PUSH OK\] Line approved exactly one git push; flag set at (?:[01]\d|2[0-3]):[0-5]\d\. Never create this flag yourself\.\r?\n\z'
$failures = 0

function Invoke-Hook([string]$Json) {
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = 'powershell.exe'
    $start.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "{0}"' -f $hook
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.EnvironmentVariables['PUSH_OK_FLAG'] = $flag
    $start.EnvironmentVariables['USERPROFILE'] = $testDir
    $child = [Diagnostics.Process]::Start($start)
    try {
        $stdout = $child.StandardOutput.ReadToEndAsync()
        $stderr = $child.StandardError.ReadToEndAsync()
        $bytes = $utf8.GetBytes($Json)
        $child.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
        $child.StandardInput.BaseStream.Close()
        $child.WaitForExit()
        if ($child.ExitCode -ne 0 -or $stderr.Result.Length -ne 0) {
            throw ('child exit {0}, stderr {1}' -f $child.ExitCode, $stderr.Result)
        }
        return $stdout.Result
    }
    finally { $child.Dispose() }
}

function Test-Case([string]$Name, [scriptblock]$Check) {
    try {
        & $Check
        Write-Output "PASS $Name"
    }
    catch {
        $script:failures++
        Write-Output "FAIL $Name ($($_.Exception.Message))"
    }
}

function Assert-Approval([string]$OutputText) {
    if ($OutputText -cnotmatch $approvalLine) { throw "unexpected stdout [$OutputText]" }
    if (-not [IO.File]::Exists($flag)) { throw 'missing flag' }
    if ((Get-Item -LiteralPath $flag).Length -ne 0) { throw 'flag is not empty' }
}

if (-not [IO.File]::Exists($hook)) { Write-Output 'FAIL missing hook'; exit 1 }
$ownsTestDir = $false
try {
    # Refuse an existing directory so cleanup only removes this run's files.
    [void](New-Item -ItemType Directory -Path $testDir)
    $ownsTestDir = $true
    foreach ($case in @(
        @('hello', '{"prompt":"hello"}'),
        @('mid-sentence', '{"prompt":"do not push ok"}'),
        @('word boundary', '{"prompt":"pushokay"}'),
        @('empty prompt', '{"prompt":""}'),
        @('invalid JSON', '{'),
        @('missing prompt', '{}')
    )) {
        Test-Case $case[0] {
            $outputText = Invoke-Hook $case[1]
            if ($outputText.Length -ne 0) { throw "unexpected stdout [$outputText]" }
            # Host PowerShell itself creates AppData\ and Microsoft\ under a redirected USERPROFILE; only the state folder is hook state.
            if (Test-Path -LiteralPath $stateDir) { throw 'created test state' }
        }
    }

    # Compose the accent explicitly because Windows PowerShell reads BOM-less scripts as ANSI.
    $vietnamese = 'Push ok nh' + [char]0x00E9
    foreach ($promptText in @('push ok', 'Push OK', 'push-ok', '/push-ok', '/push-ok push line-harness', '  push ok cho repo', $vietnamese)) {
        Test-Case "trigger [$promptText]" {
            if ([IO.File]::Exists($flag)) { [IO.File]::Delete($flag) }
            $payload = @{ prompt = $promptText } | ConvertTo-Json -Compress
            Assert-Approval (Invoke-Hook $payload)
        }
    }
    Test-Case 'refresh existing empty flag' {
        $oldTime = [DateTime]::UtcNow.AddHours(-1)
        [IO.File]::SetLastWriteTimeUtc($flag, $oldTime)
        Assert-Approval (Invoke-Hook '{"prompt":"push ok"}')
        if ([IO.File]::GetLastWriteTimeUtc($flag) -le $oldTime.AddMinutes(1)) { throw 'stale timestamp' }
        if (@(Get-ChildItem -LiteralPath $stateDir -Force).Count -ne 1) { throw 'duplicate flag' }
    }
    Test-Case 'blocked flag path' {
        $flag = Join-Path $flag 'blocked'
        $outputText = Invoke-Hook '{"prompt":"push ok"}'
        if ($outputText.Length -ne 0) { throw "unexpected stdout [$outputText]" }
        if ([IO.File]::Exists($flag)) { throw 'created flag at blocked path' }
    }
}
catch {
    $failures++
    Write-Output "FAIL setup ($($_.Exception.Message))"
}
finally {
    if ($ownsTestDir -and (Resolve-Path -LiteralPath $testDir).ProviderPath -eq (Join-Path $repoRoot '.tmp-push-ok-test')) {
        Remove-Item -LiteralPath $testDir -Recurse -Force
    }
}
if ($failures) { exit 1 }
exit 0
