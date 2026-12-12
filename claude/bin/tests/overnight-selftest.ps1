# Exercise registry, watchdog, guard and watcher with disposable state and child PowerShell processes.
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
$registry = Join-Path $bin '..\hooks\session-registry.ps1'
$sessions = Join-Path $state 'sessions'
$launches = Join-Path $state 'launches.jsonl'
$expectedPrompt = 'Watchdog (overnight-safe, not Line): phien truoc bi tat dot ngot, co the do RAM. Doc handoff moi nhat, kiem tra run Codex dang chay (codex-do.ps1 -Status), roi lam tiep viec dang do.'
$log = Join-Path $state 'overnight-watchdog.log'
$markers = Join-Path $state 'wait-runs'
$runs = Join-Path $state 'runs'
$session = [guid]::NewGuid().ToString()
$transcript = Join-Path $projects "project\$session.jsonl"
$until = (Get-Date).AddHours(2).ToString('o')
$notice = '[overnight] Line is back: overnight flag cleared.'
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
function Invoke-HookChild($hookArgs, $json, [int]$budgetMs) {
  $info = [Diagnostics.ProcessStartInfo]::new()
  $info.FileName = Join-Path $PSHOME 'powershell.exe'
  $info.Arguments = ($psArgs -join ' ') + ' ' + (($hookArgs | ForEach-Object { '"' + $_ + '"' }) -join ' ')
  $info.UseShellExecute = $false
  $info.CreateNoWindow = $true
  $info.RedirectStandardInput = $true
  $info.RedirectStandardOutput = $true
  $info.RedirectStandardError = $true
  $waitMs = $budgetMs + 5000
  $timer = [Diagnostics.Stopwatch]::StartNew()
  $child = [Diagnostics.Process]::Start($info)
  try {
    $stdout = $child.StandardOutput.ReadToEndAsync()
    $stderr = $child.StandardError.ReadToEndAsync()
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)
    $inputStream = $child.StandardInput.BaseStream
    $inputStream.Write($bytes, 0, $bytes.Length)
    $inputStream.Close()
    if (-not $child.WaitForExit([int][Math]::Max(0, $waitMs - $timer.ElapsedMilliseconds))) {
      if (-not $child.HasExited) { $child.Kill() }
      throw "hook child exceeded $waitMs ms"
    }
    if (-not [Threading.Tasks.Task]::WaitAll(@($stdout,$stderr), [int][Math]::Max(0, $waitMs - $timer.ElapsedMilliseconds))) {
      throw "hook child streams exceeded $waitMs ms"
    }
    $elapsed = ($child.ExitTime.ToUniversalTime() - $child.StartTime.ToUniversalTime()).TotalMilliseconds
    [pscustomobject]@{ExitCode=$child.ExitCode; Stdout=$stdout.Result; Stderr=$stderr.Result; ElapsedMs=$elapsed;
      ExitTicks=$child.ExitTime.ToUniversalTime().Ticks}
  } finally { $child.Dispose() }
}
function Hook($mode, $payload) {
  $json = $payload | ConvertTo-Json -Compress
  $result = Invoke-HookChild (@($guardRunner) + @($guard,'-Mode',$mode)) $json 2000
  Assert ($result.ExitCode -eq 0 -and -not $result.Stderr) "hook exit $($result.ExitCode) [$($result.Stderr)]"
  Assert ($result.ElapsedMs -lt 2000) "hook child took $($result.ElapsedMs) ms"
  if ($result.Stdout) { $result.Stdout.TrimEnd() }
}
function Save-Json($path, $value) {
  [IO.File]::WriteAllText($path, (ConvertTo-Json -InputObject $value -Compress -Depth 5))
}
function Read-Json($path) {
  $value = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($path))
  $value
}
function Record($id = $session, $age = 20, $deadMinutes = 0, $cwd = $testDir) {
  $now = [datetime]::UtcNow
  $file = Join-Path $projects "$id.jsonl"
  [IO.File]::WriteAllText($file, '{}')
  [IO.File]::SetLastWriteTimeUtc($file, $now.AddMinutes(-$age))
  $r = @{sessionId=$id; cwd=$cwd; transcriptPath=$file; pid=123456; pidStartUtc=$ownerTime; registeredAt=$ownerTime; source='startup'}
  if ($deadMinutes) { $r.deadSince = $now.AddMinutes(-$deadMinutes).ToString('o') }
  Save-Json "$sessions\$id.json" $r
}
function Snapshot($processId, $command, $time = $ownerTime) {
  Save-Json $env:WATCHDOG_PROCESS_JSON @(@{ProcessId=$processId; Name='claude.exe'; ParentProcessId=1; CreationDate=$time; CommandLine=$command})
}
function Attempts($count, $newestMinutes) {
  $dates = @(for ($i=0; $i -lt $count; $i++) { [datetime]::UtcNow.AddMinutes(-$newestMinutes - 11*$i).ToString('o') })
  Save-Json "$sessions\$session.relaunch.json" $dates
}
function Watchdog([switch]$DryRun) {
  $action = if ($DryRun) { 'simulate' } else { 'scan' }
  & powershell @psArgs $watchRunner $watchdog $action
  Assert ($LASTEXITCODE -eq 0) "watchdog exit $LASTEXITCODE"
  Assert (-not (Test-Path "$state\real-launch")) 'attempted real launcher'
}
function Launched {
  if (Test-Path -LiteralPath $launches) { Get-Content -LiteralPath $launches | ForEach-Object { $_ | ConvertFrom-Json } }
}
function Scenario($name, $scenarioCheck) {
  Case $name {
    foreach ($dir in $sessions,$markers) {
      [void][IO.Directory]::CreateDirectory($dir)
      Get-ChildItem -LiteralPath $dir -File | Remove-Item -Force
    }
    Remove-Item -LiteralPath $launches,$flag,$log,"$state\watchdog.off","$state\real-launch","$state\argv.json","$state\argv.cwd","$state\target.json" -ErrorAction SilentlyContinue
    Save-Json $env:WATCHDOG_PROCESS_JSON @()
    $env:WATCHDOG_TEST_END = ''
    $env:WATCHDOG_TEST_ARGV = ''
    $env:WATCHDOG_TEST_FAIL = ''
    $env:WATCHDOG_TEST_AFTER_SNAPSHOT = ''
    $env:WATCHDOG_TEST_DURING_QUERY = ''
    $env:WATCHDOG_TEST_DISPATCH_FIXTURE = ''
    $env:WATCHDOG_TEST_LOOKUP_DELAY_MS = ''
    & $scenarioCheck
  }
}
function Registry($mode, $owner = 'parent', $json = $hookJson) {
  # Budgets match session-registry.ps1: start 5000 ms, end 3000 ms (SessionEnd timeout 10 in
  # settings.json; Windows allows about 5 s on window close). The child adds PowerShell startup.
  $budget = if ($mode -eq 'start') { 5000 } else { 3000 }
  $timingPath = Join-Path $testDir 'registry-ms'
  [IO.File]::Delete($timingPath)
  $result = Invoke-HookChild @($registryRunner,$registry,$mode,$owner) $json $budget
  $elapsed = $result.ElapsedMs
  $script:maxHookMs = [Math]::Max($script:maxHookMs, [long][Math]::Ceiling($elapsed))
  Assert ($result.ExitCode -eq 0 -and -not $result.Stdout -and -not $result.Stderr) "exit $($result.ExitCode), output [$($result.Stdout) $($result.Stderr)]"
  $blocked = [int]$env:WATCHDOG_TEST_LOOKUP_DELAY_MS -gt $budget
  if ($blocked) {
    Assert (-not [IO.File]::Exists($timingPath)) 'blocked lookup returned to the caller instead of exiting the process'
    $started = [long][IO.File]::ReadAllText((Join-Path $testDir 'registry-start-ticks'))
    $workMs = [timespan]::FromTicks($result.ExitTicks - $started).TotalMilliseconds
  } else { $workMs = [long][IO.File]::ReadAllText($timingPath) }
  if ($env:WATCHDOG_TEST_LOOKUP_DELAY_MS) {
    Assert ($workMs -ge 900) "slow lookup returned before its delay ($workMs ms)"
    "Delayed $mode lookup: hook $workMs ms, child $([Math]::Ceiling($elapsed)) ms"
  }
  $checkTime = {
    Assert ($workMs -lt $budget -and $elapsed -lt ($budget + 1500)) "registry $mode took $workMs ms (budget $budget), child $elapsed ms (limit $($budget + 1500))"
  }
  # A blocked lookup ends through [Environment]::Exit(0); PowerShell 5.1 teardown adds about 2 s.
  # The hard limit there is the settings.json hook timeout (10 s): start runs async and end has
  # already written its .ended marker, so only exit before the timeout matters (supervisor 2026-12-05).
  if ($blocked) { Case "blocked $mode shutdown exits before the 10 s hook timeout" { Assert ($elapsed -lt 10000) "registry $mode child $elapsed ms" } }
  else { & $checkTime }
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
  $env:OVERNIGHT_SCHTASKS = $fakeTask
  $env:CLAUDE_CODE_SESSION_ID = 'A'
  $env:OVERNIGHT_TEST_PROCESSES = Join-Path $testDir 'processes.jsonl'
  $env:OVERNIGHT_TEST_CLAUDE = ''
  $OutputEncoding = New-Object Text.UTF8Encoding($false)
  [void](New-Item -ItemType Directory -Path "$projects\project","$runs\a","$runs\b","$runs\c")
  Set-Content $fakeTask @'
$args -join ' ' | Add-Content (Join-Path $env:OVERNIGHT_STATE_DIR 'task.args')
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
  $ownerTime = [datetime]::UtcNow.AddHours(-3).ToString('o')
  $env:WATCHDOG_TEST_OWNER_TIME = $ownerTime
  $env:WATCHDOG_PROCESS_JSON = Join-Path $testDir 'snapshot.json'
  $env:WATCHDOG_LAUNCHER = Join-Path $testDir 'launcher.ps1'
  $env:WATCHDOG_TEST_REGISTRY = $registry
  $registryRunner = Join-Path $testDir 'registry-child.ps1'
  $env:WATCHDOG_TEST_REGISTRY_RUNNER = $registryRunner
  $watchRunner = Join-Path $testDir 'watchdog-child.ps1'
  $maxHookMs = 0L
  $hookJson = @{hook_event_name='SessionStart'; session_id=$session; transcript_path=$transcript; cwd=$testDir; source='startup'} | ConvertTo-Json -Compress
  Set-Content $registryRunner @'
param($scriptPath, $mode, $owner)
$env:WATCHDOG_PROCESS_JSON = [IO.Path]::Combine($env:USERPROFILE,"tree-$PID.json")
$parent = if ($owner -in 'shell','reused-shell') { 123455 } else { 123456 }
$ownerName = if ($owner -eq 'missing') { 'pwsh.exe' } else { 'CLAUDE.exe' }
$start = if ($owner -eq 'old') { [datetime]::UtcNow.AddDays(-1).ToString('o') } else { $env:WATCHDOG_TEST_OWNER_TIME }
$newer = [datetime]::UtcNow.ToString('o')
$shellStart = if ($owner -eq 'reused-shell') { $newer } else { $start }
$claudeStart = if ($owner -eq 'reused-parent') { $newer } else { $start }
# Only the child knows its PID. Use native file I/O so fixture setup adds no module load to the hook timing.
$commandField = if ($owner -ne 'badrow') { ',"CommandLine":""' }
$command = switch ($owner) {
  'print-short' { 'claude.exe -p hello' }
  'quoted-short' { 'claude.exe -"p" hello' }
  'print-long' { '"C:\path with spaces\claude.exe" "--print" hello' }
  'interactive' { 'claude.exe --plugin-dir "text -p --print" --printable' }
  default { '' }
}
$commandJson = ConvertTo-Json -InputObject $command -Compress
$rows = @"
[
  {"ProcessId":$PID,"ParentProcessId":$parent,"Name":"powershell.exe","CreationDate":"$start","CommandLine":""},
  {"ProcessId":123455,"ParentProcessId":123456,"Name":"cmd.exe","CreationDate":"$shellStart"$commandField},
  {"ProcessId":123456,"ParentProcessId":1,"Name":"$ownerName","CreationDate":"$claudeStart","CommandLine":$commandJson}
]
"@
[IO.File]::WriteAllText($env:WATCHDOG_PROCESS_JSON, $rows)
[IO.File]::WriteAllText([IO.Path]::Combine($env:USERPROFILE,'registry-start-ticks'), [string][datetime]::UtcNow.Ticks)
$clock = [Diagnostics.Stopwatch]::StartNew()
& $scriptPath -Mode $mode
[IO.File]::WriteAllText([IO.Path]::Combine($env:USERPROFILE,'registry-ms'), [string]$clock.ElapsedMilliseconds)
exit $LASTEXITCODE
'@
  Set-Content $watchRunner @'
param($scriptPath, $dry)
function Start-Process($FilePath, $ArgumentList, $WorkingDirectory, $WindowStyle, [switch]$PassThru) {
  $state = $env:OVERNIGHT_STATE_DIR
  if (-not $env:WATCHDOG_TEST_ARGV) { [IO.File]::WriteAllText((Join-Path $state 'real-launch'),'blocked'); throw 'real launch blocked' }
  @{exe=$FilePath;cwd=$WorkingDirectory;window=$WindowStyle} | ConvertTo-Json | Set-Content (Join-Path $state 'target.json')
  # Exercise Windows argument splitting in a harmless real child; the target executable is never invoked.
  $reader = Join-Path $env:USERPROFILE 'argv.ps1'
  $line = '-NoProfile -ExecutionPolicy Bypass -File "' + $reader + '" ' + $ArgumentList
  $location = @{}
  if ($WorkingDirectory) { $location.WorkingDirectory = $WorkingDirectory }
  $child = Microsoft.PowerShell.Management\Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $line -WindowStyle Hidden -PassThru -Wait @location
  if ($child.ExitCode -ne 0) { throw "argument reader failed: $($child.ExitCode)" }
  $child
}
if ($env:WATCHDOG_TEST_ARGV) {
  $env:WATCHDOG_LAUNCHER = $null
  # Make WT discovery deterministic even on a machine without Windows Terminal.
  $env:PATH = $env:USERPROFILE + ';' + $env:PATH
}
if ($env:WATCHDOG_TEST_AFTER_SNAPSHOT) {
  $env:WATCHDOG_PROCESS_JSON = $null
  function Get-CimInstance($ClassName, $Filter, $Property) {
    $file = $env:WATCHDOG_TEST_AFTER_SNAPSHOT
    $r = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($file))
    $r.registeredAt = $snapshot.CapturedAt.AddSeconds(1).ToString('o')
    [IO.File]::WriteAllText($file, (ConvertTo-Json -InputObject $r))
    # The snapshot contains no Claude process.
  }
}
if ($env:WATCHDOG_TEST_DURING_QUERY) {
  $env:WATCHDOG_PROCESS_JSON = $null
  function Get-CimInstance($ClassName, $Filter, $Property) {
    if (-not $AtDispatch) { return }
    $path = $env:WATCHDOG_TEST_DURING_QUERY
    $lockPath = [IO.Path]::ChangeExtension($path,'lock')
    if ($env:WATCHDOG_TEST_QUERY_ACTION -eq 'deny') {
      if (-not [IO.File]::Exists($lockPath)) {
        [IO.File]::WriteAllText($lockPath, '')
        [IO.File]::SetAttributes($lockPath, [IO.FileAttributes]::ReadOnly)
      }
      return
    }
    # A competing registration must be able to claim the lock while CIM is running.
    $held = [IO.File]::Open($lockPath,'OpenOrCreate','ReadWrite','None')
    try {
      $r = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($path))
      if ($env:WATCHDOG_TEST_QUERY_ACTION -eq 'end-locked') {
        @{session_id=$r.sessionId} | ConvertTo-Json -Compress |
          & powershell -NoProfile -ExecutionPolicy Bypass -File $env:WATCHDOG_TEST_REGISTRY_RUNNER $env:WATCHDOG_TEST_REGISTRY end parent
        return
      }
      if ($env:WATCHDOG_TEST_QUERY_ACTION -ne 'time-only') { $r.pid++ }
      if ($env:WATCHDOG_TEST_QUERY_ACTION -ne 'pid-only') { $r.registeredAt = [datetime]::UtcNow.AddSeconds(1).ToString('o') }
      [IO.File]::WriteAllText($path, (ConvertTo-Json -InputObject $r))
    } finally { $held.Dispose() }
  }
}
if ($dry -eq 'simulate') { & $scriptPath -DryRun } else { & $scriptPath }
exit $LASTEXITCODE
'@
  [IO.File]::WriteAllText((Join-Path $testDir 'wt.exe'),'')
  Set-Content (Join-Path $testDir 'argv.ps1') @'
ConvertTo-Json -InputObject $args -Compress | Set-Content -LiteralPath (Join-Path $env:OVERNIGHT_STATE_DIR 'argv.json')
[IO.File]::WriteAllText((Join-Path $env:OVERNIGHT_STATE_DIR 'argv.cwd'),[Environment]::CurrentDirectory)
'@
  Set-Content $env:WATCHDOG_LAUNCHER @'
param($Exe, $Cwd, $SessionId, $Prompt, $Mode)
$ErrorActionPreference = 'Stop'
if ($args.Count) { throw 'unexpected launcher arguments' }
$PSBoundParameters | ConvertTo-Json -Compress | Add-Content -LiteralPath (Join-Path $env:OVERNIGHT_STATE_DIR 'launches.jsonl')
if ($env:WATCHDOG_TEST_FAIL -eq 'exit') { 4242; exit 3 }
if ($env:WATCHDOG_TEST_FAIL) { throw 'fixture launch failed' }
if ($env:WATCHDOG_TEST_END) {
  @{session_id=$env:WATCHDOG_TEST_END} | ConvertTo-Json -Compress |
    & powershell -NoProfile -ExecutionPolicy Bypass -File $env:WATCHDOG_TEST_REGISTRY_RUNNER $env:WATCHDOG_TEST_REGISTRY end parent
}
4242
'@
  $recordPath = Join-Path $sessions "$session.json"
  $attemptPath = Join-Path $sessions "$session.relaunch.json"
  $endedPath = Join-Path $sessions "$session.ended"
  Case 'CIM timeout rounds remaining lookup time up to whole seconds' {
    . $registry
    Assert ((Get-CimTimeoutSeconds (2600 - $cleanupReserveMs)) -eq 3) '2600 ms should permit 3 s'
    Assert ((Get-CimTimeoutSeconds (2300 - $cleanupReserveMs)) -eq 2) 'reserve lost at whole-second boundary'
    Assert ((Get-CimTimeoutSeconds 1) -eq 1) 'subsecond timeout should be 1 s'
  }
  Case 'test harness terminates its timed-out disposable hook child' {
    $sleeper = Join-Path $testDir 'sleep-hook.ps1'
    Set-Content -LiteralPath $sleeper -Value 'Start-Sleep -Seconds 15'
    $timedOut = $false
    try { $null = Invoke-HookChild @($sleeper) '{}' 100 }
    catch { $timedOut = $_.Exception.Message -eq 'hook child exceeded 5100 ms' }
    Assert $timedOut 'disposable hook child did not hit its wait deadline'
  }
  Scenario 'UUID of 36 hyphens is ignored by registry and watchdog' {
    $badId = '-' * 36
    $payload = ConvertFrom-Json -InputObject $hookJson
    $payload.session_id = $badId
    Registry start parent (ConvertTo-Json -InputObject $payload -Compress)
    $badPath = Join-Path $sessions "$badId.json"
    Assert (-not [IO.File]::Exists($badPath)) 'invalid session registered'
    Record $badId
    $before = [IO.File]::ReadAllText($badPath)
    Watchdog
    Assert ([IO.File]::ReadAllText($badPath) -ceq $before -and -not (Launched) -and
      -not [IO.File]::Exists((Join-Path $sessions "$badId.relaunch.json"))) 'invalid record processed'
  }
  Scenario 'invalid start source preserves existing registration' {
    Record
    $before = [IO.File]::ReadAllText($recordPath)
    foreach ($source in $null,'',' ',42) {
      $payload = ConvertFrom-Json -InputObject $hookJson
      if ($null -eq $source) { $payload.PSObject.Properties.Remove('source') } else { $payload.source = $source }
      Registry start parent (ConvertTo-Json -InputObject $payload -Compress)
      Assert ([IO.File]::ReadAllText($recordPath) -ceq $before) 'invalid source replaced record'
    }
  }
  foreach ($hookMode in 'start','end') {
    Scenario "over-budget $hookMode lookup exits with a blocked runspace" {
      Record
      $before = [IO.File]::ReadAllText($recordPath)
      $env:WATCHDOG_TEST_LOOKUP_DELAY_MS = '8000'
      Registry $hookMode
      Assert ([IO.File]::ReadAllText($recordPath) -ceq $before) 'over-budget lookup changed registration'
      if ($hookMode -eq 'end') {
        Assert ([IO.File]::ReadAllText($endedPath) -match 'Z\z') 'missing UTC end time'
        Watchdog
        Assert (-not [IO.File]::Exists($recordPath) -and -not [IO.File]::Exists($attemptPath) -and
          -not (Launched) -and (Get-Content $log -Raw) -match 'ended marker, removed') 'timed-out end was relaunched'
      } else { Assert (-not [IO.File]::Exists($endedPath)) 'start wrote an ended marker' }
    }
  }
  foreach ($owner in 'print-short','quoted-short','print-long','interactive') {
    Scenario "registry handles owner arguments for $owner" {
      Registry start $owner
      Assert ([IO.File]::Exists($recordPath) -eq ($owner -eq 'interactive')) 'incorrect headless detection'
    }
  }
  Scenario 'manual start clears ended and gave-up markers for this session' {
    Registry end missing
    Assert ([IO.File]::Exists($endedPath)) 'end missed marker with no owner'
    Record
    $gaveUp = "$sessions\$session.gaveup.json"
    [IO.File]::Move($recordPath,$gaveUp)
    Registry start
    Assert ([IO.File]::Exists($recordPath) -and -not [IO.File]::Exists($gaveUp) -and
      -not [IO.File]::Exists($endedPath)) 'start did not re-arm the session'
  }
  foreach ($markerAge in 'equal','older') {
    Scenario "compare $markerAge end marker to registration" {
      Record
      $stamp = [datetimeoffset]::Parse((Read-Json $recordPath).registeredAt).UtcDateTime
      if ($markerAge -eq 'older') { $stamp = $stamp.AddTicks(-1) }
      Set-Content -LiteralPath $endedPath -Value $stamp.ToString('o')
      Watchdog
      Assert ([IO.File]::Exists($recordPath) -eq ($markerAge -eq 'older') -and
        @(Launched).Count -eq [int]($markerAge -eq 'older')) 'wrong end marker boundary'
    }
  }
  foreach ($owner in 'parent','shell','missing','badrow','reused-parent','reused-shell') {
    Scenario "registry start, owner $owner" {
      Registry start $owner
      if ($owner -in 'missing','badrow','reused-parent','reused-shell') { Assert (-not [IO.File]::Exists($recordPath)) 'wrote orphan'; return }
      $r = Read-Json $recordPath
      Assert ($r.pid -eq 123456 -and $r.pidStartUtc -ceq $ownerTime -and -not $r.PSObject.Properties['busy'] -and
        $r.sessionId -ceq $session -and $r.transcriptPath -ceq $transcript -and $r.cwd -ceq $testDir -and
        $r.source -ceq 'startup' -and [datetime]$r.registeredAt) 'wrong owner or payload'
    }
  }
  Scenario 'registry ignores subagents, invalid id and malformed stdin silently' {
    $subagent = ConvertFrom-Json -InputObject $hookJson
    $subagent | Add-Member NoteProperty agent_id 'child'
    Registry start parent (ConvertTo-Json -InputObject $subagent -Compress)
    $invalidId = ConvertFrom-Json -InputObject $hookJson
    $invalidId.session_id = 'invalid'
    Registry start parent (ConvertTo-Json -InputObject $invalidId -Compress)
    Registry start parent '{'
    Assert (-not @(Get-ChildItem $sessions -Filter '*.json').Count) 'unexpected record'
  }
  Scenario 'registry start retains only deadSince, stale end ignored and current end removes' {
    Record $session 20 5
    $r = Read-Json $recordPath
    $r | Add-Member NoteProperty stale 'value'
    Save-Json $recordPath $r
    Registry start
    $fresh = Read-Json $recordPath
    Assert ($fresh.deadSince -ceq $r.deadSince -and -not $fresh.PSObject.Properties['busy'] -and -not $fresh.stale) 'incorrect restart merge'
    Registry end old
    Assert ([IO.File]::Exists($recordPath)) 'old end removed record'
    Registry end
    Assert (-not [IO.File]::Exists($recordPath)) 'current end missed'
  }
  Scenario 'idle session with recent transcript launches once with exact launcher arguments' {
    Record
    Watchdog
    $call = @(Launched)
    $expectedMode = if (Get-Command wt.exe -CommandType Application -ErrorAction SilentlyContinue) { 'wt' } else { 'direct' }
    Assert ($call.Count -eq 1 -and $call[0].SessionId -ceq $session -and $call[0].Cwd -ceq $testDir -and
      $call[0].Exe -ceq (Join-Path $testDir '.local\bin\claude.exe') -and $call[0].Prompt -ceq $expectedPrompt -and
      $call[0].Mode -ceq $expectedMode) 'wrong launcher arguments'
    Assert ((Get-Content $log -Raw) -match 'launcher pid\D+4242') 'launcher pid missing'
    Assert (@(Read-Json $attemptPath).Count -eq 1 -and (Read-Json $recordPath).deadSince) 'missing recovery state'
    $script:productionPrompt = $call[0].Prompt
  }
  Scenario 'transcript older than deadSince minus 60 minutes' {
    Record $session 70
    Watchdog
    Assert (-not (Launched) -and (Read-Json $recordPath).deadSince) 'old transcript launched'
  }
  Scenario 'missing transcript logs one diagnostic' {
    Record $session 20 1
    [IO.File]::Delete((Read-Json $recordPath).transcriptPath)
    Watchdog
    Assert (-not (Launched) -and @(Get-Content $log | Where-Object { $_ -match 'transcript not found' }).Count -eq 1) 'missing diagnostic'
  }
  foreach ($identity in 'pid and start','resume argument','session-id argument','reused pid','prompt text') {
    Scenario "watchdog identity by $identity" {
      Record $session 20 1
      switch ($identity) {
        'pid and start' { Snapshot 123456 'claude.exe' ([datetimeoffset]::Parse($ownerTime).AddSeconds(1).ToString('o')) }
        'resume argument' { Snapshot 42 ('"C:\a b\claude.exe" --resume "' + $session + '"') }
        'session-id argument' { Snapshot 42 "claude.exe --session-id $session" }
        'reused pid' { Snapshot 123456 'claude.exe' ([datetime]::UtcNow.ToString('o')) }
        'prompt text' { Snapshot 42 ('claude.exe "see --resume ' + $session + ' in help"') }
      }
      Watchdog
      if ($identity -in 'reused pid','prompt text') { Assert (@(Launched).Count -eq 1) 'false live identity' }
      else { Assert (-not (Launched) -and -not (Read-Json $recordPath).deadSince) 'live owner missed' }
    }
  }
  foreach ($invalid in 'missing','malformed','object') {
    Scenario "failed snapshot ($invalid) preserves session" {
      Record
      switch ($invalid) {
        'missing' { [IO.File]::Delete($env:WATCHDOG_PROCESS_JSON) }
        'malformed' { [IO.File]::WriteAllText($env:WATCHDOG_PROCESS_JSON,'[') }
        'object' { [IO.File]::WriteAllText($env:WATCHDOG_PROCESS_JSON,'{}') }
      }
      Watchdog
      Assert (-not (Launched) -and -not (Read-Json $recordPath).deadSince -and (Get-Content $log -Raw) -match 'snapshot') 'snapshot failure mishandled'
    }
  }
  Scenario 'session registered one second after snapshot is skipped' {
    Record
    $env:WATCHDOG_TEST_AFTER_SNAPSHOT = $recordPath
    Watchdog
    Assert (-not (Launched) -and -not (Read-Json $recordPath).PSObject.Properties['deadSince'] -and
      (Get-Content $log -Raw) -match 'registered after snapshot, skip') 'new registration treated as dead'
  }
  foreach ($phase in 'scan','dispatch') {
    Scenario "null Claude command line during $phase suppresses launches but confirms live PID" {
      $liveId = [guid]::NewGuid().ToString()
      Record $session 20 1
      Record $liveId 20 1
      $livePath = Join-Path $sessions "$liveId.json"
      $r = Read-Json $livePath
      $r.pid = 777
      Save-Json $livePath $r
      $snapshotFile = $env:WATCHDOG_PROCESS_JSON
      if ($phase -eq 'dispatch') {
        $snapshotFile = Join-Path $testDir 'dispatch.json'
        $env:WATCHDOG_TEST_DISPATCH_FIXTURE = $snapshotFile
      }
      Save-Json $snapshotFile @(@{ProcessId=777;Name='claude.exe';CreationDate=$ownerTime;ParentProcessId=1;CommandLine=$null})
      Watchdog
      Assert (-not (Launched) -and -not [IO.File]::Exists($attemptPath) -and
        -not [IO.File]::Exists((Join-Path $sessions "$liveId.relaunch.json"))) 'incomplete snapshot reserved or launched'
      Assert (-not (Read-Json $livePath).deadSince) 'known live PID retained deadSince'
      Assert (@(Get-Content $log | Where-Object { $_ -match 'incomplete snapshot, no launch' }).Count -eq 1) 'expected one incomplete snapshot diagnostic'
    }
  }
  foreach ($change in 'new-owner','time-only','pid-only') {
    Scenario "concurrent registration during fresh query ($change) cancels dispatch" {
      Record
      $env:WATCHDOG_TEST_DURING_QUERY = $recordPath
      $env:WATCHDOG_TEST_QUERY_ACTION = $change
      Watchdog
      Assert (-not (Launched) -and -not [IO.File]::Exists($attemptPath) -and
        (Get-Content $log -Raw) -match 'registered after dispatch snapshot, skip') 'changed registration missed'
    }
  }
  Scenario 'end publishes despite a busy lock during the fresh dispatch query' {
    Record
    $env:WATCHDOG_TEST_DURING_QUERY = $recordPath
    $env:WATCHDOG_TEST_QUERY_ACTION = 'end-locked'
    Watchdog
    Assert ([IO.File]::Exists($endedPath) -and -not [IO.File]::Exists($recordPath) -and
      -not [IO.File]::Exists($attemptPath) -and -not (Launched) -and
      (Get-Content $log -Raw) -match 'ended marker, removed') 'dispatch ignored the concurrent end'
  }
  foreach ($dispatchState in 'resumed','failed') {
    Scenario "fresh dispatch snapshot ($dispatchState) skips attempt and launch" {
      Record
      $env:WATCHDOG_TEST_DISPATCH_FIXTURE = Join-Path $testDir 'dispatch.json'
      if ($dispatchState -eq 'resumed') {
        Save-Json $env:WATCHDOG_TEST_DISPATCH_FIXTURE @(@{ProcessId=42;Name='claude.exe';CreationDate=$ownerTime;
          ParentProcessId=1;CommandLine="claude.exe --resume $session"})
        $expectedLog = 'alive at dispatch, skip'
      } else {
        [IO.File]::WriteAllText($env:WATCHDOG_TEST_DISPATCH_FIXTURE, '[')
        $expectedLog = 'dispatch snapshot failed'
      }
      Watchdog
      Assert (-not (Launched) -and -not [IO.File]::Exists($attemptPath) -and
        (Get-Content $log -Raw) -match $expectedLog) 'stale or failed identity check permitted dispatch'
      if ($dispatchState -eq 'resumed') { Assert (-not (Read-Json $recordPath).deadSince) 'live record still marked dead' }
    }
  }
  foreach ($field in 'ProcessId','Name','CreationDate','ParentProcessId','CommandLine') {
    Scenario "snapshot rejects unrelated process row missing $field" {
      Record
      $row = @{ProcessId=42;Name='cmd.exe';CreationDate=$ownerTime;ParentProcessId=1;CommandLine=''}
      $row.Remove($field)
      Save-Json $env:WATCHDOG_PROCESS_JSON @($row)
      Watchdog
      Assert (-not (Launched) -and -not (Read-Json $recordPath).PSObject.Properties['deadSince'] -and
        (Get-Content $log -Raw) -match 'snapshot failed') 'partial snapshot accepted'
    }
  }
  foreach ($invalidTime in $false,'','junk',$null) {
    Scenario "present malformed deadSince [$invalidTime] is preserved" {
      Record
      $r = Read-Json $recordPath
      $r | Add-Member NoteProperty deadSince $invalidTime
      Save-Json $recordPath $r
      $before = [IO.File]::ReadAllText($recordPath)
      Watchdog
      Assert (-not (Launched) -and [IO.File]::ReadAllText($recordPath) -ceq $before -and
        (Get-Content $log -Raw) -match 'malformed') 'invalid death time changed or silently skipped'
    }
  }
  Scenario 'watchdog.off disables scan' {
    Record
    Set-Content "$state\watchdog.off" ''
    Watchdog
    Assert (-not (Launched) -and -not (Read-Json $recordPath).deadSince) 'disabled watchdog acted'
  }
  $sortedIds = @('00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000003')
  Scenario 'dispatches two newest transcripts with id tiebreak' {
    $stamp = [datetime]::UtcNow.AddMinutes(-5)
    foreach ($id in $sortedIds) {
      Record $id
      if ($id -ne $sortedIds[0]) { [IO.File]::SetLastWriteTimeUtc("$projects\$id.jsonl",$stamp) }
    }
    Watchdog
    Assert ((@(Launched).SessionId -join ',' ) -ceq ($sortedIds[1..2] -join ',')) 'wrong dispatch order'
  }
  foreach ($event in 'attempt','registration','six attempts') {
    Scenario "new death after $event refreshes the transcript window" {
      Record $session 8 11
      $r = Read-Json $recordPath
      $t1 = [datetimeoffset]::Parse($r.deadSince).UtcDateTime
      $eventTime = $t1.AddMinutes(1).ToString('o')
      if ($event -eq 'registration') { $r.registeredAt = $eventTime; Save-Json $recordPath $r }
      else {
        $history = @($eventTime)
        if ($event -eq 'six attempts') { $history += @(for ($i=1; $i -le 5; $i++) { $t1.AddMinutes(-11*$i).ToString('o') }) }
        Save-Json $attemptPath $history
      }
      $scanStart = [datetime]::UtcNow
      Watchdog
      if ($event -eq 'six attempts') {
        Assert ([IO.File]::Exists("$sessions\$session.gaveup.json") -and -not (Launched) -and
          @(Read-Json $attemptPath).Count -eq 6) 'new death bypassed the cap'
      } else {
        $reset = [datetimeoffset]::Parse((Read-Json $recordPath).deadSince).UtcDateTime
        Assert ($reset -ge $scanStart -and $reset -le [datetime]::UtcNow -and
          @(Launched).Count -eq 1) 'second death missed'
      }
      Assert ((Get-Content $log -Raw) -match 'new death') 'missing death diagnostic'
    }
  }
  foreach ($limit in 'cooldown','five','six','expired','bad history') {
    Scenario "relaunch history $limit" {
      Record $session 20 1
      switch ($limit) {
        'cooldown' { Attempts 1 8 }
        'five' { Attempts 5 9 }
        'six' { Attempts 6 5 }
        'expired' { Record $session 140 130 }
        'bad history' { Set-Content $attemptPath '{"attempts":[]}' }
      }
      Watchdog
      if ($limit -eq 'five') { Assert (@(Launched).Count -eq 1 -and @(Read-Json $attemptPath).Count -eq 6) 'sixth attempt missed' }
      else { Assert (-not (Launched)) 'unexpected relaunch' }
      if ($limit -in 'six','expired') {
        Watchdog
        Assert ([IO.File]::Exists("$sessions\$session.gaveup.json") -and -not [IO.File]::Exists($recordPath) -and
          @(Get-Content $log | Where-Object { $_ -match 'gave up' }).Count -eq 1 -and -not (Launched)) 'give-up was not final'
        if ($limit -eq 'six') { Assert (@(Read-Json $attemptPath).Count -eq 6) 'history lost' }
      }
    }
  }
  Scenario 'future attempts do not count toward give-up or cooldown' {
    Record
    $future = [datetime]::UtcNow.AddHours(1).ToString('o')
    Save-Json $attemptPath (@($future) * 6)
    Watchdog
    Assert (@(Launched).Count -eq 1 -and @(Read-Json $attemptPath).Count -eq 7 -and
      @(Get-Content $log | Where-Object { $_ -match 'future attempt ignored' }).Count -eq 1) 'future attempts affected recovery'
  }
  Scenario 'launcher PID followed by exit 3 counts as failure' {
    Record
    $env:WATCHDOG_TEST_FAIL = 'exit'
    Watchdog
    $lines = Get-Content $log -Raw
    Assert (@(Launched).Count -eq 1 -and @(Read-Json $attemptPath).Count -eq 1 -and
      $lines -match 'launch failed.*exit 3' -and $lines -notmatch 'launcher pid') 'nonzero exit ignored'
  }
  Scenario 'launcher exception counts and stays inside fake launcher' {
    Record
    $env:WATCHDOG_TEST_FAIL = '1'
    Watchdog
    Assert (@(Launched).Count -eq 1 -and @(Read-Json $attemptPath).Count -eq 1 -and (Get-Content $log -Raw) -match 'fixture launch failed') 'launch failure mishandled'
  }
  Scenario 'cwd with space and semicolon selects direct launch' {
    $cwd = Join-Path $testDir 'a b;c'
    Record $session 20 0 $cwd
    Watchdog
    Assert ((Launched).Mode -ceq 'direct' -and (Launched).Cwd -ceq $cwd) 'direct fallback missed'
  }
  foreach ($launchMode in 'wt','direct') {
    Scenario "Windows child receives exact $launchMode arguments" {
      $cwd = if ($launchMode -eq 'wt') { Join-Path $testDir 'space [brackets]\' } else { Join-Path $testDir 'space [brackets];' }
      [void][IO.Directory]::CreateDirectory($cwd)
      Record $session 20 0 $cwd
      $env:WATCHDOG_TEST_ARGV = 'capture'
      Watchdog
      $exe = Join-Path $testDir '.local\bin\claude.exe'
      $expected = @('--resume',$session,$expectedPrompt)
      $target = Read-Json "$state\target.json"
      if ($launchMode -eq 'wt') {
        $expected = @('-w','new','-d',$cwd,$exe) + $expected
        Assert ($target.exe -eq (Join-Path $testDir 'wt.exe')) 'wrong terminal target'
      } else {
        Assert ($target.exe -eq $exe -and $target.window -eq 'Normal') 'wrong direct console'
        Assert ([IO.File]::ReadAllText("$state\argv.cwd") -ceq $cwd) 'direct child started in the wrong directory'
      }
      $actual = @(Read-Json "$state\argv.json")
      Assert ($actual.Count -eq $expected.Count -and ($actual -join '|') -ceq ($expected -join '|')) "child argv [$actual]"
    }
  }
  Scenario 'mixed directory skips malformed records and unrelated files' {
    Record
    Set-Content "$sessions\$($sortedIds[0]).json" '{'
    Save-Json "$sessions\$($sortedIds[1]).json" (Read-Json $recordPath)
    $invalid = Read-Json $recordPath
    $invalid.sessionId = $sortedIds[2]
    $invalid.PSObject.Properties.Remove('registeredAt')
    Save-Json "$sessions\$($sortedIds[2]).json" $invalid
    $extra = [guid]::NewGuid().ToString()
    foreach ($suffix in 'relaunch.json','gaveup.json','ended','lock','tmp') { Set-Content "$sessions\$extra.$suffix" 'unrelated' }
    Watchdog
    Assert (@(Launched).Count -eq 1 -and (Launched).SessionId -ceq $session -and
      (Get-Content $log -Raw) -match 'malformed') 'bad record disrupted scan'
  }
  Scenario 'empty state exits cleanly' {
    [IO.Directory]::Delete($sessions)
    Watchdog
    Assert (-not [IO.Directory]::Exists($sessions) -and -not (Launched)) 'empty state changed'
  }
  foreach ($lockName in '.watchdog.lock',"$session.lock") {
    Scenario "held $lockName skips session" {
      Record
      $held = [IO.File]::Open("$sessions\$lockName",'OpenOrCreate','ReadWrite','None')
      try { Watchdog } finally { $held.Dispose() }
      Assert (-not (Launched) -and -not (Read-Json $recordPath).deadSince) 'lock ignored'
    }
  }
  Scenario 'registry respects a held session lock' {
    Record
    $held = [IO.File]::Open("$sessions\$session.lock",'OpenOrCreate','ReadWrite','None')
    try { Registry end } finally { $held.Dispose() }
    Assert ([IO.File]::Exists($recordPath) -and [IO.File]::Exists($endedPath)) 'locked end must only write the marker'
  }
  Scenario 'SessionStart waits up to two seconds for a busy lock' {
    $held = [IO.File]::Open("$sessions\$session.lock",'OpenOrCreate','ReadWrite','None')
    try { Registry start } finally { $held.Dispose() }
    $ms = [long][IO.File]::ReadAllText((Join-Path $testDir 'registry-ms'))
    Assert ($ms -ge 1950 -and -not [IO.File]::Exists($recordPath)) "start gave up after $ms ms"
  }
  foreach ($phase in 'scan','dispatch') {
    Scenario "access denied on one session lock during $phase still recovers the other session" {
      Record $session 5
      Record $sortedIds[0] 10
      $lockPath = Join-Path $sessions "$session.lock"
      if ($phase -eq 'scan') {
        [IO.File]::WriteAllText($lockPath,'')
        [IO.File]::SetAttributes($lockPath, [IO.FileAttributes]::ReadOnly)
      } else {
        $env:WATCHDOG_TEST_DURING_QUERY = $recordPath
        $env:WATCHDOG_TEST_QUERY_ACTION = 'deny'
      }
      try {
        Watchdog
        Assert (@(Launched).Count -eq 1 -and (Launched).SessionId -ceq $sortedIds[0] -and
          -not [IO.File]::Exists($attemptPath)) 'inaccessible lock affected dispatch'
      } finally { if ([IO.File]::Exists($lockPath)) { [IO.File]::SetAttributes($lockPath, [IO.FileAttributes]::Normal) } }
    }
  }
  Scenario '900 ms owner lookup shares deadline with held session lock' {
    Record
    $before = [IO.File]::ReadAllText($recordPath)
    $held = [IO.File]::Open("$sessions\$session.lock",'OpenOrCreate','ReadWrite','None')
    $env:WATCHDOG_TEST_LOOKUP_DELAY_MS = '900'
    try { Registry end } finally { $held.Dispose() }
    Assert ([IO.File]::ReadAllText($recordPath) -ceq $before) 'slow hook changed locked record'
  }
  Scenario 'dry run reports planned launch and preserves every state file' {
    Record
    $before = [IO.File]::ReadAllText($recordPath)
    $stamp = [IO.File]::GetLastWriteTimeUtc($recordPath)
    Watchdog -DryRun
    $names = @(Get-ChildItem -LiteralPath $sessions -Force)
    Assert ($names.Count -eq 1) "dry run left files [$($names.Name)]"
    Assert ([IO.File]::ReadAllText($recordPath) -ceq $before -and [IO.File]::GetLastWriteTimeUtc($recordPath) -eq $stamp) 'dry run rewrote record'
    Assert (-not (Launched)) 'dry run dispatched'
    Assert ((Get-Content $log -Raw) -match 'would relaunch') "dry run missed dispatch: $([IO.File]::ReadAllText($log))"
  }
  Scenario 'registry end between selection and dispatch cancels second launch' {
    Record $sortedIds[0] 5
    Record $sortedIds[1] 10
    $env:WATCHDOG_TEST_END = $sortedIds[1]
    Watchdog
    Assert (@(Launched).Count -eq 1 -and (Launched).SessionId -ceq $sortedIds[0] -and
      -not [IO.File]::Exists("$sessions\$($sortedIds[1]).json") -and -not [IO.File]::Exists("$sessions\$($sortedIds[1]).relaunch.json")) 'ended owner dispatched'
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
  Case 'production watchdog prompt keeps overnight flag' {
    Assert ($productionPrompt -ceq $expectedPrompt) 'production launcher prompt missing'
    Assert (-not (Hook prompt @{prompt=$productionPrompt}) -and (Test-Path $flag)) 'production prompt archived flag'
  }
  Case 'ordinary prompt archives flag and announces once without a scheduler call' {
    Assert ((Hook prompt @{prompt='continue work'}) -ceq $notice) 'missing notice'
    $archive = @(Get-ChildItem "$state\overnight.off-*")
    Assert (-not (Test-Path $flag) -and $archive.Count -eq 1 -and $archive[0].Name -match '^overnight\.off-\d{8}-\d{6}$') 'archive missing'
    Assert ((Get-Content $archive[0].FullName) -ceq $until) 'archive contents changed'
    Assert (-not (Hook prompt @{prompt='continue work'})) 'duplicate notice'
    Assert (-not (Test-Path $taskLog)) 'unexpected task invocation'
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
"Registry child maximum $maxHookMs ms"
"$passed/$total"
if ($passed -ne $total) { exit 1 }
exit 0
