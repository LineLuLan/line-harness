# Intent: catch sandbox markers replayed to a suite's console. Status: offline regression guard.
# Next: run all three suites in order. Blockers: detach needs WMI. Confidence: production detector.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path $PSScriptRoot) 'codex-sandbox-lib.ps1')

$suites = @(
  @{ Name = 'codex-review-selftest.ps1'; Arguments = @('-OfflineOnly') },
  @{ Name = 'codex-do-detach-selftest.ps1'; Arguments = @() },
  @{ Name = 'codex-do-resume-selftest.ps1'; Arguments = @() }
)
$failures = 0
foreach ($suite in $suites) {
  $path = Join-Path $PSScriptRoot $suite.Name
  $arguments = $suite.Arguments
  $capture = Join-Path ([IO.Path]::GetTempPath()) ('sandbox-marker-leak-' + [guid]::NewGuid())
  $timer = [Diagnostics.Stopwatch]::StartNew()
  try {
    # PS 5.1 formats redirected native stderr as ErrorRecords. Preserve the original column zero.
    & {
      $ErrorActionPreference = 'Continue'
      & powershell -NoProfile -ExecutionPolicy Bypass -File $path @arguments 2>&1 | ForEach-Object { $_.ToString() }
    } *> $capture
    $code = $LASTEXITCODE
    $timer.Stop()
    Write-Host ('{0} {1:F1}s' -f $suite.Name, $timer.Elapsed.TotalSeconds)
    $line = Get-CodexSandboxFailure -Path $capture
    if ($code -ne 0) { Write-Host ('FAIL {0}: exit {1}' -f $suite.Name, $code) }
    if ($line) { Write-Host ('FAIL {0}: {1}' -f $suite.Name, $line.Substring(0, [Math]::Min(120, $line.Length))) }
    if ($code -ne 0 -or $line) { $failures++ }
  } finally {
    [IO.File]::Delete($capture)
  }
}
if ($failures) {
  Write-Host "FAILED $failures/$($suites.Count)"
  exit 1
}
Write-Host "PASS $($suites.Count)/$($suites.Count)"
exit 0
