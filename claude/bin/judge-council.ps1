# Run: -Mode -InputFile [-SpecFile -Judges|-Seats -AuthorModel -Tier -OutFile -JudgeCmd -KeepTemp]
# Without -Seats or -Judges, Standard runs use astra,sol and Important or Critical runs use astra,sol,opus.
# Calibrate: -Calibrate -Mode [-Judges -JudgeCmd]. Override: -Override -Verdict [-Note].
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# Intent: give Line auditable, evidence-based decisions across independent judges.
# Status: local council and calibration CLI. Next: compare against human overrides.
# Blockers: live scoring requires authenticated judge CLIs. Confidence: see offline fixtures.
# 2026-12-03: Include a Claude judge by default for Important and Critical decisions.
# 2026-12-03: Alias model families as Name1, Name2, ... in first-seen order per assignment.
# 2026-12-04: Support explicit three- and five-seat panels and account for every launched attempt.
# Known limits (review 2, 2026-12-03; advisory tool):
# First-Object selects the first schema-valid JSON candidate, which can follow a schema-invalid object.
# Report overlap checks compare full paths. A hard link to an input or state file can escape detection.
# If temp cleanup throws after the ledger append, the command exits 1 and the run record stays.
# Inline code spans are exempt from style normalization by design (fix1).
# Known limits (K17-C1 review, 2026-12-04; CLI output has fixed keys): envelope and usage keys are read
# case-insensitively, and a usage object with an empty key name makes ConvertFrom-Json reject the envelope.
$JudgeModels = @{astra='gpt-6.2-astra'; sol='gpt-6.2-sol'; opus='opus'; fable='fable'}
$JudgeModels.critic = $JudgeModels.opus
$utf8 = New-Object Text.UTF8Encoding($false)
$invariant = [Globalization.CultureInfo]::InvariantCulture
$assetDir = Join-Path (Split-Path $PSScriptRoot) 'judge'
$schemaPath = Join-Path $assetDir 'judge-output.schema.json'
$stateDir = if ($env:JUDGE_COUNCIL_STATE) { [IO.Path]::GetFullPath($env:JUDGE_COUNCIL_STATE) } else { Join-Path $HOME '.claude\state' }
$runFile = Join-Path $stateDir 'judge-runs.jsonl'
$anchorFile = Join-Path $stateDir 'judge-anchors.jsonl'
$logFile = Join-Path $stateDir 'judge-calibration.log'
$bound = @{}
function Invalid([string]$message) { throw [ArgumentException]::new($message,'council') }
function Read-Arguments([object[]]$arguments) {
  # The PS 5.1 parameter binder exits 1 before a script can handle a missing value.
  # Bind the public switches here so all invalid combinations have the same exit code.
  $defaults = @{Mode='';InputFile='';SpecFile='';Judges='astra,sol';Seats='';AuthorModel='';Tier='Standard';
    OutFile='';JudgeCmd='';KeepTemp=$false;Calibrate=$false;Override='';Verdict='';Note=''}
  for ($i=0; $i -lt $arguments.Count; $i++) {
    if ($arguments[$i] -notmatch '^-(\w+)(?::(.*))?$') { Invalid 'Expected a named parameter.' }
    $key = $Matches[1]
    $inline = $Matches[2]
    # Direct script invocation supplies -OutFile:'value' as '-OutFile:', 'value'.
    if ($key -eq 'OutFile' -and $inline -ceq '') { $inline = $null }
    if (!$defaults.ContainsKey($key) -or $bound.ContainsKey($key)) { Invalid "Unknown or repeated parameter: -$key" }
    if ($defaults[$key] -is [bool]) {
      if ($null -ne $inline) { Invalid "Switch -$key takes no value." }
      $value = $true
    } elseif ($null -ne $inline) { $value = $inline }
    else {
      $i++
      if ($i -ge $arguments.Count -or ([string]$arguments[$i] -match '^-(\w+)$' -and $defaults.ContainsKey($Matches[1]))) {
        if ($key -notin 'JudgeCmd','OutFile') { Invalid "Missing value for -$key" }
        # Windows PowerShell can drop an empty argument when invoking powershell.exe -File.
        $value = ''
        $i--
      } else {
        $value = if ($key -eq 'Judges') { $arguments[$i] -join ',' } else { [string]$arguments[$i] }
      }
    }
    $bound[$key] = $value
  }
  foreach ($key in $defaults.Keys) {
    $value = if ($bound.ContainsKey($key)) { $bound[$key] } else { $defaults[$key] }
    Set-Variable -Scope Script -Name $key -Value $value
  }
}
function Full-Path([string]$path) {
  if ([string]::IsNullOrWhiteSpace($path)) { Invalid 'A file path is required.' }
  try { $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($path) }
  catch { Invalid "Invalid path: $path" }
}
function Write-Utf8($path,[string]$value) { [IO.File]::WriteAllText($path,$value,$utf8) }
function Read-Source($path,[string]$expectedHash) {
  $full = Full-Path $path
  if (![IO.File]::Exists($full)) {
    if ($expectedHash) { return $null }
    Invalid "Missing file: $full"
  }
  $bytes = [IO.File]::ReadAllBytes($full)
  $sha = [Security.Cryptography.SHA256]::Create()
  try {
    $hash = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','').ToLowerInvariant()
    if ($expectedHash -and $hash -ne $expectedHash) { return $null }
    try { $raw = [Text.UTF8Encoding]::new($false,$true).GetString($bytes) }
    catch { Invalid "Invalid UTF-8: $full" }
    $normalized = $utf8.GetBytes($raw.Replace("`r`n","`n"))
    $seed = [Convert]::ToUInt32([BitConverter]::ToString($sha.ComputeHash($normalized),0,4).Replace('-',''),16)
  } finally { $sha.Dispose() }
  [pscustomobject]@{Path=$full; Text=$raw.TrimStart([char]0xfeff); Hash=$hash; Seed=$seed}
}
function Get-ModelFamily([string]$name) {
  $parts = $name.ToLowerInvariant().Split([char[]]'-',[StringSplitOptions]::RemoveEmptyEntries)
  if (!$parts.Length) { return '' }
  if ($parts[0] -eq 'gpt') { return $parts[-1] }
  if ($parts[0] -eq 'claude' -and $parts.Length -gt 1) { return $parts[1] }
  return $parts[0]
}
function Hide-Author([string]$value,[ref]$count,[hashtable]$aliases) {
  $patterns = 'gpt-[0-9][0-9.]*-[a-z]+','claude-[a-z0-9-]+','grok-[a-z0-9.-]+','\b(?:Codex|GPT|Claude|Opus|Sonnet|Haiku|Fable|Astra|Sol|Grok)\b'
  return [regex]::Replace($value,($patterns -join '|'),{
    param($match)
    $key = Get-ModelFamily $match.Value
    if (!$aliases.ContainsKey($key)) { $aliases[$key] = 'Name' + ($aliases.psbase.Count + 1) }
    $count.Value++
    return $aliases[$key]
  },'IgnoreCase,CultureInvariant')
}
# Partition Markdown once so headings and formatting inside fenced examples stay literal.
function Markdown-Parts([string]$value) {
  $fence = ''
  $buf = [Text.StringBuilder]::new()
  foreach ($line in [regex]::Matches($value,'[^\r\n]*(?:\r\n|\r|\n|$)')) {
    if (!$line.Length) { continue }
    $s = $line.Value
    if (!$fence -and $s -match '^ {0,3}(`{3,}(?=[^`]*\z)|~{3,})') {
      if ($buf.Length) { [pscustomobject]@{Code=$false;Text=$buf.ToString()}; [void]$buf.Clear() }
      $fence = $Matches[1]
    } elseif ($fence -and $s.TrimEnd() -match ('^ {0,3}' + $fence[0] + '{' + $fence.Length + ',}$')) {
      [void]$buf.Append($s)
      [pscustomobject]@{Code=$true;Text=$buf.ToString()}
      [void]$buf.Clear()
      $fence = ''
      continue
    }
    [void]$buf.Append($s)
  }
  if ($buf.Length) { [pscustomobject]@{Code=[bool]$fence;Text=$buf.ToString()} }
}
function Normalize-Style([string]$value) {
  $eol = '(?:\r\n|(?<!\r)\n|\r(?!\n))'
  $paragraphBreak = '(' + $eol + '[ \t]*' + $eol + ')'
  $inline = [regex]'(?s)(?<!`)(`+)(?!`).*?(?<!`)\1(?!`)|\x00'
  $pieces = foreach ($part in Markdown-Parts $value) {
    $s = $part.Text
    if (!$part.Code) {
      # A single opaque character lets emphasis wrap code. Queue literal NULs too
      # so restoration is lossless even when the input already uses that character.
      $protected = [Collections.Generic.Queue[string]]::new()
      $paragraphs = foreach ($text in [regex]::Split($s,$paragraphBreak)) {
        $inline.Replace($text,{
          param($span)
          $protected.Enqueue($span.Value)
          return [string][char]0
        })
      }
      $s = $paragraphs -join ''
      # U+1F300..1FAFF spans three UTF-16 high surrogates.
      $s = [regex]::Replace($s,'\uD83C[\uDF00-\uDFFF]|\uD83D[\uDC00-\uDFFF]|\uD83E[\uDC00-\uDEFF]|[\u2600-\u27BF\u2B00-\u2BFF]','')
      $s = [regex]::Replace($s,'(?s)\*\*(.+?)\*\*','$1')
      $s = [regex]::Replace($s,'(?s)__(.+?)__','$1')
      $s = [regex]::Replace($s,('(' + $eol + ')(?:[ \t]*' + $eol + '){3,}'), '$1$1')
      if ($protected.Count) {
        $s = [regex]::Replace($s,'\x00',{ $protected.Dequeue() })
      }
    }
    $s
  }
  return ($pieces -join '')
}
function Split-Options([string]$value) {
  $parts = [Collections.Generic.List[object]]::new()
  $body = [Text.StringBuilder]::new()
  $id = $null
  $preamble = ''
  foreach ($chunk in Markdown-Parts $value) {
    if ($chunk.Code) { [void]$body.Append($chunk.Text); continue }
    foreach ($line in [regex]::Matches($chunk.Text,'[^\r\n]*(?:\r\n|\r|\n|$)')) {
      if ($line.Value -cmatch '^ {0,3}##[ \t]+(Option\b[^\r\n]*)') {
        if ($null -eq $id) { $preamble = $body.ToString() }
        else { $parts.Add([pscustomobject]@{Id=$id;Body=$body.ToString()}) }
        $id = $Matches[1].Trim()
        [void]$body.Clear()
      } else { [void]$body.Append($line.Value) }
    }
  }
  if ($null -ne $id) { $parts.Add([pscustomobject]@{Id=$id;Body=$body.ToString()}) }
  if ($parts.Count -lt 2) { Invalid 'At least two option headings are required.' }
  $seen = [Collections.Generic.HashSet[string]]::new()
  foreach ($part in $parts) { if (!$seen.Add($part.Id)) { Invalid "Duplicate option id: $($part.Id)" } }
  [pscustomobject]@{Preamble=$preamble; Options=$parts.ToArray()}
}
function New-Assignment($source,$reference) {
  $aliases = @{}
  $rubricPath = Join-Path $assetDir "rubrics\$Mode.json"
  $rubric = [IO.File]::ReadAllText($rubricPath) | ConvertFrom-Json
  $criteria = @($rubric.criteria | Where-Object { $Mode -ne 'options' -or $reference -or $_.id -ne 'C5' })
  $hidden = 0
  $spec = ''
  if ($reference) {
    $spec = Hide-Author $reference.Text ([ref]$hidden) $aliases
    if ($Mode -notin 'review','options') { $spec = '' }
  }
  $views = [ordered]@{}
  $ids = @('input')
  $words = @([regex]::Matches($source.Text,'\S+').Count)
  if ($Mode -eq 'options') {
    $parsed = Split-Options $source.Text
    $ids = @($parsed.Options | ForEach-Object { $_.Id })
    $words = @($parsed.Options | ForEach-Object { [regex]::Matches($_.Body,'\S+').Count })
    $context = Normalize-Style (Hide-Author $parsed.Preamble ([ref]$hidden) $aliases)
    $bodies = @(foreach ($item in $parsed.Options) {
      $heading = Hide-Author $item.Id ([ref]$hidden) $aliases
      # Only the descriptive part of a heading belongs in the anonymous display.
      $description = $heading -creplace '^Option[ \t]+(?:(?:[A-Z]|[0-9]+)\b[ \t]*:?[ \t]*)?',''
      $body = Hide-Author $item.Body ([ref]$hidden) $aliases
      Normalize-Style (($description + "`n" + $body).TrimStart([char]10))
    })
    $indexes = @(0..($ids.Count-1))
    $rng = New-Object System.Random([int]($source.Seed % 2147483647))
    for ($i=$indexes.Count-1; $i -gt 0; $i--) {
      $j = $rng.Next(0,$i+1)
      $indexes[$i],$indexes[$j] = $indexes[$j],$indexes[$i]
    }
    foreach ($order in 'A','B') {
      if ($order -eq 'B') { [array]::Reverse($indexes) }
      $map = [ordered]@{}
      $inputParts = @($context; for ($i=0; $i -lt $indexes.Count; $i++) {
        $label = 'Option ' + ($i+1)
        $map[$label] = $indexes[$i]
        "## $label`n" + $bodies[$indexes[$i]]
      })
      $views[$order] = @{Map=$map; Input=($inputParts -join "`n")}
    }
  } else {
    $value = Hide-Author $source.Text ([ref]$hidden) $aliases
    if ($Mode -ne 'docs') { $value = Normalize-Style $value }
    $views['A'] = @{Map=@{input=0}; Input=$value}
  }
  $instructions = [IO.File]::ReadAllText((Join-Path $assetDir 'prompt-template.md'))
  $schemaText = [IO.File]::ReadAllText($schemaPath)
  foreach ($v in $views.Values) {
    $v.Prompt = @($instructions,"Mode: $Mode",'Active rubric:', (ConvertTo-Json -InputObject $criteria -Depth 6),
      'Response schema:', $schemaText,'Reference:', $spec,'Submission:', $v.Input) -join "`n"
  }
  [pscustomobject]@{Criteria=$criteria; Views=$views; Ids=$ids; Words=$words; Hidden=$hidden; Schema=($schemaText | ConvertFrom-Json)}
}
# Process and response handling
function Native-Args([string[]]$values) {
  # Windows argv escaping, including backslashes immediately before quotes or the closing quote.
  ($values | ForEach-Object {
    '"' + [regex]::Replace(([regex]::Replace($_,'(\\*)"','$1$1\"')),'(\\+)$','$1$1') + '"'
  }) -join ' '
}
function Test-ClaudeSeat($id) { $id -in 'opus','critic','fable' }
function Initialize-Backends {
  $script:codexFailure = $null
  $script:codexFlags = ''
  if ($JudgeCmd -or !@($panel | Where-Object { !(Test-ClaudeSeat $_) }).Count) { return }
  try {
    . (Join-Path $PSScriptRoot 'codex-acc-lib.ps1')
    $script:account = Get-CodexActiveAccount
    $script:accountDir = Resolve-CodexAccountHome -Name $account
    if ($account -cne 'main' -and ![IO.File]::Exists((Join-Path $accountDir 'auth.json'))) {
      throw "No login for account $account"
    }
    $native = Get-Command codex.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    $script:codexPrefix = @()
    if ($native) { $script:codexBin = $native.Source } else {
      # Launch the npm CLI entry point directly. cmd.exe would reinterpret path metacharacters.
      $shim = Get-Command codex.cmd -CommandType Application -ErrorAction Stop | Select-Object -First 1
      $entry = Join-Path (Split-Path $shim.Source) 'node_modules\@openai\codex\bin\codex.js'
      if (![IO.File]::Exists($entry)) { throw 'Cannot locate the Codex npm entry point.' }
      $script:codexBin = (Get-Command node.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
      $script:codexPrefix = @($entry)
    }
    # Windows PowerShell turns native stderr warnings into errors under Stop.
    # Let the exit status decide whether the help probe succeeded.
    $script:codexFlags = (& {
      $ErrorActionPreference = 'Continue'
      & $codexBin @codexPrefix exec --help 2>$null
    }) -join "`n"
    if ($LASTEXITCODE -ne 0) { throw "codex exec --help exited $LASTEXITCODE" }
  } catch { $script:codexFailure = $_.Exception.Message }
}
function Start-Attempt($task,$assignment) {
  $dir = $task.Dir
  [void][IO.Directory]::CreateDirectory($dir)
  $view = $assignment.Views[$task.Order]
  $promptPath = Join-Path $dir 'prompt.md'
  $stdin = Join-Path $dir 'stdin.txt'
  $prompt = $view.Prompt
  if ($task.Judge -eq 'critic') {
    $paragraph = 'You hold the critic seat. First look for failure modes, hidden costs and reasons the best-looking option is wrong. Score honestly on the rubric; do not invert or lower scores to disagree.'
    $prompt = "$paragraph`n`n$prompt"
  }
  Write-Utf8 $promptPath $prompt
  [IO.File]::Copy($promptPath,$stdin,$true)
  Write-Utf8 (Join-Path $dir 'input.md') $view.Input
  if ([IO.File]::Exists($task.Answer)) { [IO.File]::Delete($task.Answer) }
  $usesCodex = !$JudgeCmd -and !(Test-ClaudeSeat $task.Judge)
  $shim = $null
  if ($JudgeCmd) {
    $bin = (Get-Command powershell.exe -CommandType Application | Select-Object -First 1).Source
    $argv = @('-NoProfile','-File',$JudgeCmd,'-PromptFile',$promptPath,'-Judge',$task.Judge,'-Order',$task.Order,'-OutFile',$task.Answer)
  } elseif ($usesCodex) {
    if ($codexFailure) { throw $codexFailure }
    $bin = $codexBin
    $argv = $codexPrefix + @('exec','--json','--sandbox','read-only','-m',$JudgeModels[$task.Judge],'-c','model_reasoning_effort="high"')
    if ($codexFlags -match '(?m)^\s*--ephemeral\b') { $argv += '--ephemeral' }
    $argv += '--skip-git-repo-check'
    if ($codexFlags -match '(?m)^\s*--output-schema\b') { $argv += @('--output-schema',$schemaPath) }
    $argv += @('-o',$task.Answer,'-C',$dir,'-')
  } else {
    $command = Get-Command claude -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (!$command -or $command.Extension -notin '.exe','.cmd','.bat') { throw 'Cannot locate the Claude CLI.' }
    $bin = $command.Source
    if ($command.Extension -in '.cmd','.bat') {
      $shim = $bin
      $bin = Join-Path ([Environment]::SystemDirectory) 'cmd.exe'
    }
    $argv = @('-p','--model',$JudgeModels[$task.Judge],'--max-turns','1','--output-format','json')
  }
  $previous = $env:CODEX_HOME
  $arguments = Native-Args $argv
  try {
    if ($shim) {
      # Expand the resolved path once, inside quotes, even when PATH contains shell metacharacters.
      $previousShim = $env:JUDGE_COUNCIL_OPUS_SHIM
      $env:JUDGE_COUNCIL_OPUS_SHIM = $shim
      $arguments = '/d /v:off /s /c ""%JUDGE_COUNCIL_OPUS_SHIM%" ' + $arguments + '"'
    }
    if ($usesCodex) {
      if ($account -ceq 'main') { [Environment]::SetEnvironmentVariable('CODEX_HOME',$null,'Process') }
      else { $env:CODEX_HOME = $accountDir }
    }
    $task.Process = Start-Process -FilePath $bin -ArgumentList $arguments -WorkingDirectory $dir -WindowStyle Hidden -PassThru -RedirectStandardInput $stdin -RedirectStandardOutput $task.Stdout -RedirectStandardError (Join-Path $dir 'stderr.txt')
    $null = $task.Process.Handle
  } finally {
    if ($shim) { [Environment]::SetEnvironmentVariable('JUDGE_COUNCIL_OPUS_SHIM',$previousShim,'Process') }
    if ($usesCodex) { [Environment]::SetEnvironmentVariable('CODEX_HOME',$previous,'Process') }
  }
}
function First-Object([string]$stdout,$schema) {
  $depth = 0
  $quoted = $false
  $escaped = $false
  for ($i=0; $i -lt $stdout.Length; $i++) {
    if ($depth -eq 0) {
      $start = $stdout.IndexOf('{',$i)
      if ($start -lt 0) { break }
      $i = $start
      $depth = 1
      continue
    }
    $ch = $stdout[$i]
    if ($quoted) {
      if ($escaped) { $escaped = $false }
      elseif ($ch -eq '\') { $escaped = $true }
      elseif ($ch -eq '"') { $quoted = $false }
    } elseif ($ch -eq '"') { $quoted = $true }
    elseif ($ch -eq '{') { $depth++ }
    elseif ($ch -eq '}') {
      $depth--
      if ($depth -eq 0) {
        $json = $stdout.Substring($start,$i-$start+1)
        try { $data = Read-SchemaObject $json $schema }
        catch { continue } # Balanced status messages can precede the judge answer.
        return [pscustomobject]@{Json=$json; Data=$data}
      }
    }
  }
  throw 'No schema-valid JSON object in stdout.'
}
function Assert-Schema($value,$rule,[string]$location) {
  switch ($rule.type) {
    object {
      if ($value -isnot [pscustomobject]) { throw "Expected object at $location" }
      $names = @($value.PSObject.Properties | ForEach-Object { $_.Name })
      foreach ($key in $rule.required) {
        if ($names -cnotcontains $key) { throw "Missing $location.$key" }
      }
      foreach ($name in $names) {
        if ($rule.properties.PSObject.Properties.Name -cnotcontains $name) { throw "Unexpected field at $location" }
        Assert-Schema $value.$name $rule.properties.$name "$location.$name"
      }
    }
    array {
      if ($value -isnot [array]) { throw "Expected array at $location" }
      foreach ($item in $value) { Assert-Schema $item $rule.items "$location[]" }
    }
    string {
      if ($value -isnot [string]) { throw "Expected string at $location" }
      if ($rule.PSObject.Properties['enum'] -and $rule.enum -cnotcontains $value) { throw "Invalid enum at $location" }
    }
    integer {
      if (($value -isnot [int] -and $value -isnot [long]) -or $value -lt $rule.minimum -or $value -gt $rule.maximum) { throw "Invalid integer at $location" }
    }
    default { throw "Unsupported schema type at $location" }
  }
}
function Read-JsonObject([string]$json) {
  if (!$json.StartsWith('{')) { throw 'Expected a JSON object.' }
  try {
    # ConvertFrom-Json on Windows PowerShell also accepts JavaScript object literals.
    # Check JSON syntax before mapping the object into the rubric's score grid.
    if ($PSVersionTable.PSEdition -eq 'Desktop') {
      $null = [Windows.Data.Json.JsonObject,Windows.Data.Json,ContentType=WindowsRuntime]::Parse($json)
    } else {
      [Text.Json.JsonDocument]::Parse($json).Dispose()
    }
    return (ConvertFrom-Json -InputObject $json -ErrorAction Stop)
  }
  catch { throw 'Malformed JSON answer.' }
}
function Read-SchemaObject([string]$json,$schema) {
  $data = Read-JsonObject $json
  Assert-Schema $data $schema 'answer'
  return $data
}
function Read-Answer($task,$assignment) {
  if (!$JudgeCmd -and (Test-ClaudeSeat $task.Judge)) {
    $envelope = Read-JsonObject ([IO.File]::ReadAllText($task.Stdout).Trim())
    if ($envelope.result -isnot [string]) { throw 'Expected a string result in the Claude response.' }
    $candidate = First-Object $envelope.result $assignment.Schema
    Write-Utf8 $task.Answer $candidate.Json
    $data = $candidate.Data
  } else {
    if (![IO.File]::Exists($task.Answer)) { throw 'Missing answer file.' }
    $json = [IO.File]::ReadAllText($task.Answer).Trim() -replace '(?is)\A```(?:json)?\s*(.*?)\s*```\z','$1'
    $data = Read-SchemaObject $json $assignment.Schema
  }
  $cells = @{}
  $map = $assignment.Views[$task.Order].Map
  foreach ($s in $data.scores) {
    if ($assignment.Criteria.id -cnotcontains $s.criterion -or $map.Keys -cnotcontains $s.option) { throw 'Unknown criterion or option label.' }
    $key = "$($map[$s.option])/$($s.criterion)"
    if ($cells.ContainsKey($key)) { throw "Duplicate score for $key" }
    $cells[$key] = $s
  }
  if ($cells.Count -ne $map.Count * $assignment.Criteria.Count) { throw 'Incomplete score grid.' }
  if ($Mode -eq 'options') {
    $labels = [regex]::new('\bOption (\d+)\b','IgnoreCase,CultureInvariant')
    $resolveLabel = [Text.RegularExpressions.MatchEvaluator]{
      param($label)
      $key = 'Option ' + $label.Groups[1].Value
      if ($map.Contains($key)) { return $assignment.Ids[$map[$key]] }
      return $label.Value
    }
    foreach ($item in $data.improvements) {
      foreach ($field in 'target','change','why') {
        $item.$field = $labels.Replace($item.$field,$resolveLabel)
      }
    }
    for ($i=0; $i -lt $data.blockers.Count; $i++) {
      $data.blockers[$i] = $labels.Replace($data.blockers[$i],$resolveLabel)
    }
  }
  [pscustomobject]@{Cells=$cells; Blockers=$data.blockers; Improvements=$data.improvements}
}
function New-TokenTotal { [ordered]@{input=0L; cached=0L; output=0L} }
function Add-TokenUsage($total,$usage) {
  foreach ($field in 'input','cached','output') { $total[$field] += $usage[$field] }
}
function Read-TokenCount($usage,[string]$field) {
  if ($usage -isnot [pscustomobject]) { throw 'Expected a usage object.' }
  $value = $usage.$field
  if (($value -isnot [int] -and $value -isnot [long]) -or $value -lt 0) { throw 'Invalid token count.' }
  return [long]$value
}
function Read-AttemptUsage($task) {
  # A malformed or incomplete usage record makes the seat total unknown. It
  # has no bearing on whether a separately validated score should be retained.
  try {
    $total = New-TokenTotal
    if (Test-ClaudeSeat $task.Judge) {
      $usage = (Read-JsonObject ([IO.File]::ReadAllText($task.Stdout).Trim())).usage
      $total.cached = Read-TokenCount $usage 'cache_read_input_tokens'
      $total.input = (Read-TokenCount $usage 'input_tokens') + (Read-TokenCount $usage 'cache_creation_input_tokens') + $total.cached
      $total.output = Read-TokenCount $usage 'output_tokens'
    } else {
      $found = $false
      $reader = [IO.File]::OpenText($task.Stdout)
      try {
        while ($null -ne ($line = $reader.ReadLine())) {
          if ([string]::IsNullOrWhiteSpace($line)) { continue }
          $event = Read-JsonObject $line.Trim()
          if (!$event.PSObject.Properties['type'] -or $event.type -cne 'turn.completed') { continue }
          $usage = $event.usage
          $inputCount = Read-TokenCount $usage 'input_tokens'
          $cached = Read-TokenCount $usage 'cached_input_tokens'
          if ($cached -gt $inputCount) { return $null }
          $total.input += $inputCount
          $total.cached += $cached
          $total.output += Read-TokenCount $usage 'output_tokens'
          $found = $true
        }
      } finally { $reader.Dispose() }
      if (!$found) { return $null }
    }
    return $total
  } catch { return $null }
}
function Invoke-Panel($assignment,$root) {
  $judgeTokens = [ordered]@{}
  foreach ($id in $panel) { $judgeTokens[$id] = New-TokenTotal }
  $tasks = @(foreach ($id in $panel) {
    foreach ($order in $assignment.Views.Keys) {
      $dir = Join-Path $root "$id-$order"
      [pscustomobject]@{Judge=$id; Order=$order; Dir=$dir; Process=$null; Answer=(Join-Path $dir 'answer.json'); Stdout=(Join-Path $dir 'stdout.txt'); Result=$null; Failure=$null}
    }
  })
  try {
    $pending = $tasks
    for ($round=1; $round -le 2 -and $pending.Count; $round++) {
      foreach ($t in $pending) {
        try { Start-Attempt $t $assignment } catch { $t.Failure = $_.Exception.Message }
      }
      foreach ($t in $pending) {
        if ($null -eq $t.Process) { continue }
        try {
          $t.Process.WaitForExit()
          $usage = Read-AttemptUsage $t
          if ($null -eq $usage) { $judgeTokens[$t.Judge] = $null }
          elseif ($null -ne $judgeTokens[$t.Judge]) { Add-TokenUsage $judgeTokens[$t.Judge] $usage }
          if ($t.Process.ExitCode -ne 0) {
            $errText = [IO.File]::ReadAllText((Join-Path $t.Dir 'stderr.txt'))
            # Report recognizable infrastructure causes without copying arbitrary CLI logs.
            $cause = [regex]::Match($errText,'(?im)^.*?(could not find home directory|access is denied|permission denied|authentication required|not logged in|connection refused|network is unreachable|failed to connect)\b')
            $detail = if ($cause.Success) { ' (' + $cause.Groups[1].Value + ')' } else { '' }
            throw "process exit $($t.Process.ExitCode)$detail"
          }
          $t.Result = Read-Answer $t $assignment
          $t.Failure = $null
        } catch { $t.Failure = $_.Exception.Message }
        finally { $t.Process.Dispose(); $t.Process = $null }
      }
      $pending = @($pending | Where-Object { $null -eq $_.Result })
    }
  } finally {
    foreach ($t in $tasks) {
      if ($null -ne $t.Process) { $t.Process.WaitForExit(); $t.Process.Dispose() }
    }
  }
  $bad = @($tasks | Where-Object Failure)
  $dropped = @($bad | ForEach-Object { "$($_.Judge)-$($_.Order): $($_.Failure)" })
  $valid = @($panel | Where-Object { $bad.Count -eq 0 -or $_ -notin @($bad | ForEach-Object Judge) })
  if ($valid.Count -lt 2) { throw [Data.DataException]::new("Fewer than two valid judges. Dropped: $($dropped -join ', ')") }
  foreach ($task in $bad) { $judgeTokens[$task.Judge] = $null }
  $tokens = New-TokenTotal
  foreach ($usage in $judgeTokens.Values) {
    if ($null -eq $usage) { $tokens = $null; break }
    Add-TokenUsage $tokens $usage
  }
  [pscustomobject]@{Judges=$valid; Dropped=$dropped; Tasks=@($tasks | Where-Object { $_.Judge -in $valid }); JudgeTokens=$judgeTokens; Tokens=$tokens}
}
# Scoring and reporting
function Change-Tokens([string]$change) {
  $tokens = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
  foreach ($token in ($change.ToLowerInvariant() -split '\W+')) { if ($token) { [void]$tokens.Add($token) } }
  return ,$tokens
}
function Merge-Improvements($results) {
  $clusters = [Collections.Generic.List[object]]::new()
  $impact = @{high=0;medium=1;low=2}
  foreach ($t in ($results.Tasks | Sort-Object Judge,Order)) {
    foreach ($item in $t.Result.Improvements) {
      $target = ($item.target.ToLowerInvariant() -replace '[\s\p{Pd}:;,.]+',' ').Trim()
      $tokens = Change-Tokens $item.change
      $match = $null
      foreach ($cluster in $clusters) {
        if ($cluster.Target -cne $target) { continue }
        $intersection = 0
        foreach ($token in $tokens) { if ($cluster.Tokens.Contains($token)) { $intersection++ } }
        $union = $tokens.Count + $cluster.Tokens.Count - $intersection
        if (!$union -or ($intersection / $union) -ge 0.6) { $match = $cluster; break }
      }
      if ($null -eq $match) {
        $match = [pscustomobject]@{First=$item; Target=$target; Tokens=$tokens; Rank=$impact[$item.impact]; Judges=@{}; Index=$clusters.Count}
        $clusters.Add($match)
      }
      $match.Judges[$t.Judge] = $true
      $match.Rank = [math]::Min($match.Rank,$impact[$item.impact])
    }
  }
  $clusters | Sort-Object Rank,@{Expression={$_.Judges.Count};Descending=$true},Index | Select-Object -First 10
}
function Get-Scores($assignment,$results) {
  $discarded = 0
  $options = @(for ($i=0; $i -lt $assignment.Ids.Count; $i++) {
    $cells = @(foreach ($criterion in $assignment.Criteria) {
      $key = "$i/$($criterion.id)"
      $byJudge = [ordered]@{}
      $quotes = [ordered]@{}
      $unstable = @()
      $values = @(foreach ($id in $results.Judges) {
        $retained = @(foreach ($t in $results.Tasks) {
          if ($t.Judge -ne $id) { continue }
          $s = $t.Result.Cells[$key]
          if ([string]::IsNullOrWhiteSpace($s.evidence)) { $discarded++; continue }
          if (!$quotes.Contains($id)) { $quotes[$id] = $s.evidence }
          $s.score
        })
        $byJudge[$id] = $null
        if ($retained.Count -eq 2 -and [math]::Abs($retained[0]-$retained[1]) -ge 2) {
          $unstable += $id
        } elseif ($retained.Count) {
          $byJudge[$id] = ($retained | Measure-Object -Average).Average
          $byJudge[$id]
        }
      })
      $median = $null
      $insufficient = $values.Count -lt 2
      $disputed = $insufficient
      if (!$insufficient) {
        $sorted = @($values | Sort-Object)
        $lo = [int][math]::Floor(($sorted.Count-1)/2)
        $hi = [int][math]::Floor($sorted.Count/2)
        $median = ($sorted[$lo]+$sorted[$hi])/2
        $disputed = $sorted[-1]-$sorted[0] -ge 2
      }
      [pscustomobject]@{Id=$criterion.id; Weight=$criterion.weight; Median=$median; Judges=$byJudge; Quotes=$quotes; Unstable=$unstable; Disputed=$disputed; Insufficient=$insufficient}
    })
    $weight = 0
    $sum = 0.0
    foreach ($cell in $cells) {
      $sum += [double]$cell.Median * $cell.Weight
      $weight += $cell.Weight
    }
    [pscustomobject]@{Id=$assignment.Ids[$i]; Index=$i; Cells=$cells; Sum=$sum; Weight=$weight; Mean=$sum/$weight; Total=$sum/$weight/3*100; Words=$assignment.Words[$i]}
  })
  $ranked = @($options | Sort-Object @{Expression='Mean';Descending=$true},Index)
  $top = $ranked[0]
  $blockers = @(foreach ($t in $results.Tasks) { foreach ($b in $t.Result.Blockers) { "$($t.Judge)-$($t.Order): $b" } })
  $risk = $false
  if ($Mode -eq 'options') {
    $margin = ($top.Sum - $ranked[1].Sum) / $top.Weight
    $risk = $margin -lt 1 -and !@($ranked | Select-Object -Skip 1 | Where-Object { $_.Words -ge $top.Words }).Count
    $conflict = @($top.Cells + $ranked[1].Cells | Where-Object Disputed).Count
    $decision = if ($margin -ge 0.5 -and !$conflict -and !$risk) { $top.Id } else { 'NO-CONSENSUS' }
  } elseif ($Mode -eq 'review') {
    $decision = if ($blockers.Count -or @($top.Cells | Where-Object { $null -ne $_.Median -and $_.Median -le 1 }).Count) { 'FAIL' }
      elseif (@($top.Cells | Where-Object Disputed).Count) { 'NEEDS-LINE' } else { 'PASS' }
  } else {
    $decision = if (@($top.Cells | Where-Object { $_.Disputed -or $_.Median -lt 2 }).Count) { 'IMPROVE' }
      elseif ($Mode -eq 'docs') { 'GOOD' } else { 'READY' }
  }
  [pscustomobject]@{Decision=$decision; Ranked=$ranked; Total=$top.Total; Risk=$risk; Discarded=$discarded; Blockers=$blockers}
}
function Show-Number($number,[string]$format='0.##') {
  if ($null -eq $number) { return '-' }
  ([double]$number).ToString($format,$invariant)
}
function Format-Field([string]$Value) { $Value.Replace('|','/') }
function New-Report($assignment,$results,$scores,$state) {
  $seatAliases = [ordered]@{}
  foreach ($id in $panel) { $seatAliases[$id] = 'Name' + ($seatAliases.Count + 1) }
  $legend = foreach ($id in $panel) { "$($seatAliases[$id])=$id" }
  $labels = foreach ($id in $results.Judges) { $seatAliases[$id] }
  $status = 'UNCALIBRATED'
  $display = $scores.Decision + ' (advisory, Line decides)'
  if ($state.Calibrated) { $status = 'CALIBRATED'; $display = $scores.Decision }
  "COUNCIL $Mode | $(Format-Field $display) | $(Show-Number $scores.Total '0.0')/100 | judges: $($labels -join ',') | $status"
  if ($state.Spot) { 'SPOT-CHECK: Line reviews this decision' }
  "seat aliases: $($legend -join ', ')"
  '## Improvements'
  $items = @(Merge-Improvements $results)
  if (!$items.Count) { 'None' }
  foreach ($item in $items) {
    $first = $item.First
    "- $(@('high','medium','low')[$item.Rank]) | $($item.Judges.Count)/$($results.Judges.Count) judges | $(Format-Field $first.target.Trim()) | $(Format-Field $first.change) | $(Format-Field $first.why)"
  }
  '## Scores'
  $header = @('Criterion'; foreach ($o in $scores.Ranked) {
    $optionName = Format-Field $o.Id
    "$optionName median"; foreach ($label in $labels) { "$optionName $label" }; "$optionName flags"
  })
  $header -join ' | '
  for ($i=0; $i -lt $assignment.Criteria.Count; $i++) {
    $row = @($assignment.Criteria[$i].id; foreach ($o in $scores.Ranked) {
      $cell = $o.Cells[$i]
      Show-Number $cell.Median
      foreach ($id in $results.Judges) { Show-Number $cell.Judges[$id] }
      $flags = @(
        if ($cell.Disputed) { 'disputed' }
        if ($cell.Insufficient) { 'insufficient' }
        if ($cell.Unstable.Count) { "position-unstable($($cell.Unstable -join ','))" }
      )
      if ($flags.Count) { $flags -join ', ' } else { '-' }
    })
    $row -join ' | '
  }
  if ($Mode -eq 'options') { foreach ($o in $scores.Ranked) { "Total | $(Format-Field $o.Id) | $(Show-Number $o.Total '0.0')/100" } }
  '## Bias checks'
  foreach ($o in $scores.Ranked) {
    "word count | $(Format-Field $o.Id) | $($o.Words)"
    foreach ($cell in $o.Cells) {
      foreach ($id in $cell.Unstable) { "position-unstable: $($o.Id) $($cell.Id) $id" }
    }
  }
  if ($Mode -eq 'options') {
    foreach ($order in $assignment.Views.Keys) {
      $v = $assignment.Views[$order]
      $mapping = foreach ($label in $v.Map.Keys) { "$label = $(Format-Field $assignment.Ids[$v.Map[$label]])" }
      "order $order | $($mapping -join ', ')"
    }
  }
  "verbosity-risk: $($scores.Risk.ToString().ToLowerInvariant())"
  "removed author judge: $(if ($removed) {$removed} else {'none'})"
  "anonymized: $($assignment.Hidden)"
  "discarded-evidence: $($scores.Discarded)"
  "dropped judges: $(if ($results.Dropped.Count) {$results.Dropped -join ', '} else {'none'})"
  '## Blockers'
  if ($scores.Blockers.Count) { $scores.Blockers } else { 'None' }
  '## Evidence'
  foreach ($o in $scores.Ranked) {
    $optionName = Format-Field $o.Id
    foreach ($cell in $o.Cells) {
      foreach ($id in $results.Judges) {
        $quote = $cell.Quotes[$id]
        if (!$quote) { $quote = '[no retained evidence]' }
        "$optionName | $($cell.Id) | $id | $(Format-Field $quote)"
      }
    }
  }
}
# State and public commands
function With-State([scriptblock]$work) {
  $mutex = [Threading.Mutex]::new($false,'Global\judge-council-state')
  $owned = $false
  try {
    try { $owned = $mutex.WaitOne() } catch [Threading.AbandonedMutexException] { $owned = $true }
    [void][IO.Directory]::CreateDirectory($stateDir)
    & $work
  } finally {
    if ($owned) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
  }
}
function State-Lines($path) {
  if ([IO.File]::Exists($path)) { [IO.File]::ReadAllLines($path,$utf8) }
}
function Read-Records($path) {
  foreach ($line in State-Lines $path) { if ($line.Trim()) { ConvertFrom-Json -InputObject $line } }
}
function Add-Line($path,[string]$line) {
  $prefix = ''
  if ([IO.File]::Exists($path)) {
    $stream = [IO.File]::OpenRead($path)
    try {
      if ($stream.Length) {
        [void]$stream.Seek(-1,'End')
        if ($stream.ReadByte() -ne 10) { $prefix = "`n" }
      }
    } finally { $stream.Dispose() }
  }
  [IO.File]::AppendAllText($path, $prefix + $line + "`n", $utf8)
}
function Utc-Stamp { [datetime]::UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'",[Globalization.CultureInfo]::InvariantCulture) }
function Test-Calibration([string[]]$lines,[string]$kind,[datetimeoffset]$now) {
  $culture = [Globalization.CultureInfo]::InvariantCulture
  for ($i=$lines.Count-1; $i -ge 0; $i--) {
    $f = $lines[$i].Split('|')
    if ($f.Count -ne 7 -or $f[0] -cne 'calib' -or $f[2] -cne $kind -or $f[3] -notmatch '^[a-z0-9-]+(,[a-z0-9-]+)*$') { continue }
    $stamp = [datetimeoffset]::MinValue
    if ($f[1] -notmatch '^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?(?:Z|\+00:00)$' -or ![datetimeoffset]::TryParse($f[1],$culture,'AssumeUniversal',[ref]$stamp)) { continue }
    $n = 0
    if (![int]::TryParse($f[4],[ref]$n) -or $n -lt 0) { continue }
    $agreement = 0.0
    if (!($n -eq 0 -and $f[5] -ceq 'na') -and
        (![double]::TryParse($f[5],'Float',$culture,[ref]$agreement) -or !($agreement -ge 0 -and $agreement -le 1))) { continue }
    if ($f[6] -ceq 'na') { return $false }
    $kappa = 0.0
    if (![double]::TryParse($f[6],'Float',$culture,[ref]$kappa) -or !($kappa -ge -1 -and $kappa -le 1) -or $n -lt 4) { continue }
    $age = $now - $stamp
    return $age.TotalSeconds -ge 0 -and $age -le [timespan]::FromDays(14) -and $kappa -ge 0.6
  }
  return $false
}
function Invoke-Decision($source,$reference,[switch]$Record) {
  $assignment = New-Assignment $source $reference
  $base = [IO.Path]::GetFullPath((Join-Path ([IO.Path]::GetTempPath()) 'judge-council'))
  [void][IO.Directory]::CreateDirectory($base)
  do {
    $runId = [datetime]::UtcNow.ToString('yyyyMMdd-HHmmss-') + [guid]::NewGuid().ToString('N').Substring(0,4)
    $root = Join-Path $base $runId
    try { $null = New-Item -Path $root -ItemType Directory; break }
    catch [IO.IOException] { if (![IO.Directory]::Exists($root)) { throw } }
  } while ($true)
  try {
    $results = Invoke-Panel $assignment $root
    $scores = Get-Scores $assignment $results
    if ($Record) {
      With-State {
        $history = @(Read-Records $runFile)
        while (@($history | Where-Object runId -eq $runId).Count) {
          $runId = [datetime]::UtcNow.ToString('yyyyMMdd-HHmmss-') + [guid]::NewGuid().ToString('N').Substring(0,4)
        }
        $now = Utc-Stamp
        $calibrated = Test-Calibration @(State-Lines $logFile) $Mode ([datetimeoffset]::Parse($now,$invariant))
        $state = @{Calibrated=$calibrated; Spot=((@($history | Where-Object mode -eq $Mode).Count + 1) % 10 -eq 0)}
        $report = (@(New-Report $assignment $results $scores $state) -join [Environment]::NewLine) + [Environment]::NewLine
        if ($OutFile) { Write-Utf8 $OutFile $report }
        $row = [ordered]@{runId=$runId; utc=$now; mode=$Mode; tier=$Tier; inputFile=$source.Path;
          specFile=$(if ($reference) {$reference.Path}); inputSha256=$source.Hash; specSha256=$(if ($reference) {$reference.Hash});
          judges=$results.Judges; judgeTokens=$results.JudgeTokens; tokens=$results.Tokens;
          decision=$scores.Decision; total=$scores.Total; calibrated=$calibrated}
        if ($Mode -eq 'options') { $row.optionIds = $assignment.Ids }
        Add-Line $runFile (ConvertTo-Json $row -Depth 4 -Compress)
        [Console]::OutputEncoding = $utf8
        [Console]::Write($report)
      }
    }
    return $scores.Decision
  } finally {
    if (!$KeepTemp -and [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($root)) -eq $base -and
        [IO.Path]::GetFileName($root) -match '^\d{8}-\d{6}-[a-f0-9]{4}$') {
      Remove-Item -LiteralPath $root -Recurse -Force
    }
  }
}
function Save-Override {
  if (!$Verdict -or @($Verdict,$Note) -match '[|\r\n\x0B\x0C\u0085\u2028\u2029]') { Invalid 'Invalid override verdict or note.' }
  With-State {
    $run = Read-Records $runFile | Where-Object runId -ceq $Override | Select-Object -Last 1
    if (!$run) { Invalid "Unknown runId: $Override" }
    $allowed = switch ($run.mode) {
      packet { 'READY','IMPROVE' }
      review { 'PASS','FAIL','NEEDS-LINE' }
      docs { 'GOOD','IMPROVE' }
      options {
        'NO-CONSENSUS'
        if ($run.PSObject.Properties['optionIds']) { $run.optionIds }
        elseif ($Verdict -cne 'NO-CONSENSUS') {
          # Older rows lack the option list. Only their hash-matched source can supply it.
          $src = Read-Source $run.inputFile
          if ($src.Hash -ne $run.inputSha256) { Invalid 'Cannot resolve an option id against a changed input.' }
          (Split-Options $src.Text).Options.Id
        }
      }
    }
    if ($allowed -cnotcontains $Verdict) { Invalid "Unknown verdict for $($run.mode): $Verdict" }
    $id = "a-$Override"
    $old = $run.decision
    $lines = @(foreach ($anchor in Read-Records $anchorFile) {
      if ($anchor.id -ceq $id) { $old = $anchor.expected }
      else { ConvertTo-Json $anchor -Compress }
    })
    $entry = [ordered]@{id=$id;mode=$run.mode;inputFile=$run.inputFile;specFile=$run.specFile;
      inputSha256=$run.inputSha256;specSha256=$run.specSha256;expected=$Verdict;source='override';note=$Note}
    $lines += ConvertTo-Json $entry -Compress
    $tmp = Join-Path $stateDir ([guid]::NewGuid().ToString('N') + '.tmp')
    try {
      Write-Utf8 $tmp (($lines -join "`n") + "`n")
      if ([IO.File]::Exists($anchorFile)) {
        [IO.File]::Replace($tmp,$anchorFile,[System.Management.Automation.Language.NullString]::Value)
      } else { [IO.File]::Move($tmp,$anchorFile) }
    } finally { if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) } }
    $oldField = Format-Field $old
    Add-Line $logFile "override|$(Utc-Stamp)|$Override|$oldField|$Verdict|$Note"
    "Override $Override | $oldField -> $Verdict"
  }
}
function Invoke-Calibration {
  $readAnchorLines = {
    Read-Records $anchorFile | Where-Object mode -eq $Mode | ForEach-Object { ConvertTo-Json $_ -Compress }
  }
  $anchorLines = @(With-State $readAnchorLines)
  if (!$anchorLines.Count) { Invalid "No anchors for $Mode." }
  $snapshot = $anchorLines -join "`n"
  $expected = [hashtable]::new([StringComparer]::Ordinal)
  $actual = [hashtable]::new([StringComparer]::Ordinal)
  $n = 0
  $matched = 0
  $stale = 0
  $excluded = 0
  foreach ($line in $anchorLines) {
    $anchor = ConvertFrom-Json -InputObject $line
    $reference = $null
    $source = Read-Source $anchor.inputFile $anchor.inputSha256
    if ($anchor.specFile) { $reference = Read-Source $anchor.specFile $anchor.specSha256 }
    if (!$source -or ($anchor.specFile -and !$reference)) {
      $stale++; Write-Output "stale anchor $($anchor.id)"; continue
    }
    try { $label = Invoke-Decision $source $reference }
    catch [Data.DataException] { $excluded++; Write-Output "excluded $($anchor.id): $($_.Exception.Message)"; continue }
    $expected[$anchor.expected]++
    $actual[$label]++
    if ($anchor.expected -ceq $label) { $matched++ }
    $n++
  }
  $agreement = 'na'
  $kappa = 'na'
  if ($n) {
    $agreement = ([double]$matched / $n).ToString('R',$invariant)
    $pairs = 0.0
    foreach ($key in $expected.Keys) { $pairs += $expected[$key] * $actual[$key] }
    $den = [double]$n * $n - $pairs
    if ($n -ge 4 -and $den -ne 0) { $kappa = (([double]$matched * $n - $pairs)/$den).ToString('R',$invariant) }
  }
  # Judges run outside the mutex. Recheck the scored records while holding the append lock.
  $published = With-State {
    $current = (& $readAnchorLines) -join "`n"
    if (![string]::Equals($snapshot,$current,'Ordinal')) { return $false }
    Add-Line $logFile "calib|$(Utc-Stamp)|$Mode|$($panel -join ',')|$n|$agreement|$kappa"
    return $true
  }
  if (!$published) {
    [Console]::Error.WriteLine('Calibration aborted: anchors changed during scoring')
    exit 1
  }
  "Calibration $Mode | scored $n | stale $stale | excluded $excluded | agreement $agreement | kappa $kappa"
}
function Assert-Params([string[]]$allowed) {
  foreach ($key in $bound.Keys) { if ($key -notin $allowed) { Invalid "Unexpected parameter: -$key" } }
}
try {
  $arguments = $args
  if (!$MyInvocation.ScriptName -and $MyInvocation.InvocationName -eq $PSCommandPath) {
    # The -File host drops a terminal '-OutFile:' from the script arguments.
    if ([Environment]::GetCommandLineArgs()[-1] -eq '-OutFile:' -and (!$args.Count -or $args[-1] -ne '-OutFile:')) {
      $arguments = @($args) + '-OutFile:'
    }
  }
  Read-Arguments $arguments
  if ($bound.ContainsKey('JudgeCmd') -and [string]::IsNullOrWhiteSpace($JudgeCmd)) { Invalid 'Invalid: -JudgeCmd is empty' }
  if ($bound.ContainsKey('OutFile') -and [string]::IsNullOrWhiteSpace($OutFile)) { Invalid 'Invalid: -OutFile is empty' }
  if ($bound.ContainsKey('Seats')) {
    if ($Seats -notin '3','5') { Invalid 'Seats must be 3 or 5.' }
    if ($bound.ContainsKey('Judges') -or $bound.ContainsKey('Override') -or $Calibrate) { Invalid 'Seats cannot be combined with Judges, Override or Calibrate.' }
  }
  if ($bound.ContainsKey('Override')) {
    Assert-Params @('Override','Verdict','Note')
    Save-Override
    exit 0
  }
  if ($Calibrate) { Assert-Params @('Calibrate','Mode','Judges','JudgeCmd') }
  else { Assert-Params @('Mode','InputFile','SpecFile','Judges','Seats','AuthorModel','Tier','OutFile','JudgeCmd','KeepTemp') }
  if ($Mode -notin 'packet','options','review','docs') { Invalid 'Mode must be packet, options, review or docs.' }
  $Mode = $Mode.ToLowerInvariant()
  if ($Tier -notin 'Standard','Important','Critical') { Invalid "Unknown tier: $Tier" }
  $Tier = $invariant.TextInfo.ToTitleCase($Tier.ToLowerInvariant())
  if ($bound.ContainsKey('Seats')) {
    $Judges = 'astra,sol,opus'
    if ($Seats -eq '5') { $Judges += ',critic,fable' }
  } elseif (!$Calibrate -and !$bound.ContainsKey('Judges') -and $Tier -in 'Important','Critical') { $Judges += ',opus' }
  $panel = @()
  foreach ($word in $Judges.Split(',')) {
    $id = $word.Trim().ToLowerInvariant()
    if (!$JudgeModels.ContainsKey($id)) { Invalid "Unknown judge: $id" }
    if ($id -notin $panel) { $panel += $id }
  }
  $removed = $null
  if ($AuthorModel) {
    $model = if ($JudgeModels.ContainsKey($AuthorModel)) { $JudgeModels[$AuthorModel] } else { $AuthorModel }
    $family = Get-ModelFamily $model
    $knownFamilies = @($JudgeModels.Values | ForEach-Object { Get-ModelFamily $_ })
    if ($family -notin $knownFamilies -or ($model -notin $JudgeModels.Values -and
        $model -notmatch '^(?:claude-[a-z]+(?:-.+)?|[a-z]+-[0-9][\w.\[\]-]*|gpt-[0-9][0-9.]*-[a-z]+)$')) {
      Invalid "Unknown author model: $AuthorModel"
    }
    $excluded = @($panel | Where-Object { (Get-ModelFamily $JudgeModels[$_]) -eq $family })
    $removed = $excluded -join ','
    $panel = @($panel | Where-Object { $_ -notin $excluded })
  }
  if ($panel.Count -lt 2) { Invalid "At least two distinct judges required. Removed author judge: $removed" }
  if ($JudgeCmd) { $JudgeCmd = Full-Path $JudgeCmd }
  if ($OutFile) { $OutFile = Full-Path $OutFile }
  if ($PSVersionTable.PSVersion.Major -le 5) {
    $processPath = [Environment]::GetEnvironmentVariable('Path','Process')
    [Environment]::SetEnvironmentVariable('PATH',$null,'Process')
    [Environment]::SetEnvironmentVariable('Path',$processPath,'Process')
  }
  if ($Calibrate) { Initialize-Backends; Invoke-Calibration; exit 0 }
  $source = Read-Source $InputFile
  $reference = $null
  if ($SpecFile -or $Mode -eq 'review') { $reference = Read-Source $SpecFile }
  if ($OutFile -and ($OutFile -eq $source.Path -or ($reference -and $OutFile -eq $reference.Path) -or $OutFile -in $runFile,$anchorFile,$logFile)) {
    Invalid 'Report path overlaps an input or state file.'
  }
  Initialize-Backends
  $label = Invoke-Decision $source $reference -Record
  if ($label -cin 'IMPROVE','FAIL','NO-CONSENSUS','NEEDS-LINE') { exit 2 }
  exit 0
} catch [ArgumentException] {
  [Console]::Error.WriteLine($_.Exception.Message)
  if ($_.Exception.ParamName -eq 'council') { exit 4 }
  exit 1
} catch [Data.DataException] {
  [Console]::Error.WriteLine($_.Exception.Message)
  exit 3
} catch {
  [Console]::Error.WriteLine($_.Exception.Message + ' at line ' + $_.InvocationInfo.ScriptLineNumber)
  exit 1
}
