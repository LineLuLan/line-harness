# Intent: route Claude Agent calls to Codex when quota is available.
# Status: fixture-covered. Next: supervisor wires this hook. Blockers: none. Confidence: timed process checks.
$statusFolder = 'ultrathink-status'
$invariant = [Globalization.CultureInfo]::InvariantCulture
$fableReasons = 'critical-final|astra-fail|root-cause|line-asked|council|hard-impl'
# Touch-up 2026-12-04 (Astra r1+r2 P1): the four old reasons keep their legacy \s* match;
# the two new reasons must sit on the marker line (horizontal whitespace only).
$fableMarkerPattern = "(?im)^\s*FABLE-OK:\s*(critical-final|astra-fail|root-cause|line-asked)\b|^[ \t]*FABLE-OK:[ \t]*(council|hard-impl)\b"
$lineApprovalPattern = '(?im)^[ \t]*LINE-OK:[ \t]*\S+'

function ConvertTo-FiniteNumber($value) {
    $number = 0.0
    if ([double]::TryParse([string]$value, [Globalization.NumberStyles]::Float, $invariant, [ref]$number) -and
        -not [double]::IsNaN($number) -and -not [double]::IsInfinity($number)) {
        return $number
    }
}

function Get-CodexUsedPercent {
    try {
        $path = $env:CODEX_USAGE_FILE
        if (-not $path) { $path = [IO.Path]::Combine($env:TEMP, $statusFolder, 'codex-usage.json') }
        if (-not [IO.File]::Exists($path)) { return }
        $usage = [IO.File]::ReadAllText($path) | ConvertFrom-Json -ErrorAction Stop
        $timestamp = [DateTimeOffset]::MinValue
        if (-not [DateTimeOffset]::TryParse([string]$usage.dataTs, $invariant, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$timestamp) -or
            $timestamp -lt [DateTimeOffset]::UtcNow.AddHours(-6)) { return }
        ConvertTo-FiniteNumber $usage.weekly.usedPercent
    } catch {}
}

try {
    $ErrorActionPreference = 'Stop'
    # Read stdin as UTF-8 bytes: [Console]::In decodes with the OEM code page here, which turns a UTF-8 BOM
    # into junk before '{' and breaks Vietnamese text (found by supervisor layer 3, 2026-11-22).
    $stdin = New-Object IO.StreamReader([Console]::OpenStandardInput(), (New-Object Text.UTF8Encoding($false)), $true)
    $request = $stdin.ReadToEnd().TrimStart([char]0xFEFF) | ConvertFrom-Json -ErrorAction Stop
    if ($request.tool_name -ne 'Agent') { exit 0 }

    $model = [string]$request.tool_input.model
    $agentType = [string]$request.tool_input.subagent_type
    $prompt = [string]$request.tool_input.prompt
    $description = [string]$request.tool_input.description
    $rule = 'none'
    $hasMarker = $false
    $missingLineApproval = $false
    if ($model -match 'fable') {
        $rule = 'fable'
        foreach ($marker in [regex]::Matches($prompt, $fableMarkerPattern)) {
            $hasMarker = $true
            if ($marker.Groups[2].Value -eq 'hard-impl') {
                $missingLineApproval = $prompt -notmatch $lineApprovalPattern
                break
            }
        }
    }
    elseif ($agentType -notin @('Explore', 'claude-code-guide', 'web-fetch', 'statusline-setup', 'codex:codex-rescue') -and
        "$prompt`n$description" -match 'layer[- ]?2|\breviewer\b|code review|re-review|pre-dispatch read|design review|design task|architecture task') {
        $rule = 'claude-review'
        $hasMarker = $prompt -match '(?m)^\s*CLAUDE-OK:\s*\S+'
    }

    $codexPct = Get-CodexUsedPercent
    $threshold = ConvertTo-FiniteNumber $env:AGENT_GUARD_CODEX_PCT
    if ($null -eq $threshold) { $threshold = 85 }
    $codexText = 'na'
    if ($null -ne $codexPct) { $codexText = $codexPct.ToString($invariant) }

    $decision = 'allow'
    if ($rule -ne 'none') {
        if ($missingLineApproval) { $decision = 'deny' }
        elseif ($hasMarker) { $decision = 'allow-marker' }
        elseif ($null -eq $codexPct) { $decision = 'allow-nodata' }
        elseif ($codexPct -ge $threshold) { $decision = 'allow-codex-high' }
        else { $decision = 'deny' }
    }

    try {
        $logDir = $env:AGENT_GUARD_LOG_DIR
        if (-not $logDir) { $logDir = [IO.Path]::Combine($env:TEMP, $statusFolder) }
        if (-not $model) { $model = 'none' }
        if (-not $agentType) { $agentType = 'none' }
        $logLine = '{0:o} {1} rule={2} model={3} type={4} codex={5} session={6}' -f [DateTimeOffset]::UtcNow, $decision, $rule,
            ($model -replace '\s', '_'), ($agentType -replace '\s', '_'), $codexText, ($env:CLAUDE_CODE_SESSION_ID -replace '\s', '_')
        [void][IO.Directory]::CreateDirectory($logDir)
        # Exclusive append + retry: a second hook at the same moment got a sharing violation and lost its line;
        # shared write mode is worse (both writers seek to the same end offset and overwrite each other).
        $bytes = [Text.Encoding]::ASCII.GetBytes($logLine + [Environment]::NewLine)
        for ($try = 0; $try -lt 20; $try++) {
            try {
                $stream = New-Object IO.FileStream([IO.Path]::Combine($logDir, 'agent-guard.log'), [IO.FileMode]::Append, [IO.FileAccess]::Write, [IO.FileShare]::Read)
                try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
                break
            } catch [IO.IOException] { Start-Sleep -Milliseconds (10 + 5 * $try) }
        }
    } catch {}

    if ($decision -eq 'deny') {
        $reason = @(
            "Agent guard rule $rule denied this call. Codex weekly usage is $codexText%."
            'For review, run the following command.'
            'powershell -NoProfile -File C:\Users\ADMIN\.claude\bin\codex-review.ps1 -Dir <repo root> -SpecFile <packet>'
            'For pre-read, design or analysis, run the following command.'
            'powershell -NoProfile -File C:\Users\ADMIN\.claude\bin\codex-do.ps1 -Dir <repo root> -SpecFile <packet> -Sandbox read-only -Model gpt-6.2-astra'
            "Prompt overrides are FABLE-OK: $fableReasons or CLAUDE-OK: <reason>."
            "hard-impl needs a LINE-OK: <Line's approval> line."
        ) -join "`n"
        $output = @{ hookSpecificOutput = [ordered]@{
            hookEventName = 'PreToolUse'
            permissionDecision = 'deny'
            permissionDecisionReason = $reason
        } }
        [Console]::Out.WriteLine(($output | ConvertTo-Json -Compress -Depth 4))
    }
} catch {}
exit 0
