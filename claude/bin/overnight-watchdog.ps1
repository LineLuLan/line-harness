# Overnight watchdog (Line, 2026-12-04): if the named Claude Code session process is gone
# (for example killed when RAM ran out), open it again with --resume and a continue prompt.
# Config: ~/.claude/state/overnight-watchdog.json {sessionId, cwd, until, prompt, cooldownMin, aliveMin}
# Remove the config file (or let "until" pass) to turn the watchdog off.
param([switch]$DryRun)
$ErrorActionPreference = 'Stop'
$state = if ($env:OVERNIGHT_STATE_DIR) { $env:OVERNIGHT_STATE_DIR } else { Join-Path $env:USERPROFILE '.claude\state' }
$cfgPath = Join-Path $state 'overnight-watchdog.json'
$log = Join-Path $state 'overnight-watchdog.log'
function Write-Log([string]$m) { Add-Content -Path $log -Value ("{0:yyyy-MM-dd HH:mm:ss} {1}" -f (Get-Date), $m) -Encoding utf8 }
if (-not (Test-Path $cfgPath)) { exit 0 }
$cfg = Get-Content $cfgPath -Raw | ConvertFrom-Json
if ((Get-Date) -gt [datetime]$cfg.until) { exit 0 }
$id = [string]$cfg.sessionId
$alive = @(Get-CimInstance Win32_Process -Filter "Name='claude.exe'" | Where-Object { $_.CommandLine -and $_.CommandLine.Contains($id) })
if ($alive.Count -gt 0) { exit 0 }
$projects = if ($env:OVERNIGHT_PROJECTS_DIR) { $env:OVERNIGHT_PROJECTS_DIR } else { Join-Path $env:USERPROFILE '.claude\projects' }
# Sessions started without --resume may have no id in the command line. Use the newest matching transcript.
$transcript = Get-ChildItem -LiteralPath $projects -Directory -ErrorAction SilentlyContinue | ForEach-Object {
  Get-Item -LiteralPath (Join-Path $_.FullName "$id.jsonl") -ErrorAction SilentlyContinue
} | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
if (-not $transcript) { Write-Log "session $id transcript not found"; exit 0 }
$aliveMin = if ($null -ne $cfg.aliveMin) { [double]$cfg.aliveMin } else { 50 }
if (([datetime]::UtcNow - $transcript.LastWriteTimeUtc).TotalMinutes -le $aliveMin) { exit 0 }
$stamp = Join-Path $state 'overnight-watchdog.last'
if (Test-Path $stamp) {
  $last = (Get-Item $stamp).LastWriteTime
  if (((Get-Date) - $last).TotalMinutes -lt [double]$cfg.cooldownMin) { Write-Log "session $id gone; cooldown active, skip"; exit 0 }
}
if ($DryRun) { Write-Log "session $id gone; would relaunch"; exit 0 }
Set-Content -Path $stamp -Value (Get-Date -Format o) -Encoding utf8
$exe = Join-Path $env:USERPROFILE '.local\bin\claude.exe'
try {
  $p = Start-Process -FilePath $exe -ArgumentList @('--resume', $id, ('"' + ([string]$cfg.prompt).Replace('"', "'") + '"')) -WorkingDirectory $cfg.cwd -PassThru
  Write-Log "session $id gone; relaunched pid=$($p.Id)"
} catch { Write-Log "relaunch failed: $($_.Exception.Message)" }
