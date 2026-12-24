---
name: feedback-no-clear-nag
description: "Line 2026-11-15 - Do not suggest /clear or a new session. Keep working and let compaction handle context. The hook gives reminders only from 85% and only to update the handoff automatically."
metadata:
  node_type: memory
  type: feedback
  originSessionId: ea625a11-9d35-4bcd-9eab-c3b3d804ee03
  modified: 2026-11-14T17:10:19.344Z
---

Line: "Keep working. Don’t worry about clearing the session because we can compact it. You’re already warning me at just 60%."

**Why:** Line finds /clear reminders disruptive. Compaction keeps the work on track.
**How to apply:** Never suggest /clear, running /handoff and then stopping, or a "new session" to Line. Keep working. At 85% context or above, update the latest .handoff file without asking. Then keep working. The updated `context-guard.ps1` hook stays silent below 85%. CLAUDE.md no longer includes "One goal per session".
