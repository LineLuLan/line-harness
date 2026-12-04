# Intent: Exercise scoped quality gates with isolated logs. Status: K15-T3. Next: Host calibration. Blockers: none. Confidence: F1-F10 and Q1-Q16.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$bin = Split-Path -Parent $PSScriptRoot
. (Join-Path $bin 'finding-tests-lib.ps1')
$utf8 = [Text.UTF8Encoding]::new($false)
$temp = [IO.Path]::GetTempPath()
$root = Join-Path $temp ('codex-review-quality-' + [guid]::NewGuid().ToString('N'))
$emptyGitConfig = Join-Path $root 'gitconfig-empty'
$total = 0
$failed = 0
$skipRow = 'it.' + "skip('x', f)"
$tag = '// finding:' + 'abcd1234'
$warnOne = 'GATE findingtests: WARN (1 of 1 finding(s) without a tagged test)'
$passOne = 'GATE findingtests: PASS (1 of 1 finding(s) tagged)'
$slopClean = 'GATE slop: PASS (0 error(s), 0 warning(s))'
$slopWarn = 'GATE slop: WARN (1 error(s), 0 warning(s))'
$verdict = 'VERDICT: GATES-PASS (no model review)'
$missingOne = 'finding:' + 'abcd1234 MISSING'
$sample = 'abcd1234ffff0000'

function Assert-Equal($Actual, $Expected) {
  if (-not [object]::Equals($Actual, $Expected)) { throw "expected <$Expected>, got <$Actual>" }
}
function Invoke-Case([string]$Id, [scriptblock]$Check) {
  $script:total++
  try { & $Check }
  catch { $script:failed++; Write-Host ("FAIL {0}: {1}" -f $Id, $_.Exception.Message) }
}
# Intent: Isolate fixture Git commands from caller overrides. Status: process scoped. Next: host rerun. Blockers: none. Confidence: Q2c.
$gitEnvNames = @(
  'GIT_DIR','GIT_WORK_TREE','GIT_INDEX_FILE','GIT_OBJECT_DIRECTORY','GIT_ALTERNATE_OBJECT_DIRECTORIES',
  'GIT_COMMON_DIR','GIT_NAMESPACE','GIT_CEILING_DIRECTORIES','GIT_CONFIG','GIT_CONFIG_GLOBAL',
  'GIT_CONFIG_SYSTEM','GIT_CONFIG_PARAMETERS','GIT_CONFIG_COUNT','GIT_CONFIG_NOSYSTEM','GIT_TERMINAL_PROMPT',
  'GIT_TRACE','GIT_TRACE2','GIT_TRACE2_EVENT','GIT_TRACE2_PERF','GIT_TRACE_PACKET','GIT_TRACE_PERFORMANCE',
  'GIT_TRACE_SETUP','GIT_TRACE_SHALLOW','GIT_TRACE_CURL','GIT_TRACE_PACK_ACCESS','GIT_TRACE_REFS'
)
function Set-FixtureGitEnv([hashtable]$Saved) {
  foreach ($name in $gitEnvNames) {
    $Saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
    [Environment]::SetEnvironmentVariable($name, $null, 'Process')
  }
  # Intent: Use fixture-local identity and exclude host config and prompts. Status: scoped. Next: host rerun. Blockers: none. Confidence: Q2d.
  $env:GIT_CONFIG_GLOBAL = $emptyGitConfig
  $env:GIT_CONFIG_NOSYSTEM = '1'
  $env:GIT_TERMINAL_PROMPT = '0'
}
function Restore-FixtureGitEnv([hashtable]$Saved) {
  foreach ($name in $Saved.Keys) { [Environment]::SetEnvironmentVariable($name, $Saved[$name], 'Process') }
}
function Invoke-FixtureGit([string]$Repo, [string[]]$Arguments, [switch]$PassThru) {
  $savedGitEnv = @{}
  try {
    Set-FixtureGitEnv $savedGitEnv
    $output = & git -C $Repo @Arguments
    if ($LASTEXITCODE) { throw "git $Arguments exited $LASTEXITCODE" }
    if ($PassThru) { $output }
  } finally { Restore-FixtureGitEnv $savedGitEnv }
}
function New-Fixture([string]$Name, [switch]$Gate) {
  $folder = Join-Path $root $Name
  $repo = Join-Path $folder 'repo'
  $logs = Join-Path $folder 'logs'
  $spec = Join-Path $folder 'p.md'
  [void][IO.Directory]::CreateDirectory($logs)
  [void][IO.Directory]::CreateDirectory($repo)
  $test = Join-Path $repo 'tests\x.test.js'
  $source = Join-Path $repo 'src\m.js'
  [IO.File]::WriteAllText($spec, "FILES:`n" + '- modify ``tests/x.test.js``, ``src/m.js``' + "`n", $utf8)
  if ($Gate) {
    [void][IO.Directory]::CreateDirectory((Split-Path $test))
    [void][IO.Directory]::CreateDirectory((Split-Path $source))
    [IO.File]::WriteAllText($test, "a`nb`n", $utf8)
    [IO.File]::WriteAllText($source, "x`n", $utf8)
    Invoke-FixtureGit $repo @('init','--quiet','--template=')
    Invoke-FixtureGit $repo @('config','user.name','quality-test')
    Invoke-FixtureGit $repo @('config','user.email','quality@local')
    Invoke-FixtureGit $repo @('config','core.autocrlf','false')
    Invoke-FixtureGit $repo @('add','tests/x.test.js','src/m.js')
    Invoke-FixtureGit $repo @('commit','-qm','baseline')
  }
  [pscustomobject]@{
    Folder = $folder; Repo = $repo; Spec = $spec; Test = $test; Source = $source
    Log = Join-Path $logs 'reviews.jsonl'; Facts = Join-Path $logs 'findings.jsonl'
  }
}
function Add-Fact($Fixture, $Id, [hashtable]$Fields = @{}, [string[]]$Omit = @()) {
  $fact = [ordered]@{
    id = $Id; utc = 'utc'; source = 'source'; layer = 2; severity = 'P1'; category = 'other'
    title = 'title'; location = $null; criterion = $null; reviewer = $null
    dir = $Fixture.Repo; specFile = $Fixture.Spec; specSha = $null; runId = 'run'; quote = $null; kind = 'finding'
  }
  foreach ($name in $Fields.Keys) { $fact[$name] = $Fields[$name] }
  foreach ($name in $Omit) { $fact.Remove($name) }
  [IO.File]::AppendAllText($Fixture.Facts, (($fact | ConvertTo-Json -Compress) + "`n"), $utf8)
}
function Assert-Ids($Fixture, [string]$Expected, [int]$Bad = 0) {
  $result = Get-FindingIdsForSpec -Path $Fixture.Facts -Dir $Fixture.Repo -SpecFile $Fixture.Spec
  Assert-Equal ($result.Ids -is [string[]]) $true
  Assert-Equal ($result.Ids -join ',') $Expected
  Assert-Equal $result.BadLines $Bad
}
function Assert-Unreadable($Fixture) {
  try { $null = Get-FindingIdsForSpec -Path $Fixture.Facts -Dir $Fixture.Repo -SpecFile $Fixture.Spec }
  catch { Assert-Equal ($_.Exception -is [IO.IOException]) $true; return }
  throw 'expected IOException'
}
function Set-SourceChange($Fixture) { [IO.File]::WriteAllText($Fixture.Source, "y`n", $utf8) }
function Add-TestLine($Fixture, [string]$Line) { [IO.File]::AppendAllText($Fixture.Test, "$Line`n", $utf8) }
function Invoke-Review($Fixture, [string[]]$Extra, [switch]$NoSpec, [int]$ExitCode = 0,
                       [string]$Wrapper = (Join-Path $bin 'codex-review.ps1')) {
  $savedLog = $env:CODEX_REVIEW_LOG
  $savedStateDir = $env:CODEX_DO_STATE_DIR
  $savedPreference = $ErrorActionPreference
  $savedGitEnv = @{}
  try {
    Set-FixtureGitEnv $savedGitEnv
    $env:CODEX_REVIEW_LOG = $Fixture.Log
    $env:CODEX_DO_STATE_DIR = Join-Path $Fixture.Folder 'state'
    $arguments = @('-Dir', $Fixture.Repo, '-SkipModel')
    if (-not $NoSpec) { $arguments += @('-SpecFile', $Fixture.Spec) }
    $arguments += $Extra
    $ErrorActionPreference = 'Continue'
    $output = @(& powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $Wrapper @arguments 2>&1)
    $code = $LASTEXITCODE
    if ($code -ne $ExitCode) { throw "expected exit $ExitCode, got $code ($output)" }
    # Match stdout only. Diagnostics on stderr must not satisfy a gate assertion.
    return ,([string[]]@($output | Where-Object { $_ -is [string] }))
  } finally {
    $ErrorActionPreference = $savedPreference
    $env:CODEX_REVIEW_LOG = $savedLog
    $env:CODEX_DO_STATE_DIR = $savedStateDir
    Restore-FixtureGitEnv $savedGitEnv
  }
}
function Assert-Line([string[]]$Lines, [string]$Line) {
  if ($Lines -cnotcontains $Line) { throw "missing <$Line> in <$($Lines -join ' | ')>" }
}
function Assert-NextLine([string[]]$Lines, [string]$First, [string]$Second) {
  Assert-Line $Lines $First
  Assert-Equal $Lines[([array]::IndexOf($Lines, $First) + 1)] $Second
}
function Get-LastLog($Fixture) { Get-Content -LiteralPath $Fixture.Log -Tail 1 | ConvertFrom-Json }

$callerGitEnv = @{}
try {
  [void][IO.Directory]::CreateDirectory($root)
  [IO.File]::WriteAllText($emptyGitConfig, '', $utf8)
  Set-FixtureGitEnv $callerGitEnv
  # Intent: Check discovery against JSONL records and file handles. Status: isolated. Next: integration cases. Blockers: none. Confidence: exact ids, types and counts.
  $a = 'aaaaaaaa11111111'
  $b = 'bbbbbbbb11111111'
  $c = 'cccccccc11111111'
  $d = 'dddddddd11111111'
  $e = 'eeeeeeee11111111'
  Invoke-Case F1 {
    $f = New-Fixture F1
    Add-Fact $f $a
    Assert-Ids $f 'aaaaaaaa'
    Add-Fact $f $b
    $appender = [IO.File]::Open($f.Facts, 'Append', 'Write', 'Read')
    try { Assert-Ids $f 'aaaaaaaa,bbbbbbbb' } finally { $appender.Dispose() }
  }
  Invoke-Case F2 {
    $f = New-Fixture F2
    Add-Fact $f $a @{severity='P2'}
    Add-Fact $f $b @{severity='P0'}
    Add-Fact $f $c @{severity='p1'}
    Assert-Ids $f 'bbbbbbbb'

    # Intent: Reject embedded NULs in enum values. Status: JSON escapes on disk. Next: host rerun. Blockers: none. Confidence: F2b.
    $f = New-Fixture F2b
    Add-Fact $f $d @{severity=('P' + [char]0 + '1')}
    Add-Fact $f $e @{kind=('find' + [char]0 + 'ing')}
    $json = [IO.File]::ReadAllText($f.Facts)
    Assert-Equal ($json.Contains('P\u00001')) $true
    Assert-Equal ($json.Contains('find\u0000ing')) $true
    Assert-Ids $f ''
  }
  Invoke-Case F3 {
    $f = New-Fixture F3
    Add-Fact $f $a @{layer=1}
    Add-Fact $f $b @{layer=3}
    Add-Fact $f $c @{layer='2'}
    Add-Fact $f $d -Omit layer
    Add-Fact $f $e @{layer=$null}
    Assert-Ids $f 'bbbbbbbb,cccccccc'
  }
  Invoke-Case F4 {
    $f = New-Fixture F4
    Add-Fact $f $a @{kind='format-violation'}
    Add-Fact $f $b -Omit kind
    Add-Fact $f $c @{kind=$null}
    Add-Fact $f $d @{kind='Finding'}
    Assert-Ids $f 'bbbbbbbb,cccccccc'
  }
  Invoke-Case F5 {
    $f = New-Fixture F5
    Add-Fact $f $a @{dir=$f.Repo.ToUpperInvariant().Replace('\','/') + '/'}
    Add-Fact $f $b @{dir=($f.Repo + '2')}
    Assert-Ids $f 'aaaaaaaa'
  }
  Invoke-Case F6 {
    $f = New-Fixture F6
    Add-Fact $f $a @{specFile='p.md'}
    Add-Fact $f $b @{specFile=(Join-Path $f.Folder 'q.md')}
    Add-Fact $f $c @{dir=$null}
    Add-Fact $f $d @{dir='C:repo'}
    Add-Fact $f $e @{dir='\repo'}
    Assert-Ids $f ''
  }
  Invoke-Case F7 {
    $f = New-Fixture F7
    [IO.File]::WriteAllText($f.Facts, "not json`n`n   `n", $utf8)
    Add-Fact $f $a
    [IO.File]::AppendAllText($f.Facts, '{"id":', $utf8)
    Assert-Ids $f 'aaaaaaaa' 2
  }
  Invoke-Case F8 {
    $f = New-Fixture F8
    foreach ($id in 'AAAAAAAA11111111','aaaaaaaa','aaaaaaaa111111110',12345678) { Add-Fact $f $id }
    [IO.File]::AppendAllText($f.Facts, "42`n[1,2]`n", $utf8)
    Assert-Ids $f ''

    # Intent: Reject an array containing one qualifying fact. Status: valid JSON. Next: host rerun. Blockers: none. Confidence: F8b.
    $f = New-Fixture F8b
    Add-Fact $f $a
    $fact = [IO.File]::ReadAllText($f.Facts).TrimEnd()
    [IO.File]::WriteAllText($f.Facts, "[$fact]`n", $utf8)
    Assert-Ids $f '' 0
  }
  Invoke-Case F9 {
    $f = New-Fixture F9
    foreach ($id in 'bbbbbbbb22222222','aaaaaaaa22222222','aaaaaaaa33333333') { Add-Fact $f $id }
    Assert-Ids $f 'aaaaaaaa,bbbbbbbb'
  }
  Invoke-Case F10 {
    $f = New-Fixture F10a
    [IO.File]::WriteAllText($f.Facts, '', [Text.Encoding]::UTF8)
    Add-Fact $f $a
    Assert-Ids $f 'aaaaaaaa'
    Assert-Unreadable (New-Fixture F10b)
    $f = New-Fixture F10c
    Add-Fact $f $a
    $lock = [IO.File]::Open($f.Facts,'Open','Read','None')
    try { Assert-Unreadable $f } finally { $lock.Dispose() }
  }

  # Intent: Run the wrapper on a new Git baseline per subrun. Status: gates only. Next: host comparison. Blockers: none. Confidence: stdout, exit code and log assertions.
  Invoke-Case Q1 {
    $f = New-Fixture Q1 -Gate
    Add-TestLine $f $skipRow
    $lines = Invoke-Review $f
    Assert-NextLine $lines $slopWarn 'SLOP ERROR test-skip tests/x.test.js:3'
    Assert-Line $lines $verdict
    Assert-Equal (($lines -join "`n").Contains($skipRow)) $false
    $log = Get-LastLog $f
    Assert-Equal $log.gates.slop WARN
    Assert-Equal $log.verdict PASS
    Assert-Equal (Test-Path -LiteralPath $f.Facts) $false
  }
  Invoke-Case Q2 {
    $f = New-Fixture Q2a -Gate
    Set-SourceChange $f
    Assert-Line (Invoke-Review $f) $slopClean
    $f = New-Fixture Q2b -Gate
    # G1/G6 debug-leftover from the code-slop selftest.
    [IO.File]::AppendAllText($f.Source, ('debug' + "ger;`n"), $utf8)
    Assert-Line (Invoke-Review $f) 'GATE slop: PASS (0 error(s), 1 warning(s))'

    # Intent: Detect writes to the decoy and reviews against its HEAD. Status: real Git. Next: host rerun. Blockers: none. Confidence: Q2c.
    $decoy = Join-Path $root 'Q2c\decoy'
    [void][IO.Directory]::CreateDirectory((Join-Path $decoy 'tests'))
    Invoke-FixtureGit $decoy @('init','--quiet','--template=')
    Invoke-FixtureGit $decoy @('config','user.name','decoy')
    Invoke-FixtureGit $decoy @('config','user.email','decoy@local')
    # Against this baseline, the Q2a diff would remove an assertion and raise a slop warning.
    [IO.File]::WriteAllText((Join-Path $decoy 'tests\x.test.js'), 'expect(x).toBe(1);', $utf8)
    Invoke-FixtureGit $decoy @('add','tests/x.test.js')
    Invoke-FixtureGit $decoy @('commit','-qm','decoy baseline')
    $indexPath = Join-Path $decoy '.git\index'
    $headBefore = Invoke-FixtureGit $decoy @('rev-parse','HEAD') -PassThru
    $nameBefore = Invoke-FixtureGit $decoy @('config','--local','--get','user.name') -PassThru
    $indexBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($indexPath))
    $savedDir = $env:GIT_DIR
    $savedIndex = $env:GIT_INDEX_FILE
    try {
      $env:GIT_DIR = Join-Path $decoy '.git'
      $env:GIT_INDEX_FILE = $indexPath
      $f = New-Fixture Q2c -Gate
      Set-SourceChange $f
      Assert-Line (Invoke-Review $f) $slopClean
      Assert-Equal $env:GIT_DIR (Join-Path $decoy '.git')
      Assert-Equal $env:GIT_INDEX_FILE $indexPath
    } finally {
      $env:GIT_DIR = $savedDir
      $env:GIT_INDEX_FILE = $savedIndex
    }
    Assert-Equal (Invoke-FixtureGit $decoy @('rev-parse','HEAD') -PassThru) $headBefore
    Assert-Equal (Invoke-FixtureGit $decoy @('config','--local','--get','user.name') -PassThru) $nameBefore
    Assert-Equal ([Convert]::ToBase64String([IO.File]::ReadAllBytes($indexPath))) $indexBefore

    # Intent: Detect leaked hooks, signing config and trace destinations. Status: real commit and review. Next: host rerun. Blockers: none. Confidence: Q2d.
    $folder = Join-Path $root 'Q2d'
    $hooks = Join-Path $folder 'hooks'
    $marker = Join-Path $folder 'marker'
    [void][IO.Directory]::CreateDirectory($hooks)
    [void][IO.Directory]::CreateDirectory($marker)
    foreach ($hook in 'pre-commit','post-commit') {
      # Git starts commit hooks in the worktree, Q2d/repo.
      [IO.File]::WriteAllText((Join-Path $hooks $hook), "#!/bin/sh`n: > ../marker/$hook`n", $utf8)
    }
    $config = Join-Path $folder 'decoy.gitconfig'
    # A leaked config must fail the commit without invoking the caller's signer.
    $hooksPath = $hooks.Replace('\','/')
    $configText = @"
[core]
  hooksPath = "$hooksPath"
[commit]
  gpgSign = true
[gpg]
  program = "$hooksPath/missing-signer"
"@
    [IO.File]::WriteAllText($config, $configText, $utf8)
    $trace = Join-Path $folder 'trace.log'
    $trace2 = Join-Path $folder 'trace2.log'
    $savedConfig = $env:GIT_CONFIG_GLOBAL
    $savedTrace = $env:GIT_TRACE
    $savedTrace2 = $env:GIT_TRACE2_EVENT
    try {
      $env:GIT_CONFIG_GLOBAL = $config
      $env:GIT_TRACE = $trace
      $env:GIT_TRACE2_EVENT = $trace2
      $f = New-Fixture Q2d -Gate
      Set-SourceChange $f
      Assert-Line (Invoke-Review $f) $slopClean
    } finally {
      $env:GIT_CONFIG_GLOBAL = $savedConfig
      $env:GIT_TRACE = $savedTrace
      $env:GIT_TRACE2_EVENT = $savedTrace2
    }
    Assert-Equal ([IO.Directory]::GetFiles($marker).Length) 0
    Assert-Equal (Test-Path -LiteralPath $trace) $false
    Assert-Equal (Test-Path -LiteralPath $trace2) $false
  }
  Invoke-Case Q3 {
    $f = New-Fixture Q3 -Gate
    Add-Fact $f $sample
    $before = [Convert]::ToBase64String([IO.File]::ReadAllBytes($f.Facts))
    Set-SourceChange $f
    Assert-NextLine (Invoke-Review $f) $warnOne $missingOne
    $log = Get-LastLog $f
    Assert-Equal $log.gates.findingtests WARN
    Assert-Equal $log.verdict PASS
    Assert-Equal ([Convert]::ToBase64String([IO.File]::ReadAllBytes($f.Facts))) $before
  }
  Invoke-Case Q4 {
    $f = New-Fixture Q4a -Gate
    Add-Fact $f $sample
    Add-TestLine $f $tag
    Assert-Line (Invoke-Review $f) $passOne
    foreach ($scope in 'packet','all') {
      $f = New-Fixture "Q4b-$scope" -Gate
      Add-Fact $f $sample
      Set-SourceChange $f
      [IO.File]::WriteAllText((Join-Path $f.Repo 'tests\y.test.js'), "$tag`n", $utf8)
      if ($scope -eq 'all') { Assert-Line (Invoke-Review $f -Extra '-AllPaths') $passOne }
      else { Assert-Line (Invoke-Review $f) $warnOne }
    }
  }
  Invoke-Case Q5 {
    $f = New-Fixture Q5 -Gate
    Add-Fact $f $sample
    Add-TestLine $f $tag
    Set-SourceChange $f
    Assert-Line (Invoke-Review $f -Extra @('-Paths','src/m.js')) $warnOne
  }
  Invoke-Case Q6 {
    $f = New-Fixture Q6 -Gate
    Set-SourceChange $f
    Assert-Line (Invoke-Review $f -NoSpec) 'GATE findingtests: SKIP (no -SpecFile)'
  }
  Invoke-Case Q7 {
    $f = New-Fixture Q7 -Gate
    Set-SourceChange $f
    Assert-Line (Invoke-Review $f) 'GATE findingtests: SKIP (no findings file)'
  }
  Invoke-Case Q8 {
    $f = New-Fixture Q8 -Gate
    Set-SourceChange $f
    Add-Fact $f $sample @{severity='P2'}
    [IO.File]::AppendAllText($f.Facts, "not json`n", $utf8)
    Assert-Line (Invoke-Review $f) 'GATE findingtests: SKIP (no P0/P1 findings for this packet)'
  }
  Invoke-Case Q9 {
    foreach ($sub in 'a','b') {
      $f = New-Fixture "Q9$sub" -Gate
      [IO.File]::WriteAllText($f.Facts, "not json`n", $utf8)
      Add-Fact $f $sample
      if ($sub -eq 'a') { Set-SourceChange $f; $expected = $warnOne }
      else { Add-TestLine $f $tag; $expected = $passOne }
      Assert-Line (Invoke-Review $f) ($expected.TrimEnd(')') + '; 1 bad line(s) skipped)')
    }
  }
  Invoke-Case Q10 {
    $f = New-Fixture Q10 -Gate
    Set-SourceChange $f
    Add-Fact $f $sample
    $lock = [IO.File]::Open($f.Facts,'Open','Read','None')
    try { Assert-Line (Invoke-Review $f) 'GATE findingtests: SKIP (findings file unreadable)' }
    finally { $lock.Dispose() }
  }
  Invoke-Case Q11 {
    $f = New-Fixture Q11 -Gate
    Set-SourceChange $f
    $lines = Invoke-Review $f -Extra '-SkipGates'
    Assert-Line $lines 'GATE slop: SKIP (-SkipGates)'
    Assert-Line $lines 'GATE findingtests: SKIP (-SkipGates)'
  }
  Invoke-Case Q12 {
    foreach ($sub in 'a','b','c') {
      $f = New-Fixture "Q12$sub" -Gate
      Set-SourceChange $f
      Add-Fact $f $sample
      $copy = Join-Path $f.Folder 'bin'
      [void][IO.Directory]::CreateDirectory($copy)
      $files = @('codex-review.ps1','codex-acc-lib.ps1','codex-sandbox-lib.ps1','ram-preflight.ps1',
                 'review-findings-lib.ps1','packet-lint.ps1','grok-engine-lib.ps1','grok-gate.ps1')
      if ($sub -eq 'b') { $files += 'code-slop-lib.ps1' }
      if ($sub -eq 'c') { $files += 'finding-tests-lib.ps1' }
      foreach ($file in $files) { Copy-Item -LiteralPath (Join-Path $bin $file) -Destination $copy }
      $lines = Invoke-Review $f -Wrapper (Join-Path $copy 'codex-review.ps1')
      Assert-Line $lines 'GATE slop: SKIP (library not found)'
      Assert-Line $lines 'GATE findingtests: SKIP (library not found)'
    }
  }
  Invoke-Case Q13 {
    $f = New-Fixture Q13 -Gate
    Add-TestLine $f $skipRow
    [IO.File]::AppendAllText($f.Source, ('console.' + 'log("x");' + "`n"), $utf8)
    $lines = Invoke-Review $f -ExitCode 1
    Assert-Line $lines 'VERDICT: FAIL (gates)'
    Assert-Line $lines $slopWarn
    $facts = [IO.File]::ReadAllLines($f.Facts)
    Assert-Equal $facts.Length 1
    Assert-Equal ($facts[0] | ConvertFrom-Json).title 'console gate failed'
  }
  Invoke-Case Q14 {
    $f = New-Fixture Q14 -Gate
    Add-Fact $f $sample
    Set-SourceChange $f
    $lines = Invoke-Review $f
    $console = @($lines -clike 'GATE console:*')
    Assert-Equal $console.Count 1
    $previous = [array]::IndexOf($lines, $console[0])
    foreach ($line in $slopClean,$warnOne,$missingOne,$verdict) {
      $index = [array]::IndexOf($lines, $line)
      if ($index -le $previous) { throw "missing or out of order: $line" }
      $previous = $index
    }
  }
  Invoke-Case Q15 {
    $f = New-Fixture Q15 -Gate
    foreach ($i in 1..12) { Add-TestLine $f $skipRow }
    $lines = Invoke-Review $f
    Assert-Line $lines 'GATE slop: WARN (12 error(s), 0 warning(s))'
    $details = @($lines -clike 'SLOP ERROR*')
    Assert-Equal $details.Count 10
    foreach ($i in 0..9) { Assert-Equal $details[$i] "SLOP ERROR test-skip tests/x.test.js:$($i + 3)" }
  }
  Invoke-Case Q16 {
    foreach ($tagged in 0,1) {
      $f = New-Fixture "Q16-$tagged" -Gate
      Set-SourceChange $f
      foreach ($i in 11,4,6,2,9,5,3,12,8,7,10,1) { Add-Fact $f ('{0:x8}11111111' -f $i) }
      if ($tagged) { Add-TestLine $f ('// finding:' + '00000001') }
      $lines = Invoke-Review $f
      Assert-Line $lines "GATE findingtests: WARN ($(12 - $tagged) of 12 finding(s) without a tagged test)"
      $details = @($lines -cmatch '^finding:[0-9a-f]{8} MISSING$')
      Assert-Equal $details.Count 10
      foreach ($i in 0..9) { Assert-Equal $details[$i] ('finding:{0:x8} MISSING' -f ($i + 1 + $tagged)) }
      if ($tagged) { Assert-Equal ($lines -ccontains ('finding:' + '00000001 MISSING')) $false }
    }
  }
} finally {
  Restore-FixtureGitEnv $callerGitEnv
  $target = [IO.Path]::GetFullPath($root)
  if ((Split-Path $target -Parent) -ne $temp.TrimEnd('\','/') -or
      (Split-Path $target -Leaf) -notmatch '^codex-review-quality-[0-9a-f]{32}$') { throw 'Unsafe fixture cleanup path' }
  if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
}
if ($failed) { Write-Host "FAILED $failed/$total"; exit 1 }
Write-Host "PASS $total/$total"
exit 0
