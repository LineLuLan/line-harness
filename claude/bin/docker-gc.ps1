# Intent: protect Line's retained objects during cleanup. Status: A3, offline checks.
# Next: supervisor checks on the host. Blockers: none. Confidence: docker-gc.test.ps1.
[CmdletBinding(PositionalBinding=$false)]
param(
  [switch]$Report,
  [switch]$Sample,
  [switch]$Apply,
  [switch]$PruneBuildCache,
  [string]$Remove,
  [string]$Keep,
  [string]$BackupDir,
  [string]$HelperImage = 'node:22-alpine',
  [switch]$NoBackup,
  [string]$KeepFile = (Join-Path $HOME '.claude\docker-keep.json'),
  [int]$AnonGraceDays = 3,
  [int]$OnceGraceDays = 1,
  [int]$TimeoutSec = 30,
  # Reject leftovers ourselves so powershell -File returns 2 instead of a binder error.
  [Parameter(ValueFromRemainingArguments=$true,DontShow=$true)][object[]]$UnexpectedArguments
)
$ErrorActionPreference = 'Stop'
if ($PSBoundParameters.ContainsKey('UnexpectedArguments')) { exit 2 }
$manual = $PSBoundParameters.ContainsKey('Remove')
$adding = $PSBoundParameters.ContainsKey('Keep')
$cleanup = $Apply -or $manual
if (([int]$Report.IsPresent + [int]$Sample.IsPresent + [int]$Apply.IsPresent + [int]$manual + [int]$adding) -gt 1 -or
    ($PruneBuildCache -and !$Apply) -or (!$manual -and ($NoBackup -or
    $PSBoundParameters.ContainsKey('BackupDir') -or $PSBoundParameters.ContainsKey('HelperImage')))) { exit 2 }
if ($adding) {
  $kind, $pattern = $Keep -split ':', 2
  if (![string]::Equals($kind, 'volume', [StringComparison]::Ordinal) -and
      ![string]::Equals($kind, 'image', [StringComparison]::Ordinal) -and
      ![string]::Equals($kind, 'container', [StringComparison]::Ordinal)) { exit 2 }
  if (!$pattern -or !$pattern.Trim() -or $pattern -match '\p{Cc}') { exit 2 }
  try { $null = 'test' -like $pattern } catch { exit 2 }
}
if ($manual) {
  $entries = @(foreach ($part in $Remove.Split(',')) {
    if (!$part.Trim()) { exit 2 }
    $part.Trim()
  })
}
if (!$Sample) {
  try {
    $KeepFile = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($KeepFile)
    if (![IO.Path]::IsPathRooted($KeepFile)) { throw 'unresolved keep path' }
  } catch {
    if ($cleanup) { Write-Output 'docker-gc: keep file missing or invalid' }
    exit 4
  }
}
$state = if ($env:CODEX_DO_STATE_DIR) { $env:CODEX_DO_STATE_DIR } else { Join-Path $HOME '.claude\state' }
$usagePath = Join-Path $state 'docker-usage.json'
$utf8 = [Text.UTF8Encoding]::new($false, $true)
if ($AnonGraceDays -lt 1 -or $OnceGraceDays -lt 1 -or $TimeoutSec -lt 1 -or $TimeoutSec -gt 2147483) { exit 4 }

# PS 5.1 lacks Process.Kill(entireProcessTree). A private Windows job also
# covers descendants such as the buildx plugin and the test shim's child.
Add-Type -AssemblyName System.Runtime.Serialization
if (-not ('DockerGcJob' -as [type])) {
  Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
public static class DockerGcJob {
  [DllImport("kernel32.dll")]
  public static extern SafeFileHandle CreateJobObject(IntPtr attributes, string name);
  [DllImport("kernel32.dll")]
  public static extern bool AssignProcessToJobObject(SafeFileHandle job, IntPtr process);
  [DllImport("kernel32.dll")]
  public static extern bool TerminateJobObject(SafeFileHandle job, uint code);
}
'@
}

function Invoke-DockerProcess([string]$Arguments, [switch]$Prune) {
  $job = [DockerGcJob]::CreateJobObject([IntPtr]::Zero, $null)
  $p = [Diagnostics.Process]::new()
  try {
    $info = $p.StartInfo
    $info.FileName = $docker
    $info.Arguments = $Arguments
    if ($docker -match '\.(cmd|bat)$') {
      $info.FileName = $env:ComSpec
      $info.Arguments = '/d /s /c ""' + $docker + '" ' + $Arguments + '"'
    }
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = $utf8
    if ($Prune) { $info.StandardErrorEncoding = [Text.Encoding]::UTF8 }
    if ($job.IsInvalid) { throw 'cannot create Docker job' }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    [void]$p.Start()
    if (-not [DockerGcJob]::AssignProcessToJobObject($job, $p.Handle) -and -not $p.HasExited) {
      $p.Kill()
      throw 'cannot monitor Docker job'
    }
    $stdout = $p.StandardOutput.ReadToEndAsync()
    $stderr = $p.StandardError.ReadToEndAsync()
    $limit = $TimeoutSec * 1000
    if (-not $p.WaitForExit($limit) -or -not [Threading.Tasks.Task]::WaitAll(
        [Threading.Tasks.Task[]]@($stdout, $stderr), [int][math]::Max(0L, $limit - $timer.ElapsedMilliseconds))) {
      if ($cleanup -and $run.Attempted) { $run.Stop = 5 }
      if (-not [DockerGcJob]::TerminateJobObject($job, 4)) { throw 'tree termination failed' }
      throw 'Docker timeout'
    }
    $message = ''
    if ($p.ExitCode -ne 0) { $message = "Docker exit $($p.ExitCode)" }
    if ($Prune) {
      # Reserve space for both streams even when stdout alone fills the log field.
      $outText = $stdout.GetAwaiter().GetResult().Trim()
      $errText = $stderr.GetAwaiter().GetResult().Trim()
      $budget = 2000 - $message.Length - 2
      $reserve = [math]::Min($errText.Length, [int]($budget / 2))
      $outText = Limit-PruneText $outText ($budget - $reserve)
      $errText = Limit-PruneText $errText ($budget - $outText.Length)
      $message = "$message $outText $errText".Trim()
      if ($p.ExitCode -eq 0) { return $message }
    }
    if ($p.ExitCode -ne 0) { throw $message }
    return $stdout.GetAwaiter().GetResult()
  } finally { $p.Dispose(); $job.Dispose() }
}

function Limit-PruneText([string]$Text, [int]$Limit) {
  if ($Text.Length -le $Limit) { return $Text }
  if ([char]::IsHighSurrogate($Text[$Limit - 1])) { $Limit-- }
  return $Text.Substring(0, $Limit).TrimEnd()
}

function Invoke-DockerRead([string]$Arguments) {
  Invoke-DockerProcess $Arguments
}

function Get-Utc($Value) {
  if ($null -ne $Value -and $Value -isnot [string]) { throw 'invalid timestamp' }
  if (-not $Value -or $Value -like '0001-01-01*') { return $null }
  return [datetimeoffset]::Parse($Value, [cultureinfo]::InvariantCulture,
    [Globalization.DateTimeStyles]::AssumeUniversal).UtcDateTime
}
function Test-Older($Date, [datetime]$Now, [int]$Days) {
  return ($null -ne $Date -and $Days -lt ($Now - [datetime]::MinValue).TotalDays -and $Date -lt $Now.AddDays(-$Days))
}
function Read-Map($Path, [switch]$Patterns, [byte[]]$Snapshot, [switch]$Required) {
  $map = [hashtable]::new([StringComparer]::Ordinal)
  try {
    if ($null -ne $Snapshot) { $raw = $utf8.GetString($Snapshot).TrimStart([char]0xfeff) }
    else { $raw = [IO.File]::ReadAllText($Path, $utf8) }
  }
  catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] {
    if ($Required) { throw }
    return $map
  }
  catch [Text.DecoderFallbackException] { throw [IO.InvalidDataException]::new('Invalid encoding') }
  try {
    if ($raw -notmatch '^\s*\{') { throw 'expected object' }
    # PS 5.1 ConvertFrom-Json silently overwrites duplicate keys and cannot
    # round-trip case-distinct volume names. A dictionary preserves both cases.
    $settings = [Runtime.Serialization.Json.DataContractJsonSerializerSettings]::new()
    $settings.UseSimpleDictionaryFormat = $true
    $reader = [Runtime.Serialization.Json.DataContractJsonSerializer]::new(
      [Collections.Generic.Dictionary[string,object]], $settings)
    $stream = [IO.MemoryStream]::new($utf8.GetBytes($raw))
    try { $map = $reader.ReadObject($stream) } finally { $stream.Dispose() }
    if ($Patterns) { $null = ConvertFrom-Json -InputObject $raw } # Also reject trailing commas.
    foreach ($prop in $map.GetEnumerator()) {
      if ($Patterns) {
        if ($prop.Value -isnot [array] -or
            (![string]::Equals($prop.Key, 'containers', [StringComparison]::Ordinal) -and
             ![string]::Equals($prop.Key, 'images', [StringComparison]::Ordinal) -and
             ![string]::Equals($prop.Key, 'volumes', [StringComparison]::Ordinal))) { throw 'invalid keep list' }
        foreach ($glob in $prop.Value) {
          if ($glob -isnot [string] -or -not $glob.Trim()) { throw 'invalid keep pattern' }
          $null = 'test' -like $glob
        }
      } elseif ($prop.Value -isnot [string] -or -not (Get-Utc $prop.Value)) {
        throw 'invalid usage time'
      }
    }
  } catch { throw [IO.InvalidDataException]::new('Invalid JSON state') }
  return $map
}

function Add-KeepPattern($Kind, $Pattern) {
  $key = $Kind + 's'
  $target = @{Kind=$Kind; Id=$Pattern}
  foreach ($entry in $keepMap[$key]) {
    if ([string]::Equals($entry, $Pattern, [StringComparison]::Ordinal)) {
      Write-CleanupLog KEEP $target 'exists'
      return
    }
  }
  if (!$keepMap.ContainsKey($key)) { $keepMap[$key] = @() }
  $keepMap[$key] += $Pattern
  [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($KeepFile))
  $temp = "$KeepFile.$([guid]::NewGuid()).tmp"
  try {
    [IO.File]::WriteAllText($temp, (ConvertTo-Json -InputObject $keepMap -Depth 4), $utf8)
    if ($null -ne $snapshot) { [IO.File]::Replace($temp, $KeepFile, [System.Management.Automation.Language.NullString]::Value) }
    else { [IO.File]::Move($temp, $KeepFile) }
  } finally { [IO.File]::Delete($temp) }
  Write-CleanupLog KEEP $target 'added'
}

function Merge-Usage($Containers, $Now) {
  $mutex = [Threading.Mutex]::new($false, 'Global\docker-gc-usage')
  $locked = $false
  try {
    try { $locked = $mutex.WaitOne() } catch [Threading.AbandonedMutexException] { $locked = $true }
    try { $map = Read-Map $usagePath }
    catch [IO.InvalidDataException] {
      $suffix = [datetime]::UtcNow.ToString('yyyyMMddTHHmmssfffffffZ')
      [IO.File]::Move($usagePath, "$usagePath.corrupt-$suffix")
      $map = [hashtable]::new([StringComparer]::Ordinal)
    }
    foreach ($c in $Containers) {
      if (-not $c.Running) { continue }
      foreach ($key in @($c.Image, $c.Ref, $c.Project) + $c.Volumes) {
        if ($key -and (Get-Utc $map[$key]) -lt $Now) { $map[$key] = $Now.ToString('o') }
      }
    }
    $temp = "$usagePath.$([guid]::NewGuid()).tmp"
    [IO.File]::WriteAllText($temp, (ConvertTo-Json -InputObject $map -Depth 6), $utf8)
    if ([IO.File]::Exists($usagePath)) { [IO.File]::Replace($temp, $usagePath, [System.Management.Automation.Language.NullString]::Value) }
    else { [IO.File]::Move($temp, $usagePath) }
  } finally {
    if ($locked) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
  }
}

# Project only the necessary inspect fields. Do not collect container environments.
# Validate every returned ID and batch, including a successful but truncated response.
function Get-Objects($Kind, [string]$TargetId, [string]$Volume) {
  switch ($Kind) {
    container {
      $flags = '--no-trunc'
      if (-not $Sample) { $flags += ' -a' }
      if ($Volume) { $flags += " --filter volume=$Volume" }
      $fields = 'Id','Name','Image','Config.Image','Config.Labels','State.Running','State.StartedAt','State.FinishedAt','Mounts','Created'
      $pattern = '^[a-f0-9]{64}$'
    }
    image {
      $flags = '-a --no-trunc'
      $fields = 'Id','RepoTags','RepoDigests','Created','Size','Config.Labels'
      $pattern = '^sha256:[a-f0-9]{64}$'
    }
    volume {
      $flags = ''
      $fields = 'Name','Labels','CreatedAt'
      $pattern = '^[a-zA-Z0-9][a-zA-Z0-9_.-]*$'
    }
  }
  $list = ''
  $pending = [hashtable]::new([StringComparer]::Ordinal)
  if ($TargetId) { $pending[$TargetId] = $true }
  else { $list = Invoke-DockerRead "$Kind ls $flags --format ""{{json .}}""" }
  foreach ($line in $list -split '\r?\n') {
    if (-not $line.Trim()) { continue }
    $row = ConvertFrom-Json -InputObject $line
    $id = if ($Kind -eq 'volume') { $row.Name } else { $row.ID }
    if ($id -isnot [string] -or $id -cnotmatch $pattern) { throw 'invalid list ID' }
    $pending[$id] = $true
  }
  # Docker 4.87 image configs omit Labels when empty; .Config.Labels then fails the whole batch.
  # index with a Go raw string returns null instead and needs no quote escaping on the command line.
  $format = '[' + (($fields | ForEach-Object {
    if ($Kind -eq 'image' -and $_ -eq 'Config.Labels') { '{{json (index .Config `Labels`)}}' } else { "{{json .$_}}" }
  }) -join ',') + ']'
  # A volume may itself be named Keys or Count.
  $ids = @($pending.psbase.Keys)
  for ($i = 0; $i -lt $ids.Count; $i += 64) {
    $batch = $ids[$i..([math]::Min($i + 63, $ids.Count - 1))] -join ' '
    $data = Invoke-DockerRead "inspect --type $Kind --format ""$format"" $batch"
    foreach ($line in $data -split '\r?\n') {
      if (-not $line.Trim()) { continue }
      $v = ConvertFrom-Json -InputObject $line
      if ($v -isnot [array] -or @($v).Count -ne $fields.Count -or -not $pending.ContainsKey($v[0])) {
        throw 'invalid inspect response'
      }
      $pending.Remove($v[0])
      $obj = @{Kind=$Kind; Id=$v[0]; Name=$v[0]; Keys=@($v[0]); Bytes=$null}
      switch ($Kind) {
        container {
          if ($v[1] -isnot [string] -or -not $v[1].TrimStart('/') -or $v[2] -isnot [string] -or
              $v[2] -cnotmatch '^sha256:[a-f0-9]{64}$' -or $v[5] -isnot [bool] -or
              ($null -ne $v[8] -and $v[8] -isnot [array])) { throw 'invalid container' }
          $obj.Name = $v[1].TrimStart('/')
          $obj.Keys += $obj.Name
          $obj.Image = $v[2]; $obj.Ref = $v[3]; $obj.Labels = $v[4]; $obj.Running = $v[5]
          $obj.StartedAt = Get-Utc $v[6]; $obj.FinishedAt = Get-Utc $v[7]
          $obj.Volumes = @(foreach ($mount in $v[8]) {
            if (-not $mount.Type) { throw 'invalid mount' }
            if ($mount.Type -eq 'volume') {
              if ($mount.Name -isnot [string] -or -not $mount.Name) { throw 'missing volume name' }
              $mount.Name
            }
          })
          $obj.CreatedAt = Get-Utc $v[9]
        }
        image {
          foreach ($refs in $v[1..2]) {
            if ($null -ne $refs -and $refs -isnot [array]) { throw 'invalid image references' }
            foreach ($ref in $refs) {
              if ($ref -isnot [string] -or -not $ref) { throw 'invalid image reference' }
              $obj.Keys += $ref
              if ($ref -match '@(.+)$') { $obj.Keys += $Matches[1] }
            }
          }
          $obj.Tagged = $null -ne $v[1] -and @($v[1]).Count -gt 0
          if ($obj.Tagged) { $obj.Name = $v[1][0] }
          $obj.CreatedAt = Get-Utc $v[3]
          if ($null -ne $v[4]) { $obj.Bytes = [long]$v[4] }
          $obj.Labels = $v[5]
        }
        volume {
          $obj.Labels = $v[1]; $obj.CreatedAt = Get-Utc $v[2]
          $obj.CreatedStamp = $v[2]
          $obj.Anonymous = $false
        }
      }
      if ($null -ne $obj.Labels -and $obj.Labels -isnot [pscustomobject]) { throw 'invalid labels' }
      foreach ($label in $obj.Labels.psobject.Properties) {
        if ([string]::Equals($label.Name, 'line.lifetime', [StringComparison]::Ordinal)) {
          $obj.Lifetime = $label.Value
        } elseif ([string]::Equals($label.Name, 'line.owner', [StringComparison]::Ordinal)) {
          $obj.Owner = $label.Value
        } elseif ($Kind -eq 'volume' -and [string]::Equals($label.Name, 'com.docker.volume.anonymous', [StringComparison]::Ordinal)) {
          $obj.Anonymous = $true
        }
      }
      $obj.Project = $obj.Labels.'com.docker.compose.project'
      $obj.Dir = $obj.Labels.'com.docker.compose.project.working_dir'
      $obj
    }
  }
  if ($pending.psbase.Count) { throw 'missing inspect response' }
}

function Get-DockerBytes($Size) {
  if ($Size -is [int] -or $Size -is [long]) {
    if ($Size -ge 0) { return [long]$Size }
    return $null
  }
  if ($Size -isnot [string] -or $Size -notmatch '^\s*(\d+(?:\.\d+)?)\s*([KMGTPE]?)B\s*$') { return $null }
  $scale = ' KMGTPE'.IndexOf($Matches[2].ToUpperInvariant())
  try { return [long]([decimal]$Matches[1] * [decimal][math]::Pow(1000, $scale)) }
  catch { return $null }
}

function Get-VolumeSizes {
  $sizes = [hashtable]::new([StringComparer]::Ordinal)
  $section = $false; $header = $false
  foreach ($line in (Invoke-DockerRead 'system df -v') -split '\r?\n') {
    if ($line -match '^\s*Local Volumes space usage:') { $section = $true; continue }
    if (-not $section) { continue }
    if (-not $header) {
      if ($line -match '^\s*(VOLUME\s+)?NAME\s+LINKS\s+SIZE\s*$') { $header = $true }
      continue
    }
    if (-not $line.Trim() -or $line -match '^\s*Build cache') { break }
    if ($line -match '^\s*(\S+)\s+\d+\s+(.+)$') {
      $sizes[$Matches[1]] = Get-DockerBytes $Matches[2]
    }
  }
  if (-not $header) { throw 'missing volume table' }
  return $sizes
}

function Get-ApproxCacheUtc([string]$Text, [datetime]$Now) {
  switch ($Text) {
    'Less than a second ago' { return $Now }
    'About a minute ago' { return $Now.AddMinutes(-1) }
    'About an hour ago' { return $Now.AddHours(-1) }
  }
  if ($Text -match '^(\d+) (second|minute|hour|day|week|month|year)s? ago$') {
    $seconds = @{second=1; minute=60; hour=3600; day=86400; week=604800; month=2592000; year=31536000}
    return $Now.AddSeconds(-[double]$Matches[1] * $seconds[$Matches[2]])
  }
}

function Get-OldCache($Now) {
  $bytes = 0L; $count = 0; $skipped = 0; $newest = $null; $evidence = 'unknown'
  # Only malformed cache records are recoverable. A failed command still invalidates the report.
  foreach ($line in (Invoke-DockerRead 'buildx du --format "{{json .}}"') -split '\r?\n') {
    if (-not $line.Trim()) { continue }
    try {
      $entry = ConvertFrom-Json -InputObject $line
      if ($entry -isnot [pscustomobject] -or $entry.ID -isnot [string] -or -not $entry.ID.Trim()) {
        throw 'invalid cache entry'
      }
      $source = 'LastUsedAt-approx'
      $last = Get-ApproxCacheUtc $entry.LastUsedAt $Now
      if ($entry.LastUsedAt -match '^\d{4}-\d{2}-\d{2}T') {
        $source = 'LastUsedAt'
        try { $last = Get-Utc $entry.LastUsedAt }
        catch [FormatException] { $last = $null }
      }
      if (-not $last) {
        $source = 'CreatedAt'
        # Buildx prints Go's UTC suffix after the optional nanoseconds.
        $last = Get-Utc ($entry.CreatedAt -replace ' \+0000 UTC$', 'Z')
      }
      if (-not $last) { throw 'missing cache timestamp' }
    } catch { $skipped++; continue }
    if (Test-Older $last $Now 7) {
      $count++
      $size = Get-DockerBytes $entry.Size
      if ($null -eq $size) { $bytes = $null }
      elseif ($null -ne $bytes) { $bytes += $size }
      if ($last -gt $newest) { $newest = $last; $evidence = $source }
    }
  }
  if ($count -or $skipped) {
    @{Kind='buildcache'; Id='buildcache'; Name="$count entries"; Bytes=$bytes; Last=$newest
      Evidence=$evidence; Skipped=$skipped}
  }
}

function Test-MissingDir($Path) {
  if ($Path -isnot [string] -or $Path -notmatch '^[a-z]:[\\/]') { return $false }
  try {
    $drive = [IO.DriveInfo]::new($Path.Substring(0,3))
    if (-not $drive.IsReady -or $drive.DriveType -notin 'Fixed','Removable','Ram') { return $false }
    if (Test-Path -LiteralPath $Path -ErrorAction Stop) { return $false }
    # Test-Path can also return false on access denial.
    $null = [IO.File]::GetAttributes($Path)
  } catch [IO.DirectoryNotFoundException], [IO.FileNotFoundException] { return $true }
  catch { return $false }
  return $false
}

function Test-Kept($Obj) {
  foreach ($glob in $keepMap["$($Obj.Kind)s"]) {
    if ($Obj.Keys -like $glob) { return $true }
  }
  return $false
}

function Get-LifetimeDate([string]$Value) {
  if (!$Value.StartsWith('until=', [StringComparison]::Ordinal) -or
      $Value.Substring(6) -cnotmatch '\A[0-9]{4}-[0-9]{2}-[0-9]{2}\z') { return }
  try { return [datetime]::ParseExact($Value.Substring(6), 'yyyy-MM-dd', [cultureinfo]::InvariantCulture) }
  catch [FormatException] { return }
}

function Get-UsageTime($Obj, $Map) {
  $kind = $Obj.Kind
  $last = $null
  $usageKeys = @()
  if ($kind -eq 'image') { $usageKeys = $Obj.Keys }
  if ($kind -eq 'volume') { $usageKeys = @($Obj.Id, $Obj.Project) }
  if ($kind -eq 'container') { $usageKeys = @($Obj.Project) }
  foreach ($key in $usageKeys) {
    if ($key -and $Map[$key]) {
      $seen = Get-Utc $Map[$key]
      if ($seen -gt $last) { $last = $seen }
    }
  }
  return $last
}

# Report evidence prefers samples. Grace must also account for creation and later restarts.
function Get-OnceLastUse($Obj, $Refs, $Last) {
  if ($Obj.CreatedAt -gt $Last) { $Last = $Obj.CreatedAt }
  foreach ($c in $Refs) {
    if ($c.StartedAt -gt $Last) { $Last = $c.StartedAt }
    if ($c.FinishedAt -gt $Last) { $Last = $c.FinishedAt }
  }
  return $Last
}

function Get-ReportItem($Obj, $Refs, $Dirs) {
  $kind = $Obj.Kind
  $class = 'KEEP'; $reason = 'retained'
  $last = Get-UsageTime $Obj $usage
  $evidence = if ($last) { 'docker-usage.json' } else { 'unknown' }
  $running = $Obj.Running
  $stopped = $null
  $matched = Test-Kept $Obj
  foreach ($c in $Refs) {
    if ($c.Running) { $running = $true } else { $stopped = $c.Name }
    foreach ($field in 'StartedAt','FinishedAt') {
      if ($evidence -ne 'docker-usage.json' -and $c[$field] -gt $last) { $last = $c[$field]; $evidence = $field }
    }
  }
  if (-not $last -and $Obj.CreatedAt) { $last = $Obj.CreatedAt; $evidence = 'CreatedAt' }
  if ($kind -eq 'buildcache') { $last = $Obj.Last; $evidence = $Obj.Evidence }
  $value = $Obj.Lifetime
  $protect = $value -is [string] -and [string]::Equals($value, 'keep', [StringComparison]::Ordinal)
  $once = $value -is [string] -and [string]::Equals($value, 'once', [StringComparison]::Ordinal)
  $until = if ($value -is [string] -and !$protect -and !$once) { Get-LifetimeDate $value }
  $invalid = $Obj.ContainsKey('Lifetime') -and !$protect -and !$once -and !$until
  $explicit = $kind -eq 'volume'
  if ($kind -eq 'container' -and ($once -or $until)) {
    # A missing image cannot establish a container override. An inventoried image with
    # null labels has no lifetime, so any container value differs and is explicit.
    $image = $images[$Obj.Image]
    $explicit = $null -ne $image -and ![string]::Equals($value, $image.Lifetime, [StringComparison]::Ordinal)
  }
  $referenced = $kind -eq 'volume' -and $null -ne $stopped
  if ($running) { $reason = 'running' }
  elseif ($matched) { $reason = 'keep-file' }
  elseif ($protect) { $reason = 'lifetime-keep' }
  elseif (-not $complete) { $class = 'CANDIDATE'; $reason = 'inventory-incomplete' }
  elseif ($explicit -and $once) {
    $lifetimeLast = Get-OnceLastUse $Obj $Refs $last
    if (!$referenced -and (Test-Older $lifetimeLast $now $OnceGraceDays)) {
      $class = 'DEAD'; $reason = 'lifetime-once'
    } else { $class = 'CANDIDATE'; $reason = 'lifetime-once-waiting' }
  } elseif ($explicit -and $until) {
    # Comparing UTC calendar dates avoids adding a day to 9999-12-31.
    if ($now.Date -le $until) { $reason = 'lifetime-until-' + $value.Substring(6) }
    elseif ($referenced) { $class = 'CANDIDATE'; $reason = 'lifetime-expired-referenced' }
    else { $class = 'DEAD'; $reason = 'lifetime-expired' }
  } else {
    if ($kind -eq 'image' -and !$once -and !$until -and -not $Obj.Tagged -and -not $stopped) {
      $class = 'DEAD'; $reason = 'untagged-unreferenced'
    } elseif ($kind -eq 'volume' -and $Obj.Anonymous -and -not $stopped -and
              (Test-Older $Obj.CreatedAt $now $AnonGraceDays)) {
      $class = 'DEAD'; $reason = 'anonymous-unreferenced'
    } elseif ($kind -eq 'buildcache') {
      if ($last) { $class = 'CANDIDATE'; $reason = 'cache-over-7d' }
      if ($Obj.Skipped) { $reason += " skipped=$($Obj.Skipped)" }
    } elseif ($kind -eq 'image' -and $Obj.Tagged -and (Test-Older $last $now 30)) {
      $class = 'CANDIDATE'; $reason = 'unused-over-30d'
    } elseif ($kind -eq 'container' -or ($kind -eq 'volume' -and -not $Obj.Anonymous)) {
      if ($Dirs -and @($Dirs | Where-Object { -not (Test-MissingDir $_) }).Count -eq 0) {
        $class = 'CANDIDATE'; $reason = 'compose-dir-missing'
      } elseif ($kind -eq 'volume' -and (Test-Older $last $now 60)) {
        $class = 'CANDIDATE'; $reason = 'unused-over-60d'
      } elseif ($kind -eq 'container' -and (Test-Older $Obj.FinishedAt $now 30)) {
        $class = 'CANDIDATE'; $reason = 'exited-over-30d'
      }
    }
    if ($stopped -and $kind -ne 'container') { $reason = "referenced-by-stopped:$stopped" }
  }
  if ($invalid) {
    if ($class -eq 'DEAD') { $class = 'CANDIDATE' }
    $reason += ' bad-lifetime'
  }
  [pscustomobject][ordered]@{
    kind=$kind; id=$Obj.Id; name=$Obj.Name; class=$class; reason=$reason; bytes=$Obj.Bytes
    lastUsedUtc=if ($last) { $last.ToString('o') } else { $null }
    evidence=$evidence
    lifetime=$Obj.Lifetime; owner=$Obj.Owner
  }
}

function Get-EngineId {
  if (!$docker) { throw 'missing Docker executable' }
  $id = (Invoke-DockerRead 'info --format "{{.ID}}"').Trim()
  if (!$id -or $id -match '\s' -or $id -eq '<no value>') { throw 'missing engine ID' }
  return $id
}

function Resolve-Targets {
  if ($Apply) {
    foreach ($obj in $objects) { if ($obj.Class -eq 'DEAD') { $obj } }
    return
  }
  $selected = [Collections.Generic.HashSet[object]]::new()
  foreach ($entry in $entries) {
    $found = $null
    foreach ($obj in $objects) {
      if ($obj.Kind -eq 'buildcache') {
        if ($entry.Equals($obj.Id)) { throw 'ambiguous or synthetic buildcache target' }
        continue
      }
      foreach ($key in $obj.Keys) {
        if (![string]::Equals($entry, $key, [StringComparison]::Ordinal)) { continue }
        if ($found) { throw 'ambiguous target' }
        $found = $obj
        break
      }
    }
    if (!$found -or $found.Class -eq 'KEEP') { throw 'unknown or retained target' }
    if ($selected.Add($found)) { $found }
  }
}

function Get-BackupSettings {
  if ($BackupDir -notmatch '^[a-z]:[\\/]' -or $BackupDir.Substring(2) -match '[:*?"<>|\x00-\x1f]' -or
      ($docker -match '\.(cmd|bat)$' -and $BackupDir -match '[%!]')) { throw 'expected a local backup directory' }
  $dir = [IO.Path]::GetFullPath($BackupDir)
  $drive = [IO.DriveInfo]::new($dir.Substring(0,3))
  if ($drive.DriveType -ne 'Fixed' -or !$drive.IsReady) { throw 'invalid backup drive' }
  # Keep the leading empty part to check the root before descending into children.
  $path = $drive.RootDirectory.FullName
  foreach ($part in $dir.Substring(2).Split('\')) {
    $path = [IO.Path]::Combine($path, $part)
    try { $attributes = [IO.File]::GetAttributes($path) }
    catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] {
      [void][IO.Directory]::CreateDirectory($path)
      $attributes = [IO.File]::GetAttributes($path)
    }
    if (($attributes -band [IO.FileAttributes]::ReparsePoint) -or !($attributes -band [IO.FileAttributes]::Directory)) {
      throw 'backup path must contain only regular directories'
    }
  }
  if ($HelperImage -cnotmatch '^[a-zA-Z0-9][a-zA-Z0-9._/@:-]*\z') { throw 'invalid helper image' }
  $id = (Invoke-DockerRead "image inspect --format ""{{.Id}}"" $HelperImage").Trim()
  if ($id -cnotmatch '^sha256:[a-f0-9]{64}\z') { throw 'invalid helper ID' }
  return @{Dir=$dir; Id=$id}
}

function Write-CleanupLog($Action, $Target, $Message) {
  $key = "$($Target.Kind):$($Target.Id)" -replace '[|\r\n]', ' '
  $text = "$Message" -replace '[|\r\n]', ' '
  $line = "$([datetime]::UtcNow.ToString('o'))|$Action|$key|$text"
  try { [IO.File]::AppendAllText($logPath, $line + [Environment]::NewLine, $utf8) }
  catch {
    if ($run.Stop -ne 5) { $run.Stop = 7 }
    throw 'cleanup log write failed'
  }
}

function Read-FreshUsage {
  $mutex = [Threading.Mutex]::new($false, 'Global\docker-gc-usage')
  $locked = $false
  try {
    try { $locked = $mutex.WaitOne(5000) } catch [Threading.AbandonedMutexException] { $locked = $true }
    if (!$locked) { throw 'usage mutex busy' }
    # A missing first sample is normal. Losing a file we inventoried is not.
    return Read-Map $usagePath -Required:$usageWasPresent
  } finally {
    if ($locked) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
  }
}

function Get-SkipReason($Target) {
  if ($Target.Kind -eq 'buildcache') { return }
  $current = Get-Objects $Target.Kind $Target.Id
  if (Test-Kept $current) { return 'keep-file' }
  $freshKeep = $current.Lifetime -is [string] -and [string]::Equals($current.Lifetime, 'keep', [StringComparison]::Ordinal)
  if ($manual -and $freshKeep) { return 'lifetime-keep' }
  if ($Target.DeadReason -in 'lifetime-once','lifetime-expired') {
    if ($current.Lifetime -isnot [string] -or
        ![string]::Equals($current.Lifetime, $Target.Lifetime, [StringComparison]::Ordinal)) { return 'lifetime changed' }
  } elseif ($Apply -and $current.ContainsKey('Lifetime')) {
    # An unlabeled DEAD object can no longer use the original deletion rule.
    if ($freshKeep) { return 'lifetime-keep' }
    return 'lifetime changed'
  }
  switch ($Target.Kind) {
    volume {
      if (!$current.CreatedAt -or !$current.CreatedStamp.Equals($Target.CreatedStamp)) { return 'creation time changed or missing' }
      if ($manual -and $current.Anonymous -ne $Target.Anonymous) { return 'anonymous label changed' }
      if ($Target.DeadReason -eq 'anonymous-unreferenced' -and !$current.Anonymous) { return 'anonymous label lost' }
      if ((Invoke-DockerRead "ps -a --filter volume=$($Target.Id) -q").Trim()) { return 'volume in use' }
    }
    image {
      if ($Target.DeadReason -eq 'untagged-unreferenced' -and $current.Tagged) { return 'image now tagged' }
      foreach ($c in (Get-Objects container)) {
        if ($c.Image -ceq $Target.Id) { return 'image in use' }
      }
    }
    container {
      if ($current.Running) { return 'container running' }
    }
  }
  if ($Target.DeadReason -eq 'lifetime-once') {
    $refs = @($current)
    if ($Target.Kind -eq 'volume') {
      # A container may have attached since the ps check. Match mount names exactly.
      $refs = @(foreach ($c in (Get-Objects container -Volume $Target.Id)) {
        foreach ($name in $c.Volumes) {
          if ([string]::Equals($name, $Target.Id, [StringComparison]::Ordinal)) { $c; break }
        }
      })
    }
    try { $sampleTime = Get-UsageTime $current (Read-FreshUsage) }
    catch { return 'usage unreadable' }
    $last = Get-OnceLastUse $current $refs $sampleTime
    if (!(Test-Older $last ([datetime]::UtcNow) $OnceGraceDays)) { return 'once grace not elapsed' }
    if ($Target.Kind -eq 'volume' -and $refs.Count) { return 'volume in use' }
  }
}

# Every Docker mutation, including both helper runs, crosses this boundary.
# A target-specific error skips just this item. Lost global invariants stop the run.
function Invoke-DockerWrite($Target, [string]$Arguments, [string]$Action, [string]$Archive) {
  try { $reason = Get-SkipReason $Target }
  catch {
    if ($run.Stop) { throw }
    $reason = "recheck failed: $($_.Exception.Message)"
  }
  try {
    if (!$engineId.Equals((Get-EngineId))) { throw 'engine changed' }
    if (![Linq.Enumerable]::SequenceEqual($snapshot, [IO.File]::ReadAllBytes($KeepFile))) { throw 'keep file changed' }
  } catch {
    if (!$run.Stop) { $run.Stop = 4 }
    throw
  }
  if ($reason) {
    Write-CleanupLog SKIP $Target $reason
    return $false
  }
  if ($Archive -and (Test-Path -LiteralPath $Archive -ErrorAction Stop)) { throw 'archive already exists' }
  $run.Attempted = $true
  $response = Invoke-DockerProcess $Arguments -Prune:($Action -eq 'PRUNE')
  if ($Action -eq 'PRUNE') { Write-CleanupLog PRUNE $Target $response.Trim() }
  return $true
}

function Backup-Volume($Target) {
  $file = "$($Target.Id)-$([datetime]::UtcNow.ToString('yyyyMMddTHHmmssZ')).tar.gz"
  $path = [IO.Path]::Combine($backup.Dir, $file)
  $partial = "$file.$([guid]::NewGuid()).partial"
  $temp = [IO.Path]::Combine($backup.Dir, $partial)
  $tar = 'run --rm --pull=never --network none --entrypoint tar'
  $mount = $backup.Dir + ':/backup'
  # Docker can recreate a volume that disappears between inspect and run.
  $create = "$tar -v $($Target.Id):/src:ro -v ""$mount"" $($backup.Id) czf /backup/$partial -C /src ."
  $verify = "$tar -v ""$($mount):ro"" $($backup.Id) tzf /backup/$partial"
  try {
    if (!(Invoke-DockerWrite $Target $create BACKUP $path)) { return $false }
    if (!(Invoke-DockerWrite $Target $verify BACKUP)) { return $false }
    $archive = [IO.FileInfo]::new($temp)
    if (!$archive.Exists -or !$archive.Length) { throw 'missing or empty backup' }
    [IO.File]::Move($temp, $path)
  } finally { [IO.File]::Delete($temp) }
  Write-CleanupLog BACKUP $Target $path
  return $true
}

function Invoke-Cleanup {
  $counts = @{}
  foreach ($kind in 'image','volume','container') {
    $counts[$kind] = @{Removed=0; Bytes=0L; Unknown=0}
  }
  :nextTarget foreach ($target in $targets) {
    try {
      switch ($target.Kind) {
        volume {
          if ($manual -and !$target.Anonymous -and !$NoBackup -and !(Backup-Volume $target)) { continue nextTarget }
          $command = "volume rm $($target.Id)"
        }
        image { $command = "rmi --no-prune $($target.Id)" }
        container { $command = "rm $($target.Id)" }
        buildcache {
          $null = Invoke-DockerWrite $target 'builder prune -f --filter until=168h' PRUNE
          continue nextTarget
        }
      }
      if (!(Invoke-DockerWrite $target $command DELETE)) { continue }
      $count = $counts[$target.Kind]
      $count.Removed++
      if ($null -eq $target.Bytes) { $count.Unknown++ } else { $count.Bytes += $target.Bytes }
      $message = 'removed'
      if ($Apply -and $target.Kind -eq 'volume' -and $target.DeadReason -in 'lifetime-once','lifetime-expired') {
        $message = "no-backup $($target.DeadReason)"
      }
      Write-CleanupLog DELETE $target $message
    } catch {
      $message = $_.Exception.Message
      if ($run.Stop -eq 7) { break }
      $action = if ($run.Stop -eq 5) { 'UNCERTAIN' } else { 'FAIL' }
      try { Write-CleanupLog $action $target $message }
      catch { break } # Preserve timeout precedence and report completed removals.
      if ($run.Stop) { break }
      $run.Failed = $true
    }
  }
  foreach ($kind in 'image','volume','container') {
    $count = $counts[$kind]
    Write-Output "$kind removed=$($count.Removed) estimatedBytes=$($count.Bytes) unknownSize=$($count.Unknown)"
  }
}

$mutex = $null
$locked = $false
$run = @{Attempted=$false; Stop=0; Failed=$false}
try {
if ($cleanup -or $adding) {
  $mutex = [Threading.Mutex]::new($false, 'Global\docker-gc-apply')
  try { $locked = $mutex.WaitOne(5000) } catch [Threading.AbandonedMutexException] { $locked = $true }
  if (!$locked) { exit 6 }
  [void][IO.Directory]::CreateDirectory($state)
  $logPath = Join-Path $state 'cleanup.log'
  [IO.File]::Open($logPath, 'Append', 'Write', 'Read').Dispose()
  try {
    $snapshot = [IO.File]::ReadAllBytes($KeepFile)
    $keepMap = Read-Map $KeepFile -Patterns -Snapshot $snapshot
  } catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] {
    if (!$adding) { Write-Output 'docker-gc: keep file missing or invalid'; exit 4 }
    $snapshot = $null
    $keepMap = @{}
  } catch { Write-Output 'docker-gc: keep file missing or invalid'; exit 4 }
  if ($adding) {
    Add-KeepPattern $kind $pattern
    Write-Output "docker-gc: keep $Keep"
    exit 0
  }
} else { $keepMap = @{} }
if ($env:DOCKER_GC_DOCKER) {
  $docker = $env:DOCKER_GC_DOCKER
  if (-not [IO.File]::Exists($docker)) { Write-Output 'docker-gc: missing Docker executable'; exit 4 }
  $docker = [IO.Path]::GetFullPath($docker)
} else {
  $docker = (Get-Command docker -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
}
try {
  if ($cleanup) { $engineId = Get-EngineId }
  elseif (-not $docker -or -not (Invoke-DockerRead 'version').Trim()) { throw 'no response' }
} catch {
  Write-Output 'docker-gc: engine unavailable'
  if ($manual) { exit 3 }
  exit 0
}

$now = [datetime]::UtcNow
if (!$cleanup) { [void][IO.Directory]::CreateDirectory($state) }
if ($Sample) {
  try {
    $containers = @(Get-Objects container)
    Merge-Usage $containers $now
  } catch { Write-Output "docker-gc: sample failed at line $($_.InvocationInfo.ScriptLineNumber) ($($_.Exception.GetType().Name))"; exit 4 }
  exit 0
}

$complete = $true
$usage = @{}; $sizes = @{}
$objects = [Collections.Generic.List[object]]::new()
foreach ($step in 'keep','usage','image','volume','sizes','cache','container') {
  try {
    switch ($step) {
      keep { if (!$cleanup) { $keepMap = Read-Map $KeepFile -Patterns } }
      usage {
        $usageWasPresent = [IO.File]::Exists($usagePath)
        $usage = Read-Map $usagePath
      }
      sizes { $sizes = Get-VolumeSizes }
      cache { Get-OldCache $now | ForEach-Object { $objects.Add($_) } }
      default { Get-Objects $step | ForEach-Object { $objects.Add($_) } }
    }
  } catch {
    $complete = $false
    Write-Output "docker-gc: $step failed at line $($_.InvocationInfo.ScriptLineNumber) ($($_.Exception.GetType().Name))"
  }
}

$references = [hashtable]::new([StringComparer]::Ordinal)
$projects = @{}
$images = [hashtable]::new([StringComparer]::Ordinal)
foreach ($c in $objects) {
  if ($c.Kind -eq 'image') { $images[$c.Id] = $c }
  if ($c.Kind -ne 'container') { continue }
  foreach ($key in @($c.Image) + $c.Volumes) { $references[$key] += @($c) }
  if ($c.Project -and $c.Dir) { $projects[$c.Project] += @($c.Dir) }
}
$items = @(foreach ($obj in $objects) {
  $refs = $null
  if ($obj.Kind -in 'image','volume') { $refs = $references[$obj.Id] }
  $dirs = @()
  if ($obj.Kind -eq 'volume') {
    $obj.Bytes = $sizes[$obj.Id]
    if ($obj.Project -and $projects[$obj.Project]) { $dirs += $projects[$obj.Project] }
  }
  if ($obj.Dir) { $dirs += $obj.Dir }
  if ($obj.Kind -eq 'container') { $refs = @($obj) }
  $item = Get-ReportItem $obj $refs $dirs
  $obj.Class = $item.class
  if ($item.class -eq 'DEAD') { $obj.DeadReason = $item.reason }
  $item
})
if ($cleanup) {
  if (!$complete) { exit 4 }
  try {
    $targets = @(Resolve-Targets)
    if ($manual -and !$NoBackup -and @($targets | Where-Object { $_.Kind -eq 'volume' -and !$_.Anonymous }).Count) {
      $backup = Get-BackupSettings
    }
  } catch { Write-Output "docker-gc: $($_.Exception.Message)"; exit 2 }
  if ($PruneBuildCache) { $targets += @{Kind='buildcache'; Id='buildcache'} }
  Invoke-Cleanup
  if ($run.Stop) { exit $run.Stop }
  if ($run.Failed) { exit 7 }
  exit 0
}
$totals = @{DEAD=0L; CANDIDATE=0L; KEEP=0L}
foreach ($class in 'DEAD','CANDIDATE','KEEP') {
  $rows = @($items | Where-Object class -eq $class)
  foreach ($item in $rows) {
    if ($null -ne $item.bytes) { $totals[$class] += $item.bytes }
  }
  Write-Output "$class $($rows.Count) objects, $($totals[$class]) bytes (known sizes, images estimate due to shared layers)"
}
$result = [ordered]@{
  utc=$now.ToString('o'); complete=$complete; deadBytes=$totals.DEAD; candidateBytes=$totals.CANDIDATE; items=$items
}
[IO.File]::WriteAllText((Join-Path $state 'docker-gc-report.json'), (ConvertTo-Json -InputObject $result -Depth 6), $utf8)
if (-not $complete) { exit 4 }
exit 0
} catch {
  Write-Output "docker-gc: failed at line $($_.InvocationInfo.ScriptLineNumber) ($($_.Exception.GetType().Name))"
  if ($run.Stop) { exit $run.Stop }
  exit 4
} finally {
  if ($locked) { $mutex.ReleaseMutex() }
  if ($mutex) { $mutex.Dispose() }
}
