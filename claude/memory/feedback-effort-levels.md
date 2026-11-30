---
name: feedback-effort-levels
description: "Line's Claude Code effort defaults - Opus 5.5 high, Fable 5.2 high (Line 2026-11-22: xhigh not better); set per model in modelSettings"
metadata:
  node_type: memory
  type: feedback
  originSessionId: ea625a11-9d35-4bcd-9eab-c3b3d804ee03
  modified: 2026-11-22T12:20:20.666Z
---

Claude Code session effort: Opus 5.5 = `high`, Fable 5.2 = `high`. On 2026-11-21 Line wanted Fable at xhigh; on 2026-11-22 Line changed it to high ("xhigh cũng ngu quá" - not better, costs more).

**Why:** Opus 5.5's built-in default is medium and the top-level `effortLevel` in user settings is ignored for Opus 5.5+; usage audit 22/11 showed Fable xhigh output was the largest output-token share.

**How to apply:** set only `modelSettings["claude-opus-5-5"].effortLevel` / `modelSettings["claude-fable-5-2"].effortLevel` in `~/.claude/settings.json`; never use `CLAUDE_CODE_EFFORT_LEVEL` (it overrides `/effort` picks). One-off change: `/effort` then `s` for this session only.
