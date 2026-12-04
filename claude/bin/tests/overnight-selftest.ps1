# Exercise the three overnight entry points with disposable state and child PowerShell processes.
$ErrorActionPreference = 'Stop'
$bin = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$watchdog = Join-Path $bin 'overnight-watchdog.ps1'
$waitRuns = Join-Path $bin 'wait-runs.ps1'
$guard = Join-Path $bin '..\hooks\overnight-guard.ps1'
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$testDir = Join-Path $tempRoot ('overnight-' + [guid]::NewGuid())
$state = Join-Path $testDir 'state'
$projects = Join-Path $testDir 'projects'
$flag = Join-Path $state 'overnight.on'
$config = Join-Path $state 'overnight-watchdog.json'
$log = Join-Path $state 'overnight-watchdog.log'
$markers = Join-Path $state 'wait-runs'
$runs = Join-Path $state 'runs'
$session = [guid]::NewGuid().ToString()
$transcript = Join-Path $projects "project\$session.jsonl"
$until = (Get-Date).AddHours(2).ToString('o')
$notice = '[overnight] Line is back: overnight flag cleared, watchdog disabled.'
$fakeTask = Join-Path $testDir 'schtasks.ps1'
$taskLog = Join-Path $state 'task.args'
$psArgs = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File')
$passed = 0
$total = 0
$children = @()

function Case([string]$name, [scriptblock]$check) {
  $script:total++
  try {
    & $check
    $script:passed++
    "PASS $name"
  } catch { "FAIL $name - " + ($_.Exception.Message -replace '[\r\n]+', ' ') }
}
function Assert($condition, [string]$message) { if (-not $condition) { throw $message } }
function Hook($mode, $payload) {
  $json = $payload | ConvertTo-Json -Compress
  $timer = [Diagnostics.Stopwatch]::StartNew()
  $result = $json | & powershell @psArgs @guardRunner $guard -Mode $mode
  Assert ($LASTEXITCODE -eq 0) "hook exit $LASTEXITCODE"
  Assert ($timer.Elapsed.TotalSeconds -lt 2) "hook took $($timer.ElapsedMilliseconds) ms"
  $result
}
function Watchdog {
  if (Test-Path $log) { Remove-Item -LiteralPath $log }
  & powershell @psArgs $fixture $watchdog -DryRun
  Assert ($LASTEXITCODE -eq 0) "watchdog exit $LASTEXITCODE"
  if (Test-Path $log) { Get-Content -LiteralPath $log }
}
function Check-Runs($arguments, $expected) {
  $lines = & powershell @psArgs $waitRuns @arguments
  Assert ($LASTEXITCODE -eq 0) "wait-runs exit $LASTEXITCODE"
  Assert (($lines -join "`n") -cmatch $expected) "unexpected output [$lines]"
  Assert (@(Get-ChildItem $markers -File).Count -eq 0) 'marker left after exit'
}
function Start-Watcher($id, $extra) {
  $arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$waitRuns`" -Runs $id $extra"
  $child = Start-Process powershell -ArgumentList $arguments -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $testDir "$id.stdout")
  $null = $child.Handle # Windows PowerShell needs the handle to read ExitCode after the process exits.
  $script:children += $child
  [pscustomobject]@{ ProcessId = $child.Id; CommandLine = $arguments } |
    ConvertTo-Json -Compress | Add-Content -LiteralPath $env:OVERNIGHT_TEST_PROCESSES
  $child
}
function Marker($child) {
  $path = Join-Path $markers "$($child.Id).json"
  $deadline = (Get-Date).AddSeconds(4)
  while (-not (Test-Path $path) -and -not $child.HasExited -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 25 }
  Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
}

[void](New-Item -ItemType Directory -Path $testDir)
try {
  $env:USERPROFILE = $testDir
  $env:OVERNIGHT_STATE_DIR = $state
  $env:OVERNIGHT_PROJECTS_DIR = $projects
  $env:OVERNIGHT_SCHTASKS = $fakeTask
  $env:CLAUDE_CODE_SESSION_ID = 'A'
  $env:OVERNIGHT_TEST_PROCESSES = Join-Path $testDir 'processes.jsonl'
  $env:OVERNIGHT_TEST_CLAUDE = ''
  $OutputEncoding = New-Object Text.UTF8Encoding($false)
  [void](New-Item -ItemType Directory -Path "$projects\project","$runs\a","$runs\b","$runs\c")
  Set-Content $fakeTask @'
$args -join ' ' | Add-Content (Join-Path $env:OVERNIGHT_STATE_DIR 'task.args')
if (Test-Path (Join-Path $env:OVERNIGHT_STATE_DIR 'task.fail')) { exit 9 }
if (Test-Path (Join-Path $env:OVERNIGHT_STATE_DIR 'task.slow')) { Start-Sleep -Seconds 3 }
exit 0
'@
  # Supply deterministic Claude process rows. For Stop, use native CIM when available.
  # Restricted sandboxes instead query the launch records of this test's still-live processes.
  $fixture = Join-Path $testDir 'process-fixture.ps1'
  Set-Content $fixture @'
param($scriptPath, $Mode, [switch]$DryRun)
$ErrorActionPreference = 'Stop'
function Get-CimInstance($ClassName, $Filter, $OperationTimeoutSec) {
  if ($ClassName -ne 'Win32_Process') { throw "unexpected class $ClassName" }
  $rows = New-Object Data.DataTable
  [void]$rows.Columns.Add('ProcessId', [int])
  [void]$rows.Columns.Add('Name', [string])
  [void]$rows.Columns.Add('CommandLine', [string])
  if ($env:OVERNIGHT_TEST_CLAUDE) { [void]$rows.Rows.Add(1, 'claude.exe', $env:OVERNIGHT_TEST_CLAUDE) }
  if (Test-Path $env:OVERNIGHT_TEST_PROCESSES) {
    foreach ($line in (Get-Content $env:OVERNIGHT_TEST_PROCESSES)) {
      $p = $line | ConvertFrom-Json
      if (Get-Process -Id $p.ProcessId -ErrorAction SilentlyContinue) {
        [void]$rows.Rows.Add($p.ProcessId, 'powershell.exe', $p.CommandLine)
      }
    }
  }
  $rows.Select($Filter)
}
if ($DryRun) { & $scriptPath -DryRun } else { & $scriptPath -Mode $Mode }
exit $LASTEXITCODE
'@
  $guardRunner = @()
  try { $null = Get-CimInstance Win32_Process -Filter "ProcessId=$PID" -ErrorAction Stop }
  catch { $guardRunner = @($fixture) }
  $cfg = @{sessionId=$session; cwd=$testDir; until=$until; prompt='continue'; cooldownMin=15}
  $cfg | ConvertTo-Json | Set-Content $config
  Set-Content $transcript '{}'
  Case '20-minute transcript keeps session alive' {
    (Get-Item $transcript).LastWriteTime = (Get-Date).AddMinutes(-20)
    Assert (-not ((Watchdog) -match 'relaunch')) 'recent session relaunched'
  }
  Case '70-minute transcript permits relaunch' {
    (Get-Item $transcript).LastWriteTime = (Get-Date).AddMinutes(-70)
    Assert ((Watchdog) -match 'would relaunch') 'missing dry-run relaunch'
  }
  Case 'configured aliveMin overrides default' {
    $cfg.aliveMin = 80
    $cfg | ConvertTo-Json | Set-Content $config
    Assert (-not ((Watchdog) -match 'relaunch')) 'aliveMin ignored'
    $cfg.Remove('aliveMin')
    $cfg | ConvertTo-Json | Set-Content $config
  }
  Case 'cooldown suppresses stale relaunch' {
    Set-Content "$state\overnight-watchdog.last" 'recent'
    Assert ((Watchdog) -match 'cooldown') 'cooldown ignored'
    Remove-Item -LiteralPath "$state\overnight-watchdog.last"
  }
  Remove-Item -LiteralPath $transcript
  Case 'missing transcript produces one diagnostic and no relaunch' {
    $lines = @(Watchdog)
    Assert ($lines.Count -eq 1 -and $lines[0] -match 'transcript not found' -and $lines[0] -notmatch 'relaunch') "log [$lines]"
  }
  Case 'matching Claude process keeps session alive without transcript' {
    $env:OVERNIGHT_TEST_CLAUDE = "claude.exe --resume $session"
    Assert (-not (Watchdog)) 'matching process ignored'
  }
  Set-Content $flag $until
  Case 'AskUserQuestion is denied' {
    $deny = (Hook ask @{tool_name='AskUserQuestion'} | ConvertFrom-Json).hookSpecificOutput
    Assert ($deny.permissionDecision -eq 'deny' -and $deny.hookEventName -eq 'PreToolUse' -and $deny.permissionDecisionReason) 'missing deny response'
  }
  Case 'active Stop hook allows exit' { Assert (-not (Hook stop @{stop_hook_active=$true})) 'Stop blocked' }
  foreach ($promptText in 'chay qua dem nhe',('qua ' + [char]0x111 + [char]0xea + 'm'),'TOI NGU',('t' + [char]0xf4 + 'i ng' + [char]0x1ee7),'OVERNIGHT',"<task-notification>
<status>completed</status>
</task-notification>",'/compact') {
    Case "keep overnight flag for [$promptText]" {
      Assert (-not (Hook prompt @{prompt=$promptText})) 'unexpected output'
      Assert ((Test-Path $flag) -and -not (Test-Path $taskLog)) 'flag or task changed'
    }
  }
  Case 'ordinary prompt archives flag and disables task once' {
    Assert ((Hook prompt @{prompt='continue work'}) -ceq $notice) 'missing notice'
    $archive = @(Get-ChildItem "$state\overnight.off-*")
    Assert (-not (Test-Path $flag) -and $archive.Count -eq 1 -and $archive[0].Name -match '^overnight\.off-\d{8}-\d{6}$') 'archive missing'
    Assert ((Get-Content $archive[0].FullName) -ceq $until) 'archive contents changed'
    Assert (-not (Hook prompt @{prompt='continue work'})) 'duplicate notice'
    Assert (((Get-Content $taskLog) -join '|') -ceq '/change /tn claude-overnight-watchdog /disable') 'wrong task invocation'
  }
  Case 'scheduler failure is logged and nonfatal' {
    Set-Content $flag $until
    Set-Content "$state\task.fail" ''
    Assert ((Hook prompt @{prompt='continue work'}) -ceq $notice) 'missing notice on failure'
    Assert (-not (Test-Path $flag) -and ((Get-Content $log -Raw) -match 'disable.*failed')) 'missing failure log or flag still live'
  }
  Case 'stalled scheduler respects hook time budget' {
    Remove-Item -LiteralPath "$state\task.fail"
    Set-Content "$state\task.slow" ''
    Set-Content $flag $until
    Assert ((Hook prompt @{prompt='continue work'}) -ceq $notice) 'missing notice'
    Assert ((Get-Content $log -Raw) -match 'timed out') 'missing timeout log'
  }
  Set-Content $flag (Get-Date).AddMinutes(-1).ToString('o')
  foreach ($mode in 'ask','stop','prompt') {
    Case "expired flag is silent in $mode mode" {
      Assert (-not (Hook $mode @{tool_name='AskUserQuestion';prompt='continue work';session_id='A'})) 'unexpected output'
      Assert (Test-Path $flag) 'expired flag moved'
    }
  }
  Set-Content $flag $until
  Set-Content "$runs\a\exit.txt" 7
  Set-Content "$runs\c\exit.txt" 0
  Case 'first completion reports all three runs before reason' {
    Check-Runs @('-Runs','a,b,c') '\ADONE a exit=7\nRUNNING b\nDONE c exit=0\n[^\n]+\z'
  }
  Remove-Item -LiteralPath "$runs\a\exit.txt","$runs\c\exit.txt"
  Case 'timeout reports every run before reason' {
    Check-Runs @('-Runs','a,b','-MaxMin','0') '\ARUNNING a\nRUNNING b\nTIMEOUT [^\n]+\z'
  }
  Case 'stale run reports every run before reason' {
    Set-Content "$runs\b\out.log" ''
    (Get-Item "$runs\b\out.log").LastWriteTime = (Get-Date).AddMinutes(-30)
    Check-Runs @('-Runs','a,b') '\ARUNNING a\nRUNNING b\nSTALE b [^\n]+\z'
  }
  $first = Start-Watcher a ''
  $second = Start-Watcher c '-Session C'
  Case 'concurrent watchers publish independent markers' {
    $a = Marker $first
    $c = Marker $second
    Assert ($a.pid -eq $first.Id -and $a.session -ceq 'A' -and $a.runs -ceq 'a' -and [datetime]$a.started) 'wrong A marker'
    Assert ($c.pid -eq $second.Id -and $c.session -ceq 'C' -and $c.runs -ceq 'c' -and [datetime]$c.started) 'wrong C marker'
  }
  Case 'foreign live watchers cannot satisfy Stop' {
    Assert ((Hook stop @{session_id='B'} | ConvertFrom-Json).decision -eq 'block') 'foreign watcher accepted'
  }
  Case 'own live watcher satisfies Stop alongside unreadable marker' {
    Set-Content "$markers\0.json" '{'
    Assert (-not (Hook stop @{session_id='A'})) 'own watcher missed'
    Remove-Item -LiteralPath "$markers\0.json"
  }
  Case 'empty watcher session satisfies any Stop' {
    $path = Join-Path $markers "$($second.Id).json"
    $marker = Get-Content $path -Raw | ConvertFrom-Json
    $marker.session = ''
    $marker | ConvertTo-Json | Set-Content $path
    Assert (-not (Hook stop @{session_id='B'})) 'empty-session watcher missed'
  }
  Set-Content "$runs\a\exit.txt" 0
  Set-Content "$runs\c\exit.txt" 0
  Case 'both watchers remove markers when their runs finish' {
    foreach ($child in $children) {
      Assert ($child.WaitForExit(22000) -and $child.ExitCode -eq 0) 'watcher did not finish cleanly'
      Assert (-not (Test-Path "$markers\$($child.Id).json")) 'marker left behind'
    }
  }
  Case 'dead watcher and unrelated live PID cannot satisfy Stop' {
    foreach ($id in $first.Id,$PID) {
      @{pid=$id;session='A'} | ConvertTo-Json | Set-Content "$markers\$id.json"
    }
    [pscustomobject]@{ProcessId=$PID;CommandLine='powershell -File overnight-selftest.ps1'} |
      ConvertTo-Json -Compress | Add-Content $env:OVERNIGHT_TEST_PROCESSES
    Assert ((Hook stop @{session_id='A'} | ConvertFrom-Json).decision -eq 'block') 'invalid watcher accepted'
  }
} finally {
  foreach ($child in $children) {
    if (-not $child.HasExited) { $child.Kill(); $child.WaitForExit() }
    $child.Dispose()
  }
  $resolved = (Resolve-Path -LiteralPath $testDir).ProviderPath
  if ($resolved -eq $testDir -and $resolved.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase)) {
    Remove-Item -LiteralPath $resolved -Recurse -Force
  }
}
"$passed/$total"
if ($passed -ne $total) { exit 1 }
exit 0
