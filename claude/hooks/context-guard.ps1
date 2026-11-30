# UserPromptSubmit hook: surface the statusline's context usage to Claude.
# Intent: checkpoint before configured auto-compaction. Status: fixture-covered. Next: none.
# Blockers: none. Confidence: high; unreadable or stale cache stays silent.

try {
    $ErrorActionPreference = 'Stop'
    Set-StrictMode -Version 2.0
    # Speed (2026-11-12): .NET JSON and file APIs; the cmdlet versions add ~110 ms of module load.
    [void][Reflection.Assembly]::LoadWithPartialName('System.Web.Extensions')
    $json = [System.Web.Script.Serialization.JavaScriptSerializer]::new()
    $json.MaxJsonLength = 67108864   # default 2 MB: a long prompt would throw and silence the hook
    $hookInput = $json.DeserializeObject([Console]::In.ReadToEnd())
    $cachePath = $env:ULTRATHINK_CTX_OVERRIDE
    if (-not $cachePath) {
        if (-not $hookInput.ContainsKey('session_id')) { exit 0 }
        $sid = [string]$hookInput['session_id']
        if (-not $sid) { exit 0 }
        $cachePath = [IO.Path]::Combine($env:TEMP, 'ultrathink-status', "ctx-$sid.json")
    }
    if (-not [IO.File]::Exists($cachePath)) { exit 0 }
    $cache = $json.DeserializeObject([IO.File]::ReadAllText($cachePath))
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    if (($now - [double]$cache['ts']) -gt 900) { exit 0 }
    # Floor, not [int]: [int] rounds 59.6 up to 60 and would fire one step early.
    $pct = [int][math]::Floor([double]$cache['pct'])
    $fullWindow = 1000000
    $compactWindow = $null
    $settingsPath = $env:CONTEXT_GUARD_SETTINGS
    if (-not $settingsPath) {
        $settingsPath = [IO.Path]::Combine($env:USERPROFILE, '.claude', 'settings.json')
    }
    if ([IO.File]::Exists($settingsPath)) {
        try {
            $settings = $json.DeserializeObject([IO.File]::ReadAllText($settingsPath))
            $entries = @($settings)
            if ($settings['modelSettings'] -is [Collections.IDictionary]) {
                $entries += @($settings['modelSettings'].get_Values())
            }
            foreach ($entry in $entries) {
                if ($entry -isnot [Collections.IDictionary]) { continue }
                $tokens = 0L
                if ([long]::TryParse([string]$entry['autoCompactWindow'], [ref]$tokens) -and $tokens -gt 0 -and
                    ($null -eq $compactWindow -or $tokens -lt $compactWindow)) { $compactWindow = $tokens }
            }
        }
        catch { } # An unreadable settings file uses the full-window fallback.
    }
    if ($null -eq $compactWindow) { $compactWindow = $fullWindow }
    $compactPct = 100 * [decimal]$compactWindow / $fullWindow
    $threshold = [math]::Floor(0.8d * $compactPct)
    $override = 0
    if ([int]::TryParse($env:CONTEXT_GUARD_PCT, [ref]$override) -and $override -ge 1 -and $override -le 99) {
        $threshold = $override
    }
    if ($pct -lt $threshold) { exit 0 }
    $reminder = "[CONTEXT $pct% - compaction at about $compactPct%] Update the newest .handoff file now (silently, no question to Line), then continue. After a large task finishes, also write the handoff before replying."
    [Console]::Out.WriteLine($reminder)
}
catch {}
exit 0
