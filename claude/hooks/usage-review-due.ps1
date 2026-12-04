# Intent: remind Line's supervisor when the scheduled usage review is due.
# Status: SessionStart hook. Next: supervisor installs the dated marker.
# Blockers: none. Confidence: covered by usage-report-selftest.ps1.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
try {
    $state = if ($env:CODEX_DO_STATE_DIR) { $env:CODEX_DO_STATE_DIR } else { Join-Path $HOME '.claude/state' }
    $path = Join-Path $state 'usage-review.due'
    $reader = [IO.File]::OpenText($path)
    try { $line = $reader.ReadLine() } finally { $reader.Dispose() }
    if ($line -match '^(\d{4}-\d{2}-\d{2})\|(.+)$') {
        $stamp = $Matches[1]
        $command = $Matches[2].Trim()
        $due = [datetime]::ParseExact($stamp, 'yyyy-MM-dd', [cultureinfo]::InvariantCulture)
        if ($command -and [datetime]::Today -ge $due) {
            "[usage-review] due since ${stamp}: run $command, review with Line, then delete $path"
        }
    }
} catch { }
exit 0
