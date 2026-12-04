# 2026-12-03: grok.enabled opts this state directory into new Grok work.
function Get-GrokStateDir {
  param([string]$StateDir)
  if (-not $StateDir) { $StateDir = $env:CODEX_DO_STATE_DIR }
  if (-not $StateDir) { $StateDir = "$env:USERPROFILE\.claude\state" }
  try { return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($StateDir) }
  catch {
    # Keep a display path even when PowerShell cannot resolve the drive.
    try { return [IO.Path]::GetFullPath($StateDir) } catch { return $StateDir }
  }
}

function Test-GrokEnabled {
  param([string]$StateDir)
  if (-not $StateDir) { return $false }
  try {
    $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($StateDir)
    $marker = [IO.Path]::Combine($resolved, 'grok.enabled')
    if (-not [IO.File]::Exists($marker)) { return $false }
    return ([IO.File]::ReadAllText($marker) -cmatch '\Aenabled(?:\r?\n)?\z')
  } catch { return $false }
}

function Format-GrokHiddenMessage {
  param([string]$StateDir)
  $dir = (Get-GrokStateDir -StateDir $StateDir).TrimEnd('\','/')
  return "Grok is turned off. To turn it back on, put the word enabled in $dir\grok.enabled."
}
