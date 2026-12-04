param(
  [string]$StateDir = (Join-Path $env:USERPROFILE '.claude\state'),
  [string]$SpecFile,
  [switch]$WhatIf,
  [int]$BatchSize = 40,
  [int]$TimeoutSec = 180,
  [scriptblock]$Classifier
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'review-findings-lib.ps1')

function Read-ClassificationRows([string]$Path) {
  if (-not [IO.File]::Exists($Path)) { return }
  $stream = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')
  try {
    $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8)
    $number = 0
    while ($null -ne ($line = $reader.ReadLine())) {
      $number++
      if ([string]::IsNullOrWhiteSpace($line)) { continue }
      try {
        if (-not (Test-ReviewJsonTokens $line)) { throw 'invalid JSON token' }
        $row = ConvertFrom-Json -InputObject $line -ErrorAction Stop
        if ($row -isnot [pscustomobject]) { throw 'expected an object' }
      } catch { throw "$([IO.Path]::GetFileName($Path)) line $number is invalid" }
      $row
    }
  } finally {
    if ($reader) { $reader.Dispose() }
    $stream.Dispose()
  }
}

function Get-PendingReviewFindings($Row) {
  if ($Row.mode -cne 'model' -or -not $Row.findings.Count) { return }
  if ($Row.engine -cne 'codex' -and ($null -ne $Row.engine -or $Row.model -cnotlike 'gpt-*')) { return }
  if (-not $Row.utc -or -not $violations.ContainsKey($Row.utc)) { return }
  $violation = $violations[$Row.utc]
  if ($null -eq $violation) { return }
  if ($SpecFile) {
    if (-not $Row.specFile) { return }
    $packet = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Row.specFile)
    if (-not [string]::Equals($packet, $SpecFile, [StringComparison]::OrdinalIgnoreCase)) { return }
  }
  for ($i = 0; $i -lt $Row.findings.Count; $i++) {
    $seed = 'c' + $i
    $id = (New-FindingFact -Utc $Row.utc -IdSeed $seed).id
    if (-not $knownIds.Add($id)) { continue }
    $finding = $Row.findings[$i]
    $fields = @{
      Utc=$Row.utc; IdSeed=$seed; Source='codex-review'; Layer=2; Severity=$finding.severity
      Title=(Get-CleanFindingTitle -Title $finding.title -Location $finding.location); Location=$finding.location
      Reviewer=$Row.model; Dir=$Row.dir; SpecFile=$Row.specFile; SpecSha=$violation.specSha; RunId=$violation.runId; Quote=$null
    }
    [pscustomobject]@{ Finding=$finding; Fields=$fields }
  }
}

function Get-ClassifierDescendants([int]$LauncherId, [datetime]$StartedUtc, [object[]]$Processes) {
  # The root may have exited while an inherited pipe is still open. Walk from its
  # recorded identity and reject edges where a PID's supposed child predates it.
  $tree = [Collections.Generic.List[object]]::new()
  $seen = [Collections.Generic.HashSet[int]]::new()
  $tree.Add([pscustomobject]@{ ProcessId=$LauncherId; CreationDate=$StartedUtc })
  [void]$seen.Add($LauncherId)
  for ($i = 0; $i -lt $tree.Count; $i++) {
    $parent = $tree[$i]
    foreach ($row in $Processes) {
      if ($row.ParentProcessId -eq $parent.ProcessId -and $row.CreationDate -and
          $row.CreationDate.ToUniversalTime() -ge $parent.CreationDate.ToUniversalTime() -and $seen.Add($row.ProcessId)) {
        $tree.Add($row)
      }
    }
  }
  for ($i = $tree.Count - 1; $i -gt 0; $i--) { $tree[$i] }
}

function Stop-ClassifierTree([Diagnostics.Process]$Launcher, [int]$LauncherId, [datetime]$StartedUtc) {
  $failures = [Collections.Generic.List[string]]::new()
  $descendants = @()
  # Supervisor touch-up 2026-12-04 (K18-B L2 round 2 P1): a live launcher's tree goes down by its exact PID first, so a failed CIM lookup or a late child cannot survive.
  if ($Launcher -and -not $Launcher.HasExited) { & taskkill.exe /T /F /PID $LauncherId 2>&1 | Out-Null }
  try {
    $snapshot = @(Get-CimInstance -ClassName Win32_Process -Property ProcessId,ParentProcessId,CreationDate -ErrorAction Stop)
    $descendants = @(Get-ClassifierDescendants $LauncherId $StartedUtc $snapshot)
  } catch { $failures.Add("CIM lookup: $($_.Exception.Message)") }

  foreach ($node in ($descendants + @([pscustomobject]@{ ProcessId=$LauncherId }))) {
    $isLauncher = $node.ProcessId -eq $LauncherId
    $target = if ($isLauncher) { $Launcher } else { Get-Process -Id $node.ProcessId -ErrorAction SilentlyContinue }
    if (-not $target) { continue }
    try {
      if ($target.HasExited) { continue }
      if (-not $isLauncher) {
        # Pin the PID and compare the live creation time at the snapshot's precision.
        [void]$target.Handle
        $live = $target.StartTime.ToUniversalTime()
        $created = $node.CreationDate.ToUniversalTime()
        $millisecond = [TimeSpan]::TicksPerMillisecond
        $precision = if ($created.Ticks % $millisecond -eq 0) { $millisecond } else { 10 }
        if ($live -lt $StartedUtc -or $live.Ticks - ($live.Ticks % $precision) -ne $created.Ticks) { continue }
      }
      Stop-Process -InputObject $target -Force -ErrorAction Stop
      $target.WaitForExit()
    } catch {
      $failures.Add("PID $($node.ProcessId): $($_.Exception.Message)")
    } finally { if (-not $isLauncher) { $target.Dispose() } }
  }
  if ($failures.Count) { throw "classifier timed out; cleanup for launcher PID $LauncherId failed: $($failures -join '; ')" }
}

function Invoke-CodexClassifier([string]$Prompt) {
  $bin = $env:CODEX_DO_BIN
  if (-not $bin -and $env:APPDATA) {
    $bin = Join-Path $env:APPDATA 'npm\codex.cmd'
    if (-not [IO.File]::Exists($bin)) { $bin = $null }
  }
  if (-not $bin) { $bin = 'codex' }
  $exe = (Get-Command -Name $bin -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
  $temp = Join-Path ([IO.Path]::GetTempPath()) ('review-classify-' + [guid]::NewGuid().ToString('N'))
  $process = $null
  $streams = @{}
  try {
    [IO.File]::WriteAllText("$temp.in", $Prompt, [Text.UTF8Encoding]::new($false))
    # Expand quoted paths from the child's environment once. Keep the temp file handles
    # in this process so a surviving descendant cannot hold them open.
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $env:ComSpec
    $start.WorkingDirectory = if ($StateDir.StartsWith('\\')) { $env:TEMP } else { $StateDir }
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.EnvironmentVariables['REVIEW_CLASSIFY_EXE'] = $exe
    $start.EnvironmentVariables['REVIEW_CLASSIFY_DIR'] = $StateDir.Replace('\','/')
    $start.Arguments = '/d /v:off /s /c ""%REVIEW_CLASSIFY_EXE%" exec --ignore-user-config -m gpt-6.2-sol -s read-only --skip-git-repo-check -c model_reasoning_effort=\"low\" -C "%REVIEW_CLASSIFY_DIR%" -"'
    $streams.in = [IO.File]::OpenRead("$temp.in")
    $streams.out = [IO.File]::Create("$temp.out")
    $streams.err = [IO.File]::Create("$temp.err")
    $process = [Diagnostics.Process]::Start($start)
    $launcherId = $process.Id
    $launcherStartedUtc = $process.StartTime.ToUniversalTime()
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $limit = $TimeoutSec * 1000
    $outTask = $process.StandardOutput.BaseStream.CopyToAsync($streams.out)
    $errTask = $process.StandardError.BaseStream.CopyToAsync($streams.err)
    $inputTask = $streams.in.CopyToAsync($process.StandardInput.BaseStream)
    $finished = $inputTask.Wait($limit)
    if ($finished) {
      $process.StandardInput.BaseStream.Close()
      $finished = $process.WaitForExit([int][Math]::Max(0, $limit - $timer.ElapsedMilliseconds))
    }
    if ($finished) {
      $finished = [Threading.Tasks.Task]::WaitAll(@($outTask, $errTask), [int][Math]::Max(0, $limit - $timer.ElapsedMilliseconds))
    }
    if (-not $finished) {
      Stop-ClassifierTree $process $launcherId $launcherStartedUtc
      throw "classifier timed out after $TimeoutSec seconds"
    }
    if ($process.ExitCode) { throw "Codex exited $($process.ExitCode)" }
    $streams.out.Close()
    return [IO.File]::ReadAllText("$temp.out", [Text.Encoding]::UTF8)
  } finally {
    foreach ($stream in $streams.Values) { $stream.Dispose() }
    if ($process) {
      $process.StandardInput.BaseStream.Dispose()
      $process.StandardOutput.Dispose()
      $process.StandardError.Dispose()
      $process.Dispose()
    }
    foreach ($ext in 'in','out','err') { [IO.File]::Delete("$temp.$ext") }
  }
}

# Intent: classify Line's missing-block reviews once and keep failed batches out of the fact log.
# Status: serialized writers, lock-free preview. Next: host backfill. Blockers: none. Confidence: isolated CLI and retry tests.
if ($BatchSize -lt 1) { Write-Output 'review-classify: BatchSize must be positive'; exit 2 }
if ($TimeoutSec -lt 0 -or $TimeoutSec -gt 2147483) { Write-Output 'review-classify: TimeoutSec outside supported range'; exit 2 }
$StateDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($StateDir)
if ($SpecFile) { $SpecFile = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($SpecFile) }
$factsPath = Join-Path $StateDir 'findings.jsonl'
$lock = $null
try {
  if (-not $WhatIf) {
    [void][IO.Directory]::CreateDirectory($StateDir)
    try {
      $lockPath = Join-Path $StateDir 'review-classify.lock'
      $lockExisted = [IO.File]::Exists($lockPath)
      $lock = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
    } catch [IO.IOException] {
      if (($_.Exception.HResult -band 0xffff) -ne 32) { throw }
      Write-Output 'review-classify: lock held'
      exit 4
    }
  }
  $knownIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
  $violations = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
  Read-ClassificationRows $factsPath | ForEach-Object {
    if ($_.id) { [void]$knownIds.Add($_.id) }
    if ($_.utc -and $_.source -ceq 'codex-review' -and $_.kind -ceq 'format-violation' -and $_.title -ceq 'Review findings block missing') {
      if ($violations.ContainsKey($_.utc)) { $violations[$_.utc] = $null }
      else { $violations.Add($_.utc, $_) }
    }
  }
  $batches = [Collections.Generic.List[object]]::new()
  $batch = [Collections.Generic.List[object]]::new()
  $reviews = 0
  $count = 0
  Read-ClassificationRows (Join-Path $StateDir 'reviews.jsonl') | ForEach-Object {
    $pending = @(Get-PendingReviewFindings $_)
    if ($pending.Count) {
      if ($batch.Count -and $batch.Count + $pending.Count -gt $BatchSize) {
        $batches.Add($batch.ToArray())
        $batch.Clear()
      }
      $batch.AddRange($pending)
      $reviews++
      $count += $pending.Count
    }
  }
  if ($batch.Count) { $batches.Add($batch.ToArray()) }
  $summary = "review-classify: reviews=$reviews findings=$count batches=$($batches.Count)"
  if ($WhatIf) { Write-Output "$summary other=unknown"; exit 0 }

  $other = 0
  if ($count) {
    $categories = @(Get-ReviewDefectCategories)
    $facts = [Collections.Generic.List[object]]::new()
    try {
      foreach ($group in $batches) {
        $prompt = New-FindingClassifierPrompt -Findings $group.Finding -Categories $categories
        if ($Classifier) {
          $global:LASTEXITCODE = 0
          $answer = & $Classifier $prompt
          if ($global:LASTEXITCODE -ne 0) { throw "injected classifier exited $global:LASTEXITCODE" }
        } else { $answer = Invoke-CodexClassifier $prompt }
        $parsed = ConvertFrom-FindingClassifierAnswer -Text ($answer -join "`n") -Count $group.Length -Categories $categories
        if ($parsed.Status -ne 'ok') { throw "classifier answer $($parsed.Status)" }
        for ($i = 0; $i -lt $group.Length; $i++) {
          $category = $parsed.Categories[$i]
          if ($category -ceq 'other') { $other++ }
          $fields = $group[$i].Fields
          $facts.Add((New-FindingFact @fields -Category $category))
        }
      }
    } catch { Write-Output "review-classify: $($_.Exception.Message)"; exit 3 }

    $manifestDir = [IO.Directory]::CreateDirectory((Join-Path $StateDir 'review-classify')).FullName
    do {
      $manifest = Join-Path $manifestDir ((Get-Date -Format 'yyyyMMdd-HHmmss') + '.json')
      if (-not [IO.File]::Exists($manifest)) { break }
      Start-Sleep -Milliseconds 100
    } while ($true)
    # Publish a complete rollback manifest before any fact can become visible.
    $staged = $manifest + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
      [IO.File]::WriteAllText($staged, (ConvertTo-Json -InputObject @($facts.id) -Compress))
      [IO.File]::Move($staged, $manifest)
      try { Add-FindingFacts -Path $factsPath -Facts $facts.ToArray() }
      catch { [IO.File]::Delete($manifest); throw }
    } catch { Write-Output "review-classify: $($_.Exception.Message)"; exit 3 }
    finally { [IO.File]::Delete($staged) }
  }
  Write-Output "$summary other=$other"
  exit 0
} catch { Write-Output "review-classify: $($_.Exception.Message)"; exit 2 }
finally {
  if ($lock) {
    $lock.Dispose()
    try { if (-not $lockExisted) { [IO.File]::Delete($lockPath) } } catch [IO.IOException] {
      # Another classifier can acquire the file between close and delete.
      if (($_.Exception.HResult -band 0xffff) -ne 32) { throw }
    }
  }
}
