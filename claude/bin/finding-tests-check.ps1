# Intent: Check a review diff for required finding tags. Status: Standalone CLI. Next: Run on review diffs. Confidence: Covered by child-process cases.
param([string]$DiffFile, [string]$Ids, [string]$Waive, [switch]$Json)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object Text.UTF8Encoding $false
. (Join-Path $PSScriptRoot 'finding-tests-lib.ps1')

try {
  $path = Resolve-Path -LiteralPath $DiffFile
  if ($path.Provider.Name -ne 'FileSystem' -or
      -not (Test-Path -LiteralPath $path.ProviderPath -PathType Leaf)) {
    throw 'Expected a filesystem file'
  }
  $diff = [IO.File]::ReadAllText($path.ProviderPath, [Text.Encoding]::UTF8)
  $rows = @(ConvertFrom-UnifiedDiff -Text $diff)
} catch {
  [Console]::Error.WriteLine('finding-tests-check: unable to read diff file')
  exit 1
}

try {
  $label = 'id'
  $requiredIds = ConvertTo-FindingIdList -Text $Ids
  $label = 'waive id'
  $waivedIds = ConvertTo-FindingIdList -Text $Waive
} catch [FormatException] {
  $display = $_.Exception.Message -creplace '[^\x20-\x7E]', '?'
  [Console]::Error.WriteLine("finding-tests-check: bad $label '$display'")
  exit 1
}

$tags = Get-FindingTestTags -Rows $rows
$status = @(Get-FindingTestStatus -Ids $requiredIds -Tags $tags -Waive $waivedIds)
$missing = @($status | Where-Object Status -eq 'MISSING').Length
if ($Json) {
  $items = @(foreach ($s in $status) {
    [pscustomobject][ordered]@{ id = $s.Id; status = $s.Status; location = $s.Location }
  })
  ConvertTo-Json -InputObject $items -Compress
} elseif ($status.Length -eq 0) {
  'FINDING-TESTS: SKIP (no ids)'
} else {
  $tagged = 0
  foreach ($s in $status) {
    if ($s.Status -eq 'TAGGED') {
      $tagged++
      'finding:{0} TAGGED {1}' -f $s.Id, $s.Location
    } else {
      'finding:{0} {1}' -f $s.Id, $s.Status
    }
  }
  if ($missing) {
    'FINDING-TESTS: FAIL ({0} missing of {1})' -f $missing, $status.Length
  } else {
    'FINDING-TESTS: PASS ({0} tagged, {1} waived)' -f $tagged, ($status.Length - $tagged)
  }
}
if ($missing) { exit 2 }
exit 0
