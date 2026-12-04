# Intent: Exercise the diff, rule, and process contracts. Status: Standalone selftest. Next: Run after checker changes. Confidence: Measured by case results.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$bin = Split-Path -Parent $PSScriptRoot
$cli = Join-Path $bin 'code-slop-check.ps1'
. (Join-Path $bin 'code-slop-lib.ps1')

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
    Write-Output ("FAIL {0}: {1}" -f $Id, $_.Exception.Message)
  }
}

function New-TestDiff([string]$Path, [string[]]$Lines) {
  $old = 0
  $new = 0
  foreach ($line in $Lines) {
    if (-not $line.StartsWith('+')) { $old++ }
    if (-not $line.StartsWith('-')) { $new++ }
  }
  (@("--- a/$Path", "+++ b/$Path", "@@ -1,$old +1,$new @@") + $Lines) -join "`n"
}

function Test-Parser([string]$Id, [string]$Diff, [string[]]$Expected) {
  Invoke-Case $Id {
    $rows = @(ConvertFrom-UnifiedDiff -Text $Diff)
    Assert-Equal $rows.Length $Expected.Length
    for ($i = 0; $i -lt $rows.Length; $i++) {
      $row = $rows[$i]
      Assert-Equal ("{0}|{1}|{2}|{3}|{4}" -f $row.Kind, $row.File, $row.Line, $row.Hunk, $row.Text) $Expected[$i]
    }
  }
}

function Get-TestFindings([string]$Diff) {
  $rows = @(ConvertFrom-UnifiedDiff -Text $Diff)
  Get-CodeSlopFindings -Rows $rows
}

function Test-Rule([string]$Id, [string]$Path, [string[]]$Lines, [string]$Rule,
                   [int]$Line = 1, [string]$DisplayText) {
  Invoke-Case $Id {
    $items = @(Get-TestFindings (New-TestDiff $Path $Lines))
    if (-not $Rule) { Assert-Equal $items.Length 0; return }
    Assert-Equal $items.Length 1
    $item = $items[0]
    $level = if ($Rule -in @('test-skip', 'swallowed-error')) { 'ERROR' } else { 'WARN' }
    $kind = if ($Rule -eq 'test-assert-removed') { 'Removed' } else { 'Added' }
    Assert-Equal $item.Level $level
    Assert-Equal $item.Rule $Rule
    Assert-Equal $item.File $Path
    Assert-Equal ([long]$item.Line) ([long]$Line)
    Assert-Equal $item.Kind $kind
    if ($DisplayText) { Assert-Equal $item.Text $DisplayText }
  }
}

function Invoke-TestCli([string]$DiffPath, [switch]$Json) {
  Set-StrictMode -Version Latest
  $arguments = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $cli))
  if ($DiffPath) { $arguments += @('-DiffFile', ('"{0}"' -f $DiffPath)) }
  if ($Json) { $arguments += '-Json' }
  $outPath = Join-Path $temp 'stdout'
  $errPath = Join-Path $temp 'stderr'
  # C8 needs the planted file in the child working directory. U1 checks the redirected bytes.
  $child = Start-Process powershell -ArgumentList $arguments -WorkingDirectory $temp -NoNewWindow -Wait -PassThru `
    -RedirectStandardOutput $outPath -RedirectStandardError $errPath
  $code = $child.ExitCode
  $child.Dispose()
  [pscustomobject]@{
    Code = $code
    Stdout = [Text.UTF8Encoding]::new($false, $true).GetString([IO.File]::ReadAllBytes($outPath))
    Stderr = [IO.File]::ReadAllText($errPath)
  }
}

function Assert-Plain($Result, [int]$Code, [string[]]$Lines) {
  Assert-Equal $Result.Code $Code
  Assert-Equal $Result.Stderr ''
  Assert-Equal $Result.Stdout (($Lines -join [Environment]::NewLine) + [Environment]::NewLine)
}

function Assert-InputError($Result) {
  Assert-Equal $Result.Code 1
  Assert-Equal $Result.Stdout ''
  Assert-Equal ([regex]::IsMatch($Result.Stderr, '\Acode-slop-check:[^\r\n]*\r?\n\z')) $true
}

function Read-JsonResult($Result, [int]$Count) {
  Assert-Equal $Result.Code 0
  Assert-Equal $Result.Stderr ''
  $array = ConvertFrom-Json -InputObject $Result.Stdout
  Assert-Equal ($array -is [array]) $true
  Assert-Equal $array.Length $Count
  return ,$array
}

$total = 0
$failed = 0
$temp = Join-Path ([IO.Path]::GetTempPath()) ('code-slop-selftest-' + [guid]::NewGuid())
[void][IO.Directory]::CreateDirectory($temp)
try {
  $d1 = @'
diff --git a/z.js b/z.js
--- a/z.js
+++ b/z.js
@@ -3,2 +3,3 @@
 keep1
+add1
 keep2
@@ -20 +21,2 @@
 keep3
+add2
diff --git a/a.js b/a.js
--- a/a.js
+++ b/a.js
@@ -0,0 +1 @@
+first
@@ -9,2 +10,2 @@
-oldline
+newline
 ctx
'@
  $d1 = $d1.Replace("`r`n", "`n")
  $d1Rows = @('Context|z.js|3|1|keep1', 'Added|z.js|4|1|add1', 'Context|z.js|5|1|keep2',
              'Context|z.js|21|2|keep3', 'Added|z.js|22|2|add2', 'Added|a.js|1|3|first',
              'Removed|a.js|9|4|oldline', 'Added|a.js|10|4|newline', 'Context|a.js|11|4|ctx')
  Test-Parser D1 $d1 $d1Rows
  $d2 = @'
diff --git a/del.py b/del.py
--- a/del.py
+++ b/del.py
@@ -7,2 +6,0 @@
-x = 1
-y = 2
'@
  Test-Parser D2 $d2 @('Removed|del.py|7|1|x = 1', 'Removed|del.py|8|1|y = 2')
  $d3 = @'
diff --git a/old.js b/old.js
deleted file mode 100644
--- a/old.js
+++ /dev/null
@@ -1,2 +0,0 @@
-a
-b
diff --git a/new.js b/new.js
new file mode 100644
--- /dev/null
+++ b/new.js
@@ -0,0 +1 @@
+n
'@
  Test-Parser D3 $d3 @('Removed|old.js|1|1|a', 'Removed|old.js|2|1|b', 'Added|new.js|1|2|n')
  $d4 = @'
--- a/one.md
+++ b/one.md
@@ -1,2 +1,2 @@
---- old rule
++++ new rule
 tail
--- a/two.md
+++ b/two.md
@@ -4 +4 @@
-x
+y
'@
  Test-Parser D4 $d4 @('Removed|one.md|1|1|--- old rule', 'Added|one.md|1|1|+++ new rule',
                       'Context|one.md|2|1|tail', 'Removed|two.md|4|2|x', 'Added|two.md|4|2|y')
  Test-Parser D5 ($d1.Replace("`n", "`r`n")) $d1Rows
  $d6 = @'
diff --git a/src/old name.js b/src/new name.js
similarity index 90%
rename from src/old name.js
rename to src/new name.js
--- a/src/old name.js<TAB>
+++ b/src/new name.js<TAB>
@@ -2 +2 @@
-q
+r
\ No newline at end of file
diff --git a/p.js b/q.js
similarity index 100%
rename from p.js
rename to q.js
diff --git a/img.png b/img.png
Binary files a/img.png and b/img.png differ
'@
  Test-Parser D6 ($d6.Replace('<TAB>', "`t")) @('Removed|src/new name.js|2|1|q', 'Added|src/new name.js|2|1|r')
  # D7 (review3 P2): hunk lines that look exactly like file headers stay content while counts remain.
  $d7 = @'
--- a/h.md
+++ b/h.md
@@ -1,2 +1,2 @@
--- x
+++ y
 tail
'@
  Test-Parser D7 $d7 @('Removed|h.md|1|1|-- x', 'Added|h.md|1|1|++ y', 'Context|h.md|2|1|tail')

  $testJs = 'tests/a.test.js'
  $js = 'src/a.js'
  $skip = 'test-skip'
  $swallowed = 'swallowed-error'
  $empty = 'failure-as-empty'
  $todo = 'todo-stub'
  $debug = 'debug-leftover'
  $removed = 'test-assert-removed'
  $p1 = "+it." + "skip('x', f)"
  $pytest = '+@pytest.mark.' + 'skip(reason="x")'
  Test-Rule P1 $testJs $p1 $skip
  Test-Rule P2 $testJs ('+describe.' + "only('s', f)") $skip
  Test-Rule P3 $testJs ('+x' + "it('x', f)") $skip
  Test-Rule P4 'spec/b.ts' ('+x' + "describe('s', f)") $skip
  Test-Rule P5 'tests/test_m.py' $pytest $skip
  Test-Rule P6 'tests/FooTests.cs' ('+[' + 'Ignore]') $skip
  Test-Rule P7 'tests/x.Tests.ps1' ("+It 'works' -" + 'Skip {') $skip
  Test-Rule P8 $testJs ('+test.' + "todo('later')") $skip
  Test-Rule P9 '__tests__/c.jsx' ('+it.' + 'only(f)') $skip
  Test-Rule P10 'src/c_test.py' $pytest $skip
  Test-Rule P11 'test_d.py' $pytest $skip
  Test-Rule P12 'bin/z-selftest.ps1' ("+It 'a' -" + 'Skip') $skip
  Test-Rule P13 'lib/e.spec.ts' ('+test.' + "skip('y')") $skip
  Test-Rule P14 $testJs ('+it.' + "skip('x', () => x" + "it('y'))") $skip
  Test-Rule P15 $testJs "+IT.SKIP('x')"
  Test-Rule P16 'tests/a.test.md' ('+it.' + "skip('x')")
  Test-Rule S2 $js ('+} catch (e) {' + '}') $swallowed
  Test-Rule S3 'src/a.ts' ('+try { f() } catch {' + '}') $swallowed
  Test-Rule S4 'src/m.py' ('+    except ValueError: ' + 'pass') $swallowed
  Test-Rule S5 'src/m.py' ('+except: ' + 'pass') $swallowed
  Test-Rule S6 'src/s.cs' ('+catch (Exception) {' + ' }') $swallowed
  Test-Rule F1 $js @('+} catch (e) {', '+return [];') $empty 2
  Test-Rule F2 'src/m.py' @('+except KeyError:', '+    return None') $empty 2
  Test-Rule F3 'src/a.ps1' @('+catch {', '+return @()') $empty 2
  Test-Rule F4 'src/a.ps1' @('+catch {', '+return $null') $empty 2
  Test-Rule F5 $js @('+catch (e) {', '+return null;') $empty 2
  Test-Rule F6 'src/a.ts' @('+catch (e) {', '+return {};') $empty 2
  Test-Rule F7 $js @('+catch (e) {', ' ctx', '+return [];')
  Test-Rule F8 $js @('+catch (e) {', '-old', '+return [];')
  $f9 = @'
--- a/src/a.js
+++ b/src/a.js
@@ -0,0 +1 @@
+catch (e) {
@@ -5,0 +7 @@
+return [];
'@
  Invoke-Case F9 { Assert-Equal (@(Get-TestFindings $f9).Length) 0 }
  Test-Rule F10 $js @('+catch (e) { // slop-ok', '+return [];') $empty 2
  Test-Rule F11 $js @('+const catcher = 1;', '+return null;')
  $t1 = '+// TODO handle'
  Test-Rule T1 $js $t1 $todo
  Test-Rule T2 'src/a.py' '+# FIXME later' $todo
  Test-Rule T3 'src/a.cs' '+// XXX hack' $todo
  Test-Rule T4 'src/a.py' '+raise NotImplementedError' $todo
  Test-Rule T5 'src/a.ts' "+throw new Error('not implemented')" $todo
  Test-Rule T6 'src/a.ts' '+// todo later'
  Test-Rule G1 'src/a.ts' '+debugger;' $debug
  Test-Rule G2 'src/a.py' '+breakpoint()' $debug
  Test-Rule G3 'src/a.ps1' '+Write-Host "DEBUG x"' $debug
  Test-Rule G4 $testJs '+debugger;'
  Test-Rule G5 'src/a.py' '+debugger;'
  Test-Rule G6 'src/A.JS' '+debugger;' $debug
  Test-Rule A1 $testJs '-expect(x).toBe(1)' $removed
  Test-Rule A2 'tests/t_test.py' '-assert x == 1' $removed
  Test-Rule A3 'tests/x.Tests.ps1' '-$r | Should -Be 1' $removed
  Test-Rule A4 $testJs @('-expect(a).toBe(1)', '-expect(b).toBe(2)', '+expect(c).toBe(3)') $removed 1 'expect(a).toBe(1)'
  Test-Rule A5 $testJs '-expect(a).toBe(1) // slop-ok'
  Test-Rule A6 $js '-expect(x).toBe(1)'
  # A7 covers the assertion commands used by the PowerShell selftests.
  Test-Rule A7 'tests/x-selftest.ps1' @('-  Assert-True ($a -eq 1) ''one''', '+  $a = 2') $removed
  $m1 = '+const token = "abc"; // TODO rotate'
  Test-Rule M1 $js $m1 $todo 1 '<masked>'
  Test-Rule M2 $js ('+// TODO ' + ('x' * 150)) $todo 1 ('// TODO ' + ('x' * 112))
  Test-Rule M3 $js ('+' + ('x' * 125) + ' // TODO z') $todo 1 ('x' * 120)
  Test-Rule M4 $testJs ('+it.' + "skip('x'); /*" + ('p' * 120) + '*/ // slop-ok')
  # M5 places the high surrogate in the last available display unit.
  $prefix = '// TODO ' + ('x' * 111)
  Test-Rule M5 $js ('+' + $prefix + [char]0xD83E + [char]0xDDEA + 'yz') $todo -DisplayText $prefix

  Test-Rule N1 $testJs "+it('skips nothing', f)"
  Test-Rule N2 $js '+catch (e) { log(e); }'
  Test-Rule N3 $js '+skipCount = 0'
  Test-Rule N4 $js '+// see TODOS.md'
  Test-Rule N5 'src/x.js' ('+it.' + 'only(')
  Test-Rule N6 'tests/t.py' '+@pytest.mark.skipif(win)'
  Test-Rule N7 $js @('+catch (e) {', '+return [] + recovered;')
  Test-Rule N8 'docs/a.md' '+debugger;'
  $n9 = @'
--- a/tests/a.test.js
+++ b/tests/a.test.js
@@ -3 +3,0 @@
-expect(x).toBe(1)
@@ -9,0 +9 @@
+expect(x).toBe(1)
'@
  Invoke-Case N9 { Assert-Equal (@(Get-TestFindings $n9).Length) 0 }
  Test-Rule N10 $testJs ('+it.' + 'skip( // slop-ok: flaky upstream')
  $o1 = @'
--- a/z.js
+++ b/z.js
@@ -9,0 +10 @@
+debugger;
--- a/a.js
+++ b/a.js
@@ -1,0 +2 @@
+debugger; // TODO x
@@ -8,0 +10 @@
+// TODO y
'@
  Invoke-Case O1 {
    $ordered = @(foreach ($item in (Get-TestFindings $o1)) {
      "{0} {1} {2} {3} {4}" -f $item.Level, $item.Rule, $item.File, $item.Line, $item.Kind
    })
    $expected = @('WARN debug-leftover a.js 2 Added', 'WARN todo-stub a.js 2 Added',
                  'WARN todo-stub a.js 10 Added', 'WARN debug-leftover z.js 10 Added')
    Assert-Equal ($ordered -join "`n") ($expected -join "`n")
  }

  $skipFile = Join-Path $temp 'skipped test.diff'
  $todoFile = Join-Path $temp 'todo.diff'
  $blankFile = Join-Path $temp 'blank.diff'
  $bothFile = Join-Path $temp 'both.diff'
  $maskFile = Join-Path $temp 'mask.diff'
  $missing = Join-Path $temp 'missing.diff'
  $p1Diff = New-TestDiff $testJs $p1
  $t1Diff = New-TestDiff $js $t1
  [IO.File]::WriteAllText($skipFile, $p1Diff)
  [IO.File]::WriteAllText($todoFile, $t1Diff)
  [IO.File]::WriteAllText($blankFile, '')
  [IO.File]::WriteAllText($bothFile, "$p1Diff`n$t1Diff")
  [IO.File]::WriteAllText($maskFile, (New-TestDiff $js $m1))
  $skipLine = "ERROR test-skip tests/a.test.js:1: it." + "skip('x', f)"
  $todoLine = 'WARN todo-stub src/a.js:1: // TODO handle'
  Invoke-Case C1 {
    Assert-Plain (Invoke-TestCli $skipFile) 2 @($skipLine, 'CODE-SLOP: 1 error(s), 0 warning(s)')
  }
  Invoke-Case C2 {
    Assert-Plain (Invoke-TestCli $todoFile) 0 @($todoLine, 'CODE-SLOP: 0 error(s), 1 warning(s)')
  }
  Invoke-Case C3 { Assert-InputError (Invoke-TestCli $missing) }
  Invoke-Case C3b { Assert-InputError (Invoke-TestCli $temp) }
  Invoke-Case C3c { Assert-InputError (Invoke-TestCli) }
  Invoke-Case C3d { Assert-InputError (Invoke-TestCli $missing -Json) }
  Invoke-Case C4 {
    $null = Read-JsonResult (Invoke-TestCli $blankFile -Json) 0
    $items = Read-JsonResult (Invoke-TestCli $todoFile -Json) 1
    $item = $items[0]
    Assert-Equal ($item.PSObject.Properties.Name -join ',') 'level,rule,file,line,kind,text'
    Assert-Equal $item.level 'WARN'
    Assert-Equal $item.rule 'todo-stub'
    Assert-Equal $item.file 'src/a.js'
    Assert-Equal ($item.line -is [int] -or $item.line -is [long]) $true
    Assert-Equal ([long]$item.line) ([long]1)
    Assert-Equal $item.kind 'Added'
    Assert-Equal $item.text '// TODO handle'
  }
  Invoke-Case C5 { Assert-Plain (Invoke-TestCli $blankFile) 0 @('CODE-SLOP: 0 error(s), 0 warning(s)') }
  Invoke-Case C6 {
    Assert-Plain (Invoke-TestCli $bothFile) 2 @($todoLine, $skipLine, 'CODE-SLOP: 1 error(s), 1 warning(s)')
  }
  Invoke-Case C7 {
    $items = Read-JsonResult (Invoke-TestCli $maskFile -Json) 1
    Assert-Equal $items[0].text '<masked>'
  }
  # C8 detects a provider path that aliases a readable filename in the child directory.
  Invoke-Case C8 {
    [IO.File]::WriteAllText((Join-Path $temp 'Path'), $p1Diff)
    Assert-InputError (Invoke-TestCli 'Env:Path')
  }
  # U1 checks both output formats with a BMP character and a surrogate pair.
  Invoke-Case U1 {
    $sample = '// TODO ' + [char]0x00E9 + [char]0xD83E + [char]0xDDEA
    $unicodeFile = Join-Path $temp 'unicode.diff'
    [IO.File]::WriteAllText($unicodeFile, (New-TestDiff $js ('+' + $sample)), [Text.Encoding]::UTF8)
    $plain = Invoke-TestCli $unicodeFile
    $json = Invoke-TestCli $unicodeFile -Json
    Assert-Plain $plain 0 @("WARN todo-stub src/a.js:1: $sample", 'CODE-SLOP: 0 error(s), 1 warning(s)')
    Assert-Equal ($json.Stdout.Contains($sample)) $true
    $items = Read-JsonResult $json 1
    Assert-Equal $items[0].text $sample
  }
  # S1 checks physical source lines independently of finding scope and suppression.
  # Paths are relative to $bin so S1 also runs in the live copy (~/.claude/bin), not only in the repo.
  Invoke-Case S1 {
    $patterns = Get-CodeSlopErrorPatterns
    Assert-Equal $patterns.Length 8
    $violations = @(foreach ($path in @('code-slop-lib.ps1', 'code-slop-check.ps1',
                                        'tests/code-slop-check-selftest.ps1')) {
      $lines = [IO.File]::ReadAllText((Join-Path $bin $path)) -split "`n"
      for ($i = 0; $i -lt $lines.Length; $i++) {
        $line = $lines[$i] -replace '\r\z', ''
        foreach ($pattern in $patterns) {
          if ($line -cmatch $pattern) { '{0}:{1}' -f $path, ($i + 1) }
        }
      }
    })
    if ($violations.Length) {
      throw ('physical lines matched ERROR patterns at ' + ($violations -join ', '))
    }
  }
} finally {
  $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
  $target = [IO.Path]::GetFullPath($temp)
  if ([IO.Path]::GetDirectoryName($target) -eq $tempRoot -and
      [IO.Path]::GetFileName($target) -match '^code-slop-selftest-[a-f0-9-]{36}$') {
    Remove-Item -LiteralPath $target -Recurse -Force
  }
}
if ($failed) { Write-Output "FAILED $failed/$total"; exit 1 }
Write-Output "PASS $total/$total"
exit 0
