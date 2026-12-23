# Intent: test Line's retention policy offline. Status: A3. Next: host checks.
# Blockers: none. Confidence: process and fixture assertions below.
. (Join-Path $PSScriptRoot 'test-lib.ps1')
$tool = Join-Path $PSScriptRoot '..\bin\docker-gc.ps1'
$root = New-TestFolder
$state = "$root\state"
$keep = "$root\keep.json"
$report = "$state\docker-gc-report.json"
$usage = "$state\docker-usage.json"
$shim = "$root\fake docker.cmd"
$log = "$state\cleanup.log"
$backup = "$root\volume backups"
$before = $env:CODEX_DO_STATE_DIR, $env:DOCKER_GC_DOCKER, $env:GC_TEST
$now = [datetime]::UtcNow
$old = $now.AddDays(-90).ToString('o')
$recent = $now.AddDays(-1).ToString('o')
$exitTime = $now.AddDays(-35).ToString('o')
$hex = 'a' * 64
$anon = @{'com.docker.volume.anonymous'=''}
$missing = "$root\missing-dir"

function Write-Fixture($Name, $Data) {
  [IO.File]::WriteAllText("$root\$Name", ($Data -join [Environment]::NewLine))
}
function Image-Id([int]$Number) { 'sha256:' + $Number.ToString('x64') }
function Add-Row($Kind, $Values) {
  $key = if ($Kind -eq 'volume') { 'Name' } else { 'ID' }
  $lists[$Kind] += (ConvertTo-Json -Compress -InputObject @{$key=$Values[0]})
  $details[$Kind] += (ConvertTo-Json -Compress -Depth 6 -InputObject $Values)
}
function Add-Volume($Name, $Labels, $Date = $old) {
  Add-Row volume @($Name, $Labels, $Date)
}
function Add-Container($Letter, $Name, $Number, $Running, $Finished, $Dir, $Volumes, $Project = '', $Labels = @{}) {
  $labels += @{'com.docker.compose.project.working_dir'=$Dir; 'com.docker.compose.project'=$Project}
  $mounts = @(foreach ($v in $Volumes) { @{Type='volume'; Name=$v} })
  Add-Row container @(($Letter*64), "/$Name", (Image-Id $Number), 'app:latest', $labels,
    $Running, $old, $Finished, $mounts, $old)
}
function Invoke-Inventory([int]$Expected, [string[]]$Options = @()) {
  $out = & powershell -NoProfile -File $tool -KeepFile $keep @Options 2>&1
  $code = $LASTEXITCODE
  if ($code -ne $Expected) { throw "exit $code expected $Expected for $Options. $out" }
  $script:output = $out -join ' '
  if (Test-Path -LiteralPath $report) { $script:result = Get-Content -Raw -Encoding UTF8 -LiteralPath $report | ConvertFrom-Json }
}
function Check-Item($Id, $Class, $Reason = '*') {
  $rows = @($result.items | Where-Object id -eq $Id)
  Assert-True ($rows.Count -eq 1 -and $rows[0].class -eq $Class -and $rows[0].reason -and
    $rows[0].reason -like $Reason) "$Id $Class $Reason"
  return $rows[0]
}
function Check-Incomplete {
  Assert-True ($result.complete -eq $false -and $result.deadBytes -eq 0 -and
    @($result.items | Where-Object { $_.class -ne 'KEEP' -and
      ($_.class -ne 'CANDIDATE' -or $_.reason -ne 'inventory-incomplete') }).Count -eq 0) 'incomplete fails closed'
}
try {
  [void][IO.Directory]::CreateDirectory($state)
  $env:CODEX_DO_STATE_DIR = $state
  $env:DOCKER_GC_DOCKER = $shim
  $env:GC_TEST = $root
  Write-Fixture 'fake docker.cmd' @'
@echo off
setlocal
cd /d "%GC_TEST%"
>>calls echo %*
if "%1 %2"=="volume rm" goto write
if "%1"=="rm" goto write
if "%1"=="rmi" goto write
if "%1"=="run" goto write
if "%1"=="builder" goto write
>>reads echo %*
if "%1"=="info" (
  if exist engine-down goto error
  if exist engine-change if exist inventoried (
    echo other
    exit /b 0
  )
  if exist engine-after if exist attempted (
    echo other
    exit /b 0
  )
  if exist read-slow if exist attempted goto slow
  echo original
  exit /b 0
)
if "%1 %2"=="image inspect" (
  if exist no-helper goto error
  type helper
  exit /b 0
)
if "%1"=="ps" (
  if exist ps-error goto error
  if exist busy echo attached
  if exist busy-after if exist verified echo attached
  exit /b 0
)
if "%1"=="version" (
  if exist engine-slow goto slow
  echo ok
  exit /b 0
)
if "%1 %2"=="system df" (
  if exist df-error exit /b 2
  if exist df-slow goto slow
  type df
  exit /b 0
)
if "%1 %2"=="buildx du" type cache & exit /b 0
if "%1"=="inspect" (
  if "%3"=="image" if not "%~5"=="[{{json .Id}},{{json .RepoTags}},{{json .RepoDigests}},{{json .Created}},{{json .Size}},{{json (index .Config `Labels`)}}]" goto error
  if "%7"=="" if exist inventoried goto target
  if "%3"=="container" if exist inventoried if exist new-containers (
    type new-containers
    exit /b 0
  )
  if "%3"=="container" echo done>inventoried
  if "%3"=="container" if exist hold if not exist second (
    copy /y container.details first.details >nul
    echo waiting>waiting
    powershell -NoProfile -Command "while (Test-Path hold) { Start-Sleep -Milliseconds 50 }"
    type first.details
    exit /b 0
  )
  type %3.details
  exit /b 0
)
if "%2"=="ls" type %1.list & exit /b 0
exit /b 9
:target
if exist inspect-error goto error
if exist new-usage copy /y new-usage state\docker-usage.json >nul
if exist lose-usage if exist state\docker-usage.json del state\docker-usage.json
if exist new-%3 (
  findstr /l /b /c:"[\"%6\"" new-%3
  exit /b 0
)
findstr /l /b /c:"[\"%6\"" %3.details
exit /b %errorlevel%
:write
>>writes echo %*
echo done>attempted
if exist change-keep echo.>>keep.json
if exist fail-first if not exist failed (
  echo done>failed
  goto error
)
if exist break-log (
  del state\cleanup.log
  mkdir state\cleanup.log
)
if exist write-slow goto slow
if "%1"=="builder" (
  if exist prune-fail (
    type prune-out
    type prune-err 1>&2
    goto error
  )
  if exist prune-warn (
    type prune-out
    type prune-err 1>&2
    exit /b 0
  )
  echo first^|part
  echo second
)
if not "%1"=="run" exit /b 0
:shift
if "%~1"=="" exit /b 9
if "%~1"=="tzf" (
  if exist verify-fail goto error
  if exist publish-race for /f "tokens=1-3 delims=." %%A in ("%~nx2") do echo original>"volume backups\%%A.%%B.%%C"
  echo done>verified
  exit /b 0
)
if "%~1"=="czf" (
  if exist tar-fail goto error
  if exist missing-archive exit /b 0
  if exist zero-byte (
    type nul >"volume backups\%~nx2"
  ) else (
    echo data>"volume backups\%~nx2"
  )
  exit /b 0
)
shift
goto shift
:error
exit /b 8
:slow
powershell -NoProfile -Command "[IO.File]::WriteAllText('child',[string]$PID); Start-Sleep -Seconds 45"
'@
  $lists = @{}; $details = @{}
  foreach ($kind in 'container','image','volume') { $lists[$kind] = @(); $details[$kind] = @() }
  Add-Volume orphan $anon
  Add-Volume fresh $anon $recent
  Add-Volume $hex $null
  Add-Volume stopped $anon
  Add-Volume active $anon
  Add-Volume safe-vol $anon
  Add-Volume named @{}
  Add-Volume gone @{'com.docker.compose.project.working_dir'=$missing} $recent
  Add-Volume via-project @{'com.docker.compose.project'='gone-project'} $recent
  Add-Volume wsl @{'com.docker.compose.project.working_dir'='\\wsl.localhost\Ubuntu\missing'} $recent
  Add-Volume tracked @{}
  Add-Volume unknown $anon
  for ($n = 1; $n -le 8; $n++) {
    $tags = @(); $digests = @()
    if ($n -eq 3) { $tags = @('app:latest') }
    if ($n -eq 4) { $digests = @('alt@sha256:other',"repo@sha256:$hex") }
    if ($n -eq 5) { $tags = @('old:1','old:2') }
    if ($n -eq 6) { $tags = @('alt:1','protected:1') }
    if ($n -eq 7) { $tags = @('used:1') }
    Add-Row image @((Image-Id $n), $tags, $digests, $old, 100, @{})
  }
  Add-Container b live 3 $true '0001-01-01T00:00:00Z' $missing @('active') 'project'
  Add-Container c stopped-db 2 $false $exitTime $root @('stopped')
  Add-Container d gone-app 2 $false $recent $missing @() 'gone-project'
  Add-Container e linux 2 $false $recent '/home/line' @()
  Add-Container f protected 2 $false $exitTime $root @()
  foreach ($kind in $lists.Keys) {
    Write-Fixture "$kind.list" $lists[$kind]
    Write-Fixture "$kind.details" $details[$kind]
  }
  Write-Fixture cache @(
    (@{ID='one';Size=123;LastUsedAt=$exitTime;CreatedAt=$old} | ConvertTo-Json -Compress)
    (@{ID='two';Size=7;LastUsedAt=$null;CreatedAt=$old} | ConvertTo-Json -Compress)
    (@{ID='new';Size=50;LastUsedAt=$recent;CreatedAt=$old} | ConvertTo-Json -Compress)
  )
  $df = @('Images space usage:', 'orphan   0   99GB', 'Local Volumes space usage:', '',
    'VOLUME NAME     LINKS     SIZE','orphan  0  2.47GB','named  0  36 B',"$hex  0  36B",'',
    'Build cache usage: 0B','unknown  0  99GB')
  Write-Fixture df $df
  $good = '{"images":["repo@sha256:a*","protected:*","' + (Image-Id 8) + '"],"containers":["ffff*"],"volumes":["safe-*"]}'
  Write-Fixture keep.json $good
  [IO.File]::WriteAllText($usage, (ConvertTo-Json @{tracked=$recent; 'used:1'=$recent}))
  Invoke-Inventory 0
  Assert-True ($result.complete -is [bool] -and $result.complete -and $result.utc -match 'Z$' -and
    $result.items.Count -eq 26 -and $result.deadBytes -eq 2470000100 -and $result.candidateBytes -eq 302) 'complete, counts and known sizes'
  Assert-True ([IO.File]::ReadAllBytes($report)[0] -eq 123 -and $output -match 'estimate' -and
    $output -match 'DEAD' -and $output -match 'CANDIDATE' -and $output -match 'KEEP') 'no BOM and class estimates'
  $orphan = Check-Item orphan DEAD
  Assert-True ($orphan.bytes -eq 2470000000 -and $orphan.evidence -match 'CreatedAt') 'empty anonymous label and decimal GB'
  Assert-True ($null -eq (Check-Item unknown DEAD).bytes) 'absent df row stays null'
  Assert-True ((Check-Item named CANDIDATE).bytes -eq 36 -and (Check-Item $hex CANDIDATE).bytes -eq 36) 'named including hex, spaced and compact bytes'
  foreach ($v in 'fresh','wsl','active','safe-vol') { $null = Check-Item $v KEEP }
  foreach ($v in 'gone','via-project') { $null = Check-Item $v CANDIDATE }
  $seen = Check-Item tracked KEEP
  Assert-True ($seen.evidence -match 'usage' -and $seen.lastUsedUtc -eq $recent) 'usage precedes creation'
  $ref = Check-Item stopped KEEP 'referenced-by-stopped:stopped-db'
  Assert-True ($ref.lastUsedUtc -eq $exitTime -and $ref.evidence -match 'FinishedAt') 'stopped volume last use'
  $null = Check-Item (Image-Id 1) DEAD
  $ref = Check-Item (Image-Id 2) KEEP 'referenced-by-stopped:*'
  Assert-True ($ref.lastUsedUtc -eq $recent) 'newest of multiple references'
  $null = Check-Item (Image-Id 5) CANDIDATE
  foreach ($i in 3,4,6,7,8) { $null = Check-Item (Image-Id $i) KEEP }
  foreach ($letter in 'b','e','f') { $null = Check-Item ($letter*64) KEEP }
  foreach ($letter in 'c','d') { $null = Check-Item ($letter*64) CANDIDATE }
  $cache = @($result.items | Where-Object kind -eq buildcache)
  Assert-True ($cache.Count -eq 1 -and $cache[0].class -eq 'CANDIDATE' -and $cache[0].bytes -eq 130) 'one old cache aggregate'
  Write-Fixture df ($df -replace 'VOLUME NAME','NAME')
  Invoke-Inventory 0 @('-Report','-AnonGraceDays','91')
  Assert-True ((Check-Item orphan KEEP).bytes -eq 2470000000) 'short header and extended grace'
  . (Import-TestFunctions $tool)
  & {
    $complete = $true; $keepMap = @{}; $usage = @{}; $OnceGraceDays = 1
    $now = Get-Utc '2028-03-01T00:00:00Z'
    $v = @{Kind='volume'; Id='clock'; Lifetime='once'; CreatedAt=$now.AddDays(-1)}
    Assert-True ((Get-ReportItem $v).reason -eq 'lifetime-once-waiting') 'grace equality'
    $v.CreatedAt = $v.CreatedAt.AddTicks(-1)
    Assert-True ((Get-ReportItem $v).reason -eq 'lifetime-once') 'one tick past grace'
    $usage.clock = $now.AddHours(-1).ToString('o')
    Assert-True ((Get-ReportItem $v).reason -eq 'lifetime-once-waiting') 'inside grace by usage'
    $usage.clock = $old
    $v.CreatedAt = $now.AddHours(-1)
    Assert-True ((Get-ReportItem $v).reason -eq 'lifetime-once-waiting') 'creation beats stale usage'
    $v.Lifetime = 'until=2028-02-29'
    Assert-True ((Get-ReportItem $v).reason -eq 'lifetime-expired') 'leap day expires at UTC midnight'
    $now = $now.AddTicks(1)
    Assert-True ((Get-ReportItem $v).reason -eq 'lifetime-expired') 'after midnight'
    $now = $now.AddTicks(-2)
    $item = Get-ReportItem $v
    Assert-True ($item.class -eq 'KEEP' -and $item.reason -eq 'lifetime-until-2028-02-29') 'before midnight'
    $now = [datetime]::MaxValue
    $v.Lifetime = 'until=9999-12-31'
    Assert-True ((Get-ReportItem $v).class -eq 'KEEP') 'last calendar day never overflows'
  }
  # Docker Desktop 4.87, captured by Line on 2026-12-12. The recent variant
  # must be excluded even when its creation date is much older.
  $captured = '{"CreatedAt":"2026-11-24 12:11:39.945697716 +0000 UTC","Description":"pulled from docker.io/library/python:3.12-slim@sha256:...","ID":"2ejwu38yx6aw2t6ijapg8t9gk","LastUsedAt":"2 weeks ago","Mutable":false,"Parents":null,"Reclaimable":true,"Shared":true,"Size":"0B","Type":"regular","UsageCount":1}'
  $threeDays = $captured.Replace('2 weeks ago','3 days ago').Replace('2ejwu38yx6aw2t6ijapg8t9gk','recent')
  $originalCache = [IO.File]::ReadAllText("$root\cache")
  Write-Fixture cache @($captured, $threeDays)
  Invoke-Inventory 0
  $row = Check-Item buildcache CANDIDATE 'cache-over-7d'
  Assert-True ($result.complete -and $result.deadBytes -eq 2470000100 -and $row.name -eq '1 entries' -and
    $row.bytes -eq 0 -and $row.evidence -eq 'LastUsedAt-approx' -and
    $row.lastUsedUtc -eq (Get-Utc $result.utc).AddDays(-14).ToString('o')) 'Buildx relative dates preserve DEAD results'
  Write-Fixture cache @('{', '{"ID":"invalid","CreatedAt":"bad"}', $captured,
    '{"ID":"old","Size":"1.257GB","LastUsedAt":"3 months ago"}',
    '{"ID":"older","Size":"36 B","LastUsedAt":"2 years ago"}')
  Invoke-Inventory 0
  $row = Check-Item buildcache CANDIDATE '*skipped=2*'
  Assert-True ($result.complete -and $row.bytes -eq 1257000036 -and $row.name -eq '3 entries') 'bad lines isolated, decimal sizes summed'
  Write-Fixture cache @('{', $threeDays)
  Invoke-Inventory 0
  $row = Check-Item buildcache KEEP '*skipped=1*'
  Assert-True ($result.complete -and $null -eq $row.lastUsedUtc) 'skips visible without claiming old cache'
  Write-Fixture cache $originalCache
  & {
    $clock = Get-Utc '2026-12-12T12:00:00Z'
    function Invoke-DockerRead($Arguments) { $lines }
    $lines = $captured.Replace('2 weeks ago','unknown').Replace('0B','invalid')
    $entry = Get-OldCache $clock
    Assert-True ($entry.Evidence -eq 'CreatedAt' -and $null -eq $entry.Bytes -and
      $entry.Last -eq (Get-Utc '2026-11-24T12:11:39.945697716Z')) 'unknown age falls back to Go UTC, invalid size stays null'
    $lines = $lines.Replace('unknown','2026-11-24Tinvalid')
    Assert-True ((Get-OldCache $clock).Evidence -eq 'CreatedAt') 'invalid ISO-like text falls back to creation'
    $lines = $lines.Replace('.945697716','')
    Assert-True ((Get-OldCache $clock).Last -eq (Get-Utc '2026-11-24T12:11:39Z')) 'Go time without fractions'
    $lines = '{"ID":"iso","Size":"0B","LastUsedAt":"2026-11-24T12:11:39.945697716Z"}'
    $entry = Get-OldCache $clock
    Assert-True ($entry.Evidence -eq 'LastUsedAt' -and $entry.Last -eq (Get-Utc '2026-11-24T12:11:39.945697716Z')) 'ISO cache use remains exact'
    $ages = @{
      'Less than a second ago'=0; 'About a minute ago'=60; 'About an hour ago'=3600
      '2 seconds ago'=2; '2 minutes ago'=120; '2 hours ago'=7200; '3 days ago'=259200
      '2 weeks ago'=1209600; '2 months ago'=5184000; '2 years ago'=63072000
    }
    foreach ($age in $ages.Keys) {
      Assert-True ((Get-ApproxCacheUtc $age $clock) -eq $clock.AddSeconds(-$ages[$age])) "Buildx age $age"
    }
    $lines = $captured.Replace('2 weeks ago','7 days ago')
    Assert-True ($null -eq (Get-OldCache $clock)) 'exact seven-day threshold excluded'
    function Invoke-DockerRead($Arguments) { throw 'command failed' }
    Assert-Throws { Get-OldCache $clock } 'Buildx command failures still propagate'
  }
  # A host-sized list must survive batching even with names that shadow PS members.
  & {
    $names = @('Keys','Count') + @(1..1631 | ForEach-Object { "data-$_" })
    function Invoke-DockerRead($Arguments) {
      if ($Arguments -like 'volume ls *') {
        return (($names | ForEach-Object { '{"Name":"' + $_ + '"}' }) -join [Environment]::NewLine)
      }
      if ($Arguments -notlike 'inspect --type volume *') { throw 'unexpected command' }
      $batchNames = ($Arguments -split '"')[-1].Trim().Split(' ')
      return (($batchNames | ForEach-Object { '["' + $_ + '",null,"' + $old + '"]' }) -join [Environment]::NewLine)
    }
    $bulk = @(Get-Objects volume)
    Assert-True ($bulk.Count -eq $names.Count) 'all 1633 volumes inspected across batches'
  }
  Assert-True (-not (Test-Older $now.AddDays(-3) $now 3)) 'exact grace boundary retained'
  Assert-True (Test-Older $now.AddDays(-3).AddTicks(-1) $now 3) 'one tick past grace'
  Invoke-Inventory 4 @('-AnonGraceDays','0')
  foreach ($bad in '{','{"volumes":"bad"}','{"images":[42]}','{"volumes":["orphan"],"volumes":[]}', '{images:[]}') {
    Write-Fixture keep.json $bad
    Invoke-Inventory 4
    Check-Incomplete
    $null = Check-Item active KEEP
    $null = Check-Item orphan CANDIDATE inventory-incomplete
  }
  $lock = [IO.File]::Open($keep, 'Open', 'ReadWrite', 'None')
  try {
    Invoke-Inventory 4
    Check-Incomplete
  } finally { $lock.Dispose() }
  [IO.File]::Delete($keep)
  Invoke-Inventory 0
  $null = Check-Item safe-vol DEAD
  Write-Fixture keep.json $good
  foreach ($flag in 'df-error','df-slow') {
    Write-Fixture $flag ''
    Invoke-Inventory 4 @('-TimeoutSec','2')
    Check-Incomplete
    $null = Check-Item safe-vol KEEP
    $null = Check-Item orphan CANDIDATE inventory-incomplete
    [IO.File]::Delete("$root\$flag")
  }
  Write-Fixture container.details @()
  Invoke-Inventory 4
  Check-Incomplete
  Write-Fixture container.details $details.container
  Write-Fixture engine-slow ''
  $timer = [Diagnostics.Stopwatch]::StartNew()
  Invoke-Inventory 0 @('-TimeoutSec','2')
  Assert-True ($timer.Elapsed.TotalSeconds -lt 15 -and $output -match 'docker-gc: engine unavailable' -and
    -not (Get-Process -Id ([int][IO.File]::ReadAllText("$root\child")) -ErrorAction SilentlyContinue)) 'engine timeout stops child tree'
  [IO.File]::Delete("$root\engine-slow")
  $env:DOCKER_GC_DOCKER = "$root\absent.cmd"
  Invoke-Inventory 4
  $env:DOCKER_GC_DOCKER = $shim

  # Pause the earlier snapshot before it can merge. Only the first process waits.
  Write-Fixture container.details ($details.container -replace '\[\{[^\]]*"active"[^\]]*\]', '[{"Type":"volume","Name":"active"},{"Type":"volume","Name":"before-only"}]')
  Write-Fixture hold ''
  $first = Start-Process powershell -WindowStyle Hidden -PassThru -ArgumentList "-NoProfile -File ""$tool"" -KeepFile ""$keep"" -Sample"
  try {
    $until = [datetime]::UtcNow.AddSeconds(15)
    while (-not (Test-Path "$root\waiting") -and [datetime]::UtcNow -lt $until -and -not $first.HasExited) {
      Start-Sleep -Milliseconds 50
    }
    Assert-True (Test-Path "$root\waiting") 'earlier sample is in flight'
    Write-Fixture container.details ($details.container -replace '\[\{[^\]]*"active"[^\]]*\]', '[{"Type":"volume","Name":"active"},{"Type":"volume","Name":"after-only"}]')
    Write-Fixture 'second' ''
    Invoke-Inventory 0 @('-Sample')
    $newer = [IO.File]::ReadAllText($usage) | ConvertFrom-Json
  } finally {
    [IO.File]::Delete("$root\hold")
    $first.WaitForExit()
  }
  $merged = [IO.File]::ReadAllText($usage) | ConvertFrom-Json
  Assert-True ($first.ExitCode -eq 0 -and $merged.tracked -eq $recent -and -not $merged.stopped) 'preserve prior keys, skip stopped'
  Assert-True ($merged.'before-only' -and $merged.'after-only' -and
    $merged.'before-only' -lt $merged.'after-only') 'each writer preserves distinct keys and sample times'
  foreach ($key in (Image-Id 3),'app:latest','active','project') {
    Assert-True ($merged.$key -and $merged.$key -eq $newer.$key) "parallel maximum $key"
  }
  [IO.File]::WriteAllText($usage, ('{"Case":"' + $old + '","case":"' + $recent + '"}'))
  Invoke-Inventory 0 @('-Sample')
  $raw = [IO.File]::ReadAllText($usage)
  Assert-True ($raw.Contains('"Case"') -and $raw.Contains('"case"')) 'case-sensitive usage keys survive'
  [IO.File]::WriteAllText($usage, '{')
  Invoke-Inventory 0 @('-Sample')
  $saved = @(Get-ChildItem -LiteralPath $state -Filter 'docker-usage.json.corrupt-*')
  Assert-True ($saved.Count -eq 1 -and [IO.File]::ReadAllText($saved[0].FullName) -eq '{' -and
    ([IO.File]::ReadAllText($usage) | ConvertFrom-Json).active) 'corrupt usage archived and restarted'
  foreach ($kind in $lists.Keys) { Write-Fixture "$kind.list" '' }
  Write-Fixture cache ''
  Write-Fixture df $df[2..4]
  Invoke-Inventory 0
  Assert-True ($result.complete -and $result.items -is [array] -and @($result.items).Count -eq 0) 'empty engine returns an empty array'
  $calls = @(Get-Content "$root\calls")
  Assert-True ($calls.Count -gt 0 -and @($calls -notmatch '^(version|inspect --type|(container|volume|image) ls|system df|buildx du)( |$)').Count -eq 0) 'only read-only Docker verbs'
  foreach ($kind in $lists.Keys) {
    Write-Fixture "$kind.list" $lists[$kind]
    Write-Fixture "$kind.details" $details[$kind]
  }
  Write-Fixture cache $originalCache
  Write-Fixture df $df
  Write-Fixture helper (Image-Id 9)
  Write-Fixture keep.json $good
  Write-Fixture state\docker-usage.json '{}'
  function Invoke-Cleanup([int]$Expected, [string[]]$Options, [string[]]$Flags = @()) {
    foreach ($file in 'inventoried','attempted','verified','failed','reads','writes','calls') {
      [IO.File]::Delete("$root\$file")
    }
    foreach ($flag in $Flags) { Write-Fixture $flag '' }
    try { Invoke-Inventory $Expected $Options }
    finally { foreach ($flag in $Flags) { [IO.File]::Delete("$root\$flag") } }
    $script:writes = @(Get-Content "$root\writes" -ErrorAction SilentlyContinue)
    $script:reads = @(Get-Content "$root\reads" -ErrorAction SilentlyContinue)
    if ($Expected -in 2,3,6) { Assert-True (!$writes.Count) "no writes for $Options $Flags" }
    foreach ($line in $writes) {
      if ($line -match '(^| )--all( |$)' -or
          ($line -notmatch '^run ' -and $line -ne 'builder prune -f --filter until=168h' -and $line -match '(^| )-[fv]( |$)')) {
        throw "unsafe write: $line"
      }
    }
  }
  foreach ($mix in '-Apply -Remove orphan','-PruneBuildCache','-Remove orphan -PruneBuildCache',
      '-BackupDir here','-HelperImage test','-NoBackup','-Apply -BackupDir here','-Apply -HelperImage test',
      '-Apply -NoBackup','-Report -Apply','-Sample -Apply','-Report -Remove orphan','-Sample -Remove orphan','-Report -Sample') {
    Invoke-Cleanup 2 $mix.Split(' ')
    Assert-True (!(Test-Path "$root\calls")) "no Docker for $mix"
  }
  # Exercise the native -File binder, including a name that would be removable.
  $parameters = (Get-Command $tool).ParameterSets.Parameters
  Assert-True ($parameters.Count -gt 0 -and !@($parameters | Where-Object Position -ge 0).Count) 'no positional parameters'
  $null = & powershell -NoProfile -File $tool -KeepFile $keep somename
  Assert-True ($LASTEXITCODE -eq 2 -and !(Test-Path "$root\calls")) 'bare argument rejected before Docker'
  Invoke-Cleanup 2 @('orphan')
  Assert-True (!(Test-Path "$root\calls")) 'bare volume name cannot select Remove'

  # Keep PowerShell and .NET in different directories with opposite exclusions.
  Write-Fixture state\keep.json '{"volumes":["orphan"]}'
  $processDir = [Environment]::CurrentDirectory
  Push-Location
  try {
    Set-Location -LiteralPath $state
    [Environment]::CurrentDirectory = $root
    $null = & $tool -KeepFile .\keep.json -Report
    $result = [IO.File]::ReadAllText($report) | ConvertFrom-Json
    $null = Check-Item orphan KEEP keep-file
    $null = Check-Item safe-vol DEAD
    $null = & $tool -KeepFile .\keep.json -Remove orphan
    Assert-True ($LASTEXITCODE -eq 2 -and !(Test-Path "$root\writes")) 'relative keep file protects orphan in PowerShell location'
    $null = & $tool -KeepFile .\keep.json -Remove safe-vol
    Assert-True ($LASTEXITCODE -eq 0 -and [IO.File]::ReadAllText("$root\writes").Trim() -ceq 'volume rm safe-vol') 'snapshot and recheck use the same resolved keep file'
  } finally {
    [Environment]::CurrentDirectory = $processDir
    Pop-Location
  }
  $apply = @('-Apply')
  $remove = @('-Remove','orphan')
  & {
    $drive = 90..65 | ForEach-Object { [char]$_ } | Where-Object { !(Get-PSDrive -Name $_ -ErrorAction SilentlyContinue) } | Select-Object -First 1
    if (!$drive) { throw 'no unavailable drive letter for keep path test' }
    $keep = "$($drive):\keep.json"
    foreach ($mode in $apply,$remove) {
      Invoke-Cleanup 4 $mode
      Assert-True (!$reads.Count -and !$writes.Count -and $output -ceq 'docker-gc: keep file missing or invalid') "$mode unresolved keep path"
    }
  }
  foreach ($mode in $apply,$remove) {
    [IO.File]::Delete($keep)
    Invoke-Cleanup 4 $mode
    Assert-True ($output -ceq 'docker-gc: keep file missing or invalid') "$mode missing file message"
    Assert-True (!$reads.Count -and !$writes.Count) "$mode missing keep file"
    Write-Fixture keep.json '{'
    Invoke-Cleanup 4 $mode
    Assert-True ($output -ceq 'docker-gc: keep file missing or invalid') "$mode malformed file message"
    Assert-True (!$reads.Count -and !$writes.Count) "$mode invalid keep file"
    Write-Fixture keep.json $good
    Invoke-Cleanup 4 $mode df-error
    Assert-True ($reads.Count -and !$writes.Count) "$mode incomplete"
    $lock = [IO.File]::Open($log, 'OpenOrCreate', 'ReadWrite', 'None')
    try {
      Invoke-Cleanup 4 $mode
      Assert-True (!$reads.Count -and !$writes.Count) "$mode log not appendable"
    } finally { $lock.Dispose() }
  }
  $mutex = [Threading.Mutex]::new($false, 'Global\docker-gc-apply')
  $locked = $mutex.WaitOne(0)
  try {
    if (!$locked) { throw 'apply mutex already in use' }
    Invoke-Cleanup 6 $apply
    Assert-True (!$reads.Count) 'mutex contention blocks inventory'
    Invoke-Cleanup 6 @('-Keep','volume:busy')
    Assert-True (!$reads.Count -and [IO.File]::ReadAllText($keep) -ceq $good) 'Keep shares the cleanup mutex'
  } finally {
    if ($locked) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
  }
  Invoke-Cleanup 0 $apply engine-down
  Assert-True (!$writes.Count -and $output -eq 'docker-gc: engine unavailable') 'engine down skips Apply'
  Invoke-Cleanup 3 $remove engine-down
  Invoke-Cleanup 4 $apply engine-change
  Assert-True (!$writes.Count) 'changed engine before first write'
  Invoke-Cleanup 4 $apply change-keep
  Assert-True ($writes.Count -eq 1) 'byte change even with same keep rules'
  Write-Fixture keep.json $good
  Invoke-Cleanup 0 $apply
  $deadImage = "rmi --no-prune $(Image-Id 1)"
  Assert-True ($writes.Count -eq 3 -and $writes -contains $deadImage -and
    $writes -contains 'volume rm orphan' -and $writes -contains 'volume rm unknown') 'Apply only DEAD, prune off'
  Assert-True ($output -match 'image removed=1 estimatedBytes=100 unknownSize=0' -and
    $output -match 'volume removed=2 estimatedBytes=2470000000 unknownSize=1' -and
    $output -match 'container removed=0' -and $output -notmatch 'freed') 'counts and estimates by kind'
  Invoke-Cleanup 0 @('-Apply','-PruneBuildCache')
  Assert-True ($writes.Count -eq 4 -and $writes[-1] -ceq 'builder prune -f --filter until=168h') 'exactly one prune'
  $lines = [IO.File]::ReadAllLines($log)
  Assert-True ([IO.File]::ReadAllBytes($log)[0] -ne 239 -and
    !@($lines -notmatch '^[^|]+Z\|(DELETE|SKIP|FAIL|BACKUP|PRUNE|UNCERTAIN)\|[^|]+:[^|]+\|[^|]*$').Count -and
    $lines[-1] -match '\|PRUNE\|.*first part +second') 'UTF-8 no BOM, pipe and newline escaping'

  foreach ($name in 'orphan,safe-vol','orphan,missing','orphan,','orphan, ,unknown',('c'*12),
      (Image-Id 1).Substring(0,20),'Orphan','OLD:1','buildcache') {
    Invoke-Cleanup 2 @('-Remove',$name)
  }
  Write-Fixture container.details ($details.container -replace '/linux','/orphan')
  Invoke-Cleanup 2 $remove
  Write-Fixture container.details $details.container
  $cid = 'c'*64
  $aliases = " stopped-db, $cid,old:2,old:1,$(Image-Id 5),orphan,orphan "
  Invoke-Cleanup 0 @('-Remove',$aliases)
  Assert-True ($writes.Count -eq 3 -and $writes -contains "rm $cid" -and
    $writes -contains "rmi --no-prune $(Image-Id 5)" -and $writes -contains 'volume rm orphan') 'exact aliases deduplicated, unrelated DEAD untouched'
  Write-Fixture keep.json '{}'
  Invoke-Cleanup 0 @('-Remove',"repo@sha256:$hex")
  Assert-True ($writes.Count -eq 1 -and $writes[0] -ceq "rmi --no-prune $(Image-Id 4)") 'explicit empty keep, digest alias'
  Write-Fixture keep.json $good

  foreach ($flag in 'busy','ps-error','inspect-error') {
    Invoke-Cleanup 0 $remove $flag
    Assert-True (!$writes.Count -and [IO.File]::ReadAllLines($log)[-1] -match '\|SKIP\|volume:orphan\|.+') "skip $flag"
  }
  Write-Fixture new-volume @(('["orphan",{"com.docker.volume.anonymous":""},"' + $recent + '"]'),
    ('["unknown",{},"' + $old + '"]'))
  Write-Fixture new-containers ($details.container -replace (Image-Id 2),(Image-Id 1))
  Invoke-Cleanup 0 $apply
  Assert-True (!$writes.Count) 'volume recreated or lost anonymous label, image acquired stopped container'
  [IO.File]::Delete("$root\new-containers")
  Write-Fixture new-volume @(('["orphan",{},"' + $old + '"]'),
    ('["named",{"com.docker.volume.anonymous":""},"' + $old + '"]'))
  Invoke-Cleanup 0 @('-Remove','orphan,named','-BackupDir',$backup)
  Assert-True (!$writes.Count -and @([IO.File]::ReadAllLines($log)[-2..-1] -match '\|SKIP\|volume:(orphan|named)\|anonymous label changed$').Count -eq 2) 'manual anonymous flag changes block backup and removal'
  [IO.File]::Delete("$root\new-volume")
  foreach ($tag in 'protected:2','other:2') {
    Write-Fixture new-image ('["' + (Image-Id 1) + '",["' + $tag + '"],[],"' + $old + '",100,{}]')
    $mode = if ($tag -eq 'protected:2') { @('-Remove',(Image-Id 1)) } else { $apply }
    Invoke-Cleanup 0 $mode
    Assert-True ($writes -notcontains $deadImage) "skip newly tagged $tag"
  }
  [IO.File]::Delete("$root\new-image")
  Write-Fixture new-container ($details.container -replace 'false','true')
  Invoke-Cleanup 0 @('-Remove','stopped-db,orphan')
  Assert-True ($writes.Count -eq 1 -and $writes[0] -eq 'volume rm orphan') 'container started, skip and continue'
  [IO.File]::Delete("$root\new-container")

  $named = @('-Remove','named','-BackupDir',$backup)
  Invoke-Cleanup 2 @('-Remove','named')
  Invoke-Cleanup 2 @('-Remove','named','-BackupDir','relative')
  Invoke-Cleanup 2 @('-Remove','named','-BackupDir','\\server\share')
  Invoke-Cleanup 2 @('-Remove','orphan,named','-BackupDir',$backup) no-helper
  Invoke-Cleanup 0 $named
  $archives = @(Get-ChildItem -LiteralPath $backup -Filter '*.tar.gz')
  $file = $archives[0].Name
  $run = 'run --rm --pull=never --network none --entrypoint tar'
  $helper = Image-Id 9
  $partial = ($writes[0] -split '/backup/')[-1].Split(' ')[0]
  Assert-True ($partial -cmatch ('^' + [regex]::Escape($file) + '\.([0-9a-f-]+)\.partial$') -and
    [guid]::Parse($Matches[1]) -and [IO.File]::ReadAllLines($log)[-2].EndsWith("|$backup\$file")) 'verify partial and log final'
  Assert-True ($archives.Count -eq 1 -and $file -cmatch '^named-\d{8}T\d{6}Z\.tar\.gz$' -and
    @($reads -match '^image inspect .*node:22-alpine').Count -eq 1 -and
    $writes.Count -eq 3 -and $writes[0].Replace('"','') -ceq "$run -v named:/src:ro -v ${backup}:/backup $helper czf /backup/$partial -C /src ." -and
    $writes[1].Replace('"','') -ceq "$run -v ${backup}:/backup:ro $helper tzf /backup/$partial" -and
    $writes[2] -eq 'volume rm named' -and @($reads -match '^ps -a --filter volume=named -q$').Count -eq 3 -and
    @($reads -match '^info --format "{{.ID}}"$').Count -eq 4 -and
    [IO.File]::ReadAllLines($log)[-2] -match '\|BACKUP\|volume:named\|') 'pinned helper, tar, verify, fresh checks then delete'
  [IO.File]::Delete($archives[0].FullName)
  Invoke-Cleanup 0 $named busy-after
  Assert-True ($writes.Count -eq 2 -and $writes -notcontains 'volume rm named') 'reference after verification protects volume'
  foreach ($flag in 'change-keep','engine-after') {
    foreach ($archive in Get-ChildItem -LiteralPath $backup) { [IO.File]::Delete($archive.FullName) }
    Invoke-Cleanup 4 $named $flag
    Assert-True (!@(Get-ChildItem -LiteralPath $backup).Count) "$flag cleans the partial"
    Assert-True ($writes.Count -eq 1 -and $writes[0] -match ' czf ') "$flag blocks second helper run"
    Write-Fixture keep.json $good
  }
  foreach ($archive in Get-ChildItem -LiteralPath $backup) { [IO.File]::Delete($archive.FullName) }
  Invoke-Cleanup 0 @('-Remove',"named,$hex",'-BackupDir',$backup,'-HelperImage','local:1')
  Assert-True (@($reads -match '^image inspect .*local:1').Count -eq 1 -and $writes.Count -eq 6 -and
    $writes[2] -eq 'volume rm named' -and $writes[5] -eq "volume rm $hex") 'one helper lookup for two named volumes'
  foreach ($flag in 'tar-fail','verify-fail','zero-byte','missing-archive') {
    foreach ($archive in Get-ChildItem -LiteralPath $backup) { [IO.File]::Delete($archive.FullName) }
    Invoke-Cleanup 7 @('-Remove','named,orphan','-BackupDir',$backup,'-HelperImage','local:1') $flag
    Assert-True (!@(Get-ChildItem -LiteralPath $backup).Count) "$flag leaves no partial"
    Assert-True ($writes[0] -match ' czf ' -and $writes -notcontains 'volume rm named' -and
      $writes[-1] -eq 'volume rm orphan' -and [IO.File]::ReadAllLines($log)[-2] -match '\|FAIL\|volume:named\|') "$flag keeps volume and continues"
  }
  Invoke-Cleanup 7 $named publish-race
  $files = @(Get-ChildItem -LiteralPath $backup)
  Assert-True ($writes.Count -eq 2 -and $writes[1] -match ' tzf ' -and $files.Count -eq 1 -and
    $files[0].Name -match '\.tar\.gz$' -and [IO.File]::ReadAllText($files[0].FullName) -ceq ('original' + [Environment]::NewLine) -and
    [IO.File]::ReadAllLines($log)[-1] -match '\|FAIL\|volume:named\|') 'publish refuses competing final, no partial or removal'
  $start = [datetime]::UtcNow
  foreach ($offset in 0..60) {
    $path = Join-Path $backup ("named-" + $start.AddSeconds($offset).ToString('yyyyMMddTHHmmssZ') + '.tar.gz')
    [IO.File]::WriteAllText($path, 'existing')
  }
  Invoke-Cleanup 7 $named
  Assert-True (!$writes.Count) 'archive collision never overwrites'
  Invoke-Cleanup 0 @('-Remove','named','-NoBackup') no-helper
  Assert-True ($writes.Count -eq 1 -and $writes[0] -eq 'volume rm named' -and !@($reads -match '^image inspect').Count) 'explicit NoBackup'
  Invoke-Cleanup 5 @('-Apply','-TimeoutSec','2') write-slow
  Assert-True ($writes.Count -eq 1 -and [IO.File]::ReadAllLines($log)[-1] -match '\|UNCERTAIN\|') 'first mutation timeout stops'
  Invoke-Cleanup 5 @('-Apply','-TimeoutSec','2') @('fail-first','read-slow')
  Assert-True ($writes.Count -eq 1 -and [IO.File]::ReadAllLines($log)[-1] -match '\|UNCERTAIN\|') 'later read timeout overrides failure'
  Invoke-Cleanup 7 $apply fail-first
  Assert-True ($writes.Count -eq 3 -and [IO.File]::ReadAllLines($log)[-3] -match '\|FAIL\|' -and
    $output -match 'image removed=0') 'ordinary failure continues, only successes count'

  Write-Fixture prune-out @('  cache|out',('second line' + ('x' * 2200)))
  Write-Fixture prune-err @('   prune|error','details   ')
  Invoke-Cleanup 7 @('-Apply','-PruneBuildCache') prune-fail
  $failure = [IO.File]::ReadAllLines($log)[-1].Split('|')
  Assert-True ($failure.Count -eq 4 -and $failure[1] -eq 'FAIL' -and $failure[2] -eq 'buildcache:buildcache' -and
    $failure[3].Length -le 2000 -and $failure[3] -match 'cache out +second linex+' -and
    $failure[3] -match 'prune error +details$') 'failed prune preserves both streams on one bounded line'
  Invoke-Cleanup 0 @('-Apply','-PruneBuildCache') prune-warn
  $success = [IO.File]::ReadAllLines($log)[-1].Split('|')
  Assert-True ($success.Count -eq 4 -and $success[1] -eq 'PRUNE' -and $success[3].Length -le 2000 -and
    $success[3] -match 'cache out +second linex+' -and $success[3] -match 'prune error +details$') 'successful prune includes bounded stderr'

  Write-Fixture container.details ($details.container -replace '/stopped-db','/buildcache')
  Invoke-Cleanup 2 @('-Remove','orphan,buildcache')
  Write-Fixture container.details $details.container
  Write-Fixture volume.list ($lists.volume -replace '"orphan"','"buildcache"')
  Write-Fixture volume.details ($details.volume -replace '"orphan"','"buildcache"')
  Invoke-Cleanup 2 @('-Remove','buildcache')
  Write-Fixture cache ''
  Invoke-Cleanup 0 @('-Remove','buildcache')
  Assert-True ($writes.Count -eq 1 -and $writes[0] -eq 'volume rm buildcache') 'real buildcache name allowed only without synthetic row'
  Write-Fixture cache $originalCache
  Write-Fixture volume.list $lists.volume
  Write-Fixture volume.details $details.volume

  $junction = "$root\backup-link"
  $destination = [IO.Directory]::CreateDirectory("$root\destination")
  $null = New-Item -ItemType Junction -Path $junction -Target $destination.FullName
  try {
    foreach ($dir in $junction,"$junction\missing\child") {
      Invoke-Cleanup 2 @('-Remove','orphan,named','-BackupDir',$dir)
      Assert-True (!@($reads -match '^image inspect').Count -and !(Test-Path "$destination\missing")) "reject junction before creating backup path $dir"
    }
  } finally { [IO.Directory]::Delete($junction) }

  $soft = [char]0xad
  $badKey = "{""volu$($soft)mes"":[]}"
  Write-Fixture keep.json $badKey
  Invoke-Cleanup 4 $apply
  Assert-True (!$reads.Count -and !$writes.Count -and $output -ceq 'docker-gc: keep file missing or invalid') 'ordinal keep keys'
  Invoke-Cleanup 4 @('-Keep','image:x')
  Assert-True (!$reads.Count -and [IO.File]::ReadAllText($keep).Equals($badKey)) 'malformed keep file unchanged'
  foreach ($invalid in 'other:a','volume:','volume:  ','image:[','container',"volume:a$([char]9)b") {
    Invoke-Cleanup 2 @('-Keep',$invalid)
    Assert-True (!$reads.Count) "invalid Keep $invalid"
  }
  foreach ($mode in '-Report','-Sample','-Apply','-Remove') {
    $options = @('-Keep','container:test',$mode)
    if ($mode -eq '-Remove') { $options += 'named' }
    Invoke-Cleanup 2 $options
  }
  & {
    $keep = "$root\new\keep.json"
    $env:DOCKER_GC_DOCKER = "$root\absent.cmd"
    try {
      foreach ($event in 'added','exists') {
        Invoke-Cleanup 0 @('-Keep','image:repo:Tag*')
        Assert-True (!$reads.Count -and !$writes.Count -and $output -ceq 'docker-gc: keep image:repo:Tag*' -and
          [IO.File]::ReadAllLines($log)[-1].EndsWith("Z|KEEP|image:repo:Tag*|$event")) "Keep $event without Docker"
      }
      Invoke-Cleanup 0 @('-Keep','image:repo:tag*')
      $first = Start-Process powershell -WindowStyle Hidden -PassThru -ArgumentList "-NoProfile -File ""$tool"" -KeepFile ""$keep"" -Keep volume:pair*"
      try { Invoke-Cleanup 0 @('-Keep','container:peer') }
      finally { $first.WaitForExit() }
      $map = [IO.File]::ReadAllText($keep) | ConvertFrom-Json
      Assert-True ($first.ExitCode -eq 0 -and [IO.File]::ReadAllBytes($keep)[0] -eq 123 -and
        ($map.images -join ',') -ceq 'repo:Tag*,repo:tag*' -and $map.volumes[0] -ceq 'pair*' -and
        $map.containers[0] -ceq 'peer' -and !(Test-Path "$root\calls")) 'two Keep writers preserve ordinal lists and new parent'
    } finally { $env:DOCKER_GC_DOCKER = $shim }
  }
  Write-Fixture keep.json $good
  Invoke-Cleanup 4 @('-Apply','-OnceGraceDays','0')
  Assert-True (!$reads.Count -and !$writes.Count) 'invalid grace before Docker'
  & {
    $lists = @{}; $details = @{}
    foreach ($kind in 'container','image','volume') { $lists[$kind] = @(); $details[$kind] = @() }
    $once = @{'line.lifetime'='once'; 'line.owner'='Line'}
    $forever = @{'line.lifetime'='keep'}
    $expired = @{'line.lifetime'='until=2020-01-01'}
    $inside = $now.AddHours(-1).ToString('o')
    Add-Volume disposable $once
    Add-Volume expired $expired
    Add-Volume protected-vol ($anon + $forever)
    Add-Volume safe-both ($anon + $forever)
    Add-Volume running $forever
    Add-Volume waiting $once $inside
    Add-Volume attached $once
    Add-Volume attached-expired $expired
    Add-Volume future ($anon + @{'line.lifetime'='until=9999-12-31'})
    Add-Volume fake-anon @{"com.docker.volume.anon$($soft)ymous"=''}
    Add-Volume fake-name @{"line.life$($soft)time"='once'}
    $invalid = @('2026-02-30','until=2026-02-30','until=2026-2-03','until=0000-01-01','ONCE','Keep',"on$($soft)ce",'once ','')
    for ($i = 0; $i -lt $invalid.Count; $i++) {
      Add-Volume "bad$i" ($anon + @{'line.lifetime'=$invalid[$i]})
    }
    Add-Row image @((Image-Id 11), @(), @(), $old, 100, $forever)
    Add-Row image @((Image-Id 12), @(), @(), $old, 100, $once)
    Add-Row image @((Image-Id 13), @(), @(), $old, 100, $expired)
    Add-Row image @((Image-Id 14), @(), @(), $old, 100, @{})
    Add-Row image @((Image-Id 15), @(), @(), $old, 100, $null)
    Add-Row image @((Image-Id 16), @(), @(), $old, 100, $once)
    Add-Row image @((Image-Id 17), @(), @(), $old, 100, @{'line.lifetime'='bad'})
    Add-Container a inherited-keep 11 $false $old $root @() '' $forever
    Add-Container b inherits 16 $false $old $root @() '' $once
    Add-Container c explicit 14 $false $old $root @('attached','attached-expired') '' $once
    Add-Container d expired-job 16 $false $old $root @() '' $expired
    Add-Container e just-stopped 14 $false $inside $root @() 'stale' $once
    Add-Container '1' no-image 99 $false $old $root @() '' $once
    Add-Container '2' no-labels 15 $false $old $root @() '' $expired
    Add-Container '7' once-no-labels 15 $false $old $root @() '' $once
    Add-Container '3' active 14 $true $null $root @('running') '' $forever
    Add-Container '4' explicit-keep 14 $false $old $root @() '' $forever
    Add-Container '5' future-job 14 $false $old $root @() '' @{'line.lifetime'='until=9999-12-31'}
    Add-Container '6' bad-job 14 $false $old $root @() '' @{'line.lifetime'='Once'}
    foreach ($kind in $lists.Keys) {
      Write-Fixture "$kind.list" $lists[$kind]
      Write-Fixture "$kind.details" $details[$kind]
    }
    Write-Fixture state\docker-usage.json (ConvertTo-Json @{stale=$old})
    Invoke-Cleanup 0 @('-Report')
    Assert-True (@($reads | Where-Object { $_.StartsWith('inspect --type image ') -and $_.Contains('{{json (index .Config `Labels`)}}') }).Count -eq 1) 'inspect image labels'
    foreach ($id in 'protected-vol',(Image-Id 11),('a'*64),('4'*64)) { $null = Check-Item $id KEEP lifetime-keep }
    $null = Check-Item safe-both KEEP keep-file
    $null = Check-Item running KEEP running
    $null = Check-Item ('3'*64) KEEP running
    foreach ($id in 'disposable',('c'*64),('7'*64)) { $null = Check-Item $id DEAD lifetime-once }
    foreach ($id in 'expired',('d'*64),('2'*64)) { $null = Check-Item $id DEAD lifetime-expired }
    foreach ($id in 'waiting','attached',('e'*64)) { $null = Check-Item $id CANDIDATE lifetime-once-waiting }
    $null = Check-Item attached-expired CANDIDATE lifetime-expired-referenced
    foreach ($id in 'future',('5'*64)) { $null = Check-Item $id KEEP lifetime-until-9999-12-31 }
    foreach ($id in 'fake-name','fake-anon') { $null = Check-Item $id CANDIDATE unused-over-60d }
    foreach ($id in ('b'*64),('1'*64)) { $null = Check-Item $id CANDIDATE exited-over-30d }
    foreach ($id in (Image-Id 12),(Image-Id 13)) {
      $row = @($result.items | Where-Object id -eq $id)[0]
      Assert-True ($row.lifetime -and $row.class -ne 'DEAD') "image lifetime reported only $id"
    }
    $badIds = @((Image-Id 17),('6'*64)) + @(0..($invalid.Count-1) | ForEach-Object { "bad$_" })
    foreach ($id in $badIds) {
      $row = @($result.items | Where-Object id -eq $id)[0]
      Assert-True ($row.class -ne 'DEAD' -and $row.reason -like '* bad-lifetime') "invalid lifetime $id"
    }
    foreach ($id in 'disposable',('c'*64),(Image-Id 12)) {
      $row = @($result.items | Where-Object id -eq $id)[0]
      Assert-True ($row.owner -ceq 'Line' -and $row.lifetime -ceq 'once') "label fields $id"
    }
    foreach ($id in 'fake-name','buildcache') {
      $row = @($result.items | Where-Object id -eq $id)[0]
      Assert-True ($row.psobject.Properties['owner'] -and $row.psobject.Properties['lifetime'] -and
        $null -eq $row.owner -and $null -eq $row.lifetime) "explicit nulls $id"
    }
    Invoke-Cleanup 4 @('-Report') df-error
    $null = Check-Item protected-vol KEEP lifetime-keep
    $null = Check-Item disposable CANDIDATE inventory-incomplete
    Invoke-Cleanup 0 @('-Report','-OnceGraceDays','100')
    $null = Check-Item disposable CANDIDATE lifetime-once-waiting
    Invoke-Cleanup 0 $apply
    $events = [IO.File]::ReadAllText($log)
    Assert-True ($writes.Count -eq 6 -and $writes -contains 'volume rm disposable' -and $writes -contains 'volume rm expired' -and
      $writes -contains "rm $('2'*64)" -and $writes -contains "rm $('7'*64)" -and
      $writes -contains "rm $('c'*64)" -and $writes -contains "rm $('d'*64)" -and !@($reads -match '^image inspect').Count -and
      $events.Contains('|DELETE|volume:disposable|no-backup lifetime-once') -and
      $events.Contains('|DELETE|volume:expired|no-backup lifetime-expired')) 'only explicit lifetime removals, no backup'
    Write-Fixture new-volume ($details.volume -replace '"once"','"keep"' -replace '"until=2020-01-01"','"once"')
    Write-Fixture new-container ($details.container -replace '"once"','"keep"' -replace '"until=2020-01-01"','"once"')
    Invoke-Cleanup 0 $apply
    Assert-True (!$writes.Count -and @([IO.File]::ReadAllLines($log)[-6..-1] -match '\|SKIP\|.*\|lifetime changed$').Count -eq 6) 'fresh lifetime required'
    Invoke-Cleanup 0 @('-Remove','disposable','-NoBackup')
    Assert-True (!$writes.Count -and [IO.File]::ReadAllLines($log)[-1].EndsWith('|SKIP|volume:disposable|lifetime-keep')) 'manual target gained keep'
    [IO.File]::Delete("$root\new-volume")
    [IO.File]::Delete("$root\new-container")
    Write-Fixture new-container ($details.container -replace 'false','true')
    Invoke-Cleanup 0 $apply busy
    Assert-True (!$writes.Count) 'fresh references and running containers block lifetime removal'
    [IO.File]::Delete("$root\new-container")

    # Only FinishedAt changes. A stopped container can have restarted after inventory.
    $restarted = $details.container | ForEach-Object {
      $row = ConvertFrom-Json -InputObject $_
      if ($row[0] -ceq ('c'*64)) { $row[7] = $inside }
      ConvertTo-Json -Compress -Depth 6 -InputObject @($row)
    }
    Write-Fixture new-container $restarted
    Write-Fixture new-usage (ConvertTo-Json @{disposable=$inside})
    Invoke-Cleanup 0 $apply
    $events = [IO.File]::ReadAllLines($log)[-6..-1]
    Assert-True ($writes.Count -eq 4 -and $writes -notcontains "rm $('c'*64)" -and
      @($events -match "\|SKIP\|container:$('c'*64)\|once grace not elapsed$").Count -eq 1) 'restart inside grace skips container'
    Assert-True ($writes -notcontains 'volume rm disposable' -and
      @($events -match '\|SKIP\|volume:disposable\|once grace not elapsed$').Count -eq 1) 'new usage inside grace skips volume'
    [IO.File]::Delete("$root\new-container")
    [IO.File]::Delete("$root\new-usage")
    Write-Fixture state\docker-usage.json '{}'

    $single = @('-Remove','disposable','-NoBackup')
    Write-Fixture new-containers ($restarted -replace '"attached"','"disposable"')
    Invoke-Cleanup 0 $single
    Assert-True (!$writes.Count -and [IO.File]::ReadAllLines($log)[-1].EndsWith('|SKIP|volume:disposable|once grace not elapsed')) 'fresh referencing container inside grace'
    [IO.File]::Delete("$root\new-containers")
    Write-Fixture new-usage '{'
    Invoke-Cleanup 0 $single
    Assert-True (!$writes.Count -and [IO.File]::ReadAllLines($log)[-1].EndsWith('|SKIP|volume:disposable|usage unreadable')) 'malformed usage at recheck'
    [IO.File]::Delete("$root\new-usage")
    Write-Fixture state\docker-usage.json '{}'
    Invoke-Cleanup 0 $single lose-usage
    Assert-True (!$writes.Count -and [IO.File]::ReadAllLines($log)[-1].EndsWith('|SKIP|volume:disposable|usage unreadable')) 'usage disappeared after inventory'
    Invoke-Cleanup 0 $single
    Assert-True ($writes.Count -eq 1 -and $writes[0] -eq 'volume rm disposable') 'no usage file at inventory uses inspect times'
    Write-Fixture state\docker-usage.json '{}'
    $mutex = [Threading.Mutex]::new($false, 'Global\docker-gc-usage')
    $locked = $mutex.WaitOne(0)
    try {
      if (!$locked) { throw 'usage mutex already in use' }
      Invoke-Cleanup 0 $single
      Assert-True (!$writes.Count -and [IO.File]::ReadAllLines($log)[-1].EndsWith('|SKIP|volume:disposable|usage unreadable')) 'busy usage mutex skips removal'
    } finally {
      if ($locked) { $mutex.ReleaseMutex() }
      $mutex.Dispose()
    }
  }
  foreach ($kind in $lists.Keys) {
    Write-Fixture "$kind.list" $lists[$kind]
    Write-Fixture "$kind.details" $details[$kind]
  }
  Write-Fixture state\docker-usage.json '{}'

  Invoke-Cleanup 5 @('-Apply','-TimeoutSec','2') @('break-log','write-slow')
  Assert-True ($writes.Count -eq 1 -and [IO.Directory]::Exists($log)) 'timeout wins when UNCERTAIN cannot be logged'
  [IO.Directory]::Delete($log)
  Invoke-Cleanup 7 $apply break-log
  Assert-True ($writes.Count -eq 1) 'log write failure stops immediately'
} finally {
  $env:CODEX_DO_STATE_DIR, $env:DOCKER_GC_DOCKER, $env:GC_TEST = $before
  Remove-TestFolder $root
}
Complete-Tests
