# Intent: Map finding ids to added test tags. Status: Standalone library. Next: Use from the diff checker. Confidence: Covered by the finding-tests selftest.
. (Join-Path $PSScriptRoot 'code-slop-lib.ps1')

function ConvertTo-FindingIdList([string]$Text) {
  Set-StrictMode -Version Latest
  $idPattern = '\A[0-9a-f]{8}(?:[0-9a-f]{8})?\z'
  $ids = [Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
  foreach ($field in ($Text -split ',')) {
    $part = $field.Trim()
    if ($part.Length -eq 0) { continue }
    # The CLI adds the parameter name and sanitizes this part for stderr.
    if ($part -cnotmatch $idPattern) { throw [FormatException]::new($part) }
    [void]$ids.Add($part.Substring(0, 8))
  }
  return ,([string[]]$ids)
}

# Intent: Compare rooted log paths without resolving them on disk. Status: Windows paths. Next: calibration. Blockers: none. Confidence: F5/F6.
function Test-FindingScopePath($Property, [string]$Expected) {
  Set-StrictMode -Version Latest
  if ($null -eq $Property -or $Property.Value -isnot [string] -or
      $Property.Value -notmatch '^(?:[A-Za-z]:[\\/]|[\\/]{2})') { return $false }
  try { $full = [IO.Path]::GetFullPath($Property.Value).TrimEnd('\','/') }
  catch { return $false }
  return [string]::Equals($full, $Expected, [StringComparison]::OrdinalIgnoreCase)
}

# Intent: Read this packet's severe findings while the log accepts appends. Status: uncached. Next: calibration. Blockers: none. Confidence: F1-F10.
function Get-FindingIdsForSpec([string]$Path, [string]$Dir, [string]$SpecFile) {
  Set-StrictMode -Version Latest
  $expectedDir = [IO.Path]::GetFullPath($Dir).TrimEnd('\','/')
  $expectedSpec = [IO.Path]::GetFullPath($SpecFile).TrimEnd('\','/')
  $ids = [Collections.Generic.List[string]]::new()
  # Intent: Match log enums by exact characters. Status: ordinal. Next: host rerun. Blockers: none. Confidence: F2b/F3/F4.
  $layers = [Collections.Generic.HashSet[string]]::new([string[]]@('2','3'), [StringComparer]::Ordinal)
  $severities = [Collections.Generic.HashSet[string]]::new([string[]]@('P0','P1'), [StringComparer]::Ordinal)
  $badLines = 0
  $stream = $reader = $null
  try {
    $stream = [IO.FileStream]::new($Path, 'Open', 'Read', 'ReadWrite')
    $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8, $true)
    while ($null -ne ($line = $reader.ReadLine())) {
      if ([string]::IsNullOrWhiteSpace($line)) { continue }
      try { $o = ConvertFrom-Json -InputObject $line -ErrorAction Stop }
      catch { $badLines++; continue }
      # Intent: Check the JSON root even if the parser unwraps a singleton array. Status: check after parsing to count bad lines. Next: host rerun. Blockers: none. Confidence: F7/F8b.
      if (-not $line.TrimStart().StartsWith('{', [StringComparison]::Ordinal)) { continue }
      $properties = $o.PSObject.Properties
      $id = $properties['id']
      if ($null -eq $id -or $id.Value -isnot [string] -or $id.Value -cnotmatch '\A[0-9a-f]{16}\z') { continue }
      $layer = $properties['layer']
      if ($null -eq $layer -or $layer.Value -is [array] -or -not $layers.Contains([string]$layer.Value)) { continue }
      $severity = $properties['severity']
      if ($null -eq $severity -or $severity.Value -isnot [string] -or -not $severities.Contains($severity.Value)) { continue }
      $kind = $properties['kind']
      if ($null -ne $kind -and $null -ne $kind.Value -and
          ($kind.Value -isnot [string] -or -not [string]::Equals($kind.Value, 'finding', [StringComparison]::Ordinal))) { continue }
      if ((Test-FindingScopePath $properties['dir'] $expectedDir) -and
          (Test-FindingScopePath $properties['specFile'] $expectedSpec)) { $ids.Add($id.Value) }
    }
  } catch [IO.IOException] { throw $_.Exception }
  catch { throw [IO.IOException]::new('findings file unreadable', $_.Exception) }
  finally {
    if ($null -ne $reader) { $reader.Dispose() }
    elseif ($null -ne $stream) { $stream.Dispose() }
  }
  [pscustomobject]@{ Ids = ConvertTo-FindingIdList ($ids -join ','); BadLines = $badLines }
}

function Get-FindingTestTags([object[]]$Rows) {
  Set-StrictMode -Version Latest
  $tagPattern = '(?<![0-9A-Za-z_])finding:([0-9a-f]{8})(?:[0-9a-f]{8})?(?![0-9A-Za-z_])'
  $tags = [ordered]@{}
  foreach ($row in $Rows) {
    if ($row.Kind -cne 'Added' -or -not (Test-CodeSlopTestFile $row.File)) { continue }
    foreach ($tag in [regex]::Matches($row.Text, $tagPattern)) {
      $id = $tag.Groups[1].Value
      if (-not $tags.Contains($id)) { $tags.Add($id, ('{0}:{1}' -f $row.File, $row.Line)) }
    }
  }
  return $tags
}

function Get-FindingTestStatus([string[]]$Ids, $Tags, [string[]]$Waive) {
  Set-StrictMode -Version Latest
  $waived = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
  foreach ($id in $Waive) { [void]$waived.Add($id) }
  foreach ($id in $Ids) {
    $location = $null
    if ($Tags.Contains($id)) {
      $status = 'TAGGED'
      $location = $Tags[$id]
    } elseif ($waived.Contains($id)) {
      $status = 'WAIVED'
    } else {
      $status = 'MISSING'
    }
    [pscustomobject]@{ Id = $id; Status = $status; Location = $location }
  }
}
