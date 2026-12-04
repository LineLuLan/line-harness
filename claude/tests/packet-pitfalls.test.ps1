. (Join-Path $PSScriptRoot 'test-lib.ps1')
$scriptPath = Join-Path $PSScriptRoot '..\bin\packet-pitfalls.ps1'
$ontology = Join-Path $PSScriptRoot 'fixtures/packet-lessons.json'
$folder = New-TestFolder
try {
  $file = Join-Path $folder 'findings.jsonl'
  $utc = [DateTimeOffset]::UtcNow.AddDays(-1).ToString('o')
  $rows = @(
    @{ utc = $utc; category = 'ps51-traps' }
    @{ utc = $utc; category = 'ps51-traps'; kind = 'finding' }
    @{ utc = $utc; category = 'ps51-traps'; kind = 'finding' }
    @{ utc = $utc; category = 'ps51-traps'; kind = 'format-violation' }
    @{ utc = $utc; category = 'ps51-traps'; kind = $null }
    @{ utc = $utc; category = 'PS51-TRAPS' }
    @{ utc = 'bad'; category = 'ps51-traps' }
    @{ utc = 1; category = 'ps51-traps' }
    @{ utc = '2026-02-30T12:00:00Z'; category = 'ps51-traps' }
    @{ utc = [DateTimeOffset]::UtcNow.AddDays(-15).ToString('o'); category = 'ps51-traps' }
    @{ utc = [DateTimeOffset]::UtcNow.AddDays(1).ToString('o'); category = 'ps51-traps' }
    @{ utc = $utc; category = 'contradiction' }
    @{ utc = $utc; category = 'contradiction' }
    @{ utc = $utc; category = 'contradiction' }
    @{ utc = $utc; category = 'other' }
    @{ utc = $utc; category = 'other' }
    @{ utc = $utc; category = 'unknown' }
  )
  $arrayRow = '[{"utc":"' + $utc + '","category":"ps51-traps"}]'
  $lines = @($rows | ForEach-Object { $_ | ConvertTo-Json -Compress }) + @('{broken', 'null', '[]', $arrayRow)
  [IO.File]::WriteAllLines($file, $lines)
  $result = @(& $scriptPath -Tier Important -Type config -StateDir $folder -Ontology $ontology)
  Assert-True ($result.Count -eq 3 -and $result[0] -eq 'KNOWN PITFALLS:') 'ready block has header, lesson and advisory'
  Assert-True ($result[1] -eq '- [resolve-conflicts] Resolve conflicting requirements.') 'certified lesson printed first'
  Assert-True ($result[2] -eq '- [ps51-traps] Check PowerShell 5.1 syntax. (advisory: 3 findings in 14 days)') 'only valid recent finding rows count; draft does not suppress advisory'
  $result = @(& $scriptPath -Tier Important -Type ui -StateDir $folder -Ontology $ontology)
  Assert-True ($result.Count -eq 3 -and $result[1] -match '^\- \[contradiction\].*advisory: 3') 'inapplicable certified lesson does not suppress advisory'
  $result = @(& $scriptPath -Tier Important -StateDir $folder -Ontology $ontology)
  Assert-True ($result.Count -eq 3 -and ($result -join "`n") -notmatch 'resolve-conflicts') 'without TYPE only wildcard lessons apply'
  $missing = Join-Path $folder 'missing'
  $result = @(& $scriptPath -Tier Important -Type config -StateDir $missing -Ontology $ontology)
  Assert-True ($result.Count -eq 2 -and $result[1] -match '\[resolve-conflicts\]') 'missing findings keeps lessons'
  $result = @(& $scriptPath -Tier Exploration -Type config -StateDir $missing -Ontology $ontology)
  Assert-True ($result.Count -eq 1 -and $result[0] -eq 'KNOWN PITFALLS: none recorded') 'empty result prints none recorded'
  $result = @(& $scriptPath -Tier Important -StateDir $folder -Ontology $missing)
  Assert-True ($result.Count -eq 1 -and $result[0] -eq 'KNOWN PITFALLS: none recorded') 'missing ontology has no categories or lessons'
  $o = Get-Content -Raw $ontology | ConvertFrom-Json
  $o.lessons[0].appliesTo = @{ types = @('*'); tiers = @('*') }
  $wildcard = Join-Path $folder 'ontology.json'
  [IO.File]::WriteAllText($wildcard, ($o | ConvertTo-Json -Depth 10))
  $result = @(& $scriptPath -Tier Skip -StateDir $missing -Ontology $wildcard)
  Assert-True ($result.Count -eq 2 -and $result[1] -match '\[resolve-conflicts\]') 'wildcards apply without TYPE at any tier'
  . (Join-Path $PSScriptRoot '..\bin\packet-lint.ps1')
  $packet = "TIER: Skip`nPACKET CHECK: ok`nDOCS CHECKED: n/a`nGOAL: test`nSUCCESS CRITERIA: pass`nFILES: test.ps1`nCONSTRAINTS: local`nDONE WHEN: green`nVALIDATE: node test.js`nSTOP RULES: stop`n" + ($result -join "`n")
  $lint = Test-Packet $packet -Ontology $wildcard
  Assert-True ($lint.ok -and $lint.warnings.Count -eq 0) 'generated block satisfies lint using the same selection'
  foreach ($tierValue in @('Important,', 'important', 'Important.', 'Critical/Important', 'CRITICAL')) {
    $result = @(& $scriptPath -Tier $tierValue -Type config -StateDir $missing -Ontology $ontology)
    Assert-True ($result.Count -eq 2 -and $result[1] -match '\[resolve-conflicts\]') "generator normalizes tier: $tierValue"
  }
  Push-Location (Split-Path $folder -Parent)
  try {
    $result = @()
    try { $result = @(& $scriptPath -Tier Important -Type config -StateDir (Split-Path $folder -Leaf) -Ontology $ontology) } catch { }
    Assert-True ($result.Count -eq 3 -and $result[2] -match 'advisory: 3 findings') 'relative StateDir follows PowerShell location'
  } finally { Pop-Location }
  foreach ($badJson in @('{"lessons": [', '{"lessons":[],"Lessons":[]}')) {
    [IO.File]::WriteAllText($wildcard, $badJson)
    $stderr = New-Object IO.StringWriter
    $previousError = [Console]::Error
    $result = @()
    try {
      [Console]::SetError($stderr)
      $result = @(& $scriptPath -Tier Important -Type config -StateDir $folder -Ontology $wildcard)
    } catch { } finally { [Console]::SetError($previousError) }
    Assert-True ($result.Count -eq 1 -and $result[0] -eq 'KNOWN PITFALLS: none recorded') 'malformed ontology still prints block'
    Assert-True ($stderr.ToString().Trim() -eq 'ontology unreadable: lesson checks skipped') 'malformed ontology prints exactly one stderr warning'
    $stderr.Dispose()
  }
  $o = Get-Content -Raw $ontology | ConvertFrom-Json
  $o.defectCategories = @($o.defectCategories) + @(1..7 | ForEach-Object { @{ id = "category-$_"; countermeasure = "Check category $_." } })
  [IO.File]::WriteAllText($wildcard, ($o | ConvertTo-Json -Depth 10))
  $lines = New-Object 'Collections.Generic.List[string]'
  foreach ($category in $o.defectCategories) {
    $count = switch ($category.id) { 'other' { 30 } 'contradiction' { 20 } 'category-6' { 8 } 'category-7' { 9 } default { 3 } }
    for ($i = 0; $i -lt $count; $i++) { $lines.Add((@{ utc = $utc; category = $category.id } | ConvertTo-Json -Compress)) }
  }
  [IO.File]::WriteAllLines($file, $lines.ToArray())
  $result = @(& $scriptPath -Tier Important -Type config -StateDir $folder -Ontology $wildcard)
  Assert-True ($result.Count -eq 8 -and $result[1] -match '\[resolve-conflicts\]') 'cap applies only to advisories, preserving certified lessons'
  $ids = @($result | Where-Object { $_ -match 'advisory: \d+ findings' } | ForEach-Object { if ($_ -match '\[([^\]]+)\]') { $Matches[1] } })
  Assert-True (($ids -join ',') -eq 'category-7,category-6,ps51-traps,category-1,category-2') 'top five counts descending, ties by ontology order'
  Assert-True ($result[-1] -eq '- advisory: 3 more categories with 3+ findings omitted') 'omission count excludes other and categories covered by lessons'
  Assert-True (($result -join "`n") -notmatch '\[other\]') 'other never produces an advisory even with the most findings'
  [IO.File]::WriteAllText($file, ((1..3 | ForEach-Object { @{ utc = $utc; category = 'other' } | ConvertTo-Json -Compress }) -join "`n"))
  $result = @(& $scriptPath -Tier Exploration -StateDir $folder -Ontology $wildcard)
  Assert-True ($result.Count -eq 1 -and $result[0] -eq 'KNOWN PITFALLS: none recorded') 'other alone does not produce an omission line'
  . (Import-TestFunctions $scriptPath)
  $instant = [datetime]::UtcNow.AddDays(-1)
  foreach ($value in @($instant, $instant.ToLocalTime(), $instant.ToString('o'), ([DateTimeOffset]$instant).ToOffset([TimeSpan]::FromHours(7)).ToString('o'))) {
    $parsed = $null
    try { $parsed = ConvertTo-PacketFindingUtc -Value $value } catch { }
    Assert-True ($null -ne $parsed -and $parsed.UtcDateTime -eq $instant -and $parsed.Offset -eq [TimeSpan]::Zero) 'datetime or ISO string converts to the same UTC instant'
  }

  $realOntology = Join-Path $PSScriptRoot '..\ontology\harness.ontology.json'
  $argsGlobal = @{ Tier = 'Important'; Type = 'other'; StateDir = $folder; Ontology = $realOntology }
  $argsRepo = $argsGlobal.Clone()
  $argsRepo.Dir = 'D:\w\SHOP-API-auth\'
  $repoFile = Join-Path $folder 'repo-lessons.json'
  $now = [DateTimeOffset]::UtcNow
  $lines = foreach ($sample in @(
    @(1,'shop-api','logic-bug'), @(2,'shop-api-pay','logic-bug'), @(3,'shop-api','docs-sync'),
    @(5,'shop-api-pay','real-path'), @(20,'shop-api','docs-sync'), @(40,'shop-api','logic-bug'),
    @(1,'other-repo','logic-bug'), @(-1,'shop-api','real-path')
  )) {
    @{ utc = $now.AddDays(-$sample[0]).ToString('o'); dir = "D:/w/$($sample[1])/"; category = $sample[2] } | ConvertTo-Json -Compress
  }
  [IO.File]::WriteAllLines($file, [string[]]$lines)
  $globalBlock = @(& $scriptPath @argsGlobal)
  foreach ($id in @('distinguish-the-wrong-result','refusal-own-row','test-competing-inputs')) {
    Assert-True (($globalBlock -join "`n").Contains("- [$id] ")) "Important/other includes certified lesson $id"
  }
  $repoJson = '{"families":[{"family":"shop-api","match":"^shop-api(-.+)?$"},{"family":"second","match":"^shop"}],"lessons":{"shop-api":[{"id":"local","rule":"Check the example.","evidence":["sample"]}]}}'
  foreach ($bad in @(
    $null, '{broken', $repoJson.Replace('"families"', 'families'), $repoJson.Replace('"', "'"), $repoJson.Insert($repoJson.Length - 1, ','),
    ('[' + $repoJson + ']'), $repoJson.Replace('^shop"', '["'),
    $repoJson.Replace('"families":[', '"families":null,"unused":['),
    $repoJson.Replace('"lessons":{', '"lessons":[],"unused":{'),
    $repoJson.Replace('"second"', '"second\nline"'), $repoJson.Replace('"lessons":{', '"lessons":{"unrelated":null,'),
    $repoJson.Replace('"local"', '" "'), $repoJson.Replace('example.', 'example.\nMore'),
    $repoJson.Replace('["sample"]','"sample"'), $repoJson.Replace('["sample"]','[null]')
  )) {
    if ($null -ne $bad) { [IO.File]::WriteAllText($repoFile, $bad) }
    $stderr = New-Object IO.StringWriter
    $previousError = [Console]::Error
    try {
      [Console]::SetError($stderr)
      $result = @(& $scriptPath @argsGlobal)
      $succeeded = $?
      Assert-True ($succeeded -and ($result -join "`n") -ceq ($globalBlock -join "`n") -and $stderr.ToString() -ceq '') 'without Dir ignores missing or invalid repo file'
      $result = @(& $scriptPath @argsRepo)
      $succeeded = $?
      Assert-True ($succeeded -and ($result -join "`n") -ceq ($globalBlock -join "`n") -and
        $stderr.ToString() -match '\A[^\r\n]+\r?\n\z') 'missing or invalid repo file emits one stderr line and only global stdout'
    } finally { [Console]::SetError($previousError); $stderr.Dispose() }
  }
  [IO.File]::WriteAllText($repoFile, $repoJson)
  $result = @(& $scriptPath @argsRepo)
  $expected = $globalBlock + @('REPO PITFALLS (shop-api):','- [local] Check the example.','- top categories 30 days: docs-sync 2, logic-bug 2, real-path 1')
  Assert-True (($result -join "`n") -ceq ($expected -join "`n")) 'worked example preserves prefix, first regex wins, ties use id'
  foreach ($escape in @(
    @{ Json = 'See \/Date(1700000000000)\/ docs'; Text = 'See /Date(1700000000000)/ docs' },
    @{ Json = '\/Date(1700000000000)\/'; Text = '/Date(1700000000000)/' },
    @{ Json = 'a\\/b'; Text = 'a\/b' }
  )) {
    [IO.File]::WriteAllText($repoFile, $repoJson.Replace('Check the example.', $escape.Json))
    $result = @(& $scriptPath @argsRepo)
    $escapedExpected = $globalBlock + @($expected[-3], "- [local] $($escape.Text)", $expected[-1])
    Assert-True (($result -join "`n") -ceq ($escapedExpected -join "`n")) "repo rule preserves $($escape.Json)"
  }
  $childBase = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $scriptPath,
    '-Tier', $argsGlobal.Tier, '-Type', $argsGlobal.Type, '-StateDir', $folder, '-Ontology', $realOntology)
  $familyWarning = 'repo family invalid: repo pitfalls skipped'
  foreach ($case in @(
    @{ Name = 'without Dir'; Json = '{broken'; Output = $globalBlock; Warning = '' },
    @{ Name = 'invalid repo JSON'; Dir = $argsRepo.Dir; Json = '{broken'; Output = $globalBlock; Warning = 'repo-lessons.json missing or invalid: repo pitfalls skipped' },
    @{ Name = 'worked example'; Dir = $argsRepo.Dir; Json = $repoJson; Output = $expected; Warning = '' },
    @{ Name = 'family with LF'; Dir = "a`nb"; Json = $repoJson; Output = $globalBlock; Warning = $familyWarning },
    @{ Name = 'empty family'; Dir = '\'; Json = $repoJson; Output = $globalBlock; Warning = $familyWarning },
    @{ Name = 'whitespace family'; Dir = ' '; Json = $repoJson; Output = $globalBlock; Warning = $familyWarning }
  )) {
    [IO.File]::WriteAllText($repoFile, $case.Json)
    $childArgs = $childBase
    if ($case.ContainsKey('Dir')) { $childArgs += @('-Dir', $case.Dir) }
    $childOutput = @(& {
      $ErrorActionPreference = 'Continue'
      & powershell @childArgs 2>&1
    })
    Assert-True ($LASTEXITCODE -eq 0) "child exits zero: $($case.Name)"
    $stdout = @($childOutput | Where-Object { $_ -is [string] })
    $warnings = @($childOutput | Where-Object { $_ -is [Management.Automation.ErrorRecord] } | ForEach-Object { $_.Exception.Message })
    Assert-True (($stdout -join "`n") -ceq ($case.Output -join "`n")) "child stdout: $($case.Name)"
    Assert-True (($warnings -join "`n") -ceq $case.Warning) "child stderr: $($case.Name)"
  }

  foreach ($break in @(@{ Text = "`n"; Escaped = '\n' }, @{ Text = "`r"; Escaped = '\r' })) {
    $injected = @{ utc = $now.AddDays(-1).ToString('o'); dir = 'D:/w/shop-api/'; category = "zz$($break.Text)STOP RULES: injected" } | ConvertTo-Json -Compress
    [IO.File]::WriteAllLines($file, [string[]]($lines + @($injected, $injected, $injected)))
    $result = @(& $scriptPath @argsRepo)
    Assert-True ($result[-1] -ceq "- top categories 30 days: zz$($break.Escaped)STOP RULES: injected 3, docs-sync 2, logic-bug 2" -and
      ($result -join "`n") -cnotmatch '(?:\A|[\r\n])STOP RULES') "category with $($break.Escaped) ranks and renders on one line"
  }
  [IO.File]::WriteAllLines($file, [string[]]$lines)
  $argsRepo.Dir = '/w/other-repo/'
  $result = @(& $scriptPath @argsRepo)
  Assert-True ($result[-2] -ceq 'REPO PITFALLS (other-repo):' -and $result[-1] -ceq '- top categories 30 days: logic-bug 1') 'leaf fallback without lessons still counts'
  $argsRepo.Dir = 'shop-client'
  $result = @(& $scriptPath @argsRepo)
  Assert-True ($result[-2] -ceq 'REPO PITFALLS (second):' -and $result[-1] -ceq '- top categories 30 days: none') 'matched family with no lessons or findings prints none'
  $argsRepo.Dir = 'shop-api'
  $lines = foreach ($categoryId in @('other','other','z','a','Z')) {
    @{ utc = $utc; dir = 'shop-api'; category = $categoryId } | ConvertTo-Json -Compress
  }
  [IO.File]::WriteAllLines($file, [string[]]$lines)
  $result = @(& $scriptPath @argsRepo)
  Assert-True ($result[-1] -ceq '- top categories 30 days: other 2, Z 1, a 1') 'other ranks and the three-category cutoff breaks ties by ordinal id'
  [IO.File]::WriteAllText($repoFile, '{"families":[],"lessons":{"PSObject":[{"id":"reserved","rule":"Use literal family keys.","evidence":[]}]}}')
  $argsRepo.Dir = 'psobject'
  $result = @(& $scriptPath @argsRepo)
  Assert-True ($result -ccontains '- [reserved] Use literal family keys.') 'a fallback family can share a PowerShell member name'
  [IO.File]::WriteAllText($repoFile, $repoJson)

  $cutoff = $now.AddDays(-30)
  $edges = @{ old = $cutoff.AddTicks(-1); first = $cutoff; last = $now; future = $now.AddTicks(1) }
  $lines = foreach ($edge in $edges.GetEnumerator()) {
    @{ utc = $edge.Value.ToString('o'); dir = 'shop-api'; category = $edge.Key; kind = 'finding' } | ConvertTo-Json -Compress
  }
  $lines += foreach ($invalid in @(
    @{ dir = 'shop-api'; kind = 'note' }, @{ dir = 'shop-api'; kind = $null }, @{ dir = ' ' }, @{ dir = @('shop-api') }, @{}
  )) {
    $invalid.utc = $now.ToString('o')
    $invalid.category = 'excluded'
    $invalid | ConvertTo-Json -Compress
  }
  [IO.File]::WriteAllLines($file, [string[]]$lines)
  $edgeCounts = New-Object 'Collections.Generic.Dictionary[string,int]'
  $null = Get-RecentPacketFindingCounts -Path $file -Now $now -Repo (Read-PacketRepoLessons $repoFile) -Family 'shop-api' -RepoCounts $edgeCounts
  Assert-True ($edgeCounts.Count -eq 2 -and $edgeCounts['first'] -eq 1 -and $edgeCounts['last'] -eq 1) 'inclusive UTC endpoints and valid finding kind and directory are required'
} finally { Remove-TestFolder $folder }
Complete-Tests
