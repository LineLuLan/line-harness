# PreToolUse guard for the Plane MCP server (matcher mcp__plane__.*).
# Intent: Plane is the TwoHearts PM tracker; Line reviews every write first (Line 2026-12-11).
#   - read actions (explicit list below)            -> allow, no prompt
#   - a write listed in ~/.claude/plane-auto-writes.json -> allow
#   - every other action, unknown action, missing action -> ask, with a short summary (fail closed)
# Status: in use. Next: add new read actions only after checking the server's ACTIONS (read=True).
# Blockers: none. Confidence: fixture tests (bin/tests/plane-write-guard-selftest.ps1).
param([string]$ConfigFile = "$env:USERPROFILE\.claude\plane-auto-writes.json")
$ErrorActionPreference = 'Stop'

$ReadActions = @(
  'list', 'list_archived', 'retrieve', 'retrieve_by_identifier', 'search', 'count', 'read',
  'me', 'list_workspace', 'list_project', 'list_roles', 'retrieve_role',
  'list_workitems', 'list_pages', 'search_pages', 'list_members', 'list_projects',
  'list_workitem_pages', 'list_definitions', 'list_options', 'retrieve_option', 'list_points',
  'get_features', 'get_values', 'get_value', 'get_changelog', 'worklog_summary',
  'read_description_image', 'download_url',
  'list_widget_types', 'list_widgets', 'retrieve_widget', 'get_chart', 'get_charts'
)
# Not read, though the name sounds like it: workitem_type.resolve (finds OR creates a type).
$NoActionReadTools = @('get_pql_reference')
$IdKeys = @('action', 'project_id', 'workitem_id', 'workitem_identifier', 'cycle_id', 'module_id',
  'comment_id', 'page_id', 'label_id', 'state_id')

function Out-Decision([string]$decision, [string]$reason) {
  $o = @{ hookSpecificOutput = @{ hookEventName = 'PreToolUse'; permissionDecision = $decision; permissionDecisionReason = $reason } }
  [Console]::Out.Write(($o | ConvertTo-Json -Depth 4 -Compress))
  exit 0
}

try {
  $raw = [Console]::In.ReadToEnd()
  $ev = $raw | ConvertFrom-Json
  $tool = [string]$ev.tool_name
  if ($tool -notmatch '^mcp__plane__(.+)$') { exit 0 }
  $short = $matches[1]
  $in = $ev.tool_input
  $action = if ($in -and $in.PSObject.Properties['action']) { [string]$in.action } else { '' }

  if (-not $action -and $NoActionReadTools -contains $short) { Out-Decision 'allow' "plane: $short is read-only" }
  if ($action -and $ReadActions -contains $action) { Out-Decision 'allow' "plane: $short.$action is read-only" }

  # Fields the call changes: every non-empty input key that is not an id or the action.
  $fields = @()
  if ($in) { foreach ($p in $in.PSObject.Properties) { if ($IdKeys -notcontains $p.Name -and $null -ne $p.Value -and "$($p.Value)" -ne '') { $fields += $p.Name } } }

  $auto = @()
  if (Test-Path -LiteralPath $ConfigFile) { $auto = @((Get-Content -LiteralPath $ConfigFile -Raw | ConvertFrom-Json).allow) }
  $keyPlain = "$short.$action"
  $stateOnly = ($fields.Count -eq 1 -and $fields[0] -eq 'state')
  if ($action -and ($auto -contains $keyPlain -or ($stateOnly -and $auto -contains "$keyPlain.state_only"))) {
    Out-Decision 'allow' "plane: $keyPlain allowed by plane-auto-writes.json"
  }

  $target = @()
  foreach ($k in 'workitem_identifier', 'project_id', 'workitem_id', 'cycle_id', 'module_id', 'comment_id', 'page_id') {
    if ($in -and $in.PSObject.Properties[$k] -and "$($in.$k)" -ne '') { $target += "$k=$($in.$k)" }
  }
  $name = if ($in -and $in.PSObject.Properties['name']) { " name='$($in.name)'" } else { '' }
  $what = if ($action) { $action } else { '(no action)' }
  $tgt = if ($target.Count) { $target -join ' ' } else { 'no id' }
  $chg = if ($fields.Count) { $fields -join ', ' } else { 'none' }
  Out-Decision 'ask' "Plane WRITE: $short.$what on $tgt$name; fields: $chg. Line reviews every Plane write."
} catch {
  # Fail closed: a parse error never lets a call through silently.
  Out-Decision 'ask' "plane-write-guard could not read the call ($($_.Exception.Message)); Line reviews it."
}
