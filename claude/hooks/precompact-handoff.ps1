# PreCompact stdout supplies instructions to the compaction summary.
# Intent: retain resumable work for Line. Status: fixture-covered. Next: none. Blockers: none. Confidence: timed process tests.
try {
    $ErrorActionPreference = 'Stop'
    $project = $env:CLAUDE_PROJECT_DIR
    if (-not $project) {
        $project = (Get-Location).ProviderPath
        $dir = [IO.DirectoryInfo]::new($project)
        while ($dir) {
            if (Test-Path -LiteralPath (Join-Path $dir.FullName '.git')) { $project = $dir.FullName; break }
            $dir = $dir.Parent
        }
    }
    $newest = $null
    foreach ($root in @($env:USERPROFILE, $project)) {
        $directory = [IO.DirectoryInfo]::new([IO.Path]::Combine($root, '.handoff'))
        if (-not $directory.Exists) { continue }
        foreach ($file in $directory.EnumerateFiles('*.md')) {
            if ($file.Extension -ieq '.md' -and ($null -eq $newest -or $file.LastWriteTimeUtc -gt $newest.LastWriteTimeUtc)) {
                $newest = $file
            }
        }
    }
    $summary = "Keep the current task and its next step, every in-flight runId, packet path and worktree path, decisions waiting for Line, commits not yet pushed, and the rules Line gave in this session. Include the newest .handoff file path when available."
    if ($newest) { $summary += " Newest handoff: $($newest.FullName)" }
    [Console]::Out.WriteLine($summary)
    # Evidence trail (Line 2026-11-22: prove compaction runs): one line per PreCompact call; never fails the hook.
    try {
        $trigger = 'unknown'
        if ([Console]::IsInputRedirected) { $in = [Console]::In.ReadToEnd(); if ($in -match '"trigger"\s*:\s*"(\w+)"') { $trigger = $Matches[1] } }
        $logDir = Join-Path $env:TEMP 'ultrathink-status'
        [void][IO.Directory]::CreateDirectory($logDir)
        [IO.File]::AppendAllText((Join-Path $logDir 'precompact.log'), ('{0:o} trigger={1} session={2}' -f [DateTime]::Now, $trigger, $env:CLAUDE_CODE_SESSION_ID) + [Environment]::NewLine)
    } catch {}
}
catch {}
exit 0
