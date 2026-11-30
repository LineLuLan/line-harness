# Intent: test the real hook with UTF-8 stdin and isolated state. Status: active.
# Next: none. Blockers: none. Confidence: exact stdout and persisted timestamps.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$claudeDir = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$hook = Join-Path $claudeDir 'hooks\bao-codex-mode.ps1'
$fixtureRoot = Join-Path $env:TEMP ('bao-codex-mode-selftest-' + [guid]::NewGuid().ToString('N'))
$savedState = $env:BAO_CODEX_STATE
$savedNow = $env:BAO_CODEX_NOW
$savedProfile = $env:USERPROFILE
$processes = [Collections.Generic.List[Diagnostics.Process]]::new()
$maxHookMs = 0

function Assert-True($condition, $label, $details = '') {
    if (-not $condition) { throw "FAIL: $label$details" }
    [Console]::Out.WriteLine("PASS: $label")
}

function Start-Hook {
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = 'powershell'
    $start.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $hook + '"'
    $start.UseShellExecute = $false
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.CreateNoWindow = $true
    $process = [Diagnostics.Process]::Start($start)
    $processes.Add($process)
    return $process
}

function Send-HookInput($process, [string]$inputJson) {
    $bytes = [Text.Encoding]::UTF8.GetBytes($inputJson)
    $process.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
    $process.StandardInput.Close()
}

function Assert-HookResult($process, $label, $expected) {
    if ($expected.Length -gt 0) { $expected += [Environment]::NewLine }
    if (-not $process.WaitForExit(5000)) { throw "FAIL: $label child did not exit" }
    $stderr = $process.StandardError.ReadToEnd()
    $stdout = $process.StandardOutput.ReadToEnd()
    $elapsedMs = ($process.ExitTime - $process.StartTime).TotalMilliseconds
    $script:maxHookMs = [Math]::Max($script:maxHookMs, $elapsedMs)
    $duration = [Math]::Round($elapsedMs, 1)
    $passed = $process.ExitCode -eq 0 -and $stdout -ceq $expected -and $stderr.Length -eq 0 -and $elapsedMs -lt 1000
    $details = "`nExit code: $($process.ExitCode)`nExpected stdout: <$expected>`nActual stdout: <$stdout>`nStderr: <$stderr>"
    Assert-True $passed "$label (exit 0, exact stdout, silent stderr, $duration ms)" $details
}

function Assert-Hook($label, $expected, $inputJson = '{"session_id":"t1","prompt":"hello"}') {
    $process = Start-Hook
    Send-HookInput $process $inputJson
    Assert-HookResult $process $label $expected
}

function Assert-State($label, $startedAt, $expiresAt) {
    $state = $json.DeserializeObject([IO.File]::ReadAllText($statePath))
    Assert-True ($state['startedAt'] -ceq $startedAt -and $state['expiresAt'] -ceq $expiresAt) "$label state timestamps"
}

try {
    [void][Reflection.Assembly]::LoadWithPartialName('System.Web.Extensions')
    $json = [System.Web.Script.Serialization.JavaScriptSerializer]::new()
    $statePath = Join-Path $fixtureRoot '.claude\state\bao-codex.json'
    $env:BAO_CODEX_STATE = $statePath
    $env:BAO_CODEX_NOW = '2026-11-30T08:15:00.0000000+07:00'
    $on = "[BAO CODEX ON until {0}] Line turned on Bao Codex mode. Follow the 'Bao Codex mode' section of CLAUDE.md until it ends."
    $reminder = "[BAO CODEX ON until {0}] Follow the 'Bao Codex mode' section of CLAUDE.md."
    $off = '[BAO CODEX OFF] Line turned off Bao Codex mode. Normal routing applies.'
    $expired = '[BAO CODEX OFF] The mode expired at 2026-12-01 10:30. Normal routing applies.'
    $bao = 'b' + [char]0x00E0 + 'o'
    $onInput = '{"session_id":"t1","prompt":"B' + [char]0x00E0 + 'o Codex"}'
    $refreshInput = $json.Serialize(@{ session_id = 't1'; prompt = 'B' + [char]0x00C0 + 'O CODEX, l' + [char]0x00E0 + 'm task X' })
    $offInput = $json.Serialize(@{ session_id = 't1'; prompt = 't' + [char]0x1EAF + 't ' + $bao + ' codex' })
    $dungInput = $json.Serialize(@{ session_id = 't1'; prompt = ([string][char]0x0110) + [char]0x1EEA + 'NG BAO CODEX' })
    $embeddedInput = $json.Serialize(@{ session_id = 't1'; prompt = 't' + [char]0x00F4 + 'i h' + [char]0x1ECF + 'i v' + [char]0x1EC1 + ' ' + $bao + ' codex' })
    $combiningMark = [char]::ConvertFromUtf32(0x1D167)
    $spacedInput = $json.Serialize(@{ session_id = 't1'; prompt = '! b' + $combiningMark + [char]0x00E0 + "o `t codex" })

    Assert-Hook 'no state' ''
    Assert-Hook 'embedded phrase' '' $embeddedInput
    Assert-True (-not [IO.File]::Exists($statePath)) 'embedded phrase creates no state'
    Assert-Hook 'Vietnamese ON' ($on -f '2026-12-01 08:15') $onInput
    Assert-State 'initial ON' $env:BAO_CODEX_NOW '2026-12-01T08:15:00.0000000+07:00'
    $env:BAO_CODEX_NOW = '2026-11-30T10:30:00.0000000+07:00'
    Assert-Hook 'uppercase Vietnamese ON with trailing text' ($on -f '2026-12-01 10:30') $refreshInput
    Assert-State 'repeat ON refreshes' $env:BAO_CODEX_NOW '2026-12-01T10:30:00.0000000+07:00'

    $env:BAO_CODEX_NOW = '2026-12-01T01:00:00.0000000-02:00'
    Assert-Hook 'active reminder in stored offset' ($reminder -f '2026-12-01 10:30')
    Assert-Hook 'missing prompt with active state' '' '{"session_id":"t1"}'
    Assert-Hook 'non-string prompt with active state' '' '{"prompt":123}'
    Assert-Hook 'bad JSON with active state' '' 'not json'
    $locked = [IO.File]::Open($statePath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::None)
    try { Assert-Hook 'locked state' '' }
    finally { $locked.Dispose() }
    Assert-Hook 'Vietnamese OFF' $off $offInput
    Assert-True (-not [IO.File]::Exists($statePath)) 'Vietnamese OFF removes state'

    $env:BAO_CODEX_NOW = '2026-11-30T10:30:00.0000000+07:00'
    Assert-Hook 'unaccented ON' ($on -f '2026-12-01 10:30') '{"prompt":"Bao Codex"}'
    Assert-Hook 'uppercase Vietnamese OFF with stroke D' $off $dungInput
    Assert-True (-not [IO.File]::Exists($statePath)) 'uppercase Vietnamese OFF removes state'
    Assert-Hook 'ON with punctuation, a supplementary mark, and a whitespace run' ($on -f '2026-12-01 10:30') $spacedInput
    Assert-Hook 'trailing OFF takes precedence over ON' $off '{"prompt":"bao codex off"}'
    Assert-True (-not [IO.File]::Exists($statePath)) 'trailing OFF removes state'
    Assert-Hook 'OFF with no state' $off '{"prompt":"off bao codex"}'
    Assert-Hook 'ON before expiry check' ($on -f '2026-12-01 10:30') '{"prompt":"Bao Codex"}'
    $env:BAO_CODEX_NOW = '2026-12-01T03:30:00.0000000+00:00'
    Assert-Hook 'expires at the boundary in stored offset' $expired
    Assert-True (-not [IO.File]::Exists($statePath)) 'expiry removes state'
    Assert-Hook 'after expiry' ''

    [IO.File]::WriteAllText($statePath, 'not json')
    Assert-Hook 'corrupt state' ''
    [IO.File]::WriteAllText($statePath, '{"expiresAt":"2026-12-01T10:30:00.0000000+07:00"}')
    Assert-Hook 'missing state timestamp' ''
    [IO.File]::Delete($statePath)

    $env:BAO_CODEX_NOW = '2026-11-30T11:00:00.0000000+07:00'
    $first = Start-Hook
    $env:BAO_CODEX_NOW = '2026-11-30T12:00:00.0000000+07:00'
    $second = Start-Hook
    Assert-True (-not $first.HasExited -and -not $second.HasExited) 'both writer processes running before stdin'
    Send-HookInput $first $onInput
    Send-HookInput $second $onInput
    Assert-HookResult $first 'concurrent first writer' ($on -f '2026-12-01 11:00')
    Assert-HookResult $second 'concurrent second writer' ($on -f '2026-12-01 12:00')
    $state = $json.DeserializeObject([IO.File]::ReadAllText($statePath))
    $firstWon = $state['startedAt'] -ceq '2026-11-30T11:00:00.0000000+07:00' -and
        $state['expiresAt'] -ceq '2026-12-01T11:00:00.0000000+07:00'
    $secondWon = $state['startedAt'] -ceq '2026-11-30T12:00:00.0000000+07:00' -and
        $state['expiresAt'] -ceq '2026-12-01T12:00:00.0000000+07:00'
    Assert-True ($firstWon -or $secondWon) 'concurrent writers leave one complete state'
    Assert-True ([IO.Directory]::GetFiles((Split-Path -Parent $statePath)).Length -eq 1) 'no temporary state files remain'

    $env:BAO_CODEX_STATE = $null
    $env:USERPROFILE = $fixtureRoot
    $expectedExpiry = if ($firstWon) { '2026-12-01 11:00' } else { '2026-12-01 12:00' }
    Assert-Hook 'default state path' ($reminder -f $expectedExpiry)
    [Console]::Out.WriteLine("PASS: all assertions; slowest hook including PowerShell startup $([Math]::Round($maxHookMs, 1)) ms")
}
finally {
    $env:BAO_CODEX_STATE = $savedState
    $env:BAO_CODEX_NOW = $savedNow
    $env:USERPROFILE = $savedProfile
    foreach ($process in $processes) {
        if (-not $process.HasExited) {
            $process.Kill()
            $process.WaitForExit()
        }
        $process.Dispose()
    }
    $resolved = [IO.Path]::GetFullPath($fixtureRoot)
    $expectedParent = [IO.Path]::GetFullPath($env:TEMP).TrimEnd('\')
    if ((Split-Path -Parent $resolved) -ne $expectedParent -or (Split-Path -Leaf $resolved) -notlike 'bao-codex-mode-selftest-*') {
        throw "Unsafe fixture cleanup path: $resolved"
    }
    if ([IO.Directory]::Exists($resolved)) { Remove-Item -LiteralPath $resolved -Recurse -Force }
}
