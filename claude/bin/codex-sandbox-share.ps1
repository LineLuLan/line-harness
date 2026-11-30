# codex-sandbox-share.ps1 - make an extra Codex account home share the main home's Windows sandbox state.
# Intent: stop the UAC "set up sandbox" ping-pong. Each CODEX_HOME kept its own copy of the
#   CodexSandboxOffline/Online passwords; when one home re-provisioned, the other's copy went stale
#   and it asked for elevated setup again (2026-11-23: 7 re-provisions 15:09-15:28, main vs codex2).
# Status: one-off fix, run by Line. Next: codex-acc.ps1 add should junction these folders too.
# Confidence: high on cause (sandbox logs), medium on fix (verify with the next codex-do run).
param([string]$Account = 'codex2', [switch]$Force)
$ErrorActionPreference = 'Stop'
$main  = Join-Path $env:USERPROFILE '.codex'
$acc   = Join-Path $env:USERPROFILE ".codex-accounts\$Account"
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
if (-not (Test-Path -LiteralPath $acc)) { throw "No account home: $acc" }
$busy = Get-CimInstance Win32_Process -Filter "Name='codex.exe'"
if ($busy -and -not $Force) { throw "codex.exe is running (PID $(@($busy.ProcessId) -join ', ')). Wait for the runs to finish, then run this again." }

# Keep the newest password file: it matches the passwords Windows has now.
$mainUsers = Join-Path $main '.sandbox-secrets\sandbox_users.json'
$accUsers  = Join-Path $acc  '.sandbox-secrets\sandbox_users.json'
$accLinked = (Get-Item -LiteralPath (Join-Path $acc '.sandbox-secrets') -Force).Attributes -band [IO.FileAttributes]::ReparsePoint
if (-not $accLinked -and (Test-Path $accUsers) -and ((Get-Item $accUsers).LastWriteTime -gt (Get-Item $mainUsers).LastWriteTime)) {
  Copy-Item $mainUsers "$mainUsers.bak-$stamp"
  Copy-Item $accUsers $mainUsers -Force
  foreach ($f in 'setup_marker.json', 'deny_read_acl_state.json') {
    $src = Join-Path $acc ".sandbox\$f"; $dst = Join-Path $main ".sandbox\$f"
    if (Test-Path $src) { if (Test-Path $dst) { Copy-Item $dst "$dst.bak-$stamp" }; Copy-Item $src $dst -Force }
  }
  Write-Host "Took the newer sandbox state from $Account into main (old main copies kept as *.bak-$stamp)."
}

foreach ($d in '.sandbox', '.sandbox-secrets') {
  $link = Join-Path $acc $d
  $item = Get-Item -LiteralPath $link -Force -ErrorAction SilentlyContinue
  if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { Write-Host "$d already linked"; continue }
  if ($item) { Rename-Item -LiteralPath $link -NewName "$d.bak-$stamp" }
  New-Item -ItemType Junction -Path $link -Target (Join-Path $main $d) | Out-Null
  Write-Host "$Account\$d -> main\$d"
}
Write-Host 'Done. Both accounts now use one sandbox password store.'
