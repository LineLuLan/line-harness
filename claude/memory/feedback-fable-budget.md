---
name: feedback-fable-budget
description: Line 2026-11-22 - Opus does layer 3 well; Fable only once per Critical slice (final diff) + Astra-FAIL/root-cause; agent-route-guard hook enforces it
metadata:
  node_type: memory
  type: feedback
  originSessionId: ea625a11-9d35-4bcd-9eab-c3b3d804ee03
  modified: 2026-11-22T13:07:45.720Z
---

Fable is used too much while Opus does the job well (Line, 2026-11-22). Rule now:
- Layer 3 at every tier and architecture = Opus supervisor.
- Fable subagent only: the one Critical final review after Astra PASS, a review after an Astra FAIL/UNKNOWN at Important, hard root-cause after an Opus attempt failed, or Line asks. Prompt carries `FABLE-OK: critical-final|astra-fail|root-cause|line-asked`.
- Critical design review, code review and every re-review = gpt-6.2-astra fresh session.
- Claude review/pre-read/design subagents need `CLAUDE-OK: <reason>` while Codex weekly < 85%.

**Why:** audit 22/11: 162 Fable subagents in 4 days (reviews, pre-reads) while Codex sat at 7% weekly; Claude 5h window broke first. Prose rules were ignored by running sessions, so it became a HOOK.

**How to apply:** route reviews through codex-review.ps1 and pre-reads through codex-do -Sandbox read-only -Model gpt-6.2-astra. `hooks/agent-route-guard.ps1` (PreToolUse Agent) denies otherwise; log at %TEMP%\ultrathink-status\agent-guard.log. Newly wired hooks DID apply to an already-running session (tested 22/11). See [[feedback-effort-levels]], [[review-gate]].
