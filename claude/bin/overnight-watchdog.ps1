# Recover interrupted Claude sessions. The scheduler still invokes this file by its original name.
param([switch]$DryRun)
$ErrorActionPreference = 'Stop'
$state = if ($env:OVERNIGHT_STATE_DIR) { $env:OVERNIGHT_STATE_DIR } else { Join-Path $env:USERPROFILE '.claude\state' }
$dir = Join-Path $state 'sessions'
$off = Join-Path $state 'watchdog.off'
if ([IO.File]::Exists($off) -or -not [IO.Directory]::Exists($dir)) { exit 0 }
. (Join-Path $PSScriptRoot '..\hooks\session-registry.ps1')

$log = Join-Path $state 'overnight-watchdog.log'
$promptText = 'Watchdog (overnight-safe, not Line): phien truoc bi tat dot ngot, co the do RAM. Doc handoff moi nhat, kiem tra run Codex dang chay (codex-do.ps1 -Status), roi lam tiep viec dang do.'
function Write-Log([string]$Message) {
  if ($DryRun) { $Message = "dry run: $Message" }
  $line = '{0:o} {1}' -f [datetime]::UtcNow, ($Message -replace '[\r\n]+',' ')
  [IO.File]::AppendAllText($log, $line + [Environment]::NewLine)
}

function Read-ProcessSnapshot([switch]$AtDispatch) {
  $snapshot = @{CapturedAt=[datetime]::UtcNow; Incomplete=$false; Starts=@{}; Ids=@{}}
  if ($null -ne $env:WATCHDOG_PROCESS_JSON) {
    $fixture = $env:WATCHDOG_PROCESS_JSON
    if ($AtDispatch -and $env:WATCHDOG_TEST_DISPATCH_FIXTURE) { $fixture = $env:WATCHDOG_TEST_DISPATCH_FIXTURE }
    $rows = Read-ProcessFixture $fixture
  } else {
    $rows = Get-CimInstance Win32_Process -Filter "Name='claude.exe'" -Property ProcessId,CreationDate,CommandLine
  }
  foreach ($row in $rows) {
    if ($null -ne $env:WATCHDOG_PROCESS_JSON -and $row.Name -ne 'claude.exe') { continue }
    $snapshot.Starts[[int]$row.ProcessId] = Get-SessionUtc $row.CreationDate
    if ($null -eq $row.CommandLine) { $snapshot.Incomplete = $true; continue }
    if ($row.CommandLine -cnotmatch '--(resume|session-id)') { continue }
    # Let Windows split quoted paths and prompts. Substring matches can identify the wrong session.
    $argv = Split-SessionCommandLine $row.CommandLine
    for ($i=1; $i -lt $argv.Length-1; $i++) {
      if ($argv[$i] -ceq '--') { break }
      if ($argv[$i] -cin '--resume','--session-id' -and $argv[$i+1] -cmatch $sessionIdPattern) {
        $snapshot.Ids[$argv[$i+1]] = $true
      }
    }
  }
  return $snapshot
}

function Read-UtcTimestamp($Value) {
  if ($Value -isnot [string] -or $Value -notmatch '^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?(Z|\+00:00)\z') { throw 'invalid UTC timestamp' }
  Get-SessionUtc $Value
}

function Confirm-LiveSession($Record, $Started, $Snapshot) {
  $id = $Record.sessionId
  $processStart = $Snapshot.Starts[[int]$Record.pid]
  if ($Snapshot.Ids.ContainsKey($id) -or ($processStart -and [Math]::Abs(($processStart-$Started).TotalSeconds) -le 2)) {
    if ($Record.deadSince) {
      $Record.PSObject.Properties.Remove('deadSince')
      if (-not $DryRun) { Write-SessionJson (Join-Path $dir "$id.json") $Record }
      Write-Log "$id clear deadSince"
    }
    return $true
  }
  return $false
}

# Caller owns the id lock. Reuse this check before reserving a launch so an intervening
# end or owner replacement takes effect even with a queued candidate.
function Get-Candidate($Id, $Snapshot, $Expected) {
  $path = Join-Path $dir "$Id.json"
  $gaveUp = Join-Path $dir "$Id.gaveup.json"
  if (-not [IO.File]::Exists($path) -or [IO.File]::Exists($gaveUp)) { return }
  $record = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($path))
  if ($record -isnot [pscustomobject] -or $record.sessionId -isnot [string] -or $record.sessionId -ne $Id -or
      $record.source -isnot [string] -or -not $record.source -or
      ($record.pid -isnot [int] -and $record.pid -isnot [long]) -or [int]$record.pid -le 0 -or
      $record.cwd -isnot [string] -or -not $record.cwd -or
      $record.transcriptPath -isnot [string] -or -not $record.transcriptPath) { throw 'invalid session record' }
  $registered = Get-SessionUtc $record.registeredAt
  $started = Get-SessionUtc $record.pidStartUtc
  $dead = if ($record.PSObject.Properties['deadSince']) { Read-UtcTimestamp $record.deadSince }
  if ($Expected) {
    if ($registered -gt $Snapshot.CapturedAt -or $record.pid -ne $Expected.Record.pid -or $started -ne $Expected.Started) {
      Write-Log "$Id registered after dispatch snapshot, skip"
      return
    }
  } elseif ($registered -gt $Snapshot.CapturedAt) { Write-Log "$Id registered after snapshot, skip"; return }
  if (Confirm-LiveSession $record $started $Snapshot) {
    if ($Expected) { Write-Log "$Id alive at dispatch, skip" }
    return
  }
  if ($Snapshot.Incomplete) { return }
  $endedPath = Join-Path $dir "$Id.ended"
  if ([IO.File]::Exists($endedPath) -and (Read-UtcTimestamp ([IO.File]::ReadAllText($endedPath).Trim())) -ge $registered) {
    if (-not $DryRun) { [IO.File]::Delete($path) }
    Write-Log "$Id ended marker, removed"
    return
  }
  $attemptPath = Join-Path $dir "$Id.relaunch.json"
  $history = @()
  $recent = @()
  $newest = $null
  $now = [datetime]::UtcNow
  if ([IO.File]::Exists($attemptPath)) {
    $history = Read-SessionArray $attemptPath
    $recent = @(foreach ($item in $history) {
      $attempt = Read-UtcTimestamp $item
      if ($attempt -gt $now) {
        if (-not $script:futureAttemptLogged) {
          Write-Log "$Id future attempt ignored"
          $script:futureAttemptLogged = $true
        }
        continue
      }
      if ($null -eq $newest -or $attempt -gt $newest) { $newest = $attempt }
      if ($attempt -ge $now.AddHours(-2)) { $attempt }
    })
  }
  if (-not $dead -or $registered -gt $dead -or $newest -gt $dead) {
    if ($Expected -and -not $DryRun) { return }
    $action = if ($dead) { 'new death' } else { 'set deadSince' }
    $dead = $scanSnapshot.CapturedAt
    if (-not $DryRun) {
      $record | Add-Member NoteProperty deadSince ($dead.ToString('o')) -Force
      Write-SessionJson $path $record
    }
    if (-not $Expected) { Write-Log "$Id $action $($dead.ToString('o'))" }
  }
  if ($Expected -and $Expected.Dead -ne $dead) { return }
  if ($recent.Count -ge 6 -or ($now-$dead).TotalHours -gt 2) {
    if (-not $DryRun) { [IO.File]::Move($path,$gaveUp) }
    Write-Log "$Id gave up"
    return
  }
  if ($newest -gt $now.AddMinutes(-9)) { return }
  $transcript = [IO.FileInfo]::new($record.transcriptPath)
  if (-not $transcript.Exists) { Write-Log "$Id transcript not found"; return }
  $written = $transcript.LastWriteTimeUtc
  if ($written -lt $dead.AddMinutes(-60) -or $written -gt $dead) { return }

  [pscustomobject]@{Id=$Id; Record=$record; Started=$started; Dead=$dead; Written=$written;
    AttemptPath=$attemptPath; History=$history}
}

# Start-Process on Windows PowerShell 5.1 joins ArgumentList with spaces. Quote each
# argument separately, doubling trailing backslashes before its closing quote.
function Join-LaunchArguments([string[]]$Values) {
  ($Values | ForEach-Object { '"' + ($_ -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"' }) -join ' '
}
function Start-Recovery($Record) {
  $exe = Join-Path $env:USERPROFILE '.local\bin\claude.exe'
  $wt = Get-Command wt.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  $launchMode = if ($wt -and -not $Record.cwd.Contains(';') -and -not $exe.Contains(';')) { 'wt' } else { 'direct' }
  if ($null -ne $env:WATCHDOG_LAUNCHER) {
    $global:LASTEXITCODE = 0
    $result = & $env:WATCHDOG_LAUNCHER -Exe $exe -Cwd $Record.cwd -SessionId $Record.sessionId -Prompt $promptText -Mode $launchMode
    if ($global:LASTEXITCODE -ne 0) { throw "launcher exit $global:LASTEXITCODE" }
    if ([int]$result -le 0) { throw 'launcher returned no valid pid' }
    return [int]$result
  }
  $arguments = @('--resume', $Record.sessionId, $promptText)
  if ($launchMode -eq 'wt') {
    $arguments = @('-w','new','-d',$Record.cwd,$exe) + $arguments
    $child = Start-Process -FilePath $wt.Source -ArgumentList (Join-LaunchArguments $arguments) -PassThru
  } else {
    # Windows PowerShell resolves WorkingDirectory as a wildcard path.
    $literalCwd = [Management.Automation.WildcardPattern]::Escape($Record.cwd)
    $child = Start-Process -FilePath $exe -WorkingDirectory $literalCwd -WindowStyle Normal -ArgumentList (Join-LaunchArguments $arguments) -PassThru
  }
  try { return $child.Id } finally { $child.Dispose() }
}

$scanLock = Open-SessionLock (Join-Path $dir '.watchdog.lock') 0
if (-not $scanLock) { exit 0 }
try {
  $script:futureAttemptLogged = $false
  try { $scanSnapshot = Read-ProcessSnapshot } catch { Write-Log "snapshot failed: $($_.Exception.Message)"; exit 0 }
  if ($scanSnapshot.Incomplete) { Write-Log 'incomplete snapshot, no launch' }
  $candidates = foreach ($file in (Get-ChildItem -LiteralPath $dir -Filter '*.json' -File)) {
    $id = $file.BaseName
    if ($id -cnotmatch $sessionIdPattern) { continue }
    $lock = Open-SessionLock (Join-Path $dir "$id.lock")
    if (-not $lock) { continue }
    try { Get-Candidate $id $scanSnapshot }
    catch { Write-Log "$id malformed or unreadable: $($_.Exception.Message)" }
    finally { $lock.Dispose() }
  }
  $dispatched = 0
  $fresh = $null
  foreach ($candidate in ($candidates | Sort-Object @{Expression='Written';Descending=$true},Id)) {
    if ($dispatched -ge 2) { break }
    $id = $candidate.Id
    if ([IO.File]::Exists($off)) { break }
    # On incomplete identity data, use that snapshot only to reconcile known live owners
    # for the rest of the scan. A slow CIM query must leave SessionStart free to register.
    if (-not $fresh -or -not $fresh.Incomplete) {
      try { $fresh = Read-ProcessSnapshot -AtDispatch }
      catch { Write-Log "$id dispatch snapshot failed: $($_.Exception.Message)"; continue }
      if ($fresh.Incomplete) { Write-Log 'incomplete snapshot, no launch' }
    }
    $lock = Open-SessionLock (Join-Path $dir "$id.lock")
    if (-not $lock) { continue }
    try {
      if ([IO.File]::Exists($off)) { break }
      $ready = Get-Candidate $id $fresh $candidate
      if (-not $ready) { continue }
      if ([IO.File]::Exists($off)) { break }
      if (-not $DryRun) {
        $attempts = $ready.History + @([datetime]::UtcNow.ToString('o'))
        Write-SessionJson $ready.AttemptPath $attempts
      }
      $dispatched++
      if ($DryRun) { Write-Log "$id would relaunch"; continue }
      # Dispatch under the session lock (review round 2): a SessionStart for this id waits until
      # the launch returns, so a stale candidate is never launched next to a new live owner.
      try {
        $launcherPid = Start-Recovery $ready.Record
        Write-Log "$id launcher pid $launcherPid"
      } catch { Write-Log "$id launch failed: $($_.Exception.Message)" }
    } catch { Write-Log "$id malformed or reservation failed: $($_.Exception.Message)"; continue }
    finally { $lock.Dispose() }
  }
} finally { $scanLock.Dispose() }
exit 0
