# Intent: exercise Line's writable queue with disposable wrappers and no real Codex.
# Status: default rows need no WMI. Next: run -IncludeHost on Windows with WMI.
# Blockers: detached launches need host access. Confidence: HOST measures worker events.
param([switch]$IncludeHost)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'fixtures\dispatch-packet.ps1')
$bin = Split-Path -Parent $PSScriptRoot
. (Join-Path $bin 'codex-sandbox-lib.ps1')
$dispatcher = Join-Path $bin 'codex-do.ps1'
$helper = Join-Path $bin 'worker-slot.ps1'
$tempRoot = [IO.Path]::GetFullPath($env:TEMP).TrimEnd('\','/')
$root = Join-Path $tempRoot ('codex-slot ' + [guid]::NewGuid().ToString('N'))
$utf8 = New-Object Text.UTF8Encoding($false)
$created = (Get-Process -Id $PID).StartTime.ToUniversalTime().ToString('o')
$saved = @{}
$passed = 0
foreach ($name in 'CODEX_DO_STATE_DIR','CODEX_ACC_ROOT','CODEX_ACC_MAIN_HOME','CODEX_DO_BIN','CODEX_DO_NOTIFY','CODEX_DO_MAX_WORKERS','CODEX_DO_STALE_SECONDS','CODEX_HOME') {
  $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
}
function Assert-Row($Condition, [string]$Name) {
  if (-not $Condition) { throw "SELFTEST FAIL: $Name" }
  $script:passed++
  Write-Host "SELFTEST PASS: $Name"
}
function Write-Fixture($Path, $Text) { [IO.File]::WriteAllText($Path, $Text, $utf8) }
function New-FixtureRun($Group, $Id, $Fields = @{}, $Queued = '') {
  $folder = Join-Path $root "$Group\$Id"
  [void][IO.Directory]::CreateDirectory($folder)
  $meta = @{ runId = $Id; dir = $folder; model = 'fake'; engine = 'codex'; requestedSandbox = 'workspace-write'
    wrapperPid = $PID; wrapperCreationDate = $created; startedUtc = [datetime]::UtcNow.ToString('o') }
  foreach ($key in $Fields.Keys) {
    if ($null -eq $Fields[$key]) { $meta.Remove($key) } else { $meta[$key] = $Fields[$key] }
  }
  Write-Fixture "$folder\run.json" ($meta | ConvertTo-Json)
  Write-Fixture "$folder\out.log" ''
  if ($Queued) { Write-Fixture "$folder\queued" $Queued }
  return $folder
}
function Invoke-Slot($Folder, $Limit, $Minutes = 0.01, $HeartbeatSec = 60) {
  function Get-CimInstance { throw 'WMI unavailable in the sandbox fixture' }
  & $helper -RunFolder $Folder -Max $Limit -TimeoutMin $Minutes -PollSec 1 -HeartbeatSec $HeartbeatSec
  if ($LASTEXITCODE -ne 0 -or [IO.File]::Exists("$Folder\queued")) { throw "helper exit or marker: $Folder" }
  return [IO.File]::ReadAllText("$Folder\queue.log")
}
function Wait-Fixture($Condition, $Name, $Seconds = 15) {
  $end = [datetime]::UtcNow.AddSeconds($Seconds)
  while (-not (& $Condition)) {
    if ([datetime]::UtcNow -gt $end) { throw "SELFTEST FAIL: timeout waiting for $Name" }
    Start-Sleep -Milliseconds 50
  }
}
function Start-FixtureProcess($Arguments, $Name) {
  $p = New-Object Diagnostics.Process
  $p.StartInfo.FileName = "$PSHOME\powershell.exe"
  $p.StartInfo.Arguments = "-NoProfile -ExecutionPolicy Bypass $Arguments"
  $p.StartInfo.UseShellExecute = $false
  $p.StartInfo.CreateNoWindow = $true
  $p.StartInfo.RedirectStandardOutput = $true
  $p.StartInfo.RedirectStandardError = $true
  if (-not $p.Start()) { throw "cannot start $Name" }
  return $p
}
function Get-FakePeak([string[]]$Events) {
  $active = @{}
  $seen = @{}
  $peak = 0
  foreach ($event in $Events) {
    if ($event -notmatch '^(enter|exit) (repo[1-4])$') { throw "unexpected event $event" }
    $repo = $Matches[2]
    if ($Matches[1] -eq 'enter') {
      if ($seen[$repo]) { throw "duplicate entry $repo" }
      $seen[$repo] = $true
      $active[$repo] = $true
      $peak = [math]::Max($peak, $active.Count)
    } else {
      if (-not $active[$repo]) { throw "unmatched exit $repo" }
      $active.Remove($repo)
    }
  }
  if ($seen.Count -ne 4 -or $active.Count -ne 0) { throw 'expected four complete fake worker lifetimes' }
  return $peak
}
try {
  $env:CODEX_DO_STATE_DIR = "$root\state"
  $env:CODEX_ACC_ROOT = "$root\accounts"
  $env:CODEX_ACC_MAIN_HOME = "$root\main"
  $env:CODEX_DO_BIN = "$root\fake codex.cmd"
  $env:CODEX_DO_NOTIFY = '0'
  $env:CODEX_HOME = $null
  foreach ($dir in $env:CODEX_DO_STATE_DIR,$env:CODEX_ACC_ROOT,$env:CODEX_ACC_MAIN_HOME) {
    [void][IO.Directory]::CreateDirectory($dir)
  }
  # Exercise the actual launcher functions without dispatching or enumerating WMI.
  $ast = [Management.Automation.Language.Parser]::ParseFile($dispatcher, [ref]$null, [ref]$null)
  foreach ($name in 'Get-WorkerSlotCommands','Stop-DetachedRun','Write-RunTree','Read-DispatchRunMetadata') {
    $node = $ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name}, $true)
    if (-not $node) { throw "SELFTEST FAIL: missing launcher function $name" }
    . ([scriptblock]::Create($node.Extent.Text))
  }
  $target = New-FixtureRun 'wrapper' 'target'
  foreach ($case in @(@($null,3,0),@('2',2,0),@('abc',3,1),@('0',3,1),@('17',3,1),@('16',16,0))) {
    $env:CODEX_DO_MAX_WORKERS = $case[0]
    $lines = @(Get-WorkerSlotCommands -Sandbox workspace-write -RunFolder $target -Helper $helper 3>&1)
    $warnings = @($lines | Where-Object { $_ -is [Management.Automation.WarningRecord] })
    Assert-Row ($warnings.Count -eq $case[2] -and ($lines -join ' ') -match " -Max $($case[1])\b") "env '$($case[0])' -> $($case[1]), warnings $($case[2])"
  }
  $env:CODEX_DO_MAX_WORKERS = '1'
  $null = New-FixtureRun 'wrapper' 'busy'
  Assert-Row (@(Get-WorkerSlotCommands -Sandbox read-only -RunFolder $target -Helper $helper).Count -eq 0) 'read-only bypasses full cap'
  # Missing or broken helper must clean even a leftover marker before the fake call.
  foreach ($kind in 'missing','broken') {
    $path = "$root\$kind helper.ps1"
    if ($kind -eq 'broken') { Write-Fixture $path 'param($RunFolder,$Max); exit 9' }
    Write-Fixture "$target\queued" 'old'
    $cmd = @('@echo off') + @(Get-WorkerSlotCommands -Sandbox workspace-write -RunFolder $target -Helper $path)
    $cmd += 'if exist "{0}\queued" exit /b 91' -f $target
    $cmd += 'exit /b 7'
    Write-Fixture "$target\run.cmd" (($cmd -join "`r`n") + "`r`n")
    & "$target\run.cmd"
    Assert-Row ($LASTEXITCODE -eq 7 -and [IO.File]::ReadAllText("$target\queue.log") -match 'slot-error .+') "$kind helper logs and continues"
    Write-Fixture "$target\queue.log" ''
  }
  # Keep the parent alive after the helper exits, without ever publishing a launcher PID.
  $unpublished = @{ wrapperPid = 0; wrapperCreationDate = $null }
  $lost = New-FixtureRun 'lost' 'first' $unpublished
  $noWmi = "$root\no-wmi.ps1"
  Write-Fixture $noWmi @'
function Get-CimInstance { throw 'WMI unavailable in the sandbox fixture' }
& $args[0] -RunFolder $args[1] -Max $args[2] -TimeoutMin 0.5 -PollSec 1
exit $LASTEXITCODE
'@
  $command = '-File "{0}" "{1}" "{2}" {3}'
  $child = Start-FixtureProcess ($command -f $noWmi,$helper,$lost,1) 'fallback helper'
  try {
    Wait-Fixture { $child.HasExited } 'fallback grant'
    $identity = Read-CodexSharedText "$lost\slot.json" | ConvertFrom-Json
    Assert-Row ($child.ExitCode -eq 0 -and $identity.wrapperPid -eq $PID -and $identity.wrapperCreationDate -eq $created -and
      (Read-CodexSharedText "$lost\queue.log") -match '^granted ') 'parent identity fallback without WMI'
  } finally {
    if (-not $child.HasExited) { $child.Kill(); $child.WaitForExit() }
    $child.Dispose()
  }
  $expired = [datetime]::UtcNow.AddSeconds(-121).ToString('o')
  Update-CodexRunMetadata -Folder $lost -Fields @{ startedUtc = $expired }
  $blocked = Invoke-Slot (New-FixtureRun 'lost' 'next') 1
  Assert-Row ($blocked -match 'queued: 1/1 ' -and $blocked -notmatch 'granted ') 'launcher died before PID publish'
  $recent = [datetime]::UtcNow.AddSeconds(-5).ToString('o')
  $null = New-FixtureRun 'pending' 'zzzz' ($unpublished + @{startedUtc=$expired}) $recent
  $blocked = Invoke-Slot (New-FixtureRun 'pending' 'aaaa') 2
  Assert-Row ($blocked -match 'queue-timeout' -and $blocked -notmatch 'granted ') 'older queued run pending PID publish keeps FIFO'
  $prior = New-FixtureRun 'live-slot' 'zzzz' $unpublished $expired
  Write-Fixture "$prior\slot.json" ($identity | ConvertTo-Json)
  Assert-Row ((Invoke-Slot (New-FixtureRun 'live-slot' 'aaaa') 2) -match 'queue-timeout') 'older queued slot identity keeps FIFO beyond 120 seconds'
  $null = New-FixtureRun 'expired' 'zzzz' $unpublished $expired
  Assert-Row ((Invoke-Slot (New-FixtureRun 'expired' 'aaaa') 1) -match '^granted ') 'unidentified waiter expires by enqueue time'
  $wrong = ([datetime]$created).AddMinutes(-3).ToString('o')
  $prior = New-FixtureRun 'precedence' 'zzzz' @{wrapperCreationDate=$wrong} $recent
  Write-Fixture "$prior\slot.json" ($identity | ConvertTo-Json)
  Assert-Row ((Invoke-Slot (New-FixtureRun 'precedence' 'aaaa') 1) -match '^granted ') 'published PID identity outranks slot identity and grace'
  # Both helpers see the same live PID fixtures. The younger has capacity but must wait.
  $null = New-FixtureRun 'mixed' 'active'
  $null = New-FixtureRun 'mixed' 'second'
  $older = New-FixtureRun 'mixed' 'zzzz' $unpublished
  $workers = @()
  try {
    $gate = New-Object Threading.Mutex($false, 'Local\codex-do-worker-slot')
    try {
      try { [void]$gate.WaitOne() } catch [Threading.AbandonedMutexException] {}
      $workers += Start-FixtureProcess ($command -f $noWmi,$helper,$older,1) 'cap 1'
      # Supervisor touch-up (review R2 P1): the enqueue stamp and marker are written under the mutex.
      Wait-Fixture { [IO.File]::Exists("$older\slot.json") -or [IO.File]::Exists("$older\queue.log") } 'identity under contention'
      Start-Sleep -Milliseconds 500
      Assert-Row (-not [IO.File]::Exists("$older\queued") -and
        (Read-CodexSharedText "$older\slot.json" | ConvertFrom-Json).wrapperPid -eq $PID) 'identity published, marker withheld while mutex is busy'
    } finally { $gate.ReleaseMutex(); $gate.Dispose() }
    Wait-Fixture { [IO.File]::Exists("$older\queued") } 'enqueue after mutex release'
    Assert-Row ([IO.File]::ReadAllText("$older\queued") -match '\.\d{3}Z$') 'marker published with ms stamp after mutex release'
    Wait-Fixture { (Read-CodexSharedText "$older\queue.log") -match 'queued: 2/1 ' } 'cap 1 wait'
    $younger = New-FixtureRun 'mixed' 'aaaa'
    $workers += Start-FixtureProcess ($command -f $noWmi,$helper,$younger,3) 'cap 3'
    Wait-Fixture { (Read-CodexSharedText "$younger\queue.log") -match 'heartbeat |granted |slot-error ' } 'cap 3 wait'
    Assert-Row ([IO.File]::Exists("$older\queued") -and [IO.File]::Exists("$younger\queued") -and
      (Read-CodexSharedText "$younger\queue.log") -match 'heartbeat ') 'FIFO older zzzz beats newer aaaa'
    # Withdraw the FIFO head. Keep two occupied slots when the younger becomes eligible.
    $workers[0].Kill()
    $workers[0].WaitForExit()
    Write-Fixture "$older\exit.txt" '130'
    [IO.File]::Delete("$older\queued")
    Wait-Fixture { $workers[1].HasExited -or (Read-CodexSharedText "$younger\queue.log") -match 'queued:' } 'cap 3 grant with two occupied'
    $low = [IO.File]::ReadAllText("$older\queue.log")
    $high = [IO.File]::ReadAllText("$younger\queue.log")
    Assert-Row ($workers[1].HasExited -and $workers[1].ExitCode -eq 0 -and $low -match 'queued: 2/1 ' -and
      $low -notmatch 'granted ' -and $high -match 'granted ' -and $high -notmatch 'queued:|queue-timeout') 'mixed caps 1 and 3, younger granted with two occupied'
  } finally {
    foreach ($p in $workers) {
      if (-not $p.HasExited) { $p.Kill(); $p.WaitForExit() }
      $p.Dispose()
    }
  }
  $null = New-FixtureRun 'fast' 'readonly' @{ requestedSandbox = 'read-only'; sandboxMode = 'elevated' }
  $null = New-FixtureRun 'fast' 'grok' @{ engine = 'grok' }
  $null = New-FixtureRun 'fast' 'active'
  foreach ($i in 1..6) { Write-Fixture "$(New-FixtureRun 'fast' $i)\exit.txt" '0' }
  $fast = New-FixtureRun 'fast' 'next'
  $timer = [Diagnostics.Stopwatch]::StartNew()
  $result = Invoke-Slot $fast 2
  $ms = $timer.ElapsedMilliseconds
  Assert-Row ($result -match '^granted ' -and $ms -lt 1000) "read-only + Grok + 1 writable, cap 2, 10 folders in $ms ms"
  $null = New-FixtureRun 'legacy' 'busy' @{ requestedSandbox = $null; engine = $null; sandboxMode = 'read-only' }
  Assert-Row ((Invoke-Slot (New-FixtureRun 'legacy' 'next') 1) -match 'queued: 1/1 ') 'legacy run counts as writable'
  $old = [datetime]::UtcNow.AddMinutes(-2).ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
  $null = New-FixtureRun 'starting' 'busy' @{ wrapperPid = 0; wrapperCreationDate = $null }
  Assert-Row ((Invoke-Slot (New-FixtureRun 'starting' 'next') 1) -match 'queued: 1/1 ') 'identity race counts PID 0 inside 120 seconds'
  $null = New-FixtureRun 'dead' 'first' @{ wrapperCreationDate = $wrong } $old
  $null = New-FixtureRun 'dead' 'expired' @{ wrapperPid = 0; startedUtc = $old }
  Assert-Row ((Invoke-Slot (New-FixtureRun 'dead' 'next') 1) -match '^granted ') 'dead queued wrapper skipped and PID 0 expires'
  $tree = New-FixtureRun 'tree' 'busy' @{ wrapperCreationDate = $wrong }
  # G1: the first snapshot can contain only the wrapper and slot helper.
  $wrapper = @{pid=123; created=$wrong}
  Write-RunTree -Folder $tree -Tree @($wrapper, @{pid=124; parentPid=123; created=$wrong})
  Write-RunTree -Folder $tree -Tree @($wrapper, @{pid=$PID; parentPid=123; created=$created}, @{pid=125; parentPid=$PID; created=$wrong})
  $updated = @(Read-CodexSharedText "$tree\tree.json" | ConvertFrom-Json | ForEach-Object { $_ })
  Assert-Row ($updated.Count -eq 3 -and $updated.pid -contains $PID -and $updated.pid -notcontains 124) 'G1 tree replaces helper with fake worker and descendant'
  Assert-Row ((Invoke-Slot (New-FixtureRun 'tree' 'next') 1) -match 'queued: 1/1 ') 'live recorded descendant counts'
  $mutex = New-Object Threading.Mutex($false, 'Local\codex-do-worker-slot')
  try {
    $owner = Start-FixtureProcess '-Command "$m = [Threading.Mutex]::OpenExisting(''Local\codex-do-worker-slot''); if (!$m.WaitOne(5000)) {exit 1}; exit 0"' 'abandoned mutex owner'
    $owner.WaitForExit()
    Assert-Row ($owner.ExitCode -eq 0 -and (Invoke-Slot (New-FixtureRun 'abandoned' 'next') 1) -match '^granted ') 'abandoned mutex recovered'
  } finally { $mutex.Dispose() }
  $null = New-FixtureRun 'valve' 'busy'
  $waiting = New-FixtureRun 'valve' 'waiting'
  $before = [datetime]::UtcNow.AddMinutes(-11)
  [IO.File]::SetLastWriteTimeUtc("$waiting\out.log", $before)
  $timer.Restart()
  $valve = Invoke-Slot $waiting 1 0.05 -HeartbeatSec 1
  Assert-Row ($timer.Elapsed.TotalSeconds -ge 3 -and $timer.Elapsed.TotalSeconds -lt 6 -and $valve -match 'queue-timeout' -and $valve -notmatch 'granted') 'valve 0.05 minutes'
  $beats = [regex]::Matches($valve,'(?m)^heartbeat (\S+)')
  Assert-Row ($beats.Count -ge 2 -and [IO.File]::GetLastWriteTimeUtc("$waiting\out.log") -gt $before -and
    [IO.File]::ReadAllText("$waiting\activity.txt") -eq $beats[$beats.Count-1].Groups[1].Value) 'accelerated heartbeat repeats and updates out.log and activity'
  $bad = New-FixtureRun 'error' 'bad'
  Write-Fixture "$bad\run.json" '{'
  Assert-Row ((Invoke-Slot $bad 1) -match 'slot-error .+' -and -not [IO.File]::Exists("$bad\queued")) 'throw after enqueue fails open without marker'
  $env:CODEX_DO_STALE_SECONDS = '0'
  $id = '20261224-000000-ffff'
  $first = New-FixtureRun 'state\runs' $id $unpublished $old
  Write-Fixture "$first\slot.json" ($identity | ConvertTo-Json)
  $status = (& powershell -NoProfile -ExecutionPolicy Bypass -File $dispatcher -Status) -join "`n"
  Assert-Row ($LASTEXITCODE -eq 0 -and $status -match "$id.*\bqueued\b") 'Status uses slot identity and shows queued before STALE'
  # Stub only WMI enumeration. The cancellation path kills a disposable process.
  $sleeper = Start-FixtureProcess '-Command "Start-Sleep -Seconds 30"' 'queued wrapper'
  try {
    function Get-RunProcessTree {
      param($Run)
      if ($Run.wrapperPid -eq $sleeper.Id -and -not $sleeper.HasExited) {
        [pscustomobject]@{pid=$Run.wrapperPid; created=$Run.wrapperCreationDate}
      }
    }
    Write-Fixture "$first\slot.json" (@{wrapperPid=$sleeper.Id; wrapperCreationDate=$sleeper.StartTime.ToUniversalTime().ToString('o')} | ConvertTo-Json)
    $meta = Read-DispatchRunMetadata -Folder $first
    Stop-DetachedRun -Run $meta -Folder $first
    $next = Invoke-Slot (New-FixtureRun 'state\runs' 'next') 1
    Assert-Row ($sleeper.HasExited -and -not [IO.File]::Exists("$first\queued") -and [IO.File]::ReadAllText("$first\exit.txt").Trim() -eq '130' -and $next -match '^granted ') 'cancel oldest removes marker, seals 130 and advances next'
  } finally { if (-not $sleeper.HasExited) { $sleeper.Kill(); $sleeper.WaitForExit() } }
  $overlap = @('enter repo1','enter repo2','enter repo3','exit repo1','exit repo2','enter repo4','exit repo3','exit repo4')
  Assert-Row ((Get-FakePeak $overlap) -eq 3) 'fake event counter detects peak 3'
  Write-Host "SANDBOX SELFTEST COMPLETE: $passed passed"
  if (-not $IncludeHost) { Write-Host 'HOST Not verified: 4 runs, cap 2 (requires -IncludeHost and WMI)'; return }

  $env:CODEX_DO_STATE_DIR = "$root\host"
  $env:CODEX_DO_MAX_WORKERS = '2'
  $runs = "$root\host\runs"
  $events = "$root\events.log"
  Write-Fixture $events ''
  Write-Fixture $env:CODEX_DO_BIN @'
@echo off
if /i "%~1"=="sandbox" (echo PREFLIGHT-OK& exit /b 0)
if /i not "%~1"=="exec" exit /b 92
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0fake.ps1"
exit /b %ERRORLEVEL%
'@
  Write-Fixture "$root\fake.ps1" @'
$ErrorActionPreference = 'Stop'
$id = Split-Path -Leaf (Get-Location).Path
$gate = New-Object Threading.Mutex($false, 'Local\codex-do-slot-test-events')
function Write-Event($Action) {
  [void]$gate.WaitOne()
  try { [IO.File]::AppendAllText("$PSScriptRoot\events.log", "$Action $id`n") }
  finally { $gate.ReleaseMutex() }
}
Write-Event enter
Start-Sleep -Seconds 20
Write-Event exit
$gate.Dispose()
'@
  $jobs = @()
  $folders = @()
  $markers = @()
  try {
    foreach ($i in 1..4) {
      $work = "$root\repo$i"
      [void][IO.Directory]::CreateDirectory($work)
      Write-Fixture "$work\packet.txt" (New-SelftestPacket "Line slot test $i")
      $arguments = '-File "{0}" -Engine codex -NoRamCheck -NoAclRepair -Dir "{1}" -SpecFile "{1}\packet.txt"' -f $dispatcher,$work
      $jobs += Start-FixtureProcess $arguments "HOST repo$i"
      # Stagger registration so the two waiting timestamps are distinct.
      Wait-Fixture { @(Get-ChildItem -LiteralPath $runs -Directory -ErrorAction SilentlyContinue).Count -eq $i } "run $i"
      $folder = @(Get-ChildItem -LiteralPath $runs -Directory | Where-Object { $_.FullName -notin $folders })[0].FullName
      $folders += $folder
      if ($i -le 2) {
        Wait-Fixture { (Read-CodexSharedText $events) -match "enter repo$i" } "entry $i"
      } else {
        Wait-Fixture { [IO.File]::Exists("$folder\queued") -and [IO.File]::Exists("$folder\queue.log") } "queued $i"
        $markers += [IO.File]::ReadAllText("$folder\queued").Trim()
      }
    }
    $before = @([IO.File]::ReadAllLines($events))
    Assert-Row ($before.Count -eq 2 -and $before[0] -eq 'enter repo1' -and $before[1] -eq 'enter repo2' -and
      @($folders | Where-Object { [IO.File]::Exists("$_\queued") }).Count -eq 2 -and $markers[0] -lt $markers[1] -and
      $markers[0] -match '\.\d{3}Z$') 'HOST two queued before first release'
    $grants = @()
    foreach ($i in 0..3) {
      $p = $jobs[$i]
      $folder = $folders[$i]
      Wait-Fixture { $p.HasExited } "dispatcher $i" 75
      $output = $p.StandardOutput.ReadToEnd()
      $errors = $p.StandardError.ReadToEnd()
      $log = [IO.File]::ReadAllText("$folder\queue.log")
      $meta = [IO.File]::ReadAllText("$folder\run.json") | ConvertFrom-Json
      $slot = [IO.File]::ReadAllText("$folder\slot.json") | ConvertFrom-Json
      Assert-Row ($slot.wrapperPid -eq $meta.wrapperPid -and
        [math]::Abs((([datetime]$slot.wrapperCreationDate) - ([datetime]$meta.wrapperCreationDate)).TotalSeconds) -lt 1) "HOST wrapper identity matches launcher $i"
      Assert-Row ($p.ExitCode -eq 0 -and [IO.File]::ReadAllText("$folder\exit.txt").Trim() -eq '0' -and
        $meta.requestedSandbox -eq 'workspace-write' -and $log -notmatch 'slot-error|queue-timeout' -and
        [regex]::Matches($log,'(?m)^granted ').Count -eq 1) "HOST dispatcher $i completed once $errors"
      if ($i -ge 2) {
        Assert-Row ([regex]::Matches($output,'queued: 2/2 writable runs active; this run starts when a slot frees').Count -eq 1) "HOST single queue notice $i"
        $grants += [datetimeoffset]::Parse([regex]::Match($log,'(?m)^granted (\S+)').Groups[1].Value)
      }
    }
    Assert-Row ($grants[0] -lt $grants[1]) 'HOST older queued run granted first'
    $peak = Get-FakePeak ([IO.File]::ReadAllLines($events))
    Assert-Row ($peak -eq 2) "HOST 4 runs, cap 2 (fake event peak $peak)"
  } finally {
    foreach ($p in $jobs) {
      if (-not $p.HasExited) {
        foreach ($folder in $folders) {
          if ([IO.File]::Exists("$folder\run.json") -and -not [IO.File]::Exists("$folder\exit.txt")) {
            & powershell -NoProfile -ExecutionPolicy Bypass -File $dispatcher -Cancel (Split-Path -Leaf $folder)
          }
        }
        $p.WaitForExit()
      }
      $p.Dispose()
    }
    foreach ($folder in $folders) {
      if ([IO.File]::Exists("$folder\run.json")) {
        $wrapperId = ([IO.File]::ReadAllText("$folder\run.json") | ConvertFrom-Json).wrapperPid
        if ($wrapperId -gt 0) { Wait-Process -Id $wrapperId -ErrorAction SilentlyContinue }
      }
    }
  }
} finally {
  foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name], 'Process') }
  $resolved = [IO.Path]::GetFullPath($root)
  if ([IO.Path]::GetDirectoryName($resolved) -ne $tempRoot -or [IO.Path]::GetFileName($resolved) -notmatch '^codex-slot [a-f0-9]{32}$') { throw 'unsafe fixture cleanup path' }
  if ([IO.Directory]::Exists($resolved)) { Remove-Item -LiteralPath $resolved -Recurse -Force }
}
