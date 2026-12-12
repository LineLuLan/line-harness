# Fixture tests for hooks/plane-write-guard.ps1. Feeds fake PreToolUse JSON; never calls Plane.
$ErrorActionPreference = 'Stop'
$hook = "$env:USERPROFILE\.claude\hooks\plane-write-guard.ps1"
$tmp = Join-Path $env:TEMP ("plane-guard-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $tmp | Out-Null
$none = Join-Path $tmp 'none.json'
$cfg = Join-Path $tmp 'allow.json'
'{"allow":["workitem_comment.create","workitem.update.state_only"]}' | Set-Content -LiteralPath $cfg -Encoding ascii
$pass = 0; $fail = 0
function Run-Case($name, $json, $want, $config = $none) {
  $out = $json | powershell -NoProfile -ExecutionPolicy Bypass -File $hook -ConfigFile $config
  $got = if (-not $out) { 'none' } else { ($out | ConvertFrom-Json).hookSpecificOutput.permissionDecision }
  if ($got -eq $want) { $script:pass++; "PASS $name -> $got" } else { $script:fail++; "FAIL $name -> $got (want $want) $out" }
}
Run-Case 'workitem list' '{"tool_name":"mcp__plane__workitem","tool_input":{"action":"list","project_id":"p1"}}' 'allow'
Run-Case 'project list' '{"tool_name":"mcp__plane__project","tool_input":{"action":"list"}}' 'allow'
Run-Case 'member me' '{"tool_name":"mcp__plane__member","tool_input":{"action":"me"}}' 'allow'
Run-Case 'pql reference (no action)' '{"tool_name":"mcp__plane__get_pql_reference","tool_input":{}}' 'allow'
Run-Case 'workitem update' '{"tool_name":"mcp__plane__workitem","tool_input":{"action":"update","project_id":"p1","workitem_id":"w1","state":"s2"}}' 'ask'
Run-Case 'workitem delete' '{"tool_name":"mcp__plane__workitem","tool_input":{"action":"delete","project_id":"p1","workitem_id":"w1"}}' 'ask'
Run-Case 'comment create' '{"tool_name":"mcp__plane__workitem_comment","tool_input":{"action":"create","project_id":"p1","workitem_id":"w1","comment_html":"<p>x</p>"}}' 'ask'
Run-Case 'type resolve (creates)' '{"tool_name":"mcp__plane__workitem_type","tool_input":{"action":"resolve","project_id":"p1","name":"Bug"}}' 'ask'
Run-Case 'unknown action' '{"tool_name":"mcp__plane__workitem","tool_input":{"action":"frobnicate"}}' 'ask'
Run-Case 'missing action' '{"tool_name":"mcp__plane__workitem","tool_input":{"project_id":"p1"}}' 'ask'
Run-Case 'bad json' '{not json' 'ask'
Run-Case 'other tool ignored' '{"tool_name":"mcp__github__get_me","tool_input":{}}' 'none'
Run-Case 'config: comment create' '{"tool_name":"mcp__plane__workitem_comment","tool_input":{"action":"create","project_id":"p1","workitem_id":"w1","comment_html":"<p>x</p>"}}' 'allow' $cfg
Run-Case 'config: state only' '{"tool_name":"mcp__plane__workitem","tool_input":{"action":"update","project_id":"p1","workitem_id":"w1","state":"s2"}}' 'allow' $cfg
Run-Case 'config: state + name' '{"tool_name":"mcp__plane__workitem","tool_input":{"action":"update","project_id":"p1","workitem_id":"w1","state":"s2","name":"x"}}' 'ask' $cfg
Run-Case 'config: delete still asks' '{"tool_name":"mcp__plane__workitem","tool_input":{"action":"delete","project_id":"p1","workitem_id":"w1"}}' 'ask' $cfg
'{broken' | Set-Content -LiteralPath $cfg -Encoding ascii
Run-Case 'broken config asks' '{"tool_name":"mcp__plane__workitem","tool_input":{"action":"update","project_id":"p1","workitem_id":"w1","state":"s2"}}' 'ask' $cfg
Remove-Item -Recurse -Force -LiteralPath $tmp
"passed $pass / $($pass + $fail)"
if ($fail) { exit 1 }
