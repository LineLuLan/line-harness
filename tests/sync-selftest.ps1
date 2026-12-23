# Intent: Exercise Line's public-backup sync using local fixtures. Status: sandbox selftest. Confidence: asserted below.
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$sync = Join-Path $root 'sync.ps1'
$fixture = Join-Path $root '.tmp-sync-test'
$live = Join-Path $fixture 'live'
$memory = Join-Path $fixture 'project memory'
$repo = Join-Path $fixture 'repo'
$rules = Join-Path $fixture 'rules.txt'
$manifestPath = Join-Path $fixture 'state\sync-manifest.json'
$utf8 = New-Object System.Text.UTF8Encoding($false)
$ownsFixture = $false
$failed = $false

function Put-Text($base, $relative, $value, $encoding = $utf8) {
    $path = Join-Path $base $relative
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    [IO.File]::WriteAllText($path, $value, $encoding)
}

function Run-Sync([switch]$DryRun) {
    $arguments = @('-LiveClaude', $live, '-MemoryDir', $memory, '-RepoRoot', $repo, '-Replacements', $rules,
        '-ManifestPath', $manifestPath)
    if ($DryRun) { $arguments += '-DryRun' }
    # Capture the child process's terminating error for the blocked-junction assertion.
    $ErrorActionPreference = 'Continue'
    $lines = @(powershell -NoProfile -ExecutionPolicy Bypass -File $sync @arguments 2>&1)
    [pscustomobject]@{ Code = $LASTEXITCODE; Lines = $lines; Text = $lines -join "`n" }
}

function Check([string]$name, [bool]$ok) {
    if ($ok) { Write-Output "PASS $name" }
    else {
        Write-Output "FAIL $name"
        $script:failed = $true
    }
}

try {
    if (-not [IO.File]::Exists($sync)) { throw 'sync.ps1 is missing' }
    # Refuse an existing fixture directory, including one owned by another running test.
    $null = New-Item -Path $fixture -ItemType Directory -ErrorAction Stop
    $ownsFixture = $true
    $left = 'Fixture.Person'
    $expression = 'ticket([0-9]+)'
    Put-Text $fixture 'rules.txt' ("ignored line`n`n" + $left + "==>ticket42`nregex:" + $expression + '==>case-$1')
    $bom = New-Object System.Text.UTF8Encoding($true)
    $sourceText = "$left`r`ncaf$([char]0xe9)`nend"
    $expected = $sourceText.Replace($left, 'case-42')
    Put-Text $live 'CLAUDE.md' $sourceText $bom
    Put-Text $live 'settings.json' '{}'
    Put-Text $live 'statusline-ultrathink.js' '1'
    foreach ($folder in @('bin', 'hooks', 'docs', 'ontology', 'mods', 'tests')) {
        Put-Text $live "$folder\nested\ok.md" $left
    }
    Put-Text $memory 'note.md' 'noreply@anthropic.com git@github.com a@users.noreply.github.com b@example.com c@EXAMPLE.ORG d@openai.com'
    Put-Text $memory 'nested\private.md' 'out of scope'
    Put-Text $memory 'private.txt' 'out of scope'
    Put-Text $live 'skills\private.md' 'out of scope'
    $skipped = @('bin\a.bak', 'bin\a.bak.md', 'bin\a.log', 'bin\a.tmp', 'bin\a.png',
        'bin\node_modules\deep\a.js', 'hooks\__pycache__\a.txt', 'mods\.claude-plugin\types\a.ts',
        'bin\.env.json', 'tests\credentials.txt', 'tests\auth.json', 'docs\large.md')
    foreach ($name in $skipped) { Put-Text $live $name 'excluded' }
    Put-Text $live 'docs\large.md' ('z' * (2MB + 1))

    $run = Run-Sync -DryRun
    Check 'dry run creates no manifest' (-not [IO.File]::Exists($manifestPath))
    Check 'dry run reports changes without creating the destination' (
        $run.Code -eq 0 -and -not (Test-Path -LiteralPath $repo) -and
        $run.Lines -contains 'sync: new=10 updated=0 unchanged=0 skipped=12 only-in-repo=0 dryrun=true')
    Check 'missing folder and oversized file are reported' (
        $run.Text -match '(?im)^INFO .*commands' -and $run.Lines -contains 'SKIPPED-LARGE claude\docs\large.md')

    $run = Run-Sync
    $mirror = Join-Path $repo 'claude'
    Check 'new files detected' ($run.Code -eq 0 -and $run.Lines -contains 'NEW claude\CLAUDE.md' -and
        $run.Lines -contains 'sync: new=10 updated=0 unchanged=0 skipped=12 only-in-repo=0 dryrun=false')
    Check 'clean sync writes a manifest' ([IO.File]::Exists($manifestPath))
    $manifest = [IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json
    $guideHash = (Get-FileHash -LiteralPath (Join-Path $live 'CLAUDE.md') -Algorithm SHA256).Hash.ToLowerInvariant()
    Check 'manifest hashes raw bytes including BOM before redaction' (
        $manifest.version -eq 1 -and $manifest.syncedAt -cmatch '^\d{4}-\d\d-\d\dT.*Z$' -and
        $manifest.files.'claude\CLAUDE.md' -ceq $guideHash)
    $actualBytes = [IO.File]::ReadAllBytes((Join-Path $mirror 'CLAUDE.md'))
    $expectedBytes = $bom.GetPreamble() + $bom.GetBytes($expected)
    Check 'ordered literal and regex rules preserve BOM, UTF-8 and mixed line endings' (
        [Convert]::ToBase64String($actualBytes) -ceq [Convert]::ToBase64String($expectedBytes))
    $plain = Join-Path $mirror 'docs\nested\ok.md'
    Check 'BOM-free source stays BOM-free' (
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($plain)) -ceq [Convert]::ToBase64String($utf8.GetBytes('case-42')))
    Check 'rule left sides stay out of output' (-not $run.Text.Contains($left) -and -not $run.Text.Contains($expression))
    $excluded = $skipped + @('memory\nested\private.md', 'memory\private.txt', 'skills\private.md')
    $excludedCopies = @($excluded | Where-Object { Test-Path -LiteralPath (Join-Path $mirror $_) })
    Check 'filters and mirror boundaries' ($excludedCopies.Count -eq 0 -and
        [IO.File]::Exists((Join-Path $mirror 'memory\note.md')))
    $keys = @($manifest.files.PSObject.Properties.Name)
    Check 'manifest excludes skipped files' ($keys.Count -eq 10 -and
        @($excluded | Where-Object { "claude\$_" -in $keys }).Count -eq 0)

    $old = [datetime]::UtcNow.AddDays(-7)
    [IO.File]::SetLastWriteTimeUtc($plain, $old)
    $stamp = [IO.File]::GetLastWriteTimeUtc($plain)
    Put-Text $live 'settings.json' '{"revision":2}'
    Put-Text $mirror 'hooks\orphan.md' 'keep'
    Put-Text $mirror 'skills\local.md' 'outside mirror'
    $run = Run-Sync
    Check 'updated and unchanged counts use final bytes and preserve unchanged mtime' (
        $run.Code -eq 0 -and $run.Lines -contains 'UPDATED claude\settings.json' -and
        $run.Lines -contains 'sync: new=0 updated=1 unchanged=9 skipped=12 only-in-repo=1 dryrun=false' -and
        [IO.File]::ReadAllText((Join-Path $mirror 'settings.json')) -ceq '{"revision":2}' -and
        [IO.File]::GetLastWriteTimeUtc($plain) -eq $stamp)
    Check 'repo-only file is listed after summary and retained' ($run.Lines[-1] -ceq 'ONLY-IN-REPO claude\hooks\orphan.md' -and
        [IO.File]::ReadAllText((Join-Path $mirror 'hooks\orphan.md')) -ceq 'keep')
    $manifest = [IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json
    $settingsHash = (Get-FileHash -LiteralPath (Join-Path $live 'settings.json') -Algorithm SHA256).Hash.ToLowerInvariant()
    Check 'replacement manifest includes updated and unchanged files' (
        $manifest.files.'claude\settings.json' -ceq $settingsHash -and $manifest.files.'claude\CLAUDE.md' -ceq $guideHash)

    [IO.File]::WriteAllText($manifestPath, '{}', $utf8)
    $run = Run-Sync -DryRun
    Check 'clean dry run preserves existing manifest' ($run.Code -eq 0 -and [IO.File]::ReadAllText($manifestPath) -ceq '{}')
    $run = Run-Sync
    $saved = [IO.File]::ReadAllText($manifestPath)
    $manifest = $saved | ConvertFrom-Json
    Check 'no-change sync rebuilds the full manifest' ($run.Code -eq 0 -and
        @($manifest.files.PSObject.Properties.Name).Count -eq 10 -and $manifest.files.'claude\CLAUDE.md' -ceq $guideHash)

    Put-Text $live 'settings.json' '{"revision":3}'
    Put-Text $live 'bin\pending.txt' 'pending'
    $address = 'jane' + '@corp.test'
    $message = "noreply@anthropic.com`r`n$address"
    Put-Text $memory 'unsafe.md' $message
    foreach ($dry in @($false, $true)) {
        $run = Run-Sync -DryRun:$dry
        Check "blocked sync preserves manifest (dryrun=$dry)" ([IO.File]::ReadAllText($manifestPath) -ceq $saved)
        $hits = @($run.Lines | Where-Object { $_ -like 'LEAK *' })
        Check "masked email, allowlist and zero writes (dryrun=$dry)" ($run.Code -eq 2 -and $hits.Count -eq 1 -and
            $hits[0] -cmatch '^LEAK .*claude\\memory\\unsafe\.md:2' -and $hits[0].Contains('j***@corp.test') -and
            -not $run.Text.Contains($address) -and -not [IO.File]::Exists((Join-Path $mirror 'bin\pending.txt')) -and
            -not [IO.File]::Exists((Join-Path $mirror 'memory\unsafe.md')) -and
            [IO.File]::ReadAllText((Join-Path $mirror 'settings.json')) -ceq '{"revision":2}')
    }
    $tokens = @(('ghp_' + ('a' * 22)), ('github_pat_' + ('b_' * 12)), ('sk-' + ('c-' * 12)),
        ('xai-' + ('d' * 20)), ('AKIA' + ('E' * 16)), ('-----BEGIN ' + 'RSA PRIVATE KEY-----'))
    Put-Text $memory 'unsafe.md' ($message + "`r" + ($tokens -join "`r"))
    $run = Run-Sync
    $printedTokens = @($tokens | Where-Object { $run.Text.Contains($_) })
    $hits = @($run.Lines | Where-Object { $_ -like 'LEAK *' })
    Check 'all secret patterns block the batch, take precedence and hide values' ($run.Code -eq 3 -and
        $hits.Count -eq 7 -and $printedTokens.Count -eq 0 -and $run.Text.Contains('claude\memory\unsafe.md:8') -and
        -not [IO.File]::Exists((Join-Path $mirror 'bin\pending.txt')) -and
        [IO.File]::ReadAllText((Join-Path $mirror 'settings.json')) -ceq '{"revision":2}')

    $hostToken = 'sk-' + ('h' * 20)
    Put-Text $memory 'unsafe.md' ('jane@' + $hostToken + '.test')
    $run = Run-Sync -DryRun
    Check 'email diagnostics mask a secret inside the domain' ($run.Code -eq 3 -and
        $run.Text.Contains('j***@***.test') -and -not $run.Text.Contains($hostToken))

    $rules = Join-Path $fixture 'absent.txt'
    $run = Run-Sync
    Check 'missing replacements block copying' ($run.Code -eq 4 -and $run.Lines -contains 'replacements file not found' -and
        -not [IO.File]::Exists((Join-Path $mirror 'bin\pending.txt')))

    # Isolate the path and link checks from the content-leak fixtures above.
    $live = Join-Path $fixture 'link-live'
    $memory = Join-Path $fixture 'link-memory'
    $repo = Join-Path $fixture 'link-repo'
    $manifestPath = Join-Path $fixture 'link-state\sync-manifest.json'
    $mirror = Join-Path $repo 'claude'
    $rules = Join-Path $fixture 'rules.txt'
    Put-Text $live 'bin\safe.md' 'new bytes'
    $unsafeName = "$left.md"
    Put-Text $memory $unsafeName 'safe contents'
    $run = Run-Sync
    Check 'rule match in source filename hides the name and blocks the batch' ($run.Code -eq 2 -and
        $run.Lines -contains 'LEAK path rule 2' -and -not $run.Text.Contains($left) -and -not (Test-Path -LiteralPath $repo))
    Check 'leak creates no manifest' (-not [IO.File]::Exists($manifestPath))
    [IO.File]::Delete((Join-Path $memory $unsafeName))

    $unsafeName = $tokens[0] + '.md'
    Put-Text $memory $unsafeName 'safe contents'
    $run = Run-Sync -DryRun
    Check 'secret filename is reported only by index' ($run.Code -eq 3 -and
        $run.Lines -contains 'LEAK path secret 2' -and -not $run.Text.Contains($tokens[0]))
    [IO.File]::Delete((Join-Path $memory $unsafeName))
    $unsafeName = $address + '.md'
    Put-Text $memory $unsafeName 'safe contents'
    $run = Run-Sync -DryRun
    Check 'email filename is reported only by index' ($run.Code -eq 2 -and
        $run.Lines -contains 'LEAK path email 2' -and -not $run.Text.Contains($address))
    [IO.File]::Delete((Join-Path $memory $unsafeName))

    # A regex can match without changing the path. The existing entry must still be protected.
    $unsafeName = 'alias42.md'
    [IO.File]::AppendAllText($rules, ("`n" + 'regex:alias[0-9]+==>$0'), $utf8)
    Put-Text $memory $unsafeName 'new contents'
    Put-Text $mirror "memory\$unsafeName" 'old contents'
    $run = Run-Sync
    Check 'unchanged regex substitution blocks a sensitive UPDATED path' ($run.Code -eq 2 -and
        $run.Lines -contains 'LEAK path rule 2' -and -not $run.Text.Contains($unsafeName) -and
        [IO.File]::ReadAllText((Join-Path $mirror "memory\$unsafeName")) -ceq 'old contents')
    [IO.File]::Delete((Join-Path $memory $unsafeName))
    [IO.File]::Delete((Join-Path $mirror "memory\$unsafeName"))

    Put-Text $fixture 'outside\original.txt' 'original bytes'
    $outside = Join-Path $fixture 'outside'
    $original = Join-Path $outside 'original.txt'
    $bin = [IO.Directory]::CreateDirectory((Join-Path $mirror 'bin'))
    Put-Text $live 'bin\shared.md' 'new bytes'
    $linkedFile = Join-Path $bin.FullName 'shared.md'
    $null = New-Item -ItemType HardLink -Path $linkedFile -Target $original
    $run = Run-Sync
    Check 'update replaces the hard link and preserves the outside file' ($run.Code -eq 0 -and
        $run.Lines -contains 'UPDATED claude\bin\shared.md' -and [IO.File]::ReadAllText($linkedFile) -ceq 'new bytes' -and
        [IO.File]::ReadAllText($original) -ceq 'original bytes')

    Put-Text $mirror 'memory\nested\old.md' 'keep'
    Put-Text $mirror 'memory\old.txt' 'keep'
    $run = Run-Sync -DryRun
    Check 'repo-only memory includes nested and non-Markdown files' ($run.Code -eq 0 -and
        $run.Lines -contains 'ONLY-IN-REPO claude\memory\nested\old.md' -and $run.Lines -contains 'ONLY-IN-REPO claude\memory\old.txt')

    $junction = Join-Path $bin.FullName 'node_modules'
    $null = New-Item -ItemType Junction -Path $junction -Target $outside
    try {
        $run = Run-Sync -DryRun
        Check 'unrelated destination junction is skipped during inventory' ($run.Code -eq 0 -and
            $run.Text -match '(?m)^sync: .*only-in-repo=2 dryrun=true$' -and -not $run.Text.Contains('original.txt'))
    } finally {
        [IO.Directory]::Delete($junction)
    }
    $junction = Join-Path $mirror 'docs'
    $null = New-Item -ItemType Junction -Path $junction -Target $outside
    try {
        Put-Text $live 'docs\escape.md' 'blocked'
        Put-Text $live 'bin\earlier.md' 'also blocked'
        $run = Run-Sync
        Check 'target beneath a junction blocks writes across the batch' ($run.Code -ne 0 -and
            $run.Text.Contains('Linked directory on destination path') -and
            -not [IO.File]::Exists((Join-Path $outside 'escape.md')) -and
            -not [IO.File]::Exists((Join-Path $bin.FullName 'earlier.md')))
    } finally {
        [IO.Directory]::Delete($junction)
    }
} catch {
    Write-Output "FAIL selftest ($($_.Exception.Message))"
    $failed = $true
} finally {
    if ($ownsFixture) {
        $target = (Resolve-Path -LiteralPath $fixture).ProviderPath
        if ($target -ne [IO.Path]::Combine($root, '.tmp-sync-test')) { throw 'Unexpected cleanup path' }
        Remove-Item -LiteralPath $target -Recurse -Force
    }
}
if ($failed) { exit 1 }
exit 0
