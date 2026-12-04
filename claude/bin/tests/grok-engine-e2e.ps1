<# Host only: powershell -NoProfile -ExecutionPolicy Bypass -File claude/bin/tests/grok-engine-e2e.ps1
   Uses WMI and a fake CLI; no Grok account, network, or model calls. #>
# Intent: exercise the actual durable wrapper for Line. Status: supervisor host check. Next: run outside sandbox. Blockers: WMI. Confidence: asserts real artifacts and original working-tree state.
$ErrorActionPreference = 'Stop'
$bin = Split-Path -Parent $PSScriptRoot
. (Join-Path $bin 'grok-gate.ps1')
# 2026-12-03: inspect inherited grok.enabled before creating any suite fixtures.
if (-not (Test-GrokEnabled -StateDir (Get-GrokStateDir))) { Write-Host 'SKIP (Grok hidden)'; exit 0 }
$source = Split-Path -Parent (Split-Path -Parent $bin)
. (Join-Path $bin 'grok-engine-lib.ps1')
. (Join-Path $PSScriptRoot 'fixtures/dispatch-packet.ps1')
$tempRoot = [IO.Path]::GetFullPath($env:TEMP).TrimEnd('\')
$fixture = Join-Path $tempRoot ('grok-engine-e2e-' + [guid]::NewGuid().ToString('N'))
$utf8 = New-Object Text.UTF8Encoding($false)
$saved = @{}; $launchers = @(); $passed = 0; $failed = 0
foreach ($name in @('CODEX_DO_STATE_DIR','GROK_DO_BIN','CODEX_DO_NOTIFY','GIT_CONFIG_COUNT','GIT_CONFIG_KEY_0','GIT_CONFIG_VALUE_0')) { $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }
function Assert-Host($Condition, [string]$Name) {
  if (-not $Condition) { throw "FAIL: $Name" }
  $script:passed++; Write-Host "PASS: $Name"
}
function Write-HostFixture([string]$Path, [string]$Text) { [IO.File]::WriteAllText($Path, $Text, $utf8) }
function Wait-HostCondition([scriptblock]$Condition, [string]$Name) {
  $deadline = [datetime]::UtcNow.AddSeconds(60)
  while ($true) {
    try { if (& $Condition) { return } } catch {}
    if ([datetime]::UtcNow -gt $deadline) { throw "FAIL: timed out waiting for $Name" }
    Start-Sleep -Milliseconds 100
  }
}
function Invoke-HostDispatcher([string[]]$Arguments) {
  $output = @(& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $bin 'codex-do.ps1') @Arguments 2>&1)
  return [pscustomobject]@{ Code=$LASTEXITCODE; Text=($output -join "`n") }
}
try {
  $env:GIT_CONFIG_COUNT='1'; $env:GIT_CONFIG_KEY_0='safe.directory'; $env:GIT_CONFIG_VALUE_0='*'
  $env:CODEX_DO_STATE_DIR = Join-Path $fixture 'state space'
  $env:GROK_DO_BIN = Join-Path $PSScriptRoot 'fixtures/fake-grok.cmd'
  $env:CODEX_DO_NOTIFY = '0'
  New-Item -ItemType Directory -Path $fixture | Out-Null
  [void][IO.Directory]::CreateDirectory($env:CODEX_DO_STATE_DIR)
  $grokMarker = Join-Path $env:CODEX_DO_STATE_DIR 'grok.enabled'
  $repo = Join-Path $fixture 'original repo'
  [void](Invoke-GrokGit -Dir $source -Arguments @('clone','--shared','--quiet','--', $source, $repo))
  [void](Invoke-GrokGit -Dir $repo -Arguments @('config','core.autocrlf','false'))
  $tracked = Join-Path $repo 'README.md'
  $baseText = [IO.File]::ReadAllText($tracked).Replace("`r`n", "`n") + "`nLine's earlier change`n"
  Write-HostFixture (Join-Path $repo 'notes with space.txt') 'earlier notes'
  foreach ($scenario in @('applied','conflict','cancel','observer-gone')) {
    Write-HostFixture $grokMarker 'enabled'
    Write-HostFixture $tracked $baseText
    if (Test-Path -LiteralPath (Join-Path $repo 'a.txt')) { [IO.File]::Delete((Join-Path $repo 'a.txt')) }
    $spec = Join-Path $fixture "$scenario.txt"
    Write-HostFixture $spec (New-SelftestPacket 'Offline Grok fixture: edit README.md and create a.txt.')
    $known = @(Get-ChildItem -LiteralPath (Join-Path $env:CODEX_DO_STATE_DIR 'runs') -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
    $argsText = '-NoProfile -ExecutionPolicy Bypass -File "{0}" -Engine grok -NoRamCheck -Dir "{1}" -SpecFile "{2}"' -f (Join-Path $bin 'codex-do.ps1'), $repo, $spec
    $process = Start-Process -FilePath powershell -ArgumentList $argsText -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $fixture "$scenario.out") -RedirectStandardError (Join-Path $fixture "$scenario.err")
    $null = $process.Handle; $launchers += $process
    $script:folder = $null
    Wait-HostCondition {
      $script:folder = Get-ChildItem -LiteralPath (Join-Path $env:CODEX_DO_STATE_DIR 'runs') -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notin $known -and (Test-Path -LiteralPath (Join-Path $_.FullName 'fake-started.json')) } | Select-Object -First 1
      $null -ne $script:folder -and ([IO.File]::ReadAllText((Join-Path $script:folder.FullName 'run.json')) | ConvertFrom-Json).wrapperPid -gt 0
    } "$scenario fake startup"
    $runFolder = $folder.FullName
    $meta = [IO.File]::ReadAllText((Join-Path $runFolder 'run.json')) | ConvertFrom-Json
    $record = [IO.File]::ReadAllText((Join-Path $runFolder 'fake-started.json')) | ConvertFrom-Json
    Assert-Host ($meta.engine -eq 'grok' -and $meta.dir -eq $repo -and $meta.model -eq 'grok-4.7' -and $meta.effort -eq 'high') "$scenario engine, defaults and original Dir"
    Assert-Host ($meta.sandboxMode -eq 'grok-workspace' -and $meta.account -eq '' -and $meta.accountHome -eq '') "$scenario no Codex account or sandbox"
    Assert-Host ($meta.specSha256 -eq (Get-FileHash -LiteralPath $spec -Algorithm SHA256).Hash.ToLowerInvariant()) "$scenario ledger spec hash preserved"
    Assert-Host ($record.cwd -eq $meta.worktreeDir -and $record.tracked -ceq $baseText -and $record.notes -ceq 'earlier notes') "$scenario isolated cwd contains dirty state"
    Assert-Host ($record.prompt.StartsWith("You are a worker in Line's harness.") -and $record.prompt.Contains('STOP BEFORE EDITING')) "$scenario guard preamble"
    Assert-Host ([IO.File]::ReadAllText($tracked) -ceq $baseText -and -not (Test-Path -LiteralPath (Join-Path $repo 'a.txt'))) "$scenario original unchanged during run"
    $busy = Invoke-HostDispatcher @('-Engine','grok','-NoRamCheck','-Dir',$repo,'-SpecFile',$spec)
    Assert-Host ($busy.Code -eq 3) "$scenario original Dir lock refuses overlap"
    # 2026-12-03: removing grok.enabled affects the next launch while this wrapper stays manageable.
    [IO.File]::Delete($grokMarker)
    $hidden = Invoke-HostDispatcher @('-Engine','grok','-NoRamCheck','-Dir',$repo,'-SpecFile',$spec)
    Assert-Host ($hidden.Code -eq 2 -and $hidden.Text -ceq (Format-GrokHiddenMessage -StateDir $env:CODEX_DO_STATE_DIR)) "$scenario next launch sees hidden marker"
    if ($scenario -eq 'cancel') {
      $cancelled = Invoke-HostDispatcher @('-Cancel',$meta.runId)
      Assert-Host ($cancelled.Code -eq 0 -and $cancelled.Text.Contains($meta.worktreeDir)) 'cancel reports preserved worktree'
      Assert-Host ((Test-Path -LiteralPath $meta.worktreeDir) -and -not (Test-Path -LiteralPath (Join-Path $runFolder 'apply.json')) -and [IO.File]::ReadAllText((Join-Path $runFolder 'exit.txt')).Trim() -eq '130') 'cancel never applies and publishes 130'
    } else {
      if ($scenario -eq 'conflict') { Write-HostFixture $tracked "concurrent edit`n" }
      if ($scenario -eq 'observer-gone') { $process.Kill(); $process.WaitForExit() }
      Write-HostFixture (Join-Path $runFolder 'fake-release') 'go'
      Wait-HostCondition { Test-Path -LiteralPath (Join-Path $runFolder 'exit.txt') } "$scenario durable completion"
      $expected = if ($scenario -eq 'conflict') { 77 } else { 0 }
      Assert-Host ([IO.File]::ReadAllText((Join-Path $runFolder 'exit.txt')).Trim() -eq [string]$expected) "$scenario final exit $expected"
      $marker = [IO.File]::ReadAllText((Join-Path $runFolder 'apply.json'))
      $applied = $marker | ConvertFrom-Json
      if ($scenario -eq 'conflict') {
        Assert-Host ($applied.status -eq 'conflict' -and (Test-Path -LiteralPath $meta.worktreeDir) -and [IO.File]::ReadAllText($tracked) -ceq "concurrent edit`n") 'conflict keeps both versions'
      } else {
        Assert-Host ($applied.status -eq 'applied' -and -not (Test-Path -LiteralPath $meta.worktreeDir) -and [IO.File]::ReadAllText($tracked) -ceq ($baseText + "fake edit`n") -and [IO.File]::ReadAllText((Join-Path $repo 'a.txt')) -ceq 'fake new file') "$scenario wrapper brought back edits"
      }
      Wait-HostCondition { [IO.File]::ReadAllText((Join-Path $runFolder 'session.txt')) -eq 'fake-final-id' } "$scenario completion telemetry"
      $attached = Invoke-HostDispatcher @('-Attach',$meta.runId)
      Assert-Host ($attached.Code -eq $expected -and $attached.Text.Contains('grok patch:') -and [IO.File]::ReadAllText((Join-Path $runFolder 'apply.json')) -ceq $marker) "$scenario attach replays without reapplying"
      $status = Invoke-HostDispatcher @('-Status')
      $expectedState = if ($expected) { 'failed 77' } else { 'done' }
      Assert-Host ($status.Code -eq 0 -and $status.Text.Contains($expectedState)) "$scenario status"
      if ($scenario -eq 'applied') {
        $undo = Invoke-HostDispatcher @('-Undo',$meta.runId)
        Assert-Host ($undo.Code -eq 0 -and [IO.File]::ReadAllText($tracked) -ceq $baseText -and -not [IO.File]::Exists((Join-Path $repo 'a.txt'))) 'hidden Grok run can be undone'
      }
      Wait-HostCondition { [IO.File]::ReadAllText((Join-Path $env:CODEX_DO_STATE_DIR 'runs/notify.log')).Contains("|$($meta.runId)|") } "$scenario notification"
    }
    if (-not $process.HasExited) { Assert-Host ($process.WaitForExit(15000)) "$scenario observer ended" }
    Wait-HostCondition { $null -eq (Get-Process -Id $meta.wrapperPid -ErrorAction SilentlyContinue) } "$scenario wrapper ended"
  }
} catch { $failed++; Write-Host $_.Exception.Message }
finally {
  # Stop launchers first; discover even runs that failed before fake-started.json was published.
  foreach ($process in $launchers) {
    if (-not $process.HasExited) { $process.Kill(); $process.WaitForExit() }
    $process.Dispose()
  }
  foreach ($folder in @(Get-ChildItem -LiteralPath (Join-Path $env:CODEX_DO_STATE_DIR 'runs') -Directory -ErrorAction SilentlyContinue)) {
    $metaPath = Join-Path $folder.FullName 'run.json'
    if (Test-Path -LiteralPath $metaPath) {
      $meta = [IO.File]::ReadAllText($metaPath) | ConvertFrom-Json
      if ($meta.wrapperPid -gt 0) {
        $cleanup = Invoke-HostDispatcher @('-Cancel',$meta.runId)
        if ($cleanup.Code -ne 0) { $failed++; Write-Host "FAIL: cleanup $($meta.runId): $($cleanup.Text)" }
      }
    }
  }
  foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name], 'Process') }
  $resolved = [IO.Path]::GetFullPath($fixture)
  if ((Split-Path -Parent $resolved) -ne $tempRoot -or (Split-Path -Leaf $resolved) -notlike 'grok-engine-e2e-*') { throw 'unsafe host fixture cleanup path' }
  if ($failed) { Write-Host "Host evidence retained: $resolved" }
  elseif (Test-Path -LiteralPath $resolved) { Remove-Item -LiteralPath $resolved -Recurse -Force }
}
Write-Host "PASS: $passed FAIL: $failed"
if ($failed) { exit 1 }
