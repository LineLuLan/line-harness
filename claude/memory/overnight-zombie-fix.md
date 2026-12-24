---
name: overnight-zombie-fix
description: "4/12 Line: 2 overnight sessions became zombies for 4-6 hours. Causes and prevention (overnight.on, overnight-guard hook, wait-runs.ps1)."
metadata:
  node_type: memory
  type: feedback
  originSessionId: 82b631d0-2eac-4feb-9f2e-7144dc6ca5e1
  modified: 2026-12-05T11:33:51.617Z
---

On the night of 3-4/12/2026, two Claude sessions stalled for hours while Line slept. Line: "My 2 sessions turned into zombies and kept running for 3 or 4 hours. What a waste."
- ea625a11 stalled from 02:28 to 08:11. It called AskUserQuestion while Line slept. The dialog blocked the whole session. Run completion notifications queued behind it.
- 82b631d0 stalled from 03:22 to 08:11. The watcher `powershell -File watch-runs.ps1 -Runs a,b` received "a,b" as ONE string, so it looped forever. It had no time limit.

**Why:** Overnight work is useful only if the session always wakes up on its own. An indefinite wait wastes the whole night.
At Line's request, the watchdog has been ALWAYS ON since 5/12/2026, including during the day. The session-registry hook records each session. If a session dies without SessionEnd (RAM during a CI run of ~15 minutes), the watchdog reopens it in Windows Terminal with `--resume` and a prompt to continue. Closing the window (X) runs SessionEnd, so the watchdog leaves it closed (tested in both conhost and WT). To disable it, use `~/.claude/state/watchdog.off`. Do not block on RAM. Line chose to reopen immediately and retry every ~10 minutes.

**How to apply:** When Line leaves the machine running overnight, write the ISO end time to `~/.claude/state/overnight.on`. The watchdog task is already always on. Wait for runs ONLY with `bin/wait-runs.ps1 -Runs "id1,id2" -MaxMin 40` in the background. Never open a question dialog while Line sleeps (the `overnight-guard.ps1` hook blocks it). Choose the recommended option and record it in the morning report. Delete the flag when Line returns. Leave the task on. See [[bao-codex-mode]], [[background-task-keepalive]].
