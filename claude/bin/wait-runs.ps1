# Wait for codex-do runs (and optionally a log line), then exit so the background task wakes the session.
# Fix for the 2026-12-04 zombie: `powershell -File x.ps1 -Runs a,b` passes "a,b" as ONE string, so the old
# watcher looked for a run dir that did not exist and looped forever. Runs are now split here, every run dir
# must exist, and the wait always ends after -MaxMin (a timeout also wakes the session).
# Usage: powershell -NoProfile -File wait-runs.ps1 -Runs "id1,id2" [-Log path -Pattern 'ALL DONE'] [-MaxMin 40] [-StaleMin 15]
param([string]$Runs = '', [string]$Log = '', [string]$Pattern = '', [int]$MaxMin = 40, [int]$StaleMin = 15, [string]$Session = $env:CLAUDE_CODE_SESSION_ID)
$state = if ($env:OVERNIGHT_STATE_DIR) { $env:OVERNIGHT_STATE_DIR } else { Join-Path $env:USERPROFILE '.claude\state' }
$root = Join-Path $state 'runs'
$ids = @($Runs -split '[,;\s]+' | Where-Object { $_ })
if (-not $ids.Count -and -not $Log) { 'USAGE: give -Runs and/or -Log'; exit 2 }
foreach ($id in $ids) { if (-not (Test-Path (Join-Path $root $id))) { "MISSING run $id"; exit 2 } }
if ($Log -and -not $Pattern) { 'USAGE: -Log needs -Pattern'; exit 2 }
$start = Get-Date
$dir = [IO.Directory]::CreateDirectory((Join-Path $state 'wait-runs')).FullName
$marker = Join-Path $dir "$PID.json"
try {
  @{pid=$PID; session=$Session; runs=$ids; started=$start.ToString('o')} | ConvertTo-Json -Compress |
    Set-Content -LiteralPath "$marker.tmp" -Encoding utf8 -ErrorAction Stop
  Move-Item -LiteralPath "$marker.tmp" -Destination $marker -Force -ErrorAction Stop
  while ($true) {
    $firstDone = $null
    $stale = $null
    $status = foreach ($id in $ids) {
      $d = Join-Path $root $id
      $exit = Join-Path $d 'exit.txt'
      if (Test-Path -LiteralPath $exit) {
        "DONE $id exit=" + (Get-Content -LiteralPath $exit -Raw).Trim()
        if (-not $firstDone) { $firstDone = $id }
      } else {
        "RUNNING $id"
        $o = Get-Item -LiteralPath (Join-Path $d 'out.log') -ErrorAction SilentlyContinue
        if (-not $stale -and $o -and ((Get-Date) - $o.LastWriteTime).TotalMinutes -gt $StaleMin) { $stale = $id }
      }
    }
    $reason = if ($firstDone) { "First finished run: $firstDone" }
      elseif ($stale) { "STALE $stale (out.log unchanged ${StaleMin}+ min)" }
      elseif ($Log -and (Test-Path $Log) -and (Select-String -Path $Log -Pattern $Pattern -Quiet)) { "LOG MATCH $Pattern in $Log" }
      elseif (((Get-Date) - $start).TotalMinutes -ge $MaxMin) { "TIMEOUT after $MaxMin min; still running: $($ids -join ',')" }
    if ($reason) { $status; $reason; exit 0 }
    Start-Sleep -Seconds 20
  }
} finally {
  Remove-Item -LiteralPath $marker,"$marker.tmp" -Force -ErrorAction SilentlyContinue
}
