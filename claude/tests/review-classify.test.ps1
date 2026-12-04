. (Join-Path $PSScriptRoot 'test-lib.ps1')
. (Join-Path $PSScriptRoot '..\bin\review-findings-lib.ps1')
$classify = Join-Path $PSScriptRoot '..\bin\review-classify.ps1'
$fixture = New-TestFolder
$packet = Join-Path $fixture 'One packet.md'
$accent = [char]0xe9
$dash = [char]0x2014
$calls = New-Object 'Collections.Generic.List[string]'
$first = '```categories' + "`n" + '[{"index":3,"category":"docs-sync"},{"index":0,"category":"logic-bug"}]' + "`n" + '```'
$second = '```categories' + "`n" + '[{"index":0,"category":"docs-sync"}]' + "`n" + '```'
$fake = {
  param($Prompt)
  $calls.Add($Prompt)
  if ($calls.Count -eq 1) { return $first }
  return $second
}

function New-ReviewFixture([string]$Name) {
  $state = Join-Path $fixture $Name
  [void][IO.Directory]::CreateDirectory($state)
  $counts = [ordered]@{ A=2; B=0; C=1; D=3; F=2; G=2; H=1; E=45 }
  $line = 0
  foreach ($key in $counts.Keys) {
    $line++
    $utc = '2026-12-01T00:00:00.{0:D7}Z' -f $line
    $row = [ordered]@{
      utc=$utc; mode='model'; engine='codex'; model='gpt-6.2-astra'; dir=$state
      specFile=$(if ($key -eq 'E') { Join-Path $fixture 'two.md' } else { $packet })
      findings=@(for ($i=0; $i -lt $counts[$key]; $i++) {
        $title = if ($key -eq 'A' -and $i -eq 0) { "Caf$accent $dash a.ps1:7-7" } else { "$key$i" }
        [pscustomobject]@{ severity='P1'; location='a.ps1:7'; title=$title }
      })
    }
    if ($key -eq 'F') { $row.engine = 'grok' }
    if ($key -eq 'H') { $row.engine = $null }
    [IO.File]::AppendAllText((Join-Path $state 'reviews.jsonl'), (($row | ConvertTo-Json -Compress -Depth 4) + "`n"))
    if ($key -eq 'C') { continue }
    $title = if ($key -eq 'G') { 'Review findings block is not valid JSON' } else { 'Review findings block missing' }
    $fact = New-FindingFact -Utc $utc -IdSeed violation -Source codex-review -Kind format-violation -Title $title -SpecSha "sha$key" -RunId "run$key"
    Add-FindingFacts -Path (Join-Path $state 'findings.jsonl') -Facts @($fact)
    if ($key -eq 'D') {
      $prior = New-FindingFact -Utc $utc -IdSeed c0 -Source codex-review -Title D0 -Category other
      Add-FindingFacts -Path (Join-Path $state 'findings.jsonl') -Facts @($prior)
    }
  }
  return $state
}

function Get-StateSnapshot([string]$State) {
  return (@(Get-ChildItem -LiteralPath $State -Recurse -Force | Sort-Object FullName | ForEach-Object {
    if ($_.PSIsContainer) { $_.FullName }
    else { $_.FullName + '|' + $_.LastWriteTimeUtc.Ticks + '|' + (Get-FileHash -LiteralPath $_.FullName).Hash }
  }) -join "`n")
}

$binBefore = $env:CODEX_DO_BIN
$tempBefore = $env:TEMP
$tmpBefore = $env:TMP
$appDataBefore = $env:APPDATA
$pathBefore = $env:Path
try {
  $state = New-ReviewFixture 'full state'
  $factsPath = Join-Path $state 'findings.jsonl'
  $snapshot = Get-StateSnapshot $state
  $output = & $classify -StateDir $state -WhatIf -Classifier $fake
  Assert-True ($LASTEXITCODE -eq 0 -and $output -ceq 'review-classify: reviews=4 findings=50 batches=2 other=unknown' -and !$calls.Count -and (Get-StateSnapshot $state) -ceq $snapshot) 'preview plans both batches without calls, writes or lock'
  $output = & $classify -StateDir $state -BatchSize 0 -Classifier $fake
  Assert-True ($LASTEXITCODE -eq 2 -and !$calls.Count -and (Get-StateSnapshot $state) -ceq $snapshot) 'invalid batch size exits 2 before mutation'
  $lock = [IO.File]::Open((Join-Path $state 'review-classify.lock'), 'CreateNew', 'ReadWrite', 'None')
  try {
    $output = & $classify -StateDir $state -Classifier $fake
    Assert-True ($LASTEXITCODE -eq 4 -and !$calls.Count) 'held exclusive lock rejects real run'
    $output = & $classify -StateDir $state -WhatIf -Classifier $fake
    Assert-True ($LASTEXITCODE -eq 0 -and $output -match 'findings=50' -and !$calls.Count) 'preview ignores held lock'
  } finally { $lock.Dispose() }

  $before = (Get-FileHash -LiteralPath $factsPath).Hash
  foreach ($failure in 'exception','missing','invalid') {
    $calls.Clear()
    $failSecond = {
      param($Prompt)
      $calls.Add($Prompt)
      if ($calls.Count -eq 1) { return $first }
      if ($failure -eq 'exception') { throw 'fixture classifier failure' }
      if ($failure -eq 'missing') { return 'no block' }
      return ('```categories' + "`n{bad`n" + '```')
    }
    $output = & $classify -StateDir $state -Classifier $failSecond
    Assert-True ($LASTEXITCODE -eq 3 -and $calls.Count -eq 2 -and (Get-FileHash -LiteralPath $factsPath).Hash -ceq $before -and !(Test-Path (Join-Path $state 'review-classify'))) "batch two $failure leaves facts and manifests untouched"
  }
  $calls.Clear()
  $output = & $classify -StateDir $state -Classifier $fake
  Assert-True ($LASTEXITCODE -eq 0 -and $output -ceq 'review-classify: reviews=4 findings=50 batches=2 other=47' -and $calls.Count -eq 2) 'retry classifies A, D, H then oversized E'
  Assert-True ($calls[0] -match '(?m)^2\. \[P1\] D1 ' -and $calls[0] -match '(?m)^4\. \[P1\] H0 ' -and $calls[0] -notmatch '(?m)^5\. ') 'first batch skips existing c0 and preserves row order'
  Assert-True ($calls[1] -match '(?m)^0\. \[P1\] E0 ' -and $calls[1] -match '(?m)^44\. \[P1\] E44 ') 'oversized row stays whole and numbering restarts at zero'
  $added = @([IO.File]::ReadAllLines($factsPath) | Select-Object -Last 50 | ConvertFrom-Json)
  $a = $added[0]
  Assert-True ($a.id -ceq (New-FindingFact -Utc '2026-12-01T00:00:00.0000001Z' -IdSeed c0).id -and $a.title -ceq "Caf$accent" -and $a.category -ceq 'logic-bug' -and $a.location -ceq 'a.ps1:7' -and $a.severity -ceq 'P1') 'UTF-8 title cleaned and answer index zero maps to original c0'
  Assert-True ($a.source -ceq 'codex-review' -and $a.layer -eq 2 -and $a.reviewer -ceq 'gpt-6.2-astra' -and $a.specSha -ceq 'shaA' -and $a.runId -ceq 'runA' -and $a.dir -ceq $state -and $a.specFile -ceq $packet -and $null -eq $a.quote) 'row and violation supply fact provenance'
  Assert-True ($added[3].id -ceq (New-FindingFact -Utc '2026-12-01T00:00:00.0000004Z' -IdSeed c2).id -and $added[3].category -ceq 'docs-sync' -and $added[2].category -ceq 'other' -and $added[5].category -ceq 'docs-sync') 'out-of-order answers map across sparse indexes and batches'
  $manifests = @(Get-ChildItem -LiteralPath (Join-Path $state 'review-classify') -Filter '*.json')
  $ids = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($manifests[0].FullName))
  Assert-True ($manifests.Count -eq 1 -and $manifests[0].Name -match '^\d{8}-\d{6}\.json$' -and ($ids -join ',') -ceq ($added.id -join ',')) 'one rollback manifest lists exactly the appended ids'
  $calls.Clear()
  $before = (Get-FileHash -LiteralPath $factsPath).Hash
  $output = & $classify -StateDir $state -Classifier $fake
  Assert-True ($LASTEXITCODE -eq 0 -and $output -ceq 'review-classify: reviews=0 findings=0 batches=0 other=0' -and !$calls.Count -and (Get-FileHash -LiteralPath $factsPath).Hash -ceq $before) 'rerun skips all classified ids'

  $state = New-ReviewFixture 'filtered'
  $output = & $classify -StateDir $state -SpecFile (Join-Path $fixture '.\ONE PACKET.md') -Classifier $fake
  Assert-True ($LASTEXITCODE -eq 0 -and $output -ceq 'review-classify: reviews=3 findings=5 batches=1 other=3' -and $calls.Count -eq 1) 'case-insensitive full packet path selects only A, D, H'

  $state = New-ReviewFixture 'failed writes'
  $factsPath = Join-Path $state 'findings.jsonl'
  $manifestDir = Join-Path $state 'review-classify'
  $before = (Get-FileHash -LiteralPath $factsPath).Hash
  $output = & $classify -StateDir $state -Classifier { $first; & cmd /d /c exit 9 }
  Assert-True ($LASTEXITCODE -eq 3 -and (Get-FileHash -LiteralPath $factsPath).Hash -ceq $before -and !(Test-Path $manifestDir)) 'injected native exit 9 discards valid categories before publishing or appending'

  $state = New-ReviewFixture 'append denied'
  $factsPath = Join-Path $state 'findings.jsonl'
  $manifestDir = Join-Path $state 'review-classify'
  $before = (Get-FileHash -LiteralPath $factsPath).Hash
  $atAppend = [Collections.Generic.List[string]]::new()
  $realAppend = (Get-Command Add-FindingFacts -CommandType Function).ScriptBlock
  $readLock = [IO.File]::Open($factsPath, 'Open', 'Read', 'Read')
  try {
    $output = & {
      function Invoke-ObservedAppend([string]$Path, [object[]]$Facts) {
        $files = [IO.Directory]::GetFiles($manifestDir, '*.json')
        $atAppend.Add($(if ($files.Length -eq 1) { [IO.File]::ReadAllText($files[0]) } else { '[]' }))
        & $realAppend @PSBoundParameters
      }
      Set-Alias Add-FindingFacts Invoke-ObservedAppend
      & $classify -StateDir $state -SpecFile $packet -Classifier { $first }
    }
    $code = $LASTEXITCODE
  } finally { $readLock.Dispose() }
  Assert-True ($atAppend.Count -eq 1 -and (ConvertFrom-Json -InputObject $atAppend[0]).Length -eq 5) 'final rollback manifest exists at the single append attempt'
  Assert-True ($code -eq 3 -and (Get-FileHash -LiteralPath $factsPath).Hash -ceq $before -and ![IO.Directory]::GetFileSystemEntries($manifestDir).Count) 'denied append removes its manifest and preserves fact bytes'
  $state = New-ReviewFixture 'malformed'
  [IO.File]::AppendAllText((Join-Path $state 'reviews.jsonl'), "`n{broken`n")
  $snapshot = Get-StateSnapshot $state
  $calls.Clear()
  $output = & $classify -StateDir $state -Classifier $fake
  $code = $LASTEXITCODE
  $after = Get-StateSnapshot $state
  Assert-True ($code -eq 2 -and "$output" -match 'line 10\b' -and !$calls.Count) "malformed late review exits 2 before calls (exit $code, calls $($calls.Count), $output)"
  Assert-True ($after -ceq $snapshot) 'malformed review leaves all files untouched'

  $state = New-ReviewFixture 'eligibility'
  $reviewsPath = Join-Path $state 'reviews.jsonl'
  $rows = @([IO.File]::ReadAllLines($reviewsPath) | ConvertFrom-Json)
  $rows[0].mode = 'gates-only'
  $rows[3].engine = ''
  $rows[6].PSObject.Properties.Remove('engine')
  $duplicate = New-FindingFact -Utc $rows[7].utc -IdSeed v2 -Source codex-review -Kind format-violation -Title 'Review findings block missing'
  Add-FindingFacts -Path (Join-Path $state 'findings.jsonl') -Facts @($duplicate)
  [IO.File]::WriteAllLines($reviewsPath, [string[]]@($rows | ForEach-Object { $_ | ConvertTo-Json -Compress -Depth 4 }))
  $output = & $classify -StateDir $state -Classifier $fake
  Assert-True ($LASTEXITCODE -eq 0 -and $output -ceq 'review-classify: reviews=1 findings=1 batches=1 other=0' -and $calls[0] -match '(?m)^0\. \[P1\] H0 ') 'absent engine admits GPT, duplicate violations, gates-only and explicit empty engine are excluded'

  $state = New-ReviewFixture 'cli state'
  $env:CODEX_DO_BIN = Join-Path $fixture 'fake codex.cmd'
  $scratch = [IO.Directory]::CreateDirectory((Join-Path $fixture 'scratch')).FullName
  $env:TEMP = $scratch
  $env:TMP = $scratch
  $env:APPDATA = Join-Path $fixture 'appdata'
  $npmDir = [IO.Directory]::CreateDirectory((Join-Path $env:APPDATA 'npm')).FullName
  $pathDir = [IO.Directory]::CreateDirectory((Join-Path $fixture 'path')).FullName
  $env:Path = "$pathDir;$env:SystemRoot\System32;$PSHOME"
  foreach ($shim in @(@($npmDir,'npm'), @($pathDir,'path'))) {
    [IO.File]::WriteAllLines((Join-Path $shim[0] 'codex.cmd'), @('@echo off',("echo " + $shim[1] + '>picked.txt'),'echo ```categories','echo []','echo ```'))
  }
  $cmdLines = @('@echo off','echo %*>>argv.txt','more >prompt.txt','echo ```categories','echo []','echo ```')
  [IO.File]::WriteAllLines($env:CODEX_DO_BIN, $cmdLines)
  $output = & $classify -StateDir $state -SpecFile $packet
  $argv = [IO.File]::ReadAllLines((Join-Path $state 'argv.txt'))
  $stdin = [IO.File]::ReadAllText((Join-Path $state 'prompt.txt'))
  $expectedArgs = 'exec --ignore-user-config -m gpt-6.2-sol -s read-only --skip-git-repo-check -c model_reasoning_effort=\"low\" -C "' + $state.Replace('\','/') + '" -'
  Assert-True ($LASTEXITCODE -eq 0 -and $output -match 'findings=5 batches=1 other=5' -and $argv.Count -eq 1 -and $argv[0].Trim() -ceq $expectedArgs -and $stdin.Contains("Caf$accent")) 'default CLI inherits fake binary, sends UTF-8 stdin and required argv once'
  [IO.File]::WriteAllLines($env:CODEX_DO_BIN, @('@echo off','more >nul','echo %CD%','echo %*'))
  & {
    . (Import-TestFunctions $classify)
    # Pass the UNC spelling of this fixture to the fake CLI. It only echoes cwd and argv.
    $StateDir = if ($state.StartsWith('\\')) { $state } else { '\\localhost\' + $state.Replace(':','$') }
    $TimeoutSec = 5
    $lines = (Invoke-CodexClassifier 'UNC fixture').TrimEnd() -split '\r?\n'
    Assert-True ($lines[0] -ieq $scratch -and $lines[1].EndsWith(('-C "' + $StateDir.Replace('\','/') + '" -'))) 'UNC state uses TEMP as launcher cwd and keeps the full UNC -C argument'
  }
  $before = (Get-FileHash -LiteralPath (Join-Path $state 'findings.jsonl')).Hash
  [IO.File]::WriteAllLines($env:CODEX_DO_BIN, @('@echo off','echo ```categories','echo []','echo ```','exit /b 9'))
  $output = & $classify -StateDir $state
  Assert-True ($LASTEXITCODE -eq 3 -and (Get-FileHash -LiteralPath (Join-Path $state 'findings.jsonl')).Hash -ceq $before) 'nonzero CLI exit discards a valid-looking answer'
  [IO.File]::WriteAllLines($env:CODEX_DO_BIN, @('@echo off','powershell -NoProfile -Command "[IO.File]::WriteAllText(''child.pid'', [string]$PID); Start-Sleep -Seconds 20"'))
  $output = & $classify -StateDir $state -TimeoutSec 2
  $exit = $LASTEXITCODE
  $childId = [int][IO.File]::ReadAllText((Join-Path $state 'child.pid'))
  $survivor = Get-Process -Id $childId -ErrorAction SilentlyContinue
  Assert-True ($exit -eq 3 -and (Get-FileHash -LiteralPath (Join-Path $state 'findings.jsonl')).Hash -ceq $before) 'timeout exits 3 and preserves facts'
  Assert-True (!$survivor) "timeout kills the exact CLI process tree ($output)"
  Assert-True (@(Get-ChildItem -LiteralPath $scratch -Filter 'review-classify-*').Count -eq 0) 'CLI temp files removed on success, error and timeout'
  if ($survivor) {
    # A sandbox can deny CIM or termination. Let surviving fixtures release their cwd.
    $launcher = if ($output -match 'cleanup for launcher PID (\d+) failed') { Get-Process -Id $Matches[1] -ErrorAction SilentlyContinue }
    $survivor.WaitForExit()
    if ($launcher) { $launcher.WaitForExit() }
  }
  $orphanPid = Join-Path $state 'orphan.pid'
  $naturalExit = Join-Path $state 'natural-exit.txt'
  [IO.File]::WriteAllLines($env:CODEX_DO_BIN, @('@echo off',
    'start "" /b powershell -NoProfile -Command "[Console]::WriteLine(''child started''); [IO.File]::WriteAllText(''orphan.pid'', [string]$PID); Start-Sleep -Seconds 30; [IO.File]::WriteAllText(''natural-exit.txt'', ''finished'')"',
    'exit /b 0'))
  $output = & $classify -StateDir $state -TimeoutSec 2
  $code = $LASTEXITCODE
  $childId = [int][IO.File]::ReadAllText($orphanPid)
  $survivor = Get-Process -Id $childId -ErrorAction SilentlyContinue
  Assert-True ($code -eq 3 -and $output -match 'timed out' -and (Get-FileHash -LiteralPath (Join-Path $state 'findings.jsonl')).Hash -ceq $before) 'inherited stdout times out after launcher exit and keeps facts intact'
  Assert-True (!$survivor -and !(Test-Path $naturalExit)) "timeout terminates the child holding stdout before its 30 s sleep ends ($output)"
  if ($survivor) { $survivor.WaitForExit() }
  $env:CODEX_DO_BIN = $null
  $state = New-ReviewFixture 'fallback'
  $output = & $classify -StateDir $state -SpecFile $packet
  $picked = Join-Path $state 'picked.txt'
  Assert-True ($LASTEXITCODE -eq 0 -and [IO.File]::ReadAllText($picked).Trim() -ceq 'npm') 'npm shim wins when a PATH shim also exists'
  $env:APPDATA = Join-Path $fixture 'without npm'
  $output = & $classify -StateDir $state
  Assert-True ($LASTEXITCODE -eq 0 -and [IO.File]::ReadAllText($picked).Trim() -ceq 'path') 'missing npm shim falls back to isolated PATH'
  & {
    . (Import-TestFunctions $classify)
    $start = [datetime]::UtcNow
    $rows = foreach ($node in @(@(32,31,2), @(40,30,-1), @(31,30,1), @(41,31,0), @(33,30,3), @(42,99,4))) {
      [pscustomobject]@{ ProcessId=$node[0]; ParentProcessId=$node[1]; CreationDate=$start.AddSeconds($node[2]) }
    }
    $tree = @(Get-ClassifierDescendants -LauncherId 30 -StartedUtc $start -Processes $rows)
    $ids = @($tree.ProcessId)
    Assert-True (($ids | Sort-Object) -join ',' -ceq '31,32,33' -and [Array]::IndexOf($ids,32) -lt [Array]::IndexOf($ids,31)) 'exited launcher snapshot keeps only age-valid descendants and orders grandchildren before parents'
  }
} finally {
  $env:Path = $pathBefore
  $env:APPDATA = $appDataBefore
  $env:CODEX_DO_BIN = $binBefore
  $env:TEMP = $tempBefore
  $env:TMP = $tmpBefore
  Remove-TestFolder $fixture
}
Complete-Tests
