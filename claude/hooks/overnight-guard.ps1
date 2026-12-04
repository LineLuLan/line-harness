# Overnight guard (Line, 2026-12-04). Active while ~/.claude/state/overnight.on holds a future ISO time.
# PreToolUse AskUserQuestion: deny (a dialog blocked session ea625a11 for 5.7 h while Line slept).
# Stop: block ending a turn when no wait-runs.ps1 watcher is alive (session 82b631d0 idled 4.8 h).
param([ValidateSet('ask', 'stop', 'prompt')][string]$Mode = 'ask')
$state = if ($env:OVERNIGHT_STATE_DIR) { $env:OVERNIGHT_STATE_DIR } else { Join-Path $env:USERPROFILE '.claude\state' }
$flag = Join-Path $state 'overnight.on'
if (-not (Test-Path $flag)) { exit 0 }
try { $until = [datetime](Get-Content -LiteralPath $flag -Raw -ErrorAction Stop).Trim() } catch { exit 0 }
if ((Get-Date) -gt $until) { exit 0 }
$stdin = New-Object IO.StreamReader([Console]::OpenStandardInput(), (New-Object Text.UTF8Encoding($false)), $true)
try { $request = $stdin.ReadToEnd().TrimStart([char]0xFEFF) | ConvertFrom-Json -ErrorAction Stop } catch { exit 0 }
if ($Mode -eq 'prompt') {
  # Background-task notifications (<task-notification>) and slash commands also fire UserPromptSubmit; they are not Line (found 2026-12-04).
  if ($null -eq $request.prompt -or ([string]$request.prompt).TrimStart() -match '^[<\/]' -or $request.prompt -match 'qua dem|qua \u0111\u00eam|toi ngu|t\u00f4i ng\u1ee7|overnight') { exit 0 }
  $archive = Join-Path $state ('overnight.off-' + (Get-Date -Format yyyyMMdd-HHmmss))
  # Only the prompt that claims the flag should disable the task and announce the change.
  try { Move-Item -LiteralPath $flag -Destination $archive -Force -ErrorAction Stop } catch { exit 0 }
  $scheduler = if ($env:OVERNIGHT_SCHTASKS) { $env:OVERNIGHT_SCHTASKS } else { 'schtasks.exe' }
  $arguments = '/change /tn claude-overnight-watchdog /disable'
  if ([IO.Path]::GetExtension($scheduler) -eq '.ps1') {
    $arguments = "-NoProfile -NonInteractive -File `"$scheduler`" $arguments"
    $scheduler = Join-Path $PSHOME 'powershell.exe'
  }
  $task = $null
  try {
    $task = Start-Process -FilePath $scheduler -ArgumentList $arguments -WindowStyle Hidden -PassThru -ErrorAction Stop
    if (-not $task.WaitForExit(850)) { $task.Kill(); throw 'timed out' }
    if ($task.ExitCode -ne 0) { throw "exit $($task.ExitCode)" }
  } catch {
    Add-Content -LiteralPath (Join-Path $state 'overnight-watchdog.log') -Value ("{0:yyyy-MM-dd HH:mm:ss} watchdog disable failed: {1}" -f (Get-Date), $_.Exception.Message) -Encoding utf8 -ErrorAction SilentlyContinue
  } finally { if ($task) { $task.Dispose() } }
  '[overnight] Line is back: overnight flag cleared, watchdog disabled.'
  exit 0
}
if ($Mode -eq 'ask') {
  if ($request.tool_name -ne 'AskUserQuestion') { exit 0 }
  $reason = "Overnight mode until $($until.ToString('HH:mm')): Line is asleep and a dialog blocks the whole session. Take the recommended option, record the decision for Line in the morning report, and continue. For a hard-stop gate (commit, push, PR, DB, prod, secrets) stop only that slice and move to the next."
  @{ hookSpecificOutput = [ordered]@{ hookEventName = 'PreToolUse'; permissionDecision = 'deny'; permissionDecisionReason = $reason } } | ConvertTo-Json -Compress -Depth 4
  exit 0
}
if ($request.stop_hook_active) { exit 0 }
$watchers = foreach ($file in (Get-ChildItem -LiteralPath (Join-Path $state 'wait-runs') -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
  try {
    $marker = Get-Content -LiteralPath $file.FullName -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ($marker.session -isnot [string] -or ($marker.session -and $marker.session -cne $request.session_id)) { continue }
    $watcherPid = [int]$marker.pid
    if ($watcherPid -gt 0 -and $file.BaseName -eq [string]$watcherPid) { "ProcessId=$watcherPid" }
  } catch { continue }
}
if ($watchers) {
  $live = Get-CimInstance Win32_Process -Filter ($watchers -join ' OR ') -OperationTimeoutSec 1 -ErrorAction SilentlyContinue
  if ($live | Where-Object { $_.CommandLine -match 'wait-runs\.ps1' }) { exit 0 }
}
$reason = "Overnight mode until $($until.ToString('HH:mm')): no wait-runs.ps1 watcher is running, so nothing will wake this session. Start one in the background (powershell -NoProfile -File `"$env:USERPROFILE\.claude\bin\wait-runs.ps1`" -Runs <ids> -MaxMin 40) or continue with the next task. If all overnight work is finished, delete ~/.claude/state/overnight.on first."
@{ decision = 'block'; reason = $reason } | ConvertTo-Json -Compress
exit 0
