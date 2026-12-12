param([string]$PromptFile, [string]$Judge, [string]$Order, [string]$OutFile)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# Intent: exercise Line's public commands with independent, deterministic judge processes.
# Status: offline fixtures. Next: host smoke with both model backends. Blockers: none locally.
# Confidence: decisions, retry isolation and persisted state are checked at the process boundary.
# 2026-12-04: Exercise seat selection, CLI envelopes, prompt bytes and per-attempt usage offline.
$utf8 = New-Object Text.UTF8Encoding($false)
function Put($path, $value) { [IO.File]::WriteAllText($path, $value, $utf8) }
if ($PromptFile) {
  $dir = $env:JC_TEST_CASE
  $fixture = $env:JC_TEST_NAME
  $prompt = [IO.File]::ReadAllText($PromptFile)
  if ($fixture -eq 'Docs') {
    $reader = [IO.StreamReader]::new([Console]::OpenStandardInput(),$utf8)
    try { Put (Join-Path $dir "$Judge-$Order.stdin") $reader.ReadToEnd() } finally { $reader.Dispose() }
  }
  $mark = Join-Path $dir "$Judge-$Order.started"
  $retry = [IO.File]::Exists($mark)
  [IO.File]::AppendAllText($mark, "started`n", $utf8)
  Put (Join-Path $dir "$Judge-$Order.prompt") $prompt
  if ($fixture -eq 'AnchorRace' -and $Judge -eq 'astra' -and !$retry -and $env:JC_TEST_ANCHOR_FILE) {
    $anchor = [IO.File]::ReadAllText($env:JC_TEST_ANCHOR_FILE) | ConvertFrom-Json
    $anchor.expected = 'IMPROVE'
    Put $env:JC_TEST_ANCHOR_FILE (ConvertTo-Json $anchor -Compress)
  }
  if ($fixture -eq 'F13') {
    $deadline = [datetime]::UtcNow.AddSeconds(20)
    while (@(Get-ChildItem $dir -Filter '*.started').Count -lt 4) {
      if ([datetime]::UtcNow -gt $deadline) { exit 9 }
      Start-Sleep -Milliseconds 80
    }
  }
  if (($fixture -eq 'F8' -and $Judge -eq 'sol' -and !$retry) -or
      ($fixture -in 'F9','F10' -and $Judge -eq 'opus') -or
      ($fixture -eq 'F10' -and $Judge -eq 'sol') -or
      ($fixture -eq 'DropOrder' -and $Judge -eq 'opus' -and $Order -eq 'B')) { Put $OutFile '{'; exit 0 }
  $count = @{packet=8; options=5; review=5; docs=5}[$env:JC_TEST_MODE]
  $labels = @('input')
  if ($env:JC_TEST_MODE -eq 'options') {
    $labels = @('Option 1','Option 2')
    $xFirst = $prompt.IndexOf('bodyX') -lt $prompt.IndexOf('bodyY')
    if ($fixture -eq 'NoSpec') { $count = 4 }
  }
  $scores = @(foreach ($label in $labels) {
    for ($c=1; $c -le $count; $c++) {
      $s = 3
      if ($label -ne 'input') {
        $isX = ($label -eq 'Option 1') -eq $xFirst
        $s = if ($isX) { @(3,2,2,3,3)[$c-1] } else { @(3,1,2,2,1)[$c-1] }
        if ($fixture -eq 'F5b') { $s = 2; if ($isX -and $c -eq 1) { $s = 3 } }
        if ($fixture -eq 'F6' -and $Judge -eq 'astra' -and $Order -eq 'B' -and $isX -and $c -eq 1) { $s = 1 }
      }
      if ($fixture -in 'F2','F3c' -and $Judge -eq 'sol' -and $c -eq 5) { $s = 1 }
      if ($fixture -eq 'F2b' -and $c -eq 4) { $s = 1 }
      if ($fixture -eq 'F3b' -and $c -eq 2) { $s = 1 }
      if ($fixture -eq 'F3d') { $s = @(2,2,3,2,2)[$c-1] }
      if ($fixture -eq 'F17' -and $prompt.Contains('anchor-negative')) { $s = 1 }
      $quote = "quote-$Judge-$c"
      if ($fixture -eq 'PipeFields') { $quote = 'left | right' }
      if ($fixture -eq 'F19') { $quote += [char]0x0E44 }
      if ($fixture -eq 'F11' -and $c -eq 1 -and $Judge -eq 'sol') { $quote = '' }
      if ($fixture -eq 'OneQuote' -and $isX -and $c -eq 1 -and $Judge -eq 'sol' -and $Order -eq 'A') { $quote = '' }
      @{criterion="C$c"; option=$label; score=$s; evidence=$quote}
    }
  })
  $blocks = @()
  if ($fixture -eq 'F3' -and $Judge -eq 'sol') { $blocks += 'drops data' }
  if ($fixture -eq 'DropOrder' -and $Judge -eq 'opus') { $blocks += 'excluded-blocker' }
  $items = @()
  if ($fixture -eq 'OptionReferences') {
    $redesign = if ($xFirst) { 'Option 2' } else { 'Option 1' }
    $accept = if ($xFirst) { 'Option 1' } else { 'Option 2' }
    $blocks += "$accept lacks tests; compare $redesign and Option 9"
    $items += @{target=$redesign; change="Compare $($redesign.ToUpperInvariant()) with $accept"; why="Retest $redesign"; impact='high'}
    $items += @{target='Option 9'; change="Check $accept"; why='Preserve Option 9, PreOption 1 and Option 2x'; impact='low'}
  }
  if ($fixture -eq 'TargetPunctuation') {
    $target = if ($Judge -eq 'astra') { 'Option B: redesign ' + [char]0x2014 + ' table rule' } else { 'option B redesign table rule' }
    $items += @{target=$target;change='add table tests';why='cover rule';impact='medium'}
  }
  if ($fixture -eq 'SymbolTargets') {
    $targets = if ($Judge -eq 'astra') { 'C','table_rule' } else { 'C++','table rule' }
    foreach ($target in $targets) { $items += @{target=$target;change='add tests';why='cover rule';impact='medium'} }
  }
  if ($fixture -eq 'PipeFields') {
    $items += @{target='batch | stream';change='add | remove';why='cost | time';impact='low'}
  }
  if ($fixture -eq 'F18') {
    if ($Judge -eq 'astra') {
      $items += @{target=' Tests '; change='add unit tests now'; why='first reason'; impact='low'}
      foreach ($i in 1..10) { $items += @{target="target$i"; change="change$i"; why='reason'; impact='low'} }
    } else {
      $items += @{target='tests'; change='add unit tests here'; why='other reason'; impact='high'}
      $items += @{target='tests'; change='add unit checks here'; why='separate'; impact='medium'}
    }
  }
  $answer = @{scores=$scores; blockers=$blocks; improvements=$items}
  if ($fixture -eq 'BadSchema' -and $Judge -eq 'sol') { $answer.scores[0].score = '3' }
  $json = ConvertTo-Json $answer -Depth 6 -Compress
  if ($fixture -eq 'BadQuotes' -and $Judge -eq 'sol') { $json = $json.Replace('"',"'") }
  Put $OutFile $json
  exit 0
}

$council = Join-Path (Split-Path $PSScriptRoot) 'judge-council.ps1'
$councilAst = [Management.Automation.Language.Parser]::ParseFile($council,[ref]$null,[ref]$null)
$quoteArgs = $councilAst.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Native-Args'},$true)
. ([scriptblock]::Create($quoteArgs.Extent.Text))
$self = $PSCommandPath
$root = Join-Path ([IO.Path]::GetTempPath()) ('jc-test-' + [guid]::NewGuid().ToString('N'))
$priorState = $env:JUDGE_COUNCIL_STATE
$passed = 0
function Check([bool]$ok, [string]$name) {
  if (!$ok) { throw "$name failed. Exit $script:code. Stderr: $script:stderr. Output: $script:output" }
  $script:passed++
  Write-Host "ok $name"
}
function Call-Council([string[]]$Params) {
  $capture = Join-Path $root 'council.stdout'
  $errors = Join-Path $root 'council.stderr'
  $argv = Native-Args (@('-NoProfile','-File',$council) + $Params)
  $child = Start-Process (Join-Path $PSHOME 'powershell.exe') -ArgumentList $argv -WindowStyle Hidden -RedirectStandardOutput $capture -RedirectStandardError $errors -PassThru
  try {
    $null = $child.Handle
    $child.WaitForExit()
    $script:code = $child.ExitCode
    $script:output = [Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes($capture))
    $script:stderr = [IO.File]::ReadAllText($errors)
  } finally { $child.Dispose() }
}
function Case([string]$name, [string]$kind='packet', [string[]]$extra=@()) {
  $env:JC_TEST_NAME = $name
  $env:JC_TEST_MODE = $kind
  $env:JC_TEST_CASE = Join-Path $root ([guid]::NewGuid().ToString('N'))
  [void][IO.Directory]::CreateDirectory($env:JC_TEST_CASE)
  $p = @('-Mode',$kind,'-InputFile',$source,'-JudgeCmd',$self)
  if ($kind -in 'options','review' -and $name -ne 'NoSpec') { $p += @('-SpecFile',$spec) }
  Call-Council ($p + $extra)
}
function Decision($name,$kind,$expected,$exitCode) {
  Check ($code -eq $exitCode -and $output.StartsWith("COUNCIL $kind | $expected")) $name
}
function Last-Run { (Get-Content -LiteralPath $ledger -Tail 1) | ConvertFrom-Json }
function Test-ModelAliases {
  $packets = @(
    @('panel astra,sol,opus','panel Name1,Name2,Name3',3),
    @('gpt-6.3-astra wrote it; Astra again','Name1 wrote it; Name1 again',2),
    @('claude-opus-5-5 and Opus and Claude','Name1 and Name1 and Name2',3),
    @('Codex GPT grok-4.1 Grok claude-fable-5-2 Fable','Name1 Name2 Name3 Name3 Name4 Name4',6)
  )
  foreach ($packet in $packets) {
    Put $source $packet[0]
    Case AliasPacket
    $prompt = [IO.File]::ReadAllText("$env:JC_TEST_CASE/astra-A.prompt")
    Check ($prompt.Contains($packet[1]) -and !$prompt.Contains('Author') -and
      ($output -split '\r?\n') -ccontains "anonymized: $($packet[2])") "aliases for $($packet[0])"
  }

  # Calibration builds both assignments in one council process. The last prompt is retained.
  Put $source 'first Astra and Sol'
  Put $spec 'second Sol and Astra'
  $rows = foreach ($path in $source,$spec) {
    @{id=[IO.Path]::GetFileName($path);mode='packet';inputFile=$path;inputSha256=(Get-FileHash $path).Hash;
      specFile=$null;expected='READY'} | ConvertTo-Json -Compress
  }
  Put $anchors ($rows -join "`n")
  Call-Council @('-Calibrate','-Mode','packet','-JudgeCmd',$self)
  $prompt = [IO.File]::ReadAllText("$env:JC_TEST_CASE/astra-A.prompt")
  Check ($code -eq 0 -and $output.Contains('scored 2') -and $prompt.Contains('second Name1 and Name2')) 'aliases reset between assignments'

  Put $spec 'reference from Grok'
  Put $source "panel Astra`n## Option A: Sol`nbodyX Opus and Astra`n## Option B: Opus`nbodyY Sol and Grok"
  Case AliasOptions options
  foreach ($order in 'A','B') {
    $prompt = [IO.File]::ReadAllText("$env:JC_TEST_CASE/astra-$order.prompt")
    Check ($prompt.Contains('reference from Name1') -and $prompt.Contains('panel Name2') -and
      $prompt.Contains("Name3`nbodyX Name4 and Name2") -and $prompt.Contains("Name4`nbodyY Name3 and Name1") -and
      ($output -split '\r?\n') -ccontains 'anonymized: 8') "aliases in option order $order"
  }
}
function Test-TierPanels {
  Case ImportantPanel packet @('-Tier','Important')
  Check ($code -eq 0 -and ((Last-Run).judges -join ',') -ceq 'astra,sol,opus') 'Important default panel'
  Case CriticalPanel packet @('-Tier','critical')
  Check ($code -eq 0 -and ((Last-Run).judges -join ',') -ceq 'astra,sol,opus') 'lowercase critical default panel'
  Case StandardPanel packet
  Check ($code -eq 0 -and ((Last-Run).judges -join ',') -ceq 'astra,sol') 'omitted tier default panel'
  Case ExplicitPanel packet @('-Tier','Important','-Judges','astra,sol')
  Check ($code -eq 0 -and ((Last-Run).judges -join ',') -ceq 'astra,sol') 'Important explicit panel'
  Case OpusAuthor packet @('-Tier','Important','-AuthorModel','claude-opus-5-5')
  Check ($code -eq 0 -and ((Last-Run).judges -join ',') -ceq 'astra,sol' -and $output.Contains('removed author judge: opus')) 'Important default panel removes Opus author'
  Case AstraAuthor packet @('-Tier','Important','-AuthorModel','gpt-6.3-astra')
  Check ($code -eq 0 -and ((Last-Run).judges -join ',') -ceq 'sol,opus') 'Important default panel removes Astra author'
}
function Test-SeatSelection {
  foreach ($size in '3','5') {
    Case SeatSize packet @('-Seats',$size,'-Tier','Critical')
    $expected = if ($size -eq '3') { 'astra,sol,opus' } else { 'astra,sol,opus,critic,fable' }
    Check ($code -eq 0 -and ((Last-Run).judges -join ',') -ceq $expected) "$size seats in panel order"
  }
  $aliasLine = 'seat aliases: Name1=astra, Name2=sol, Name3=opus, Name4=critic, Name5=fable'
  Check (@(($output -split '\r?\n') -ceq $aliasLine).Count -eq 1 -and
    $output.Contains('input Name3 | input Name4 | input Name5')) 'distinct report aliases for both Opus seats'
  foreach ($author in 'opus','claude-opus-5-5') {
    Case SeatAuthor packet @('-AuthorModel',$author,'-Seats','5')
    Check ($code -eq 0 -and ((Last-Run).judges -join ',') -ceq 'astra,sol,fable' -and
      ((Last-Run).judgeTokens.PSObject.Properties.Name -join ',') -ceq 'astra,sol,fable' -and
      $output.Contains('seat aliases: Name1=astra, Name2=sol, Name3=fable') -and
      @(Get-ChildItem $env:JC_TEST_CASE -Filter '*.started').Count -eq 3) "exclude family $author before launch"
  }
  $before = [IO.File]::ReadAllText($ledger)
  $ordinary = @('-Mode','packet','-InputFile',$source,'-JudgeCmd',$self)
  foreach ($request in @(($ordinary + @('-Seats','4')),($ordinary + @('-Seats','3','-Judges','sol,opus')),
      ($ordinary + @('-Judges','astra,sol','-Seats','5')),($ordinary + @('-Judges','opus,critic,fable','-AuthorModel','opus')),
      @('-Calibrate','-Mode','packet','-JudgeCmd',$self,'-Seats','3'),@('-Override',(Last-Run).runId,'-Verdict','READY','-Seats','5'))) {
    $env:JC_TEST_CASE = Join-Path $root ([guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($env:JC_TEST_CASE)
    Call-Council $request
    Check ($code -eq 4 -and !@(Get-ChildItem $env:JC_TEST_CASE -Filter '*.started').Count -and
      [IO.File]::ReadAllText($ledger) -ceq $before) "reject $request before launch"
  }
}
function Test-CliUsage {
  # Supply offline executables at the backend discovery boundary. Exercise the real
  # argv builders, shim, wait/retry loop, answer readers, report and ledger writer.
  foreach ($node in $councilAst.EndBlock.Statements) {
    if ($node -is [Management.Automation.Language.FunctionDefinitionAst] -or
        ($node -is [Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -like '$JudgeModels*')) {
      . ([scriptblock]::Create($node.Extent.Text))
    }
  }
  $dir = Join-Path $root 'Opus shim & tests'
  $fake = Join-Path $dir 'offline-cli.ps1'
  Put $fake @'
$ErrorActionPreference = 'Stop'
$work = (Get-Location).Path
$id,$order = (Split-Path -Leaf $work).Split('-')
$answer = Join-Path $work 'answer.json'
$claude = $id -in 'opus','critic','fable'
if ($claude) {
  $argv = $args
  $model = if ($id -eq 'critic') { 'opus' } else { $id }
  $expected = @('-p','--model',$model,'--max-turns','1','--output-format','json')
} else {
  $argv = [IO.File]::ReadAllLines((Join-Path $work 'codex.argv'))
  $expected = @('exec','--json','--sandbox','read-only','-m',(@{astra='gpt-6.3-astra'; sol='gpt-6.2-sol'})[$id],'-c','model_reasoning_effort="high"',
    '--skip-git-repo-check','-o',$answer,'-C',$work,'-')
}
if (($argv -join '|') -cne ($expected -join '|')) { throw "Unexpected argv [$argv]" }
$retry = Test-Path (Join-Path $env:JC_TEST_CASE "$id-$order.started")
$tag = if ($retry) { 'retry' } else { 'first' }
$stdin = [Console]::OpenStandardInput()
$bytes = [IO.File]::Create((Join-Path $env:JC_TEST_CASE "$id-$order-$tag.stdin"))
try { $stdin.CopyTo($bytes) } finally { $stdin.Dispose(); $bytes.Dispose() }
$prompt = Join-Path $work 'prompt.md'
[IO.File]::Copy($prompt,(Join-Path $env:JC_TEST_CASE "$id-$order-$tag.md"))
$scoreFile = if ($claude) { Join-Path $work 'fixture-score.json' } else { $answer }
& $env:JC_TEST_SELF -PromptFile $prompt -Judge $id -Order $order -OutFile $scoreFile
if ($claude) {
  $usage = @{input_tokens=2;cache_creation_input_tokens=3;cache_read_input_tokens=5;output_tokens=7}
  $result = [IO.File]::ReadAllText($scoreFile)
  if ($id -eq 'critic' -and $order -eq 'A' -and !$retry) { $result = @{bad='type'}; $usage.input_tokens=13 }
  if ($env:JC_TEST_NAME -eq 'Partial' -and $order -eq 'B' -and $id -eq 'opus') { $result = 'incomplete' }
  if ($env:JC_TEST_NAME -eq 'Partial' -and $order -eq 'A' -and $id -eq 'fable') { $usage.Remove('output_tokens') }
  if ($env:JC_TEST_NAME -eq 'Partial' -and $order -eq 'A' -and $id -eq 'critic' -and !$retry) { $usage = @($usage) }
  @{result=$result;usage=$usage} | ConvertTo-Json -Compress
} else {
  '{"type":"thread.started"}'
  $usage = if ($order -eq 'A') { @{input_tokens=500;cached_input_tokens=400;output_tokens=25} }
    else { @{input_tokens=450;cached_input_tokens=350;output_tokens=20} }
  if ($id -eq 'sol') { $usage = @{input_tokens=0;cached_input_tokens=0;output_tokens=0} }
  $event = @{type='turn.completed';usage=$usage}
  $event | ConvertTo-Json -Compress
  '{"type":"item.completed","item":{"text":"no score on stdout"}}'
  if ($env:JC_TEST_NAME -eq 'Partial' -and $id -eq 'astra' -and $order -eq 'B') { $usage.input_tokens='450' }
  $event | ConvertTo-Json -Compress
}
'@
  Put (Join-Path $dir 'claude.cmd') "@echo off`r`n`"$PSHOME\powershell.exe`" -NoProfile -File `"%~dp0offline-cli.ps1`" %*`r`n"
  # powershell.exe -File interprets Codex's final stdin marker as a parameter.
  # A native entry point records Windows argv before starting the fixture.
  $codexBin = Join-Path $dir 'codex.exe'
  Add-Type -OutputAssembly $codexBin -OutputType ConsoleApplication -TypeDefinition @'
using System;
using System.Diagnostics;
using System.IO;
class OfflineCodex {
  static int Main(string[] args) {
    File.WriteAllLines("codex.argv", args);
    var fixture = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "offline-cli.ps1");
    var shell = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
    var start = new ProcessStartInfo(shell, "-NoProfile -File \"" + fixture + "\"");
    start.UseShellExecute = false;
    using (var child = Process.Start(start)) {
      child.WaitForExit();
      return child.ExitCode;
    }
  }
}
'@
  $codexPrefix = @()
  $codexFlags = ''
  $codexFailure = $null
  $account = 'main'
  $panel = 'astra','sol','opus','critic','fable'
  $Mode = 'options'
  $Tier = 'Standard'
  $JudgeCmd = ''
  $removed = $null
  $KeepTemp = $false
  $assetDir = Join-Path (Split-Path (Split-Path $council)) 'judge'
  $schemaPath = Join-Path $assetDir 'judge-output.schema.json'
  $invariant = [Globalization.CultureInfo]::InvariantCulture
  $stateDir = $env:JUDGE_COUNCIL_STATE
  $runFile = $ledger
  $logFile = $log
  $OutFile = Join-Path $dir 'report.md'
  Put $source ($optionsText + [char]0x0E44)
  $src = Read-Source $source
  $ref = Read-Source $spec
  $assignment = New-Assignment $src $ref
  $paragraph = 'You hold the critic seat. First look for failure modes, hidden costs and reasons the best-looking option is wrong. Score honestly on the rubric; do not invert or lower scores to disagree.'
  $launch = ${function:Start-Attempt}
  function Start-Attempt($task,$assignment) {
    $calls.Add("$($task.Judge)-$($task.Order)")
    & $launch $task $assignment
  }
  $previousPath = $env:Path
  $previousSelf = $env:JC_TEST_SELF
  try {
    $env:Path = $dir
    $env:JC_TEST_SELF = $self
    $env:JC_TEST_MODE = $Mode
    foreach ($fixture in 'Known','Partial') {
      $env:JC_TEST_NAME = $fixture
      $env:JC_TEST_CASE = Join-Path $dir $fixture
      [void][IO.Directory]::CreateDirectory($env:JC_TEST_CASE)
      $calls = [Collections.Generic.List[string]]::new()
      $null = Invoke-Decision $src $ref -Record
      $row = Last-Run
      $expected = @(foreach ($id in $panel) { "$id-A"; "$id-B" })
      if ($fixture -eq 'Partial') { $expected += 'opus-B' }
      $expected += 'critic-A'
      Check (($calls -join ',') -ceq ($expected -join ',')) "$fixture launch and retry order"
      Check ($row.decision -ceq 'Option X' -and ($row.judgeTokens.PSObject.Properties.Name -join ',') -ceq ($panel -join ',')) "$fixture score and ledger seat ids"
      $usage = $row.judgeTokens.sol
      Check ($usage.input -eq 0 -and $usage.cached -eq 0 -and $usage.output -eq 0) "$fixture zero usage"
      if ($fixture -eq 'Partial') {
        $report = [IO.File]::ReadAllText($OutFile)
        Check ($null -eq $row.tokens -and $null -eq $row.judgeTokens.astra -and $null -eq $row.judgeTokens.fable -and
          $null -eq $row.judgeTokens.opus -and $null -eq $row.judgeTokens.critic -and ($row.judges -join ',') -ceq 'astra,sol,critic,fable' -and
          $report.Contains('Name2 | Option X Name4 | Option X Name5') -and $report.Contains('dropped judges: opus-B')) 'invalid, missing and dropped usage retain other seat totals and labels'
        continue
      }
      $usage = $row.judgeTokens.critic
      Check ($usage.input -eq 41 -and $usage.cached -eq 15 -and $usage.output -eq 21) 'critic retry usage'
      Check ($row.judgeTokens.astra.input -eq 1900 -and $row.judgeTokens.astra.cached -eq 1500 -and
        $row.judgeTokens.astra.output -eq 90 -and $row.tokens.input -eq 1981 -and $row.tokens.cached -eq 1535 -and
        $row.tokens.output -eq 139) 'Codex events, Claude cache counters and panel totals'
      foreach ($call in $expected | Select-Object -Unique) {
        $id,$order = $call.Split('-')
        $basePrompt = $assignment.Views[$order].Prompt
        $tags = if ($call -eq 'critic-A') { 'first','retry' } else { 'first' }
        foreach ($tag in $tags) {
          $stem = Join-Path $env:JC_TEST_CASE "$call-$tag"
          $bytes = [IO.File]::ReadAllBytes("$stem.md")
          $prompt = $utf8.GetString($bytes)
          $matchesBase = $prompt -ceq $basePrompt
          if ($id -eq 'critic') {
            $index = $prompt.IndexOf($paragraph,[StringComparison]::Ordinal)
            $matchesBase = $index -ge 0 -and $index -eq $prompt.LastIndexOf($paragraph,[StringComparison]::Ordinal) -and
              $index -lt $prompt.IndexOf('Reference:') -and $index -lt $prompt.IndexOf('Submission:') -and
              $prompt.Replace("$paragraph`n`n",'') -ceq $basePrompt
          }
          Check ($matchesBase -and [Convert]::ToBase64String($bytes) -ceq
            [Convert]::ToBase64String([IO.File]::ReadAllBytes("$stem.stdin"))) "$call $tag prompt and stdin bytes"
        }
      }
    }
  } finally { $env:Path = $previousPath; $env:JC_TEST_SELF = $previousSelf }
}
function Test-StyleAndReferences {
  $emoji = [char]::ConvertFromUtf32(0x2705)
  $examples = @(
    @('Write `Done X` then **ok** X', 'Write `Done X` then ok ', 'inline emoji'),
    @('Use ``a ` X`` here X', 'Use ``a ` X`` here ', 'exact double-backtick span'),
    @('a ` b X', 'a ` b ', 'unmatched backtick'),
    @('a ` b X then ``__raw__``', 'a ` b  then ``__raw__``', 'unmatched opener before a valid span'),
    @('```**raw**``` then **ok**', '```**raw**``` then ok', 'line-leading triple-backtick span'),
    @('keep `**raw**` but **this**', 'keep `**raw**` but this', 'inline bold markers'),
    @("wrap **start ``__raw__`r`nX`` end**", "wrap start ``__raw__`r`nX`` end", 'multiline span inside emphasis')
  )
  $paragraphBreak = "`r`n`r`n"
  Put $source (($examples | ForEach-Object { $_[0].Replace('X',$emoji) }) -join $paragraphBreak)
  Case InlineStyle
  $prompt = [IO.File]::ReadAllText("$env:JC_TEST_CASE/astra-A.prompt")
  $submission = ($prompt -csplit "Submission:`n",2)[1]
  $paragraphs = $submission -csplit $paragraphBreak
  for ($i=0; $i -lt $examples.Count; $i++) {
    Check ([string]::Equals($paragraphs[$i],$examples[$i][1].Replace('X',$emoji),'Ordinal')) $examples[$i][2]
  }

  foreach ($acceptId in 'Option A: accept','Option 1: accept Option 2') {
    Put $source "## $acceptId`nbodyX`n## Option B: redesign`nbodyY more words"
    Case OptionReferences options
    $improvements = (($output -split '## Improvements')[1] -split '## Scores')[0].Trim() -split '\r?\n'
    $merged = "- high | 2/2 judges | Option B: redesign | Compare Option B: redesign with $acceptId | Retest Option B: redesign"
    Check ($improvements.Count -eq 2 -and $improvements[0] -ceq $merged) "per-order merge with $acceptId"
    $unknown = "- low | 2/2 judges | Option 9 | Check $acceptId | Preserve Option 9, PreOption 1 and Option 2x"
    Check ($improvements -ccontains $unknown) "unknown and whole-word labels with $acceptId"
    $blockers = (($output -split '## Blockers')[1] -split '## Evidence')[0].Trim() -split '\r?\n'
    $expected = "$acceptId lacks tests; compare Option B: redesign and Option 9"
    Check ($blockers.Count -eq 4 -and !@($blockers | Where-Object { !($_.EndsWith($expected)) }).Count) "R6 blockers from both orders with $acceptId"
  }
}
function Test-Review2 {
  Put $source 'A packet'
  Case SymbolTargets
  $lines = @(($output -split '\r?\n') -clike '- medium | 1/2 judges | *')
  Check ($lines.Count -eq 4 -and $lines -ccontains '- medium | 1/2 judges | C++ | add tests | cover rule' -and $lines -ccontains '- medium | 1/2 judges | C | add tests | cover rule') 'separate symbol-bearing target keys'

  Put $source "## Option Redis: low latency`nbodyX`n## Option SQLite: low latency`nbodyY more words"
  Case NamedOptions options
  $prompts = @(Get-ChildItem $env:JC_TEST_CASE -Filter '*.prompt')
  $missing = @($prompts | Where-Object {
    $prompt = [IO.File]::ReadAllText($_.FullName)
    !$prompt.Contains('Redis: low latency') -or !$prompt.Contains('SQLite: low latency')
  })
  Check ($prompts.Count -eq 4 -and !$missing.Count) 'descriptive option headings in both judge orders'

  $winner = 'Option A: batch | stream'
  Put $source "## $winner`nbodyX`n## Option B: other`nbodyY more words"
  Case PipeFields options
  $run = Last-Run
  $rows = $output -split '\r?\n'
  Check ($code -eq 0 -and $run.decision -ceq $winner -and $run.optionIds -ccontains $winner) 'raw winner in options ledger'
  Check ($rows[0].StartsWith('COUNCIL options | Option A: batch / stream ') -and $rows[0].Split('|').Count -eq 5) 'pipe-safe winner header'
  $widths = @{'Criterion'=9;'C1'=9;'Total'=3;'word count'=3;'order A'=2;'order B'=2}
  foreach ($name in $widths.Keys) {
    $matchingRows = @($rows | Where-Object { $_.StartsWith("$name | ") })
    Check ($matchingRows.Count -gt 0 -and !@($matchingRows | Where-Object { $_.Split('|').Count -ne $widths[$name] }).Count) "pipe-safe $name fields"
  }
  Check ($rows -ccontains '- low | 2/2 judges | batch / stream | add / remove | cost / time' -and $rows -ccontains 'Option A: batch / stream | C1 | astra | left / right') 'pipe-safe improvements and evidence'
  Call-Council @('-Override',$run.runId,'-Verdict','NO-CONSENSUS')
  $last = [IO.File]::ReadAllLines($log)[-1].Split('|')
  Check ($code -eq 0 -and $last.Count -eq 6 -and $last[3] -ceq 'Option A: batch / stream' -and $output.Contains('Option A: batch / stream -> NO-CONSENSUS')) 'pipe-safe old verdict in override log and console'

  $before = [IO.File]::ReadAllText($ledger)
  foreach ($extra in @(@('-OutFile:'),@('-OutFile','   '))) {
    Case EmptyReport packet $extra
    Check ($code -eq 4 -and $stderr.Contains('Invalid: -OutFile is empty') -and !@(Get-ChildItem $env:JC_TEST_CASE -Filter '*.started').Count -and [IO.File]::ReadAllText($ledger) -ceq $before) "empty report path rejected before launch ($($extra.Count) arguments)"
  }

  Put $source 'A packet'
  $anchor = @{id='a-race';mode='packet';inputFile=$source;specFile=$null;inputSha256=(Get-FileHash $source).Hash;specSha256=$null;expected='READY';source='override';note=''}
  Put $anchors (ConvertTo-Json $anchor -Compress)
  $env:JC_TEST_CASE = Join-Path $root 'anchor-race'
  [void][IO.Directory]::CreateDirectory($env:JC_TEST_CASE)
  $env:JC_TEST_NAME = 'AnchorRace'
  $env:JC_TEST_MODE = 'packet'
  $before = [IO.File]::ReadAllText($log)
  $env:JC_TEST_ANCHOR_FILE = $anchors
  try { Call-Council @('-Calibrate','-Mode','packet','-JudgeCmd',$self) }
  finally { Remove-Item Env:JC_TEST_ANCHOR_FILE }
  Check ($code -eq 1 -and ($stderr + $output).Contains('Calibration aborted: anchors changed during scoring') -and ([IO.File]::ReadAllText($anchors) | ConvertFrom-Json).expected -ceq 'IMPROVE' -and [IO.File]::ReadAllText($log) -ceq $before) 'replaced anchor aborts calibration without publishing'
  $before = [IO.File]::ReadAllLines($log).Count
  Call-Council @('-Calibrate','-Mode','packet','-JudgeCmd',$self)
  $lines = [IO.File]::ReadAllLines($log)
  Check ($code -eq 0 -and $lines.Count -eq $before + 1 -and $lines[-1].StartsWith('calib|')) 'stable anchor publishes calibration'
}
function Test-EmptyJudgeCmd {
  $originalPath = $env:Path
  $originalTemp = $env:TEMP
  $originalTmp = $env:TMP
  try {
    # An empty search path for model binaries also protects a red pre-fix run.
    $env:Path = $root
    $env:TEMP = $root
    $env:TMP = $root
    foreach ($blank in '','   ') {
      Call-Council @('-Mode','packet','-InputFile',$source,'-KeepTemp','-JudgeCmd',$blank)
      Check ($code -eq 4 -and $stderr.Contains('Invalid: -JudgeCmd is empty') -and !(Test-Path (Join-Path $root 'judge-council'))) "R1 JudgeCmd with $($blank.Length) characters"
    }
  } finally { $env:Path = $originalPath; $env:TEMP = $originalTemp; $env:TMP = $originalTmp }
}
function Test-Opus {
  # Exercise the production attempt and response reader without a second model backend.
  foreach ($fn in $councilAst.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.FunctionDefinitionAst] }) {
    . ([scriptblock]::Create($fn.Extent.Text))
  }
  $Mode = 'packet'
  $JudgeCmd = ''
  $JudgeModels = @{opus='opus'}
  $assetDir = Join-Path (Split-Path (Split-Path $council)) 'judge'
  $schemaPath = Join-Path $assetDir 'judge-output.schema.json'
  $assignment = New-Assignment (Read-Source $source) $null
  $dir = Join-Path $root 'Opus shim & tests'
  [void][IO.Directory]::CreateDirectory($dir)
  $task = [pscustomobject]@{Judge='opus';Order='A';Dir=$dir;Answer=(Join-Path $dir 'answer.json');Stdout=(Join-Path $dir 'stdout.txt');Process=$null}
  $response = Join-Path $dir 'response.json'
  & $self -PromptFile (Join-Path $env:JC_TEST_CASE 'astra-A.prompt') -Judge opus -Order A -OutFile $response
  $json = [IO.File]::ReadAllText($response)
  Put $response (ConvertTo-Json @{result=$json;usage=@{input_tokens=1;cache_creation_input_tokens=0;cache_read_input_tokens=0;output_tokens=2}} -Compress)
  $originalPath = $env:Path
  try {
    $env:Path = $dir
    Put (Join-Path $dir 'claude.cmd') "@echo off`r`nif not `"%~1 %~2 %~3 %~4 %~5 %~6 %~7%~8`"==`"-p --model opus --max-turns 1 --output-format json`" exit /b 8`r`ntype `"%~dp0response.json`"`r`n"
    $shimOk = $false
    try {
      Start-Attempt $task $assignment
      $task.Process.WaitForExit()
      $shimOk = $task.Process.ExitCode -eq 0 -and (Read-Answer $task $assignment).Cells.Count -eq 8
    } catch { Write-Host "Opus shim: $($_.Exception.Message)" }
    Check $shimOk 'R4 claude.cmd result'
  } finally {
    $env:Path = $originalPath
    if ($task.Process) { $task.Process.Dispose() }
  }
  $later = $json.Replace('quote-opus','later-opus')
  $noisy = "status {pending}`n" + '{"status":{"detail":"brace } and escaped \"quote\""}}' + "`n$json`n$later"
  Put $task.Stdout (ConvertTo-Json @{result=$noisy;usage=@{}} -Compress)
  $selected = $false
  try { $selected = (Read-Answer $task $assignment).Cells['0/C1'].evidence -ceq 'quote-opus-1' }
  catch { Write-Host "Opus candidates: $($_.Exception.Message)" }
  Check $selected 'R5 first schema-valid stdout object'
}
try {
  [void][IO.Directory]::CreateDirectory($root)
  $env:JUDGE_COUNCIL_STATE = Join-Path $root 'state'
  $source = Join-Path $root 'sample input.md'
  $spec = Join-Path $root 'spec.md'
  $ledger = Join-Path $env:JUDGE_COUNCIL_STATE 'judge-runs.jsonl'
  $anchors = Join-Path $env:JUDGE_COUNCIL_STATE 'judge-anchors.jsonl'
  $log = Join-Path $env:JUDGE_COUNCIL_STATE 'judge-calibration.log'
  Put $spec 'The spec'
  Test-StyleAndReferences
  Put $source 'A packet'
  Case F1
  Decision F1 packet READY 0
  Check ($output -match '100\.0/100' -and $output -match 'quote-astra-8' -and $output -match 'quote-sol-8') 'F1 scores and evidence'
  Check ($output -match 'READY \(advisory, Line decides\)' -and $output -match 'UNCALIBRATED') F14
  Test-EmptyJudgeCmd
  Test-Opus
  Case F2
  Decision F2 packet IMPROVE 2
  Check ($output -match '(?im)^.*C5.*disputed') 'F2 dispute'
  Check (($output -split '\r?\n') -ccontains 'C5 | 2 | 3 | 1 | disputed') 'F2 C5 median of 3 and 1 is 2'
  Case F2b
  Decision F2b packet IMPROVE 2
  Check ($output -notmatch 'disputed') 'F2b undisputed low score'
  foreach ($f in 'F3','F3b','F3c','F3d') {
    Case $f review
    $expect = @{F3='FAIL';F3b='FAIL';F3c='NEEDS-LINE';F3d='PASS'}[$f]
    Decision $f review $expect $(if ($f -eq 'F3d') {0} else {2})
    if ($f -eq 'F3') { Check ($output -match '(?s)## Blockers.*drops data') 'F3 blocker' }
  }
  $optionsText = "context-only`n## Option X`nbodyX`n## Option Y`nbodyY more words"
  Put $source $optionsText
  Case F4 options
  Decision F4 options 'Option X' 0
  Check ($output -match '87\.9/100' -and $output -match '63\.6') 'F4 weighted totals'
  Case OneQuote options
  Check ($code -eq 0 -and $output.Contains('discarded-evidence: 1') -and $output -notmatch 'insufficient') 'single retained order contributes'
  Case DropOrder options @('-Judges','astra,opus,sol')
  Check ($code -eq 0 -and $output.Contains('dropped judges: opus-B') -and !$output.Contains('excluded-blocker') -and @((Last-Run).judges).Count -eq 2) 'one failed order drops whole judge'
  Case F13 options
  Decision F13 options 'Option X' 0
  $markers = @(Get-ChildItem $env:JC_TEST_CASE -Filter '*.started')
  Check ($markers.Count -eq 4 -and !@($markers | Where-Object { [IO.File]::ReadAllLines($_.FullName).Count -ne 1 }).Count) 'F13 all four overlapped on first attempt'
  $a = [IO.File]::ReadAllText((Join-Path $env:JC_TEST_CASE 'astra-A.prompt'))
  $b = [IO.File]::ReadAllText((Join-Path $env:JC_TEST_CASE 'astra-B.prompt'))
  Check ($a.Contains('context-only') -and (($a.IndexOf('bodyX') -lt $a.IndexOf('bodyY')) -ne ($b.IndexOf('bodyX') -lt $b.IndexOf('bodyY')))) 'F13 reversed order'
  Case NoSpec options
  Decision 'optional C5 (margin 4/9)' options NO-CONSENSUS 2
  Put $source ($optionsText.Replace('bodyX','bodyX has the longest body'))
  Case F5 options
  Decision F5 options NO-CONSENSUS 2
  Check ($output -match 'verbosity-risk: true') 'F5 verbosity'
  Put $source $optionsText
  Case F5b options
  Decision F5b options NO-CONSENSUS 2
  # LF digest prefix BE43C2D5 keeps X first for seed order A, including on CRLF disk input.
  Put $source ($optionsText.Replace('context-only','context').Replace("`n","`r`n"))
  Case F6 options
  Decision F6 options NO-CONSENSUS 2
  Check ($output -match 'order A \| Option 1 = Option X' -and $output -match 'order B \| Option 1 = Option Y') 'F6 canonical CRLF seed and labels'
  Check ($output -match '(?im)^.*C1.*insufficient' -and $output -match 'position-unstable') 'F6 lost cell'
  Case F7 packet @('-AuthorModel','astra')
  Check ($code -eq 4) 'F7 too few'
  Case F7 packet @('-AuthorModel','gpt-6.3-astra','-Judges','ASTRA,sol,opus,Sol')
  Decision F7 packet READY 0
  Check (!(Test-Path "$env:JC_TEST_CASE/astra-A.started") -and @(Get-ChildItem $env:JC_TEST_CASE -Filter '*.started').Count -eq 2) 'F7 exclusion'
  Case F8
  Decision F8 packet READY 0
  Check (@(Get-Content "$env:JC_TEST_CASE/sol-A.started").Count -eq 2 -and @(Get-Content "$env:JC_TEST_CASE/astra-A.started").Count -eq 1) 'F8 attempt retry'
  Case F9 packet @('-Judges','astra,sol,opus')
  Decision F9 packet READY 0
  Check ($output -match '(?im)dropped.*opus') 'F9 reason'
  $before = @(Get-Content $ledger).Count
  Case F10 packet @('-Judges','astra,sol,opus')
  Check ($code -eq 3 -and @(Get-Content $ledger).Count -eq $before) F10
  Case BadSchema
  Check ($code -eq 3) 'numeric string rejected'
  Case BadQuotes
  Check ($code -eq 3) 'JavaScript object literal rejected'
  Case F11
  Check ($code -eq 2 -and $output -match 'discarded-evidence: 1') F11
  $ticks = ([string][char]96) * 3
  Put $source ("gpt-6.3-astra and Claude **Fast** __fix__ " + [char]0x2705 + "`n`n`n`n* item a_b`n$ticks`n**keep**`n$ticks")
  Case F12
  $prompt = [IO.File]::ReadAllText("$env:JC_TEST_CASE/astra-A.prompt").Replace("`r`n","`n")
  Check ($prompt -cnotmatch '(?i)gpt-6.3-astra|Claude' -and $prompt.Contains("Name1 and Name2 Fast fix `n`n* item a_b") -and $prompt.Contains('**keep**') -and $output -match 'anonymized: 2') F12
  Case Docs docs
  Decision 'docs mode' docs GOOD 0
  Check ([IO.File]::ReadAllText("$env:JC_TEST_CASE/astra-A.prompt").Contains('**Fast**')) 'docs style retained'
  Check ([IO.File]::ReadAllText("$env:JC_TEST_CASE/astra-A.stdin").Contains([char]0x2705)) 'model stdin preserves Unicode'
  Case F18
  $imps = ($output -split '## Improvements')[1].Split('#')[0]
  Check ($imps -match '(?s)high.*2/2.*add unit tests now.*first reason.*medium.*add unit checks here' -and @($imps.Trim() -split '\r?\n').Count -eq 10) F18
  Case TargetPunctuation
  $imps = (($output -split '## Improvements')[1] -split '## Scores')[0].Trim()
  Check ($imps.StartsWith('- medium | 2/2 judges |') -and @($imps -split '\r?\n').Count -eq 1) 'L3 punctuation-equivalent targets merge'
  $report = Join-Path $root 'report.md'
  $originalEncoding = [Console]::OutputEncoding
  try {
    foreach ($page in 437,65001) {
      [Console]::OutputEncoding = [Text.Encoding]::GetEncoding($page)
      Case F19 packet @('-OutFile',$report,'-SpecFile',$spec)
      Check ([string]::Equals([IO.File]::ReadAllText($report),$output,'Ordinal') -and $output.EndsWith([Environment]::NewLine) -and $output.Contains([char]0x0E44)) "F19 R2 exact UTF-8 stdout under CP$page"
    }
  } finally { [Console]::OutputEncoding = $originalEncoding }
  $run = Last-Run
  Call-Council @('-Override',$run.runId,'-Verdict','IMPROVE')
  $anchor = Get-Content $anchors | ConvertFrom-Json
  Check ($code -eq 0 -and $anchor.expected -eq 'IMPROVE' -and $anchor.specFile -eq $spec -and $anchor.specSha256 -eq (Get-FileHash $spec).Hash -and $anchor.inputSha256 -eq (Get-FileHash $source).Hash) F16
  Call-Council @('-Override',$run.runId,'-Verdict','READY','-Note','replacement')
  Check ($code -eq 0 -and @(Get-Content $anchors).Count -eq 1 -and (Get-Content $anchors | ConvertFrom-Json).note -eq 'replacement') 'F16 replace'
  Call-Council @('-Override',$run.runId,'-Verdict','A|B')
  Check ($code -eq 4) 'F16 delimiter'
  Call-Council @('-Override','no-such-id','-Verdict','READY')
  Check ($code -eq 4) 'F16 unknown run'
  Put $ledger ((1..9 | ForEach-Object { $run | ConvertTo-Json -Compress }) -join "`n")
  [IO.File]::AppendAllText($ledger,"`n",$utf8)
  Case F15
  Check ($code -eq 0 -and $output.Contains('SPOT-CHECK: Line reviews this decision')) F15
  $rows = @(foreach ($i in 1..4) {
    $path = Join-Path $root "anchor$i.md"
    Put $path $(if ($i -eq 1) {'anchor-positive'} else {'anchor-negative'})
    @{id="a-$i"; mode='packet'; inputFile=$path; specFile=$null; inputSha256=(Get-FileHash $path).Hash; specSha256=$null; expected=$(if ($i -le 2) {'READY'} else {'IMPROVE'}); source='override'; note=''} | ConvertTo-Json -Compress
  })
  Put $anchors ($rows -join "`n")
  $env:JC_TEST_NAME = 'F17'
  Call-Council @('-Calibrate','-Mode','packet','-JudgeCmd',$self)
  Check ($code -eq 0 -and (Get-Content $log -Tail 1) -match '\|4\|0.75\|0.5$' -and @(Get-Content $ledger).Count -eq 10) F17
  Case F17
  Check ($code -eq 0 -and $output -match 'UNCALIBRATED') 'F17 low kappa'
  # Exercise the exact second deterministically, independent of child process startup time.
  $ast = [Management.Automation.Language.Parser]::ParseFile($council,[ref]$null,[ref]$null)
  $statusFn = $ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-Calibration'},$true)
  . ([scriptblock]::Create($statusFn.Extent.Text))
  $now = [datetimeoffset]::Parse('2026-12-03T00:00:00Z')
  $line = 'calib|2026-11-19T00:00:00Z|packet|astra,sol|4|0.8|0.6'
  Check ((Test-Calibration @($line,'calib|bad') packet $now) -and !(Test-Calibration @($line) packet $now.AddSeconds(1))) 'F17 inclusive 14-day and kappa boundaries'
  $recent = [datetime]::UtcNow.AddDays(-13).ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
  [IO.File]::AppendAllText($log,"calib|$recent|packet|astra,sol|4|0.8|0.6`ncalib|bad`n",$utf8)
  Case F17
  Check ($code -eq 0 -and $output.StartsWith('COUNCIL packet | READY |') -and (Last-Run).calibrated) 'F17 calibrated normal run'
  $thai = & powershell.exe -NoProfile -Command {
    param($councilPath,$logPath)
    [Threading.Thread]::CurrentThread.CurrentCulture = 'th-TH'
    $ast = [Management.Automation.Language.Parser]::ParseFile($councilPath,[ref]$null,[ref]$null)
    foreach ($fn in $ast.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -in 'Utc-Stamp','Test-Calibration' }) {
      . ([scriptblock]::Create($fn.Extent.Text))
    }
    $stamp = Utc-Stamp
    $line = "calib|$stamp|packet|astra,sol|4|1|1"
    [IO.File]::WriteAllText($logPath,$line,[Text.UTF8Encoding]::new($false))
    (Test-Calibration ([IO.File]::ReadAllLines($logPath)) packet ([datetimeoffset]::UtcNow)) -and
      $stamp.StartsWith([datetime]::UtcNow.Year.ToString([Globalization.CultureInfo]::InvariantCulture))
  } -Args $council,(Join-Path $root 'thai-calibration.log')
  Check ($thai -eq $true) 'R3 fresh calibration written under th-TH'
  [IO.File]::WriteAllBytes((Join-Path $root 'anchor2.md'),[byte[]]@(255))
  Call-Council @('-Calibrate','-Mode','packet','-JudgeCmd',$self)
  Check ($code -eq 0 -and $output.Contains('stale anchor a-2') -and $output.Contains('scored 3') -and (Get-Content $log -Tail 1).EndsWith('|na')) 'stale anchor excluded before decoding'
  Call-Council @('-Calibrate','-Mode','docs','-JudgeCmd',$self)
  Check ($code -eq 4) 'missing anchors'
  Call-Council @('-Mode','packet','-InputFile')
  Check ($code -eq 4) 'missing argument'
  Put $source "## Option X`nbodyX`n$ticks`n## Option Y`n$ticks"
  Case NoSpec options
  Check ($code -eq 4) 'fenced heading excluded'
  Put $source $optionsText
  Case F4 options
  $optionRun = Last-Run
  Put $source ($optionsText.Replace('more words','edited words'))
  Call-Council @('-Override',$optionRun.runId,'-Verdict','Option Y')
  Check ($code -eq 0) 'R7 override original option after body edit'
  Put $source ($optionsText.Replace('Option Y','Option Z'))
  Call-Council @('-Override',$optionRun.runId,'-Verdict','Option Z')
  Check ($code -eq 4) 'R7 reject later heading'
  Call-Council @('-Calibrate','-Mode','options','-JudgeCmd',$self)
  Check ($code -eq 0 -and $output.Contains("stale anchor a-$($optionRun.runId)")) 'R7 original hash retained'
  $optionRun.PSObject.Properties.Remove('optionIds')
  Put $ledger (ConvertTo-Json $optionRun -Compress)
  Put $source $optionsText
  Call-Council @('-Override',$optionRun.runId,'-Verdict','Option Y')
  Check ($code -eq 0) 'R7 legacy row with matching input'
  Put $source ($optionsText.Replace('Option Y','Option Z'))
  Call-Council @('-Override',$optionRun.runId,'-Verdict','Option Z')
  Check ($code -eq 4) 'R7 legacy row rejects changed input'
  Test-Review2
  Put $source 'A packet'
  Test-TierPanels
  Test-ModelAliases
  Test-SeatSelection
  Test-CliUsage
  Write-Output "PASS $passed/$passed"
} finally {
  $env:JUDGE_COUNCIL_STATE = $priorState
  $testRoot = [IO.Path]::GetFullPath($root)
  if ([IO.Path]::GetDirectoryName($testRoot) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and [IO.Path]::GetFileName($testRoot) -match '^jc-test-[0-9a-f]{32}$') {
    Remove-Item -LiteralPath $testRoot -Force -Recurse
  }
}
