# Intent: SessionStart reminder when docker-gc found >= 10 GB to reclaim (Line, 2026-12-12).
# Status: reads <state>\docker-gc-report.json only. Next: none. Blockers: none. Confidence: manual fixtures.
$ErrorActionPreference = 'Stop'
try {
    $state = if ($env:CODEX_DO_STATE_DIR) { $env:CODEX_DO_STATE_DIR } else { Join-Path $HOME '.claude/state' }
    $r = [IO.File]::ReadAllText((Join-Path $state 'docker-gc-report.json')) | ConvertFrom-Json
    if ($r.complete -ne $true) { exit 0 }  # incomplete inventory inflates CANDIDATE; never advertise it
    $utc = [datetime]::Parse($r.utc, [cultureinfo]::InvariantCulture).ToUniversalTime()
    $dead = [double]$r.deadBytes; $cand = [double]$r.candidateBytes
    if ([datetime]::UtcNow - $utc -lt [timespan]::FromDays(8) -and ($dead + $cand) -ge 10e9) {
        '[docker-gc] about {0:N1} GB estimated in old objects (dead {1:N1} GB, candidates {2:N1} GB; images share layers, old cache may not be reclaimable) at {3:yyyy-MM-dd}: run ~/.claude/bin/docker-gc.ps1 -Report, review with Line' -f (($dead + $cand) / 1e9), ($dead / 1e9), ($cand / 1e9), $utc
    }
} catch { }  # a reminder must never block session start; a missing or bad report means no reminder
exit 0
