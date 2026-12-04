# Intent: supply certified rules and recent category advisories before dispatch.
# Status: complete. Next: P3 lesson certification. Blockers: none. Confidence: isolated fixtures.
param(
  [Parameter(Mandatory=$true)][string]$Tier,
  [string]$Type,
  [string]$StateDir = (Join-Path $HOME '.claude\state'),
  [string]$Ontology = '',
  [string]$Dir
)
# Touch-up 2026-11-15 (live e2e, ps51-traps): $PSScriptRoot is empty in a param default under powershell -File on 5.1.
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $Ontology) { $Ontology = Join-Path $scriptDir '..\ontology\harness.ontology.json' }
. (Join-Path $scriptDir 'packet-lint.ps1')
$Tier = Get-PacketTier $Tier
$StateDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($StateDir)

# Intent: accept JSON timestamps from both Windows PowerShell and newer parsers.
# Status: complete. Next: none. Blockers: none. Confidence: string and datetime fixtures.
function ConvertTo-PacketFindingUtc {
  param([object]$Value)
  if ($Value -is [datetime]) { return [DateTimeOffset]($Value.ToUniversalTime()) }
  if ($Value -isnot [string] -or $Value -cnotmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,7})?(?:Z|[+-]\d{2}:\d{2})$') { return $null }
  $utc = [DateTimeOffset]::MinValue
  if ([DateTimeOffset]::TryParse($Value, [Globalization.CultureInfo]::InvariantCulture,
      [Globalization.DateTimeStyles]::None, [ref]$utc)) { return $utc.ToUniversalTime() }
  return $null
}

function Test-PacketRepoText {
  param($Value)
  return ($Value -is [string] -and -not [string]::IsNullOrWhiteSpace($Value) -and $Value -notmatch '[\r\n]')
}

# Validate every family and lesson before any private state contributes to a packet.
function Read-PacketRepoLessons {
  param([string]$Path)
  $json = [IO.File]::ReadAllText($Path)
  if (-not $json.TrimStart().StartsWith('{')) { throw 'Expected repo lessons object' }
  # The 5.1 parser checks structure but also accepts JavaScript tokens such as bare keys.
  # Only a quoted member name can consume a colon. A number must end at a value boundary.
  $escapeSequence = '\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4})'
  $quoted = '"(?>[^"\\\x00-\x1f]+|' + $escapeSequence + ')*"'
  $number = '-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?'
  $tokens = '\A(?>[ \t\r\n]+|[{}\[\]]|,(?![ \t\r\n]*[\]}])|' + $quoted + '(?:[ \t\r\n]*:)?|(?:true|false|null|' + $number + ')(?=[ \t\r\n,\]}]))*\z'
  if ($json -cnotmatch $tokens) { throw 'Invalid repo lessons JSON' }
  # Dictionary keys keep folder names such as "PSObject" out of PowerShell's member namespace.
  if ($PSVersionTable.PSVersion.Major -le 5) {
    Add-Type -AssemblyName System.Web.Extensions -ErrorAction Stop
    # Preserve slash escapes as text when JavaScriptSerializer checks for dates.
    $json = [regex]::Replace($json, $escapeSequence, {
      param($escape)
      if ($escape.Value -ceq '\/') { return '\u002F' }
      return $escape.Value
    })
    $repo = [Web.Script.Serialization.JavaScriptSerializer]::new().DeserializeObject($json)
  } else {
    $repo = ConvertFrom-Json -InputObject $json -AsHashtable -ErrorAction Stop
  }
  if ($repo -isnot [Collections.IDictionary] -or $repo.families -isnot [array] -or $repo.lessons -isnot [Collections.IDictionary]) {
    throw 'Invalid repo lessons structure'
  }
  foreach ($entry in $repo.families) {
    if ($entry -isnot [Collections.IDictionary] -or -not (Test-PacketRepoText $entry.family) -or $entry.match -isnot [string]) {
      throw 'Invalid family mapping'
    }
    $entry.match = [regex]::new($entry.match, 'IgnoreCase, CultureInvariant')
  }
  $lessonsByFamily = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
  foreach ($name in $repo.lessons.psbase.Keys) {
    $group = $repo.lessons[$name]
    if (-not (Test-PacketRepoText $name) -or $group -isnot [array]) { throw 'Invalid family lessons' }
    foreach ($lesson in $group) {
      if ($lesson -isnot [Collections.IDictionary] -or -not (Test-PacketRepoText $lesson.id) -or
          -not (Test-PacketRepoText $lesson.rule) -or $lesson.evidence -isnot [array]) { throw 'Invalid repo lesson' }
      foreach ($id in $lesson.evidence) {
        if (-not (Test-PacketRepoText $id)) { throw 'Invalid repo evidence id' }
      }
    }
    $lessonsByFamily[$name] = $group
  }
  return [pscustomobject]@{ families = $repo.families; lessons = $lessonsByFamily }
}

function Get-PacketRepoFamily {
  param([string]$Path, [array]$Families)
  $pathText = $Path.Replace('\','/').TrimEnd('/')
  $leaf = $pathText.Substring($pathText.LastIndexOf('/') + 1)
  foreach ($entry in $Families) {
    if ($entry.match.IsMatch($leaf)) { return $entry.family }
  }
  return $leaf
}

# Intent: share the finding filters and UTC reference across both reporting windows.
# Status: implemented. Next: host verification. Blockers: none. Confidence: isolated counting fixtures.
function Get-RecentPacketFindingCounts {
  param([string]$Path, $Repo, [string]$Family, $RepoCounts, [DateTimeOffset]$Now = [DateTimeOffset]::UtcNow)
  $counts = New-Object 'Collections.Generic.Dictionary[string,int]'
  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $counts }
  $cutoff = $now.AddDays(-14)
  $repoCutoff = $now.AddDays(-30)
  foreach ($line in [IO.File]::ReadLines($Path)) {
    # ConvertFrom-Json unwraps singleton arrays in 5.1; only object lines are facts.
    if (-not $line.TrimStart().StartsWith('{')) { continue }
    try { $row = ConvertFrom-Json -InputObject $line -ErrorAction Stop } catch { continue }
    if ($null -eq $row -or $row -isnot [pscustomobject]) { continue }
    if ($null -ne $row.PSObject.Properties['kind'] -and $row.kind -cne 'finding') { continue }
    $utc = ConvertTo-PacketFindingUtc -Value $row.utc
    if ($null -eq $utc) { continue }
    if ($utc -lt $repoCutoff -or $utc -gt $now -or $row.category -isnot [string] -or -not $row.category) { continue }
    if ($utc -ge $cutoff) {
      if (-not $counts.ContainsKey($row.category)) { $counts[$row.category] = 0 }
      $counts[$row.category]++
    }
    if ($null -ne $Repo -and $row.dir -is [string] -and -not [string]::IsNullOrWhiteSpace($row.dir)) {
      $rowFamily = Get-PacketRepoFamily -Path $row.dir -Families $Repo.families
      if ([string]::Equals($rowFamily, $Family, [StringComparison]::OrdinalIgnoreCase)) {
        if (-not $RepoCounts.ContainsKey($row.category)) { $RepoCounts[$row.category] = 0 }
        $RepoCounts[$row.category]++
      }
    }
  }
  return $counts
}

$knowledge = $null
try {
  if (Test-Path -LiteralPath $Ontology -PathType Leaf -ErrorAction Stop) {
    $knowledge = Get-Content -LiteralPath $Ontology -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
  }
} catch { [Console]::Error.WriteLine('ontology unreadable: lesson checks skipped') }
$lines = New-Object 'Collections.Generic.List[string]'
$lessons = @(Get-ApplicablePacketLessons -Lessons $knowledge.lessons -Tier $Tier -Type $Type)
foreach ($lesson in $lessons) { $lines.Add("- [$($lesson.id)] $($lesson.rule)") }
$repo = $null
$family = $null
$repoCounts = $null
if ($Dir) {
  try { $repo = Read-PacketRepoLessons -Path (Join-Path $StateDir 'repo-lessons.json') }
  catch { [Console]::Error.WriteLine('repo-lessons.json missing or invalid: repo pitfalls skipped') }
}
if ($null -ne $repo) {
  $family = Get-PacketRepoFamily -Path $Dir -Families $repo.families
  if (Test-PacketRepoText $family) {
    $repoCounts = New-Object 'Collections.Generic.Dictionary[string,int]'
  } else {
    [Console]::Error.WriteLine('repo family invalid: repo pitfalls skipped')
    $repo = $null
  }
}
$counts = Get-RecentPacketFindingCounts -Path (Join-Path $StateDir 'findings.jsonl') -Repo $repo -Family $family -RepoCounts $repoCounts
$order = 0
$advisories = @(foreach ($category in $knowledge.defectCategories) {
  if ($category.id -cne 'other' -and $counts[$category.id] -ge 3 -and @($lessons | Where-Object { $_.category -ceq $category.id }).Count -eq 0) {
    [pscustomobject]@{ Category = $category; Count = $counts[$category.id]; Order = $order }
  }
  $order++
})
foreach ($advisory in @($advisories | Sort-Object @{ Expression = 'Count'; Descending = $true }, Order | Select-Object -First 5)) {
  $category = $advisory.Category
  $lines.Add("- [$($category.id)] $($category.countermeasure) (advisory: $($advisory.Count) findings in 14 days)")
}
if ($advisories.Count -gt 5) { $lines.Add("- advisory: $($advisories.Count - 5) more categories with 3+ findings omitted") }
if ($lines.Count) { 'KNOWN PITFALLS:'; $lines.ToArray() } else { 'KNOWN PITFALLS: none recorded' }
if ($null -ne $repo) {
  "REPO PITFALLS ($family):"
  foreach ($lesson in $repo.lessons[$family]) { "- [$($lesson.id)] $($lesson.rule)" }
  $ranked = [Collections.Generic.List[string]]::new($repoCounts.psbase.Keys)
  $ranked.Sort([Comparison[string]]{
    param($a, $b)
    $byCount = $repoCounts[$b].CompareTo($repoCounts[$a])
    if ($byCount) { return $byCount }
    return [StringComparer]::Ordinal.Compare($a, $b)
  })
  $top = @(foreach ($id in $ranked | Select-Object -First 3) {
    $displayId = $id.Replace("`r", '\r').Replace("`n", '\n')
    "$displayId $($repoCounts[$id])"
  })
  if ($top.Count) { '- top categories 30 days: ' + ($top -join ', ') } else { '- top categories 30 days: none' }
}
