# Intent: Report code slop in a UTF-8 diff. Status: Standalone CLI. Next: Run on review diffs. Confidence: Covered by child-process tests.
param([string]$DiffFile, [switch]$Json)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# Redirected findings must preserve the same Unicode text in plain and JSON output.
[Console]::OutputEncoding = New-Object Text.UTF8Encoding $false
. (Join-Path $PSScriptRoot 'code-slop-lib.ps1')

if ([string]::IsNullOrEmpty($DiffFile)) {
  [Console]::Error.WriteLine('code-slop-check: -DiffFile is required')
  exit 1
}
try {
  # A provider-native name can coincide with a local file in the working directory.
  $path = Resolve-Path -LiteralPath $DiffFile
  if ($path.Provider.Name -ne 'FileSystem' -or
      -not (Test-Path -LiteralPath $path.ProviderPath -PathType Leaf)) {
    throw 'Expected a filesystem file'
  }
  $diff = [IO.File]::ReadAllText($path.ProviderPath, [Text.Encoding]::UTF8)
} catch {
  [Console]::Error.WriteLine('code-slop-check: unable to read diff file')
  exit 1
}

$rows = @(ConvertFrom-UnifiedDiff -Text $diff)
$findings = @(Get-CodeSlopFindings -Rows $rows)
$errors = @($findings | Where-Object Level -eq 'ERROR').Length
if ($Json) {
  $items = @(foreach ($item in $findings) {
    [pscustomobject][ordered]@{
      level = $item.Level; rule = $item.Rule; file = $item.File
      line = $item.Line; kind = $item.Kind; text = $item.Text
    }
  })
  ConvertTo-Json -InputObject $items -Compress
} else {
  foreach ($item in $findings) {
    '{0} {1} {2}:{3}: {4}' -f $item.Level, $item.Rule, $item.File, $item.Line, $item.Text
  }
  'CODE-SLOP: {0} error(s), {1} warning(s)' -f $errors, ($findings.Length - $errors)
}
if ($errors) { exit 2 }
exit 0
