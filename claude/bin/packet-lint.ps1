# Intent: use CHECKLIST's case-insensitive word boundary for lesson tiers too.
# Status: complete. Next: none. Blockers: none. Confidence: punctuation and case fixtures.
function Get-PacketTier {
  param([string]$Value)
  foreach ($name in @('Skip','Standard-A','Standard-B','Important','Critical','Exploration')) {
    if ($Value -match ('^\s*' + [regex]::Escape($name) + '\b')) { return $name }
  }
  return ($Value.Trim() -split '[\s|]+', 2)[0]
}

# Intent: keep lint and generated blocks on the same certified lesson selection.
# Status: complete. Next: P3 lesson certification. Blockers: none. Confidence: fixture tests.
function Get-ApplicablePacketLessons {
  param([object[]]$Lessons, [string]$Tier, [string]$Type)
  $Tier = Get-PacketTier $Tier
  foreach ($lesson in $Lessons) {
    if ($null -eq $lesson -or $lesson.status -cne 'certified') { continue }
    if (($lesson.appliesTo.tiers -contains '*' -or $lesson.appliesTo.tiers -contains $Tier) -and
        ($lesson.appliesTo.types -ccontains '*' -or ($Type -and $lesson.appliesTo.types -ccontains $Type))) {
      $lesson
    }
  }
}

# Intent: share section boundaries between lint and review scope. Status: extracted unchanged. Next: install. Blockers: none. Confidence: existing lint fixtures.
function Get-PacketSections {
  param([AllowEmptyString()][string]$Text)
  $sections = @{}
  $keys = 'GOAL|BUSINESS REASON|CONTEXT|SUCCESS CRITERIA|ORACLE|SAFETY FACT|FILES|PATTERNS|CONSTRAINTS|NON-GOALS|DONE WHEN|VALIDATE|STOP RULES|ROLLBACK|TIER|KNOWN PITFALLS|PACKET CHECK|CHECKLIST|DOCS CHECKED'
  $heading = '(?i)^[#>*\s-]*(?<key>(?:' + $keys + ')(?:\s*/\s*(?:' + $keys + '))*)(?:\*\*)?\s*(?:\([^)\r\n]*\)\s*)?:\s*(?:\*\*)?\s*(?<value>.*)$'
  $current = ''
  $tier = $null
  $inlineType = $null
  $type = $null
  $markers = @{}
  foreach ($line in ($Text -split '\r?\n')) {
    if ($line -cmatch '^REPO PITFALLS \([^\r\n]*\):$') {
      $current = 'REPO PITFALLS'
      if (-not $sections.ContainsKey($current)) { $sections[$current] = New-Object 'Collections.Generic.List[string]' }
      continue
    }
    # TYPE is metadata, never a section boundary; lowercase prose remains body text.
    if ($line -cmatch '^(?:## )?(?:\*\*)?TYPE(?:\*\*)?:(?:\*\*)? (?<type>[a-z][a-z0-9-]*)(?:\*\*)?$') {
      if ($null -eq $type) { $type = $Matches['type'] }
      continue
    }
    if ($line -match $heading) {
      $current = @($Matches['key'].ToUpperInvariant() -split '\s*/\s*')
      $value = $Matches['value']
      foreach ($key in $current) {
        if ($key -in @('PACKET CHECK','CHECKLIST') -and $value -match '^ok\b') { $markers[$key] = $true }
        # A later SAFETY FACT supersedes the earlier section for both lint and review.
        if ($key -eq 'SAFETY FACT' -or -not $sections.ContainsKey($key)) { $sections[$key] = New-Object 'Collections.Generic.List[string]' }
        $sections[$key].Add($value)
        if ($key -eq 'TIER' -and $null -eq $tier) {
          $tier = Get-PacketTier $value
          if ($value -match '(?i)\|\s*TYPE:\s*([^|]+)(?:\||$)') { $inlineType = $Matches[1].Trim() }
        }
      }
    } elseif ($current) { foreach ($key in $current) { $sections[$key].Add($line) } }
  }
  if ($null -ne $inlineType) { $type = $inlineType }
  return [pscustomobject]@{ Sections = $sections; Tier = $tier; Type = $type; Markers = $markers }
}

# Intent: keep the exemption identical in lint and review. Status: shared. Next: host checks.
# Blockers: none. Confidence: reason length and captured reviewer stdin tests.
function Test-SafetyFactExemption {
  param([string]$Value)
  if ($Value -notmatch '(?s)^n/a - (.*)$') { return $false }
  return $Matches[1].Trim().Length -ge 10
}

# Intent: keep lint's path tokenizer as the shared source. Status: unchanged regex. Next: install. Blockers: none. Confidence: path-count fixtures.
function Get-PacketPathPattern {
  return '(?i)(?:[A-Z]:)?[\w.@-]+(?:[/\\][\w.@-]+)+|[\w@-]+\.[A-Z0-9]+'
}

# Intent: limit review to ordered repo paths in FILES. Status: normalized and bounded. Next: install. Blockers: none. Confidence: scope fixtures.
function Get-PacketFilePaths {
  param([AllowEmptyString()][string]$Text, [Parameter(Mandatory=$true)][string]$RepoRoot)
  $sections = (Get-PacketSections -Text $Text).Sections
  if (-not $sections.ContainsKey('FILES')) { return @() }
  $root = [IO.Path]::GetFullPath($RepoRoot).Replace('\','/').TrimEnd('/') + '/'
  $seen = @{}
  # Retain absolute prefixes, folder suffixes and quoted spaces around the lint tokenizer.
  # Touch-up 2026-11-15 (L2 Astra + Fable): bare root names may start with a dot or hold several dots (.gitignore, settings.local.json).
  $tokenizer = '(?i)"[^"\r\n]+"|''[^''\r\n]+''|(?<![\w.@-])(?:\.?[\w@-]+(?:\.[\w@-]+)+|\.[\w@-]+)(?![\w.@/\\-])|(?:(?:[A-Z]:)?[/\\]+)?(?:' + (Get-PacketPathPattern) + '|[\w.@-]+[/\\])[/\\]?'
  $filesText = $sections['FILES'] -join "`n"
  foreach ($match in [regex]::Matches($filesText, $tokenizer)) {
    $next = $match.Index + $match.Length
    # A glob (claude/bin/*.ps1) would be cut to its folder and widen the scope silently: drop it.
    if ($next -lt $filesText.Length -and '*?['.Contains($filesText[$next])) { continue }
    $path = $match.Value.Trim('"', "'").Replace('\','/')
    if ($path -match '(?:^|/)\.\.(?:/|[,.;:)]*$)') { continue }
    $path = $path.TrimEnd(',.;:)')
    if ($path.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { $path = $path.Substring($root.Length) }
    elseif ($path -match '^(?:[A-Z]:|/)') { continue }
    if (-not $path) { continue }
    if (-not $path.Contains('/') -and ($path -notmatch '^\.?[\w@ -]+(?:\.[\w@-]+)*\.[A-Z0-9]+$' -and $path -notmatch '^\.[\w@-]+$' -or -not (Test-Path -LiteralPath (Join-Path $RepoRoot $path)))) { continue }
    if (-not $seen.ContainsKey($path)) { $seen[$path] = $true; $path }
  }
}

# Intent: reject incomplete packets before spending a worker run.
# Status: dot-sourceable lint with local ontology input. Next: supervisor installs after review.
# Blockers: none. Confidence: packet fixtures cover headings, commands and byte limits.
function Test-Packet {
  param([AllowEmptyString()][string]$Text, [switch]$AllowLarge,
    [string]$Ontology = (Join-Path $PSScriptRoot '..\ontology\harness.ontology.json'))
  $errors = New-Object 'Collections.Generic.List[string]'
  $warnings = New-Object 'Collections.Generic.List[string]'
  $parsed = Get-PacketSections -Text $Text
  $sections = $parsed.Sections; $tier = $parsed.Tier; $type = $parsed.Type; $markers = $parsed.Markers
  if ($type -and @('ui','collector','review','research','docs','config','other') -cnotcontains $type) {
    $warnings.Add("Unknown TYPE: $type.")
  }
  if (-not $type -and $tier -in @('Important','Critical')) { $warnings.Add('add TYPE: to receive typed lessons') }
  $knowledge = $null
  try {
    if (Test-Path -LiteralPath $Ontology -PathType Leaf -ErrorAction Stop) {
      $knowledge = Get-Content -LiteralPath $Ontology -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    }
  } catch { $warnings.Add('ontology unreadable: lesson checks skipped') }
  if ($null -ne $knowledge) {
    $pitfalls = ''
    if ($sections.ContainsKey('KNOWN PITFALLS')) { $pitfalls = $sections['KNOWN PITFALLS'] -join "`n" }
    foreach ($lesson in @(Get-ApplicablePacketLessons -Lessons $knowledge.lessons -Tier $tier -Type $type)) {
      if (-not $pitfalls.Contains('[' + $lesson.id + ']')) {
        $message = "KNOWN PITFALLS missing certified lesson [$($lesson.id)]."
        if ($tier -in @('Important','Critical')) { $errors.Add($message) } else { $warnings.Add($message) }
      }
    }
  }
  foreach ($name in @('GOAL','SUCCESS CRITERIA','FILES','CONSTRAINTS','DONE WHEN','VALIDATE','STOP RULES','DOCS CHECKED')) {
    if (-not $sections.ContainsKey($name)) { $errors.Add("Missing ${name}: heading.") }
  }
  $requiresProof = $tier -in @('Important','Critical')
  $oracle = ($sections['ORACLE'] -join "`n").Trim()
  if (-not $oracle -or $oracle -match '^n/a\b') {
    if ($requiresProof) { $errors.Add('Missing ORACLE: heading.') }
    elseif ($tier -eq 'Standard-B') { $warnings.Add('Missing ORACLE: heading.') }
  }
  if ($requiresProof) {
    $fact = ($sections['SAFETY FACT'] -join "`n").Trim()
    if (-not $fact) { $errors.Add('Missing SAFETY FACT: heading.') }
    elseif ($fact -match '^n/a\b' -and -not (Test-SafetyFactExemption $fact)) {
      $errors.Add('SAFETY FACT n/a needs a reason.')
    }
  }
  foreach ($name in @('PACKET CHECK', 'CHECKLIST')) {
    if ($name -eq 'CHECKLIST' -and $tier -notmatch '^(Important|Critical)\b') { continue }
    if (-not $markers.ContainsKey($name)) {
      $errors.Add("Missing ${name}: ok.")
    }
  }
  # Accept command lines, including list/code prefixes and quoted script paths.
  $prefix = '^(?:(?:[-*]|\d+[.)])\s+)?`?(?:&\s+)?'
  $executable = '(?:node|npm|pnpm|npx|python|pytest|powershell|pwsh|git|dotnet|cargo|go|corepack|uv|mvn|gradle|java|javac|make|bun|deno|rg|grep|findstr|find|bash)(?:\.exe|\.cmd)?|(?:Get|Invoke|Test|Select)-[A-Za-z][\w-]*|"[^"\r\n]+\.(?:ps1|js|py|cmd|exe)"|''[^''\r\n]+\.(?:ps1|js|py|cmd|exe)''|[^\s`"'']+\.(?:ps1|js|py|cmd|exe)'
  $command = $prefix + '(?:Measure-Command|' + $executable + ')(?:\s|`|$)'
  $isCommand = {
    param([string]$Candidate)
    $Candidate = $Candidate.Trim() -replace '^(?:[-*]|\d+[.)])\s+', ''
    # Strip only setup statements, respecting semicolons inside quoted values.
    $setup = '^(?:cd\s+|\$env:\w+\s*=\s*)(?:"[^"\r\n]*"|''[^''\r\n]*''|[^;"''\r\n])+;\s*'
    while ($Candidate -match $setup) { $Candidate = $Candidate.Substring($Matches[0].Length).TrimStart() }
    if ($Candidate -match '^(make|go|find)\s+([a-z]+)\b' -and
        $Candidate -notmatch '(?:^|\s)[-/\\.]|[/\\]' -and
        $Candidate -notmatch '^(?:make\s+(?:test|check|build|clean|all|install)|go\s+(?:test|build|run|vet|fmt|version|mod|list))\b') { return $false }
    return ($Candidate -match $command)
  }
  $hasCommand = $false
  if ($sections.ContainsKey('VALIDATE')) {
    foreach ($line in $sections['VALIDATE']) {
      if (& $isCommand $line) { $hasCommand = $true }
      foreach ($code in [regex]::Matches($line, '`([^`]+)`')) {
        if (& $isCommand $code.Groups[1].Value) { $hasCommand = $true }
      }
      if (($tier -match '\bExploration\b' -or $Text -match '\bread-only\b') -and $line.Trim() -match '^(?:[-*]\s+)?n/a\s*(?:-\s*\S|\(\s*[^\s)]+.*\))') { $hasCommand = $true }
    }
  }
  if (-not $hasCommand) {
    $errors.Add('VALIDATE has no runnable command.')
  }
  if (-not $AllowLarge -and [Text.Encoding]::UTF8.GetByteCount($Text) -gt 8KB) {
    $errors.Add('Packet exceeds 8 KB (UTF-8); use -AllowLarge to override.')
  }
  if ($sections.ContainsKey('FILES')) {
    $paths = [regex]::Matches(($sections['FILES'] -join "`n"), (Get-PacketPathPattern))
    if ($paths.Count -gt 8) { $warnings.Add("FILES lists $($paths.Count) paths (more than 8).") }
  }
  [pscustomobject]@{ ok = ($errors.Count -eq 0); errors = @($errors.ToArray()); warnings = @($warnings.ToArray()) }
}
