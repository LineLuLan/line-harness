# Intent: let Line's writable wrappers wait without depending on their launchers.
# Status: removing queued under the mutex reserves the slot until exit or process death.
# Next: host four-run test. Blockers: WMI in the sandbox. Confidence: local PID and queue fixtures.
param(
  [Parameter(Mandatory)][string]$RunFolder,
  [Parameter(Mandatory)][ValidateRange(1,16)][int]$Max,
  [double]$TimeoutMin = 120,
  [ValidateRange(1,2147483647)][int]$PollSec = 5,
  [ValidateRange(1,2147483647)][int]$HeartbeatSec = 60
)
$ErrorActionPreference = 'Stop'
$RunFolder = [IO.Path]::GetFullPath($RunFolder).TrimEnd('\','/')
$runs = [IO.Path]::GetDirectoryName($RunFolder)
$marker = Join-Path $RunFolder 'queued'
$log = Join-Path $RunFolder 'queue.log'
$utf8 = New-Object Text.UTF8Encoding($false)
$mutex = $null

function Write-SlotLog([string]$Text) {
  [IO.File]::AppendAllText($log, $Text + "`n", $utf8)
}

# Intent: retain Line's wrapper identity even if the launcher dies before updating run.json.
# Status: publish before enqueue. Next: compare with the WMI launch PID on the host.
# Blockers: sandbox WMI. Confidence: forced native fallback and PID reuse fixtures.
function Get-SlotWrapper {
  try {
    $parentId = [int](Get-CimInstance -ClassName Win32_Process -Filter "ProcessId = $PID" -Property ParentProcessId -ErrorAction Stop).ParentProcessId
    if ($parentId -le 0) { throw 'missing parent process' }
  } catch {
    if (-not ('CodexSlotParent' -as [type])) {
      Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class CodexSlotParent {
    [DllImport("ntdll.dll")]
    private static extern int NtQueryInformationProcess(IntPtr process, int infoClass,
        [Out] IntPtr[] info, int size, out int length);
    public static int GetParentId() {
        // PROCESS_BASIC_INFORMATION ends with the parent PID on both x86 and x64.
        var info = new IntPtr[6];
        int size = info.Length * IntPtr.Size, length;
        int status = NtQueryInformationProcess(new IntPtr(-1), 0, info, size, out length);
        if (status != 0 || length != size) throw new InvalidOperationException("Parent lookup failed: " + status);
        return info[5].ToInt32();
    }
}
'@
    }
    $parentId = [CodexSlotParent]::GetParentId()
  }
  $parent = Get-Process -Id $parentId -ErrorAction Stop
  try {
    $created = $parent.StartTime.ToUniversalTime()
    if ($parent.HasExited -or $created -gt (Get-Process -Id $PID).StartTime.ToUniversalTime()) { throw 'wrapper exited or PID reused' }
    return @{ wrapperPid = $parentId; wrapperCreationDate = $created.ToString('o') }
  } finally { $parent.Dispose() }
}

function Test-SlotProcess([int]$ProcessId, $CreationDate) {
  # Match Test-DispatchProcessAlive, including WMI's creation-time tolerance.
  if ($ProcessId -le 0 -or -not $CreationDate) { return $false }
  $process = $null
  try {
    $process = Get-Process -Id $ProcessId -ErrorAction Stop
    $delta = $process.StartTime.ToUniversalTime() - ([datetime]$CreationDate).ToUniversalTime()
    return (-not $process.HasExited -and [math]::Abs($delta.TotalSeconds) -lt 1)
  } catch { return $false }
  finally { if ($process) { $process.Dispose() } }
}

function Test-SlotTree([string]$Folder) {
  $text = Read-CodexSharedText "$Folder\tree.json"
  if ($text) {
    foreach ($entry in @($text | ConvertFrom-Json | ForEach-Object { $_ })) {
      if (Test-SlotProcess $entry.pid $entry.created) { return $true }
    }
  }
  return $false
}

function Get-SlotState {
  $occupied = 0
  $first = $true
  foreach ($folder in [IO.Directory]::EnumerateDirectories($runs)) {
    if ($folder -eq $RunFolder -or [IO.File]::Exists("$folder\exit.txt") -or
        -not [IO.File]::Exists("$folder\run.json")) { continue }
    # The launcher briefly holds an exclusive handle while publishing the PID.
    # Supervisor touch-up (review R2 P2): malformed metadata in one folder must not fail the
    # whole helper open. A fresh unreadable run (written in the last 120 s) counts as occupied.
    try {
      $run = Read-CodexRunMetadata -Folder $folder
      if ($run.engine -eq 'grok' -or $run.requestedSandbox -eq 'read-only') { continue }
      $identity = $run
      if ([int]$identity.wrapperPid -le 0) {
        $identity = Read-CodexSharedText "$folder\slot.json" | ConvertFrom-Json
      }
    } catch {
      if ([IO.File]::GetLastWriteTimeUtc("$folder\run.json") -ge [datetime]::UtcNow.AddSeconds(-120)) { $occupied++ }
      continue
    }
    $pending = [int]$identity.wrapperPid -le 0
    $live = -not $pending -and (Test-SlotProcess $identity.wrapperPid $identity.wrapperCreationDate)
    if ([IO.File]::Exists("$folder\queued")) {
      if ($live -or $pending) {
        $stamp = Read-CodexSharedText "$folder\queued"
        if ($stamp) {
          $other = [datetimeoffset]::Parse($stamp)
          if ($pending -and $other -lt [datetimeoffset]::UtcNow.AddSeconds(-120)) { continue }
          if ($other -lt $enqueued -or ($other -eq $enqueued -and $run.runId -lt $self.runId)) { $first = $false }
        }
      }
      continue
    }
    if ($live -or ($pending -and $run.startedUtc -and ([datetime]$run.startedUtc).ToUniversalTime() -ge [datetime]::UtcNow.AddSeconds(-120)) -or
        (Test-SlotTree $folder)) { $occupied++ }
  }
  return @{ Occupied = $occupied; First = $first }
}

try {
  . (Join-Path $PSScriptRoot 'codex-sandbox-lib.ps1')
  $timer = [Diagnostics.Stopwatch]::StartNew()
  $timeout = [timespan]::FromMinutes($TimeoutMin)
  $pollMs = [math]::Min(60, [math]::Min($HeartbeatSec, $PollSec)) * 1000
  $nextBeat = [timespan]::Zero
  $reported = $false
  $slot = Get-SlotWrapper
  [IO.File]::WriteAllText("$RunFolder\slot.json.tmp", ($slot | ConvertTo-Json -Compress), $utf8)
  [IO.File]::Move("$RunFolder\slot.json.tmp", "$RunFolder\slot.json")
  # Supervisor touch-up (review R2 P1): take the enqueue timestamp and publish the marker
  # while holding the slot mutex, so no waiter can decide FIFO between another run's
  # timestamp and its marker. Holders keep the mutex only for a scan; after 30 s the
  # marker is published anyway (best-effort order, cap rules unchanged).
  $mutex = New-Object Threading.Mutex($false, 'Local\codex-do-worker-slot')
  $enqueueHeld = $false
  try {
    try { $enqueueHeld = $mutex.WaitOne(30000) }
    catch [Threading.AbandonedMutexException] { $enqueueHeld = $true }
    $stamp = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [cultureinfo]::InvariantCulture)
    $enqueued = [datetimeoffset]::Parse($stamp)
    [IO.File]::WriteAllText("$marker.tmp", $stamp, $utf8)
    [IO.File]::Move("$marker.tmp", $marker)
  } finally { if ($enqueueHeld) { $mutex.ReleaseMutex() } }
  $self = Read-CodexRunMetadata -Folder $RunFolder
  if ($self.engine -eq 'grok' -or $self.requestedSandbox -eq 'read-only') { exit 0 }
  while ($true) {
    $held = $false
    try {
      $waitMs = [int][math]::Max(0.0, [math]::Min([double]$pollMs, ($timeout - $timer.Elapsed).TotalMilliseconds))
      try { $held = $mutex.WaitOne($waitMs) }
      catch [Threading.AbandonedMutexException] { $held = $true }
      if ($held) {
        $state = Get-SlotState
        if ($state.Occupied -lt $Max -and $state.First) {
          Write-SlotLog "granted $([datetime]::UtcNow.ToString('o'))"
          [IO.File]::Delete($marker)
          break
        }
        if (-not $reported -and $state.Occupied -ge $Max) {
          Write-SlotLog "queued: $($state.Occupied)/$Max writable runs active; this run starts when a slot frees"
          $reported = $true
        }
      }
    } finally { if ($held) { $mutex.ReleaseMutex() } }
    if ($timer.Elapsed -ge $timeout) {
      Write-SlotLog "queue-timeout $([datetime]::UtcNow.ToString('o'))"
      break
    }
    if ($timer.Elapsed -ge $nextBeat) {
      $now = [datetime]::UtcNow
      Write-SlotLog "heartbeat $($now.ToString('o'))"
      [IO.File]::SetLastWriteTimeUtc("$RunFolder\out.log", $now)
      [IO.File]::WriteAllText("$RunFolder\activity.txt", $now.ToString('o'), $utf8)
      $nextBeat = $timer.Elapsed.Add([timespan]::FromSeconds($HeartbeatSec))
    }
    if ($held) { Start-Sleep -Milliseconds $waitMs }
  }
} catch {
  Write-SlotLog "slot-error $($_.Exception.Message)"
} finally {
  if ($mutex) { $mutex.Dispose() }
  [IO.File]::Delete($marker)
  [IO.File]::Delete("$marker.tmp")
}
exit 0
