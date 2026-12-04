# Intent: verify the research skills against their Markdown and routing contracts.
# Status: local, read-only check for Windows PowerShell 5.1.
# Next: run after either skill changes.
# Blockers: none. Confidence: checks the files that the harness installs.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$claudeRoot = (Get-Item -LiteralPath "$PSScriptRoot/../..").FullName
$utf8 = [Text.UTF8Encoding]::new($false, $true)
$passed = 0
$total = 0

function Test-Rule([string]$Name, [bool]$Condition) {
    $script:total++
    if ($Condition) {
        $script:passed++
        "PASS $Name"
    } else {
        "FAIL $Name"
    }
}

# Use UTF-16 surrogate pairs for supplementary emoji in the .NET 4 regex engine.
$emoji = '[\u00A9\u00AE\u203C\u2049\u20E3\u2122\u2139\u2194-\u2199\u21A9\u21AA\u231A\u231B\u2328\u23CF\u23E9-\u23F3\u23F8-\u23FA\u24C2\u25AA\u25AB\u25B6\u25C0\u25FB-\u25FE\u2600-\u27BF\u2934\u2935\u2B05-\u2B07\u2B1B\u2B1C\u2B50\u2B55\u3030\u303D\u3297\u3299\uFE0F]|\uD83C[\uDC00-\uDFFF]|\uD83D[\uDC00-\uDFFF]|\uD83E[\uDC00-\uDEFF]'
$scripts = 'research-add.ps1', 'research-find.ps1', 'judge-council.ps1', 'codex-do.ps1'
$triggers = @{
    'research-flow' = 'research','nghien cuu','nghi\u00ean c\u1ee9u','tim hieu','t\u00ecm hi\u1ec3u','tim nguon','t\u00ecm ngu\u1ed3n','dao sau','\u0111\u00e0o s\u00e2u'
    'knowledge-sources' = 'nguon','tim nguon','source','where to look'
}
$bodies = @{}
foreach ($name in 'research-flow', 'knowledge-sources') {
    $path = Join-Path $claudeRoot "skills/$name/SKILL.md"
    $raw = ''
    try { $raw = [IO.File]::ReadAllText($path, $utf8).Replace("`r`n", "`n") }
    catch { Write-Verbose $_.Exception.Message }
    $parts = [regex]::Match($raw, '(?s)\A---\n(?<meta>.*?)\n---\n(?<body>.*)\z')
    $meta = $parts.Groups['meta'].Value
    $body = $parts.Groups['body'].Value
    $bodies[$name] = $body
    $keys = "^name: $name$", '^description: \S.+$', '^verified: 2026-12$', '^layer: utility$', '^category: workflow$', '^triggers: \[.+\]$'
    $missing = @($keys | Where-Object { $meta -cnotmatch "(?m)$_" })
    Test-Rule "$name frontmatter" ($parts.Success -and $missing.Count -eq 0)

    $items = [regex]::Match($meta, '(?m)^triggers: \[(.*)\]$').Groups[1].Value -split ','
    $values = @($items | ForEach-Object { $_.Trim().Trim('"') })
    $absent = @($triggers[$name] | Where-Object { [regex]::Unescape($_) -cnotin $values })
    Test-Rule "$name triggers" ($absent.Count -eq 0)
    # Count physical lines; the empty string after a final newline is not a line.
    $lines = [regex]::Matches($body, '[^\n]*\n|[^\n]+\z').Count
    Test-Rule "$name body length ($lines/90)" ($lines -ge 1 -and $lines -le 90)
    Test-Rule "$name emoji ranges" ($parts.Success -and $raw -notmatch $emoji)

    $references = [regex]::Matches($raw, '(?i)(?:[\w./\\~-]+[/\\])?[\w.-]+\.ps1\b')
    $invalid = @(foreach ($reference in $references) {
        $leaf = [IO.Path]::GetFileName($reference.Value)
        if ($reference.Value -notmatch '^(?:(?:~/\.claude/|claude/)?bin/)?[\w-]+\.ps1$' -or
            $leaf -cnotin $scripts -or !(Test-Path -LiteralPath (Join-Path $claudeRoot "bin/$leaf") -PathType Leaf)) {
            $reference.Value
        }
    })
    Test-Rule "$name script references" ($references.Count -gt 0 -and $invalid.Count -eq 0)
}

$flow = $bodies['research-flow']
$sources = $bodies['knowledge-sources']
$expected = '1. Look up first','2. Frame','3. Choose the topic','4. Find sources','5. Synthesize','6. Critique','7. Report','8. Cost'
$actual = foreach ($m in [regex]::Matches($flow, '(?m)^(\d+)\. \*\*([^*\n]+?)\.?\*\*')) {
    '{0}. {1}' -f $m.Groups[1].Value, $m.Groups[2].Value
}
Test-Rule 'eight numbered steps in order' (($actual -join '|') -ceq ($expected -join '|'))
Test-Rule 'source routing table header' ($sources -cmatch '(?m)^\| Question type \| First source \| Tool \| Then \|$')
Test-Rule 'five source label definitions' (@(('read','cited','located','contradicted','not-found') | Where-Object {
    $sources -cnotmatch ('(?m)^- \x60' + $_ + '\x60\s+\S')
}).Count -eq 0)
Test-Rule 'skills cross-reference each other' ($flow -cmatch '\bknowledge-sources\b' -and $sources -cmatch '\bresearch-flow\b')
Test-Rule 'five PaperOrchestra credits' ([regex]::Matches($flow, '(?m)^- .*idea from PaperOrchestra.*$').Count -eq 5)
"$passed/$total"
if ($passed -ne $total) { exit 1 }
exit 0
