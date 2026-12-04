---
name: codex-plugin-env-append-patch
description: Codex plugin 1.0.6 SessionStart hook appended env lines each compaction; local patch makes it replace; re-apply after plugin update
metadata:
  node_type: memory
  type: project
  originSessionId: ea625a11-9d35-4bcd-9eab-c3b3d804ee03
  modified: 2026-12-03T19:19:41.599Z
---

2026-12-04: Bash and Monitor calls in a long session failed with `/usr/bin/bash: -c: line 84: unexpected EOF while looking for matching ''`.
Cause (verified on the machine): `plugins/cache/openai-codex/codex/1.0.6/scripts/session-lifecycle-hook.mjs` `appendEnvVar` used `fs.appendFileSync` on `CLAUDE_ENV_FILE`, so every SessionStart (resume, compact) added 3 `export` lines; this session's file reached 138 lines / 13 KB. A fresh session ran Bash fine. That Claude Code cuts the env text near 8 KB mid-quote is inference (84 lines x ~96 bytes).
Fix: local patch in that file, `appendEnvVar` now drops old `export NAME=` lines and rewrites the file (tested 3 runs -> 3 lines). The running session heals at its next SessionStart.

**Why:** a plugin update replaces the cache folder and brings the bug back.
**How to apply:** after any codex plugin update, check `appendEnvVar` in the new version's `session-lifecycle-hook.mjs`; if it still appends, re-apply the patch. Bash failing with that EOF error in a long session = check `~/.claude/session-env/<session>/sessionstart-hook-*.sh` size first. Related: [[harness-reliability-2026-10-12]].
