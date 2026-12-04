# Intent: Parse unified diffs and identify code slop. Status: Standalone library. Next: Verify with the selftest. Confidence: Covered by parser and rule cases.
function Get-CodeSlopDiffPath([string]$Header) {
  Set-StrictMode -Version Latest
  $path = $Header.Substring(4).Split([char]9)[0]
  if ($path.Length -ge 2 -and $path.StartsWith('"') -and $path.EndsWith('"')) {
    $path = $path.Substring(1, $path.Length - 2)
  }
  return ($path -creplace '^[ab]/', '')
}

function ConvertFrom-UnifiedDiff([string]$Text) {
  Set-StrictMode -Version Latest
  $oldPath = ''
  $file = ''
  $hunk = 0
  $oldRemaining = $newRemaining = 0
  $oldLine = $newLine = 0
  foreach ($raw in ($Text -split "`n")) {
    $line = $raw
    if ($line.EndsWith("`r")) { $line = $line.Substring(0, $line.Length - 1) }
    if ($oldRemaining -eq 0 -and $newRemaining -eq 0) {
      if ($line.StartsWith('--- ')) {
        $oldPath = Get-CodeSlopDiffPath $line
      } elseif ($line.StartsWith('+++ ')) {
        $file = Get-CodeSlopDiffPath $line
        if ($file -ceq '/dev/null') { $file = $oldPath }
      } elseif ($line -cmatch '^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@') {
        $oldLine = [long]$Matches[1]
        $newLine = [long]$Matches[3]
        $oldRemaining = if ($Matches.ContainsKey(2)) { [long]$Matches[2] } else { 1 }
        $newRemaining = if ($Matches.ContainsKey(4)) { [long]$Matches[4] } else { 1 }
        $hunk++
      }
      continue
    }

    $content = ''
    if ($line.Length) { $content = $line.Substring(1) }
    if ($line.StartsWith('+')) {
      $kind = 'Added'
      $number = $newLine
      $newLine++
      $newRemaining--
    } elseif ($line.StartsWith('-')) {
      $kind = 'Removed'
      $number = $oldLine
      $oldLine++
      $oldRemaining--
    } elseif ($line.Length -eq 0 -or $line.StartsWith(' ')) {
      $kind = 'Context'
      $number = $newLine
      $oldLine++
      $newLine++
      $oldRemaining--
      $newRemaining--
    } else {
      continue
    }
    [pscustomobject]@{ Kind = $kind; File = $file; Line = $number; Text = $content; Hunk = $hunk }
  }
}

function New-CodeSlopFinding($Row, [string]$Level, [string]$Rule) {
  Set-StrictMode -Version Latest
  if ($Row.Text -match '(?i)(api[_-]?key|secret|token|password)\s*[:=]') {
    $display = '<masked>'
  } else {
    $display = $Row.Text.Trim()
    $limit = 120
    if ($display.Length -gt $limit) {
      # Keep both UTF-16 units of a surrogate pair on the same side of the cut.
      if ([char]::IsHighSurrogate($display[$limit - 1])) { $limit-- }
      $display = $display.Substring(0, $limit)
    }
  }
  [pscustomobject]@{
    Level = $Level; Rule = $Rule; File = $Row.File; Line = $Row.Line; Kind = $Row.Kind; Text = $display
  }
}

# These predicates also define file eligibility for callers outside the checker.
function Test-CodeSlopCodeFile([string]$Path) {
  Set-StrictMode -Version Latest
  return $Path -imatch '\.(js|jsx|ts|tsx|mjs|cjs|py|ps1|psm1|cs)\z'
}

function Test-CodeSlopTestFile([string]$Path) {
  Set-StrictMode -Version Latest
  $testPath = '(^|/)(tests?|__tests__|spec)/|\.(test|spec)\.[a-z]+$|_test\.[a-z]+$|(^|/)test_[^/]*\.py$|-selftest\.ps1$|\.Tests\.ps1$'
  return $Path -cmatch $testPath -and (Test-CodeSlopCodeFile $Path)
}

# S1 requests every ERROR pattern. The finding rules request their own group.
function Get-CodeSlopErrorPatterns([ValidateSet('All', 'test-skip', 'swallowed-error')][string]$Rule = 'All') {
  Set-StrictMode -Version Latest
  [string[]]$patterns = @(
    if ($Rule -in @('All', 'test-skip')) {
      '\b(it|test|describe)\.(skip|only)\('
      '\bx(it|describe)\('
      '@pytest\.mark\.skip\b(?!if)'
      '\[Ignore\]'
      '\bIt\b.*\s-Skip\b'
      '\btest\.todo\('
    }
    if ($Rule -in @('All', 'swallowed-error')) {
      'catch\s*(\([^)]*\))?\s*\{\s*\}'
      '^\s*except\b[^:]*:\s*pass\s*$'
    }
  )
  return ,$patterns
}

function Get-CodeSlopFindings([object[]]$Rows) {
  Set-StrictMode -Version Latest
  # Use the same grouped patterns that S1 checks individually.
  $skip = (Get-CodeSlopErrorPatterns -Rule test-skip) -join '|'
  $swallowed = (Get-CodeSlopErrorPatterns -Rule swallowed-error) -join '|'
  $emptyReturn = '^\s*return\s+(\[\]|@\(\)|null|\$null|\{\}|None)\s*;?\s*$'
  $stub = '\b(TODO|FIXME|XXX)\b|NotImplementedError|throw new Error\([''"]not implemented'
  $jsDebug = '\bdebugger;'
  $psDebug = 'Write-Host\s+[''"]DEBUG'
  $debugPatterns = @{
    '.js' = $jsDebug; '.jsx' = $jsDebug; '.ts' = $jsDebug; '.tsx' = $jsDebug
    '.mjs' = $jsDebug; '.cjs' = $jsDebug; '.py' = '\bbreakpoint\(\)'
    '.ps1' = $psDebug; '.psm1' = $psDebug
  }
  $assertions = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
  $findings = [Collections.Generic.List[object]]::new()
  $lastRow = $null
  foreach ($row in $Rows) {
    $previous = $lastRow
    $lastRow = $row
    $fullText = $row.Text
    if ($row.Kind -eq 'Context' -or $fullText.Contains('slop-ok')) { continue }
    if (-not (Test-CodeSlopCodeFile $row.File)) { continue }
    $isTest = Test-CodeSlopTestFile $row.File
    # PowerShell selftests use Assert-* commands alongside Pester assertions.
    if ($isTest -and $fullText -cmatch '\bassert|expect\(|\bShould\b|\bAssert-[A-Z]') {
      if (-not $assertions.ContainsKey($row.File)) {
        $assertions[$row.File] = @{ Removed = 0; Added = 0; FirstRemoved = $null }
      }
      $counts = $assertions[$row.File]
      $counts[$row.Kind]++
      if ($row.Kind -eq 'Removed' -and ($null -eq $counts.FirstRemoved -or $row.Line -lt $counts.FirstRemoved.Line)) {
        $counts.FirstRemoved = $row
      }
    }
    if ($row.Kind -ne 'Added') { continue }
    if ($isTest -and $fullText -cmatch $skip) {
      $findings.Add((New-CodeSlopFinding $row ERROR test-skip))
    }
    if ($fullText -cmatch $swallowed) {
      $findings.Add((New-CodeSlopFinding $row ERROR swallowed-error))
    }
    if ($fullText -cmatch $emptyReturn -and $null -ne $previous -and $previous.Kind -eq 'Added' -and
        $previous.Hunk -eq $row.Hunk -and [string]::Equals($previous.File, $row.File, [StringComparison]::Ordinal) -and
        $previous.Text -cmatch '\b(catch|except)\b') {
      $findings.Add((New-CodeSlopFinding $row WARN failure-as-empty))
    }
    if ($fullText -cmatch $stub) {
      $findings.Add((New-CodeSlopFinding $row WARN todo-stub))
    }
    $extension = [regex]::Match($row.File, '\.[^./]+\z').Value
    $debugPattern = $debugPatterns[$extension]
    if (-not $isTest -and $debugPattern -and $fullText -cmatch $debugPattern) {
      $findings.Add((New-CodeSlopFinding $row WARN debug-leftover))
    }
  }
  foreach ($counts in $assertions.Values) {
    if ($counts.Removed -gt $counts.Added) {
      $findings.Add((New-CodeSlopFinding $counts.FirstRemoved WARN test-assert-removed))
    }
  }
  $findings.Sort([Comparison[object]]{
    param($left, $right)
    $order = [string]::CompareOrdinal($left.File, $right.File)
    if ($order) { return $order }
    $order = ([long]$left.Line).CompareTo([long]$right.Line)
    if ($order) { return $order }
    return [string]::CompareOrdinal($left.Rule, $right.Rule)
  })
  $findings
}
