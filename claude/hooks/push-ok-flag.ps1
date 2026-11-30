# UserPromptSubmit hook: create Line's one-use git push approval flag.
# Intent: approve one push from Line's prompt. Status: ready for hook registration.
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
    if ($prompt -cnotmatch '\A\W*(?:/push-ok\b|push[\s-]*ok\b)') { exit 0 }

    $flagPath = $env:PUSH_OK_FLAG
    if (-not $flagPath) { $flagPath = [IO.Path]::Combine($env:USERPROFILE, '.claude', 'state', 'allow-push-once') }
    $flagPath = [IO.Path]::GetFullPath($flagPath)
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($flagPath))
    [IO.File]::Create($flagPath).Dispose()

    $time = [DateTime]::Now.ToString('HH:mm', [Globalization.CultureInfo]::InvariantCulture)
    [Console]::Out.WriteLine("[PUSH OK] Line approved exactly one git push; flag set at $time. Never create this flag yourself.")
}
catch {}
exit 0
