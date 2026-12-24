---
name: feedback-no-auto-grok
description: "3/12 Line: Stop using Grok. HIDE IT FOR NOW (disable it but keep the code to restore it). The earlier 30/11 rule allowed Grok only when Line asked."
metadata:
  node_type: memory
  type: feedback
  originSessionId: ea625a11-9d35-4bcd-9eab-c3b3d804ee03
  modified: 2026-12-03T16:05:01.789Z
---

2026-12-03 Line: "Take Grok out completely because I no longer use it. Hide it for now." Line chose "Hide for now". Keep the Grok code. Block -Engine grok / review grok. Remove the grok line from the statusline and Grok from CLAUDE.md/docs. Have the grok test report SKIP. Restore it when Line wants it back.
- Earlier, on 2026-11-30: "Stop switching to Grok automatically. Use Grok only when I ask." `~/.claude/state/engine.txt` = `codex`.
- When Codex reaches >= 95%, switch to the least used Codex account (codex-acc). If all 3 reach >= 95%, use an Opus subagent as the worker and Fable for L2. Tell Line.

**Why:** Line no longer uses Grok. Line wants a lean harness and a way to bring Grok back.
**How to apply:** Do not suggest Grok for routing or the backlog. Enable it again only if Line explicitly asks. Slice K16-G covers how to hide Grok (see the 03-dec handoff). Related: [[grok-cli]], [[account-switcher]], [[bao-codex-mode]].
