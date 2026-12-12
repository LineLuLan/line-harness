# Top-level Claude hook and the watchdog's shared session-file operations.
param([string]$Mode = 'start')
$hookTimer = [Diagnostics.Stopwatch]::StartNew()
$sessionIdPattern = '\A[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\z'
$cleanupReserveMs = 300

function Open-SessionLock([string]$Path, [int]$WaitMs = 500) {
  $timer = [Diagnostics.Stopwatch]::StartNew()
  do {
    try {
      if ([IO.File]::Exists($Path)) { return [IO.File]::Open($Path, 'Open', 'ReadWrite', 'None') }
      # Remove only locks we create. Cast the enum to avoid the FileStream useAsync overload.
      return [IO.FileStream]::new($Path, [IO.FileMode]::CreateNew, [IO.FileAccess]::ReadWrite,
        [IO.FileShare]::None, 1, [IO.FileOptions]::DeleteOnClose)
    } catch [IO.IOException], [UnauthorizedAccessException] {
      $remaining = $WaitMs - $timer.ElapsedMilliseconds
      if ($remaining -le 0) { return }
      [Threading.Thread]::Sleep([int][Math]::Min(20, $remaining))
    }
  } while ($timer.ElapsedMilliseconds -lt $WaitMs)
}

function Write-SessionText([string]$Path, [string]$Text) {
  $temp = $Path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
  try {
    [IO.File]::WriteAllText($temp, $Text)
    # End may publish without the lock. Retry if a racing create, delete or reader changed the target.
    for ($try = 1; ; $try++) {
      try {
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temp, $Path, [NullString]::Value) }
        else { [IO.File]::Move($temp, $Path) }
        return
      } catch [IO.IOException] {
        if ($try -ge 3) { throw }
        [Threading.Thread]::Sleep(10)
      }
    }
  } finally { [IO.File]::Delete($temp) }
}

function Write-SessionJson([string]$Path, $Value) {
  Write-SessionText $Path (ConvertTo-Json -InputObject $Value -Depth 5 -Compress)
}

function Split-SessionCommandLine([string]$Line) {
  if (-not ('WatchdogCommandLine' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
public static class WatchdogCommandLine {
    [DllImport("shell32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr CommandLineToArgvW(string commandLine, out int count);
    [DllImport("kernel32.dll")]
    private static extern IntPtr LocalFree(IntPtr memory);
    public static string[] Split(string line) {
        int count;
        IntPtr args = CommandLineToArgvW(line, out count);
        if (args == IntPtr.Zero) throw new Win32Exception();
        try {
            string[] result = new string[count];
            for (int i = 0; i < count; i++)
                result[i] = Marshal.PtrToStringUni(Marshal.ReadIntPtr(args, i * IntPtr.Size));
            return result;
        } finally { LocalFree(args); }
    }
}
'@
  }
  return ,([WatchdogCommandLine]::Split($Line))
}

function Read-SessionArray([string]$Path) {
  $json = [IO.File]::ReadAllText($Path).Trim()
  if (-not $json.StartsWith('[') -or -not $json.EndsWith(']')) { throw 'expected JSON array' }
  $items = ConvertFrom-Json -InputObject $json -ErrorAction Stop
  return ,$items
}

function Get-SessionUtc($Value) {
  if ($Value -is [datetime]) { return $Value.ToUniversalTime() }
  return [datetimeoffset]::Parse($Value, [Globalization.CultureInfo]::InvariantCulture).UtcDateTime
}

function Read-ProcessFixture([string]$Path) {
  $rows = Read-SessionArray $Path
  foreach ($row in $rows) {
    if (($row.ProcessId -isnot [int] -and $row.ProcessId -isnot [long]) -or $row.ProcessId -le 0 -or
        ($row.ParentProcessId -isnot [int] -and $row.ParentProcessId -isnot [long]) -or $row.ParentProcessId -lt 0 -or
        [string]::IsNullOrWhiteSpace($row.Name) -or $row.Name -isnot [string] -or
        -not $row.PSObject.Properties['CommandLine'] -or ($null -ne $row.CommandLine -and $row.CommandLine -isnot [string]) -or
        ($row.CreationDate -isnot [string] -and $row.CreationDate -isnot [datetime])) { throw 'invalid process row' }
    $null = Get-SessionUtc $row.CreationDate
  }
  return ,$rows
}

function Get-CimTimeoutSeconds {
  param([long]$LookupRemainingMs)
  # The caller already subtracted the cleanup reserve. CIM takes max(1, ceil(remaining ms / 1000)).
  [int][Math]::Max(1, [Math]::Ceiling($LookupRemainingMs / 1000.0))
}

function Find-SessionOwner {
  param($HookPid, $Tree, $Timer, $LookupDeadlineMs, [int]$FixtureDelayMs)
  if ($null -ne $Tree -and $FixtureDelayMs -gt 0) { [Threading.Thread]::Sleep($FixtureDelayMs) }
  $seen = @{}
  $cursor = $HookPid
  $childStart = $null
  for ($hop = 0; $hop -le 8; $hop++) {
    $remaining = $LookupDeadlineMs - $Timer.ElapsedMilliseconds
    if ($remaining -le 0 -or $seen.ContainsKey($cursor)) { return }
    $seen[$cursor] = $true
    $row = if ($null -ne $Tree) { $Tree[$cursor] } else {
      Get-CimInstance Win32_Process -Filter "ProcessId=$cursor" -Property ProcessId,Name,ParentProcessId,CreationDate,CommandLine -OperationTimeoutSec (Get-CimTimeoutSeconds $remaining) -ErrorAction Stop
    }
    if (-not $row) { return }
    $rowStart = Get-SessionUtc $row.CreationDate
    if ($null -ne $childStart -and $rowStart -gt $childStart) { return }
    if ($hop -gt 0 -and $row.Name -eq 'claude.exe') { return $row }
    $childStart = $rowStart
    $cursor = [int]$row.ParentProcessId
  }
}

if ($MyInvocation.InvocationName -eq '.') { return }

$ErrorActionPreference = 'Stop'
try {
  $reader = [IO.StreamReader]::new([Console]::OpenStandardInput(), [Text.Encoding]::UTF8, $true)
  try { $request = ConvertFrom-Json -InputObject ($reader.ReadToEnd().TrimStart([char]0xFEFF)) }
  finally { $reader.Dispose() }
  $id = $request.session_id
  if ($request -isnot [pscustomobject] -or $request.agent_id -or $id -isnot [string] -or $id -cnotmatch $sessionIdPattern -or
      $Mode -notin 'start','end') { exit 0 }
  $state = if ($env:OVERNIGHT_STATE_DIR) { $env:OVERNIGHT_STATE_DIR } else { Join-Path $env:USERPROFILE '.claude\state' }
  $dir = Join-Path $state 'sessions'
  $lockPath = Join-Path $dir "$id.lock"
  $endedPath = Join-Path $dir "$id.ended"
  if ($Mode -eq 'end') {
    $endedAt = [datetime]::UtcNow.ToString('o')
    [void][IO.Directory]::CreateDirectory($dir)
    $markerLock = Open-SessionLock $lockPath 200
    try { Write-SessionText $endedPath $endedAt }
    finally { if ($markerLock) { $markerLock.Dispose() } }
  } elseif ($request.source -isnot [string] -or [string]::IsNullOrWhiteSpace($request.source)) { exit 0 }

  $hookPid = $PID
  # SessionStart has no short deadline; SessionEnd gets timeout 10 in settings.json and Windows
  # allows about 5 s on window close. Host 2026-12-05: per-hop CIM took over 1 s under memory pressure.
  $budgetMs = if ($Mode -eq 'start') { 5000 } else { 3000 }
  $lookupDeadlineMs = $budgetMs - $cleanupReserveMs
  if ($hookTimer.ElapsedMilliseconds -ge $lookupDeadlineMs) { exit 0 }
  $tree = $null
  $delay = 0
  if ($null -ne $env:WATCHDOG_PROCESS_JSON) {
    $tree = @{}
    foreach ($row in (Read-ProcessFixture $env:WATCHDOG_PROCESS_JSON)) { $tree[[int]$row.ProcessId] = $row }
    $delay = [int]$env:WATCHDOG_TEST_LOOKUP_DELAY_MS
  }
  if ($null -ne $tree -and $delay -le 0) {
    $owner = Find-SessionOwner $hookPid $tree $hookTimer $lookupDeadlineMs
  } else {
    # CIM's timeout has whole-second granularity. A later hop can have only milliseconds left.
    $query = [powershell]::Create()
    $pending = $null
    try {
      [void]$query.AddScript("function Get-SessionUtc { ${function:Get-SessionUtc} }").AddStatement()
      [void]$query.AddScript("function Get-CimTimeoutSeconds { ${function:Get-CimTimeoutSeconds} }").AddStatement()
      [void]$query.AddScript(${function:Find-SessionOwner}.ToString()).AddArgument($hookPid).AddArgument($tree).AddArgument($hookTimer).AddArgument($lookupDeadlineMs).AddArgument($delay)
      $pending = $query.BeginInvoke()
      $remaining = [int][Math]::Max(0, $lookupDeadlineMs - $hookTimer.ElapsedMilliseconds)
      if (-not $pending.AsyncWaitHandle.WaitOne($remaining)) { [Environment]::Exit(0) }
      $owner = $query.EndInvoke($pending) | Select-Object -First 1
    } finally {
      if ($pending -and -not $pending.IsCompleted) { [void]$query.BeginStop($null, $null) }
      else { $query.Dispose() }
    }
  }
  if (-not $owner -or $hookTimer.ElapsedMilliseconds -ge $lookupDeadlineMs) { exit 0 }
  $start = Get-SessionUtc $owner.CreationDate
  if ($Mode -eq 'start') {
    if ($owner.CommandLine -like '*-*') {
      $argv = Split-SessionCommandLine $owner.CommandLine
      if ($argv -ccontains '-p' -or $argv -ccontains '--print') { exit 0 }
    }
    if ($request.cwd -isnot [string] -or -not $request.cwd -or $request.transcript_path -isnot [string] -or -not $request.transcript_path) { exit 0 }
    [void][IO.Directory]::CreateDirectory($dir)
  }
  $path = Join-Path $dir "$id.json"
  $remaining = $lookupDeadlineMs - $hookTimer.ElapsedMilliseconds
  if ($remaining -le 0) { exit 0 }
  $lockWaitMs = if ($Mode -eq 'start') { 2000 } else { 500 }
  $lock = Open-SessionLock $lockPath ([Math]::Min($lockWaitMs, $remaining))
  if (-not $lock) { exit 0 }
  try {
    if ($hookTimer.ElapsedMilliseconds -ge $lookupDeadlineMs) { exit 0 }
    $old = $null
    if ([IO.File]::Exists($path)) {
      try { $old = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($path)) }
      catch { if ($Mode -ne 'start') { exit 0 } }
    }
    if ($Mode -eq 'start') {
      $record = [ordered]@{sessionId=$id; cwd=$request.cwd; transcriptPath=$request.transcript_path;
        pid=[int]$owner.ProcessId; pidStartUtc=$start.ToString('o'); registeredAt=[datetime]::UtcNow.ToString('o');
        source=$request.source}
      if ($old.sessionId -eq $id -and $old.PSObject.Properties['deadSince']) { $record.deadSince = $old.deadSince }
      [IO.File]::Delete((Join-Path $dir "$id.gaveup.json"))
      [IO.File]::Delete($endedPath)
      Write-SessionJson $path $record
    } elseif ($old.sessionId -eq $id -and $old.pid -eq $owner.ProcessId -and (Get-SessionUtc $old.pidStartUtc) -eq $start) {
      [IO.File]::Delete($path)
    }
  } finally { $lock.Dispose() }
} catch {
  # A failed lookup or owner update must stay silent; an end marker already published still applies.
  $null = $_
}
exit 0
