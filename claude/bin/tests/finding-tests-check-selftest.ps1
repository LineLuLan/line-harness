# Intent: Verify finding tags and CLI output. Status: Standalone selftest. Next: Run after changes. Confidence: Measured by the case results.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$bin = Split-Path -Parent $PSScriptRoot
$lib = Join-Path $bin 'finding-tests-lib.ps1'
$cli = Join-Path $bin 'finding-tests-check.ps1'
. $lib

function Assert-Equal($Actual, $Expected) {
  if (-not [object]::Equals($Actual, $Expected)) {
    throw "expected <$Expected>, got <$Actual>"
  }
}

function Invoke-Case([string]$Id, [scriptblock]$Check) {
  $script:total++
  try { & $Check }
  catch {
    $script:failed++
    "FAIL {0}: {1}" -f $Id, $_.Exception.Message
  }
}

function Assert-Ids([string]$InputText, [string[]]$Expected) {
  $actual = ConvertTo-FindingIdList -Text $InputText
  Assert-Equal ($actual -is [string[]]) $true
  Assert-Equal $actual.Length $Expected.Length
  Assert-Equal ($actual -join ',') ($Expected -join ',')
}

function Assert-BadId([string]$InputText, [string]$BadPart) {
  try { $null = ConvertTo-FindingIdList -Text $InputText }
  catch {
    Assert-Equal ($_.Exception.Message.Contains($BadPart)) $true
    return
  }
  throw "accepted invalid id <$BadPart>"
}

function New-TestDiff([string]$Path, [string]$Hunk, [string[]]$Lines) {
  (@("--- a/$Path", "+++ b/$Path", $Hunk) + $Lines + '') -join "`n"
}

function Assert-Tags([string]$Diff, $Expected) {
  $tags = Get-FindingTestTags -Rows @(ConvertFrom-UnifiedDiff -Text $Diff)
  Assert-Equal ($tags -is [Collections.Specialized.OrderedDictionary]) $true
  Assert-Equal ($tags.Keys -join ',') ($Expected.Keys -join ',')
  foreach ($key in $Expected.Keys) { Assert-Equal $tags[$key] $Expected[$key] }
}

function Assert-Status($Row, [string]$Id, [string]$Status, $Location) {
  Assert-Equal $Row.Id $Id
  Assert-Equal $Row.Status $Status
  Assert-Equal $Row.Location $Location
}

function Invoke-TestCli([string[]]$Tokens) {
  $arguments = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $cli))
  # Start-Process joins ArgumentList into a command line. Quote each fixture token.
  $arguments += @(foreach ($token in $Tokens) { '"{0}"' -f $token })
  $outPath = Join-Path $temp 'stdout'
  $errPath = Join-Path $temp 'stderr'
  $child = Start-Process powershell -ArgumentList $arguments -WorkingDirectory $temp -NoNewWindow -Wait -PassThru `
    -RedirectStandardOutput $outPath -RedirectStandardError $errPath
  try {
    [pscustomobject]@{
      Code = $child.ExitCode
      Stdout = $utf8.GetString([IO.File]::ReadAllBytes($outPath))
      Stderr = [IO.File]::ReadAllText($errPath)
    }
  } finally { $child.Dispose() }
}

function Assert-Cli([string[]]$Tokens, [int]$Code, [string]$Stderr, [string[]]$Lines) {
  $result = Invoke-TestCli $Tokens
  Assert-Equal $result.Code $Code
  Assert-Equal $result.Stderr $Stderr
  $stdout = if ($Lines.Count) { ($Lines -join $newline) + $newline } else { '' }
  Assert-Equal $result.Stdout $stdout
}

function Assert-JsonCli([string[]]$Tokens, [int]$Code, [string]$Stderr, [string]$Expected) {
  $result = Invoke-TestCli ($Tokens + '-Json')
  Assert-Equal $result.Code $Code
  Assert-Equal $result.Stderr $Stderr
  Assert-Equal $result.Stdout.Trim() $Expected
  return $result.Stdout
}

$total = 0
$failed = 0
$newline = [Environment]::NewLine
$utf8 = [Text.UTF8Encoding]::new($false, $true)
$temp = Join-Path ([IO.Path]::GetTempPath()) ('finding-tests-selftest-' + [guid]::NewGuid())
[void][IO.Directory]::CreateDirectory($temp)
try {
  $testJs = 'tests/a.test.js'
  $add = '@@ -0,0 +1 @@'
  $tagLine = '+// finding:11111111'
  $dg = New-TestDiff $testJs '@@ -1,2 +1,3 @@' @(' a', ' b', $tagLine)
  $d8 = (New-TestDiff 'tests/b.test.js' '@@ -8,0 +9 @@' $tagLine) +
        (New-TestDiff $testJs '@@ -1,0 +2 @@' $tagLine)
  $tagPath = Join-Path $temp 'tag.diff'
  $emptyPath = Join-Path $temp 'empty.diff'
  $missingPath = Join-Path $temp 'missing.diff'
  [IO.File]::WriteAllText($tagPath, $dg, $utf8)
  [IO.File]::WriteAllText((Join-Path $temp 'order.diff'), $d8, $utf8)
  [IO.File]::WriteAllText($emptyPath, '', $utf8)

  Invoke-Case I1 {
    Assert-Ids '22222222, 11111111ffffffff ,,11111111' @('11111111', '22222222')
    Assert-Ids '00abcd12' @('00abcd12')
  }
  Invoke-Case I2 { Assert-Ids '' @() }
  Invoke-Case I3 { Assert-Ids ' , ,' @() }
  Invoke-Case I4 {
    $actual = ConvertTo-FindingIdList -Text $null
    Assert-Equal ($actual -is [string[]]) $true
    Assert-Equal $actual.Length 0
  }
  Invoke-Case I5 { Assert-BadId 'ABCDEF12' 'ABCDEF12' }
  Invoke-Case I6 { Assert-BadId '1234' '1234'; Assert-BadId '11111111,zz' 'zz' }
  Invoke-Case I7 { Assert-BadId '111111110' '111111110' }

  Invoke-Case G1 {
    Assert-Tags $dg @{ '11111111' = 'tests/a.test.js:3' }
    Assert-Tags (New-TestDiff $testJs $add '+x((finding:abcdef12));') @{ 'abcdef12' = 'tests/a.test.js:1' }
  }
  Invoke-Case G2 {
    $diff = New-TestDiff 'tests/test_m.py' '@@ -0,0 +1,2 @@' @('+import x', '+# finding:1111111100000000')
    Assert-Tags $diff @{ '11111111' = 'tests/test_m.py:2' }
  }
  Invoke-Case G3 { Assert-Tags ($dg.Replace($testJs, 'src/a.js')) @{} }
  Invoke-Case G4 { Assert-Tags (New-TestDiff $testJs '@@ -1 +1 @@' ' // finding:11111111') @{} }
  Invoke-Case G5 { Assert-Tags (New-TestDiff $testJs '@@ -1 +0,0 @@' '-// finding:11111111') @{} }
  Invoke-Case G6 {
    foreach ($tag in 'FINDING:11111111', 'finding:1111111', 'finding:111111110',
                     'xfinding:11111111', 'finding:ABCDEF12', 'finding:11111111_x') {
      Assert-Tags (New-TestDiff $testJs $add "+// $tag") @{}
    }
  }
  Invoke-Case G7 {
    Assert-Tags (New-TestDiff $testJs $add '+// finding:22222222 finding:11111111') ([ordered]@{
      '22222222' = 'tests/a.test.js:1'; '11111111' = 'tests/a.test.js:1'
    })
  }
  Invoke-Case G8 { Assert-Tags $d8 @{ '11111111' = 'tests/b.test.js:9' } }
  Invoke-Case G9 { Assert-Tags (New-TestDiff 'tests/notes.md' $add '+finding:11111111') @{} }
  Invoke-Case G10 {
    Assert-Tags (New-TestDiff $testJs $add '+// finding:11111111ffffffff') @{ '11111111' = 'tests/a.test.js:1' }
  }
  Invoke-Case R1 {
    $tags = @{ '22222222' = 'tests/a.test.js:3' }
    $rows = @(Get-FindingTestStatus -Ids @('33333333','22222222','11111111') -Tags $tags -Waive @('33333333','22222222'))
    Assert-Equal $rows.Length 3
    Assert-Status $rows[0] '33333333' 'WAIVED' $null
    Assert-Status $rows[1] '22222222' 'TAGGED' 'tests/a.test.js:3'
    Assert-Status $rows[2] '11111111' 'MISSING' $null
  }
  Invoke-Case R2 {
    $rows = @(Get-FindingTestStatus -Ids @('11111111') -Tags @{} -Waive @('99999999'))
    Assert-Equal $rows.Length 1
    Assert-Status $rows[0] '11111111' 'MISSING' $null
  }

  $base = @('-DiffFile', $tagPath)
  $twoIds = $base + @('-Ids', '22222222,11111111')
  $tagged = 'finding:11111111 TAGGED tests/a.test.js:3'
  $pass = 'FINDING-TESTS: PASS (1 tagged, 0 waived)'
  $skip = 'FINDING-TESTS: SKIP (no ids)'
  Invoke-Case C1 { Assert-Cli ($base + @('-Ids','11111111')) 0 '' @($tagged, $pass) }
  Invoke-Case C2 {
    Assert-Cli $twoIds 2 '' @($tagged, 'finding:22222222 MISSING', 'FINDING-TESTS: FAIL (1 missing of 2)')
  }
  Invoke-Case C3 {
    $tokens = $base + @('-Ids','11111111,22222222,33333333','-Waive','33333333,22222222')
    Assert-Cli $tokens 0 '' @($tagged, 'finding:22222222 WAIVED', 'finding:33333333 WAIVED', 'FINDING-TESTS: PASS (1 tagged, 2 waived)')
  }
  Invoke-Case C4 {
    $expected = '[{"id":"11111111","status":"TAGGED","location":"tests/a.test.js:3"},{"id":"22222222","status":"MISSING","location":null}]'
    $items = ConvertFrom-Json -InputObject (Assert-JsonCli $twoIds 2 '' $expected)
    Assert-Equal ($items -is [array]) $true
    Assert-Equal $items.Length 2
    foreach ($item in $items) { Assert-Equal ($item.PSObject.Properties.Name -join ',') 'id,status,location' }
    Assert-Equal $items[1].location $null
  }
  Invoke-Case C5 {
    $null = Assert-JsonCli ($base + @('-Ids','22222222','-Waive','22222222')) 0 '' '[{"id":"22222222","status":"WAIVED","location":null}]'
  }
  Invoke-Case C6 { Assert-Cli $base 0 '' @($skip); $null = Assert-JsonCli $base 0 '' '[]' }
  Invoke-Case C7 { Assert-Cli ($base + @('-Ids',',')) 0 '' @($skip) }
  Invoke-Case C8 {
    Assert-Cli @('-DiffFile',$emptyPath,'-Ids','11111111') 2 '' @('finding:11111111 MISSING', 'FINDING-TESTS: FAIL (1 missing of 1)')
  }

  $readError = 'finding-tests-check: unable to read diff file' + $newline
  $badId = "finding-tests-check: bad id 'zz'" + $newline
  $badWaive = "finding-tests-check: bad waive id '1234'" + $newline
  $missing = @('-DiffFile', $missingPath)
  Invoke-Case E1 { Assert-Cli @('-Ids','11111111') 1 $readError @() }
  Invoke-Case E2 {
    $tokens = $missing + @('-Ids','11111111')
    Assert-Cli $tokens 1 $readError @()
    Assert-Cli ($tokens + '-Json') 1 $readError @()
  }
  Invoke-Case E3 {
    Assert-Cli @('-DiffFile',$temp,'-Ids','11111111') 1 $readError @()
    $locked = Join-Path $temp 'locked.diff'
    [IO.File]::WriteAllText($locked, $dg, $utf8)
    $stream = [IO.File]::Open($locked, 'Open', 'Read', 'None')
    try { Assert-Cli @('-DiffFile',$locked,'-Ids','11111111') 1 $readError @() }
    finally { $stream.Dispose() }
  }
  Invoke-Case E4 {
    Assert-Cli ($base + @('-Ids','zz')) 1 $badId @()
    Assert-Cli ($base + @('-Ids','zz','-Waive','yy')) 1 $badId @()
  }
  Invoke-Case E5 {
    Assert-Cli ($base + @('-Ids','11111111','-Waive','1234')) 1 $badWaive @()
    Assert-Cli ($base + @('-Waive','1234')) 1 $badWaive @()
  }
  Invoke-Case E6 {
    Assert-Cli ($base + @('-Ids','ABCDEF12')) 1 ("finding-tests-check: bad id 'ABCDEF12'" + $newline) @()
  }
  Invoke-Case E7 {
    [IO.File]::WriteAllText((Join-Path $temp 'Path'), $dg, $utf8)
    Assert-Cli @('-DiffFile','Env:Path','-Ids','11111111') 1 $readError @()
  }
  Invoke-Case E8 {
    Assert-Cli ($missing + @('-Ids','zz')) 1 $readError @()
    Assert-Cli $missing 1 $readError @()
  }
  Invoke-Case U1 {
    $name = 'tests/caf' + [char]0x00E9 + '.test.js'
    $location = $name + ':3'
    $path = Join-Path $temp 'uni, x.diff'
    [IO.File]::WriteAllText($path, $dg.Replace($testJs, $name), $utf8)
    $tokens = @('-DiffFile',$path,'-Ids','11111111')
    Assert-Cli $tokens 0 '' @("finding:11111111 TAGGED $location", $pass)
    $result = Invoke-TestCli ($tokens + '-Json')
    Assert-Equal $result.Code 0
    Assert-Equal $result.Stderr ''
    $items = ConvertFrom-Json -InputObject $result.Stdout
    Assert-Equal ($items -is [array]) $true
    Assert-Equal $items.Length 1
    Assert-Status $items[0] '11111111' 'TAGGED' $location
  }
  Invoke-Case S1 {
    $patterns = Get-CodeSlopErrorPatterns
    foreach ($file in $lib, $cli, $PSCommandPath) {
      $number = 0
      foreach ($line in ([IO.File]::ReadAllText($file) -split "`n")) {
        $number++
        foreach ($pattern in $patterns) {
          if ($line.Replace([string][char]13, '') -cmatch $pattern) { throw ("{0}:{1} matched {2}" -f $file, $number, $pattern) }
        }
      }
    }
  }
} finally {
  $target = (Resolve-Path -LiteralPath $temp).ProviderPath
  if ([IO.Path]::GetDirectoryName($target).TrimEnd('\') -ne [IO.Path]::GetTempPath().TrimEnd('\') -or
      [IO.Path]::GetFileName($target) -notmatch '^finding-tests-selftest-[0-9a-f-]{36}$') { throw "Unexpected temp path <$target>" }
  Remove-Item -LiteralPath $target -Recurse -Force
}
if ($failed) { "FAILED $failed/$total"; exit 1 }
"PASS $total/$total"
exit 0
