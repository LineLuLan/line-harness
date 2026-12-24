# Intent: Check the English-only sync gate with isolated source, repo and state directories.
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$sync = Join-Path $root 'sync.ps1'
$fixture = Join-Path $root '.tmp-sync-vi-test'
$live = Join-Path $fixture 'live'
$memory = Join-Path $fixture 'project memory'
$repo = Join-Path $fixture 'repo'
$rules = Join-Path $fixture 'rules.txt'
$manifest = Join-Path $fixture 'state.json'
$target = Join-Path $repo 'claude\memory\note.md'
$allow = Join-Path $repo 'sync-vi-allow.txt'
$utf8 = New-Object System.Text.UTF8Encoding($false)
$failed = $false
$ownsFixture = $false

function Put-Text($path, $value) {
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    [IO.File]::WriteAllText($path, $value, $utf8)
}

function Run-Sync([switch]$DryRun) {
    $arguments = @('-LiveClaude', $live, '-MemoryDir', $memory, '-RepoRoot', $repo,
        '-Replacements', $rules, '-ManifestPath', $manifest)
    if ($DryRun) { $arguments += '-DryRun' }
    $ErrorActionPreference = 'Continue'
    $lines = @(powershell -NoProfile -ExecutionPolicy Bypass -File $sync @arguments 2>&1)
    [pscustomobject]@{ Code = $LASTEXITCODE; Lines = $lines; Text = $lines -join "`n" }
}

function Check([string]$name, [bool]$ok) {
    if ($ok) { Write-Output "PASS $name" }
    else {
        Write-Output "FAIL $name (exit $($run.Code))"
        $script:failed = $true
    }
}

try {
    $null = New-Item -Path $fixture -ItemType Directory -ErrorAction Stop
    $ownsFixture = $true
    $note = Join-Path $memory 'note.md'
    $phrase = "L$([char]0xe0)m ti$([char]0x1ebf)p nha"
    Put-Text $rules ''
    Put-Text (Join-Path $live 'CLAUDE.md') 'pending'
    Put-Text $note "English`r`n$phrase"
    $run = Run-Sync
    Check 'missing allowlist blocks hits and preserves the entire batch' ($run.Code -eq 5 -and
        -not (Test-Path -LiteralPath $repo) -and -not [IO.File]::Exists($manifest))

    Put-Text $allow "# unrelated path`n`nclaude/docs/*.md`t$phrase"
    foreach ($dry in @($false, $true)) {
        $run = Run-Sync -DryRun:$dry
        Check "unlisted line reports path and line before writes (dryrun=$dry)" ($run.Code -eq 5 -and
            $run.Text.Contains('VIETNAMESE claude/memory/note.md:2: L') -and
            $run.Lines -contains 'sync: Vietnamese text outside sync-vi-allow.txt; translate at the source' -and
            -not [IO.File]::Exists($target) -and -not [IO.File]::Exists($manifest))
    }
    Put-Text $allow "claude/memory/*.md`t^other$"
    $run = Run-Sync
    Check 'matching glob alone cannot allow a line' ($run.Code -eq 5)
    Put-Text $allow "# exact phrase`n`nclaude/memory/*.md`t^$phrase$"
    $run = Run-Sync
    Check 'matching glob and regex allow the same line' ($run.Code -eq 0 -and
        [IO.File]::ReadAllText($target) -ceq "English`r`n$phrase")

    Put-Text $note ([char]0x0110)
    $run = Run-Sync
    Check 'uppercase letter blocks an update' ($run.Code -eq 5 -and
        [IO.File]::ReadAllText($target) -ceq "English`r`n$phrase")
    $token = 'ghp_' + ('a' * 20)
    Put-Text $note "$phrase $token"
    $run = Run-Sync
    Check 'secret takes priority without printing a snippet' ($run.Code -eq 3 -and
        -not $run.Text.Contains('VIETNAMESE') -and -not $run.Text.Contains($token))
    Put-Text $note ($phrase + ' user' + '@corp.test')
    $run = Run-Sync
    Check 'email takes priority' ($run.Code -eq 2 -and -not $run.Text.Contains('VIETNAMESE'))
    [IO.File]::Delete($rules)
    $run = Run-Sync
    Check 'missing replacements take priority' ($run.Code -eq 4)

    Put-Text $rules ''
    Put-Text $note 'Clean English'
    $run = Run-Sync
    Check 'clean English syncs' ($run.Code -eq 0 -and [IO.File]::ReadAllText($target) -ceq 'Clean English')
    Put-Text $rules "$phrase==>Translated`ninsert==>$phrase"
    Put-Text $note $phrase
    $run = Run-Sync
    Check 'redaction can remove a hit' ($run.Code -eq 0 -and [IO.File]::ReadAllText($target) -ceq 'Translated')
    Put-Text $note 'insert'
    Put-Text $allow ''
    $run = Run-Sync
    Check 'redaction can introduce a hit' ($run.Code -eq 5)

    git init --quiet $repo
    if ($LASTEXITCODE) { throw 'Cannot initialize fixture repo' }
    $tracked = Join-Path $repo 'docs\nested\guide.html'
    Put-Text $tracked (("prefix " + ('x' * 100) + "$phrase`n") * 23)
    Put-Text (Join-Path $repo 'junk.md') $phrase
    Put-Text $target $phrase
    git -C $repo -c core.autocrlf=false add -- docs/nested/guide.html claude/memory/note.md
    if ($LASTEXITCODE) { throw 'Cannot track fixture files' }
    Put-Text $note 'Replacement'
    Put-Text $allow "docs/*.html`t$phrase"
    $run = Run-Sync
    $hits = @($run.Lines | Where-Object { $_ -like 'VIETNAMESE *' })
    Check 'tracked lines count fully with 20 previews capped at 100 characters' ($run.Code -eq 5 -and
        $hits.Count -eq 20 -and $hits[0] -ceq ('VIETNAMESE docs/nested/guide.html:1: prefix ' + ('x' * 93)) -and
        $run.Lines -contains 'sync: Vietnamese lines=23' -and [IO.File]::ReadAllText($target) -ceq $phrase)
    Put-Text $allow "docs/**/*.html`t$phrase"
    $run = Run-Sync
    Check 'recursive glob allows tracked file, stale target and untracked junk are ignored' (
        $run.Code -eq 0 -and [IO.File]::ReadAllText($target) -ceq 'Replacement')

    # Exercise the shipped rules as tracked text, including the allowlist itself.
    Put-Text $rules ''
    Put-Text $tracked 'English'
    Put-Text $allow ([IO.File]::ReadAllText((Join-Path $root 'sync-vi-allow.txt'), $utf8))
    git -C $repo -c core.autocrlf=false add -- sync-vi-allow.txt
    if ($LASTEXITCODE) { throw 'Cannot track fixture allowlist' }
    $trigger = "Use B$([char]0xe0)o Codex and t$([char]0x1eaf)t b$([char]0xe0)o codex"
    Put-Text $note $trigger
    $run = Run-Sync -DryRun
    Check 'shipped allowlist accepts the memory trigger and scans cleanly' ($run.Code -eq 0)
    Put-Text $note "$trigger`n$phrase"
    $run = Run-Sync -DryRun
    Check 'shipped rule leaves the next line blocked' ($run.Code -eq 5 -and
        $run.Lines -contains 'sync: Vietnamese lines=1' -and $run.Text.Contains('VIETNAMESE claude/memory/note.md:2: L') -and
        [IO.File]::ReadAllText($target) -ceq 'Replacement')
} catch {
    Write-Output "FAIL selftest ($($_.Exception.Message))"
    $failed = $true
} finally {
    if ($ownsFixture) {
        $targetDir = (Resolve-Path -LiteralPath $fixture).ProviderPath
        if ($targetDir -ne [IO.Path]::Combine($root, '.tmp-sync-vi-test')) { throw 'Unexpected cleanup path' }
        Remove-Item -LiteralPath $targetDir -Recurse -Force
    }
}
if ($failed) { exit 1 }
exit 0
