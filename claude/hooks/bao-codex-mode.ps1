# UserPromptSubmit hook: switch or remind Claude about Bao Codex mode.
# Intent: persist Line's 24-hour mode. Status: ready for hook registration.
# Next: supervisor wires the hook. Blockers: none. Confidence: covered by the selftest.

try {
    $ErrorActionPreference = 'Stop'
    Set-StrictMode -Version 2.0
    [void][Reflection.Assembly]::LoadWithPartialName('System.Web.Extensions')
    $json = [System.Web.Script.Serialization.JavaScriptSerializer]::new()
    $json.MaxJsonLength = 67108864
    $utf8 = [Text.UTF8Encoding]::new($true, $true)
    $stdin = [IO.StreamReader]::new([Console]::OpenStandardInput(), $utf8, $false)
    try { $hookInput = $json.DeserializeObject($stdin.ReadToEnd()) }
    finally { $stdin.Dispose() }
    if ($hookInput -isnot [Collections.IDictionary] -or $hookInput['prompt'] -isnot [string]) { exit 0 }

    $prompt = [regex]::Replace($hookInput['prompt'].Normalize([Text.NormalizationForm]::FormD), '\p{Mn}+', '')
    # The regex category covers BMP marks. Check supplementary code points as pairs.
    $prompt = [regex]::Replace($prompt, '[\uD800-\uDBFF][\uDC00-\uDFFF]', [Text.RegularExpressions.MatchEvaluator]{
        param($match)
        if ([Globalization.CharUnicodeInfo]::GetUnicodeCategory($match.Value, 0) -eq [Globalization.UnicodeCategory]::NonSpacingMark) {
            return ''
        }
        return $match.Value
    })
    $prompt = $prompt.Replace([char]0x0111, [char]'d').Replace([char]0x0110, [char]'d').ToLowerInvariant().Trim()
    $turnOff = $prompt -cmatch '\A\W*(?:(?:tat|dung|ngung|off)\s+bao\s+codex|bao\s+codex\s+off)\b'
    $turnOn = -not $turnOff -and $prompt -cmatch '\A\W*bao\s+codex\b'

    $statePath = $env:BAO_CODEX_STATE
    if (-not $statePath) { $statePath = [IO.Path]::Combine($env:USERPROFILE, '.claude', 'state', 'bao-codex.json') }
    $statePath = [IO.Path]::GetFullPath($statePath)
    $stateDir = [IO.Path]::GetDirectoryName($statePath)

    # Serialize state operations across sessions so expiry cannot delete a newer ON.
    $hash = [Security.Cryptography.SHA256]::Create()
    try { $stateKey = [BitConverter]::ToString($hash.ComputeHash($utf8.GetBytes($statePath.ToUpperInvariant()))) }
    finally { $hash.Dispose() }
    $mutex = [Threading.Mutex]::new($false, "Global\BaoCodexMode-$stateKey")
    try {
        try { [void]$mutex.WaitOne() }
        catch [Threading.AbandonedMutexException] { } # The waiting thread now owns the mutex.
        try {
            if ($turnOff) {
                if ([IO.File]::Exists($statePath)) { [IO.File]::Delete($statePath) }
                [Console]::Out.WriteLine('[BAO CODEX OFF] Line turned off Bao Codex mode. Normal routing applies.')
                exit 0
            }

            $stateExists = [IO.File]::Exists($statePath)
            if (-not $turnOn -and -not $stateExists) { exit 0 }
            $culture = [Globalization.CultureInfo]::InvariantCulture
            $now = [DateTimeOffset]::Now
            if ($env:BAO_CODEX_NOW) { $now = [DateTimeOffset]::ParseExact($env:BAO_CODEX_NOW, 'o', $culture) }

            if ($turnOn) {
                $expiresAt = $now.AddHours(24)
                $state = $json.Serialize(@{
                    startedAt = $now.ToString('o', $culture)
                    expiresAt = $expiresAt.ToString('o', $culture)
                })
                [void][IO.Directory]::CreateDirectory($stateDir)
                $tempPath = [IO.Path]::Combine($stateDir, [IO.Path]::GetRandomFileName())
                try {
                    [IO.File]::WriteAllText($tempPath, $state)
                    if ($stateExists) { [IO.File]::Replace($tempPath, $statePath, [NullString]::Value) }
                    else { [IO.File]::Move($tempPath, $statePath) }
                }
                finally { [IO.File]::Delete($tempPath) }
                $until = $expiresAt.ToString('yyyy-MM-dd HH:mm', $culture)
                [Console]::Out.WriteLine("[BAO CODEX ON until $until] Line turned on Bao Codex mode. Follow the 'Bao Codex mode' section of CLAUDE.md until it ends.")
                exit 0
            }

            $state = $json.DeserializeObject([IO.File]::ReadAllText($statePath))
            if ($state -isnot [Collections.IDictionary] -or $state['startedAt'] -isnot [string] -or $state['expiresAt'] -isnot [string]) { exit 0 }
            [void][DateTimeOffset]::ParseExact($state['startedAt'], 'o', $culture)
            $expiresAt = [DateTimeOffset]::ParseExact($state['expiresAt'], 'o', $culture)
            $until = $expiresAt.ToString('yyyy-MM-dd HH:mm', $culture)
            if ($now -lt $expiresAt) {
                [Console]::Out.WriteLine("[BAO CODEX ON until $until] Follow the 'Bao Codex mode' section of CLAUDE.md.")
            }
            else {
                [IO.File]::Delete($statePath)
                [Console]::Out.WriteLine("[BAO CODEX OFF] The mode expired at $until. Normal routing applies.")
            }
        }
        finally { $mutex.ReleaseMutex() }
    }
    finally { $mutex.Dispose() }
}
catch {}
exit 0
