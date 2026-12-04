# 2026-12-03: exercise grok.enabled through the resolver and both real entry points.
param([string]$BaselineBin)
$ErrorActionPreference = 'Stop'
$bin = Split-Path -Parent $PSScriptRoot
$source = Split-Path -Parent (Split-Path -Parent $bin)
if ($BaselineBin) { $bin = (Resolve-Path -LiteralPath $BaselineBin).ProviderPath }
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$root = Join-Path $tempRoot ('grok-hidden-' + [guid]::NewGuid().ToString('N'))
$profileDir = Join-Path $root 'profile'
$state = Join-Path $root 'state'
$marker = Join-Path $state 'grok.enabled'
$engineFile = Join-Path $state 'engine.txt'
$repo = Join-Path $root 'repo'
$bad = Join-Path $root 'bad.txt'
$fake = Join-Path $root 'review-fake.cmd'
$log = Join-Path $root 'reviews.jsonl'
$refusal = "Grok is turned off. To turn it back on, put the word enabled in $marker."
$hidden = 'codex-do: Grok is hidden; using codex'
$failed = 0
$environment = @{
  USERPROFILE = $profileDir
  HOME = $profileDir
  CODEX_DO_STATE_DIR = $state
  CODEX_ACC_ROOT = (Join-Path $root 'accounts')
  CODEX_ACC_MAIN_HOME = (Join-Path $root 'main')
  CODEX_HOME = (Join-Path $root 'codex')
  CODEX_DO_USAGE_CACHE_DIR = (Join-Path $root 'cache')
  ULTRATHINK_ONTOLOGY = (Join-Path $source 'claude\ontology\harness.ontology.json')
  CODEX_DO_ENGINE = $null
  CODEX_DO_BIN = $fake
  GROK_DO_BIN = $fake
  CODEX_REVIEW_LOG = $log
  CODEX_DO_NOTIFY = '0'
  GIT_CONFIG_GLOBAL = (Join-Path $root 'empty.gitconfig')
  GIT_DIR = $null
  GIT_WORK_TREE = $null
  GIT_INDEX_FILE = $null
  GIT_TRACE = $null
  GIT_TRACE2 = $null
  GIT_TRACE2_EVENT = $null
  GIT_TRACE2_PERF = $null
  GIT_CONFIG_COUNT = '1'
  GIT_CONFIG_KEY_0 = 'safe.directory'
  GIT_CONFIG_VALUE_0 = '*'
}
$saved = @{}
function Check($Condition, [string]$Name, [string]$Detail) {
  if ($Condition) { Write-Host "PASS: $Name" }
  else { $script:failed++; Write-Host "FAIL: $Name ($Detail)" }
}
function Invoke-Cli([string]$Name, [string[]]$Arguments, [string]$Evidence) {
  $ErrorActionPreference = 'Continue'
  $output = @(& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $bin $Name) @Arguments 2>&1)
  $code = $LASTEXITCODE
  if ($Evidence) { Write-Host ('{0} | exit {1} | {2}' -f $Evidence, $code, ($output | Select-Object -First 1)) }
  return [pscustomobject]@{ Code = $code; Text = ($output -join "`n") }
}
function Check-Refusal($Result, [string]$Name) {
  Check ($Result.Code -eq 2 -and $Result.Text -ceq $refusal) $Name "exit=$($Result.Code) $($Result.Text)"
}
function Check-Fallback($Decision, [string]$Source) {
  Check ($Decision.engine -ceq 'codex' -and $Decision.exitCode -eq 0 -and $Decision.source -ceq $Source -and
    $Decision.recordSource -ceq "$Source-fallback" -and $Decision.fellBack -and $Decision.messages.Count -eq 1 -and
    $Decision.messages[0] -ceq $hidden) "hidden $Source fallback drops Grok announcements and emits only the hidden line" ($Decision | ConvertTo-Json -Compress)
}
try {
  foreach ($key in $environment.Keys) {
    $saved[$key] = [Environment]::GetEnvironmentVariable($key, 'Process')
    [Environment]::SetEnvironmentVariable($key, $environment[$key], 'Process')
  }
  foreach ($folder in @($profileDir,$state,$env:CODEX_ACC_ROOT,$env:CODEX_ACC_MAIN_HOME,$env:CODEX_DO_USAGE_CACHE_DIR,$env:CODEX_HOME)) {
    [void][IO.Directory]::CreateDirectory($folder)
  }
  [IO.File]::WriteAllText($env:GIT_CONFIG_GLOBAL,'')
  [IO.File]::WriteAllText($bad, 'bad packet')
  [IO.File]::WriteAllText($fake, "@echo off`r`n@echo called>>""%~dp0model-called""`r`n@exit /b 91`r`n")
  $dispatch = @('-Dir',$source,'-Engine','grok','-Effort','ultra','-SpecFile',$bad)
  Check-Refusal (Invoke-Cli 'codex-do.ps1' $dispatch 'bad packet + grok ultra') 'dispatch refuses before ultra and packet checks'
  Check (-not [IO.Directory]::Exists((Join-Path $state 'runs'))) 'no run directory created' ''
  foreach ($seeded in @($true,$false)) {
    $seed = [byte[]]@(99,111,100,101,120,13,10)
    if ($seeded) { [IO.File]::WriteAllBytes($engineFile,$seed) } else { [IO.File]::Delete($engineFile) }
    Check-Refusal (Invoke-Cli 'codex-do.ps1' @('-SetEngine','auto') "SetEngine auto (seeded=$seeded)") "refuse SetEngine auto (seeded=$seeded)"
    if ($seeded) {
      Check ([Convert]::ToBase64String([IO.File]::ReadAllBytes($engineFile)) -ceq [Convert]::ToBase64String($seed)) 'preserve engine.txt bytes' ''
    } else { Check (-not [IO.File]::Exists($engineFile)) 'preserve absent engine.txt' '' }
  }
  $emptyGitDir = [IO.Directory]::CreateDirectory((Join-Path $root 'empty-git')).FullName
  & git -c "core.hooksPath=$emptyGitDir" clone "--template=$emptyGitDir" --local --shared --quiet -- $source $repo
  if ($LASTEXITCODE) { throw 'Cannot clone local review fixture' }
  $work = Join-Path $repo 'empty'
  [void][IO.Directory]::CreateDirectory($work)
  Check-Refusal (Invoke-Cli 'codex-review.ps1' @('-Dir',$work,'-Engine','grok','-SkipModel') 'review grok SkipModel') 'review refuses explicit grok before gates'
  $result = Invoke-Cli 'codex-review.ps1' @('-Dir',$work,'-SkipModel') 'review SkipModel'
  $entry = Get-Content -LiteralPath $log -Tail 1 | ConvertFrom-Json
  Check ($result.Code -eq 0 -and $result.Text.Contains('VERDICT: GATES-PASS') -and $entry.mode -ceq 'gates-only' -and
    $entry.PSObject.Properties['engine'] -and $null -eq $entry.engine) 'plain SkipModel runs gates and logs null engine' $result.Text
  if ($BaselineBin) { exit [int]($failed -gt 0) }

  . (Join-Path $bin 'grok-engine-lib.ps1')
  $now = [DateTimeOffset]'2026-12-03T00:00:00Z'
  $quota = [pscustomobject]@{ weekly = [pscustomobject]@{ usedPercent = 96; resetsAt = $now.AddDays(2).ToUnixTimeSeconds() } }
  $argsAuto = @{ Explicit='auto'; FileValue='grok'; Tier='Standard-B'; Now=$now; Threshold=95; Cache=$quota }
  Check-Fallback (Resolve-DispatchEngine @argsAuto -StateDir $state) 'auto'
  $withoutState = Resolve-DispatchEngine @argsAuto
  Check ($withoutState.engine -ceq 'codex') 'omitted state stays hidden' $withoutState.engine
  [IO.File]::WriteAllText($marker, 'enabled')
  $decision = Resolve-DispatchEngine @argsAuto -StateDir $state
  Check ($decision.engine -ceq 'grok' -and $decision.exitCode -eq 0) 'enabled hot auto via original resolver interface' $decision.engine
  Check-Fallback (Resolve-DispatchEngine @argsAuto -StateDir $state -GrokEnabled $false) 'auto'
  [IO.File]::Delete($marker)
  $snapshot = Resolve-DispatchEngine @argsAuto -StateDir $state -GrokEnabled $true
  Check ($snapshot.engine -ceq 'grok') 'enabled snapshot survives marker removal' $snapshot.engine
  $critical = Resolve-DispatchEngine -Explicit auto -Tier Critical -Cache $quota -Now $now -StateDir $state
  Check ($critical.engine -ceq 'codex' -and -not $critical.fellBack -and $critical.messages.Count -eq 1 -and
    $critical.messages[0] -ceq 'codex-do: Critical packet stays on Codex; use an Opus subagent if Codex is out') 'Critical keeps original decision' $critical.messages
  $quota.weekly.usedPercent = 40
  [IO.File]::WriteAllText($engineFile,'grok')
  Check-Fallback (Resolve-DispatchEngine -StateDir $state -Cache $quota -Now $now) 'file'
  $decision = Resolve-DispatchEngine -StateDir $state -EnvValue bogus -Cache $quota -Now $now
  $envWarning = "codex-do: warning: CODEX_DO_ENGINE='bogus' is not codex, grok or auto; ignored"
  Check ($decision.engine -ceq 'codex' -and $decision.messages.Count -eq 2 -and
    $decision.messages[0] -ceq $envWarning -and $decision.messages[1] -ceq $hidden) 'hidden fallback preserves the unrelated env warning and ends with one hidden line' $decision.messages
  Check-Fallback (Resolve-DispatchEngine -StateDir $state -EnvValue grok -Tier Critical) 'env'
  $decision = Resolve-DispatchEngine -ResumeOwner grok -StateDir $state
  Check ($decision.exitCode -eq 2 -and $decision.messages.Count -eq 1 -and $decision.messages[0] -ceq $refusal) 'Grok owner refuses resume' $decision.reason
  foreach ($owner in @('codex','unknown')) {
    $decision = Resolve-DispatchEngine -ResumeOwner $owner -StateDir $state
    Check ($decision.exitCode -eq 0 -and $decision.engine -ceq 'codex' -and $decision.recordSource -ceq 'file-fallback' -and
      $decision.messages.Count -eq 1 -and $decision.messages[0] -ceq 'codex-do: -Resume continues on codex (engine file ignored)') "$owner resume keeps original decision" $decision.messages
  }
  [IO.File]::WriteAllText($marker,'enabled')
  $decision = Resolve-DispatchEngine -StateDir $state -Cache $quota -Now $now
  Check ($decision.exitCode -eq 0 -and $decision.engine -ceq 'grok') 'enabled file grok with cool cache' $decision.engine
  [IO.File]::Delete($marker)
  [IO.File]::WriteAllText($marker,'Enabled')
  Check-Refusal (Invoke-Cli 'codex-do.ps1' @('-SetEngine','grok')) 'mixed-case marker stays hidden'
  [IO.File]::WriteAllText($marker,"enabled`r`n")
  $result = Invoke-Cli 'codex-do.ps1' $dispatch
  Check ($result.Code -eq 2 -and $result.Text -ceq 'codex-do: -Engine grok does not support -Effort ultra') 'next command sees enabled CRLF' $result.Text
  [IO.File]::Delete($marker)
  [IO.File]::WriteAllText($engineFile,'grok')
  $result = Invoke-Cli 'codex-do.ps1' @('-SetEngine','show')
  Check ($result.Code -eq 0 -and $result.Text.Contains('engine mode: grok (file)') -and $result.Text.Contains('Codex weekly used:') -and
    $result.Text.Contains('effective engine for a non-Critical packet: codex')) 'show keeps configured mode and displays effective codex' $result.Text
  foreach ($settings in @(@('grok','codex'),@('','grok'))) {
    $env:CODEX_DO_ENGINE = $settings[0]
    [IO.File]::WriteAllText($engineFile,$settings[1])
    $result = Invoke-Cli 'codex-review.ps1' @('-Dir',$root,'-Account','missing')
    Check ($result.Code -eq 5) 'hidden Grok review resolves Codex account before diff' $result.Text
  }
  # Use the default under a disposable profile even when the parent has an enabled override.
  [IO.File]::WriteAllText($marker,'enabled')
  $env:CODEX_DO_STATE_DIR = $null
  $env:CODEX_DO_ENGINE = $null
  $state = Join-Path $profileDir '.claude\state'
  $marker = Join-Path $state 'grok.enabled'
  $refusal = "Grok is turned off. To turn it back on, put the word enabled in $marker."
  Check-Refusal (Invoke-Cli 'codex-do.ps1' $dispatch) 'dispatch uses profile default'
  Check-Refusal (Invoke-Cli 'codex-review.ps1' @('-Dir',$root,'-Engine','grok','-Account','missing')) 'review refuses before account or diff'
  $driveRoot = ([int][char]'D')..([int][char]'Z') | ForEach-Object { ([char]$_).ToString() + ':\' } |
    Where-Object { -not (Test-Path -LiteralPath $_) } | Select-Object -First 1
  if (-not $driveRoot) { throw 'Missing prerequisite: an unmapped drive in D..Z' }
  $env:CODEX_DO_STATE_DIR = $driveRoot + 'state'
  $unmappedRefusal = "Grok is turned off. To turn it back on, put the word enabled in $env:CODEX_DO_STATE_DIR\grok.enabled."
  . (Join-Path $bin 'grok-gate.ps1')
  Check (-not (Test-GrokEnabled -StateDir $env:CODEX_DO_STATE_DIR)) 'unmapped drive hides Grok' $driveRoot
  Check ((Get-GrokStateDir) -ceq $env:CODEX_DO_STATE_DIR) 'unmapped state keeps its full path' $driveRoot
  Check ((Format-GrokHiddenMessage) -ceq $unmappedRefusal) 'unmapped marker is named in the refusal' $driveRoot
  $invalidPath = $driveRoot + 'invalid' + [char]0 + 'path'
  Check ((Get-GrokStateDir -StateDir $invalidPath) -ceq $invalidPath -and
    (Format-GrokHiddenMessage -StateDir $invalidPath) -ceq "Grok is turned off. To turn it back on, put the word enabled in $invalidPath\grok.enabled.") 'unresolvable and invalid path keeps the original text' ''
  $result = Invoke-Cli 'codex-do.ps1' $dispatch
  Check ($result.Code -eq 2 -and $result.Text -ceq $unmappedRefusal) 'unmapped drive refuses dispatch' $result.Text
  $result = Invoke-Cli 'codex-review.ps1' @('-Dir',$work,'-Engine','grok','-SkipModel')
  Check ($result.Code -eq 2 -and $result.Text -ceq $unmappedRefusal) 'unmapped drive refuses explicit Grok review' $result.Text
  $result = Invoke-Cli 'codex-review.ps1' @('-Dir',$work,'-SkipModel')
  Check ($result.Code -eq 0 -and $result.Text.Contains('VERDICT: GATES-PASS')) 'unmapped drive permits gates-only review' $result.Text
  $env:CODEX_DO_STATE_DIR = $null
  Check (-not [IO.File]::Exists((Join-Path $root 'model-called'))) 'no model process launched' ''
  Check (-not (Test-GrokEnabled -StateDir $state) -and -not [IO.Directory]::Exists($state)) 'reader leaves missing state absent' ''
  [void][IO.Directory]::CreateDirectory($marker)
  Check (-not (Test-GrokEnabled -StateDir $state)) 'directory marker is hidden' ''
  [IO.Directory]::Delete($marker)
  foreach ($invalid in @('', 'Enabled','enabled ',"enabled`n`n","enabled`r")) {
    [IO.File]::WriteAllText($marker,$invalid)
    Check (-not (Test-GrokEnabled -StateDir $state)) 'invalid marker text is hidden' $invalid
  }
  foreach ($valid in @('enabled',"enabled`n","enabled`r`n")) {
    [IO.File]::WriteAllText($marker,$valid)
    Check (Test-GrokEnabled -StateDir $state) 'exact marker with optional newline is enabled' ''
  }
  $lock = [IO.File]::Open($marker,'Open','Read','None')
  try { Check (-not (Test-GrokEnabled -StateDir $state)) 'unreadable marker is hidden' '' } finally { $lock.Dispose() }
  Push-Location -LiteralPath $state
  try {
    Check ([Environment]::CurrentDirectory -ne $state) 'fixture location differs from process directory' $state
    Check (Test-GrokEnabled -StateDir .) 'relative marker uses PowerShell location' $state
    $message = Format-GrokHiddenMessage -StateDir .
    Check ($message -ceq $refusal) 'relative refusal names the fixture marker' $message
    $env:CODEX_DO_STATE_DIR = '.'
    $resolved = Get-GrokStateDir
    Check ($resolved -eq $state) 'relative state override uses PowerShell location' $resolved
  } finally { Pop-Location }
} finally {
  foreach ($key in $saved.Keys) { [Environment]::SetEnvironmentVariable($key,$saved[$key],'Process') }
  if ([IO.Directory]::Exists($root) -and [IO.Path]::GetDirectoryName($root) -eq $tempRoot.TrimEnd('\')) {
    Remove-Item -LiteralPath $root -Recurse -Force
  }
}
if ($failed) { exit 1 }
exit 0
