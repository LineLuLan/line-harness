---
name: bao-codex-mode
description: "`Bào Codex` prompt turns on a 24h Codex-first routing mode (hook bao-codex-mode.ps1 + CLAUDE.md section); `tắt bào codex` turns it off"
metadata:
  type: project
---

2026-11-30 Line asked for a way to use up Codex quota in one day. Built K12:
- Hook `~/.claude/hooks/bao-codex-mode.ps1` (UserPromptSubmit). Prompt starting with `Bào Codex` -> state `~/.claude/state/bao-codex.json`, 24h, repeat refreshes. `tắt/dừng/ngưng bào codex` or `bao codex off` -> off. Prints a reminder each prompt while on.
- Rules live in CLAUDE.md "Bao Codex mode": all >5-line work to codex-do Astra high, Codex review at every tier, read-only Codex for exploration, parallel per repo, rotate account at >=95%, never spend credits.

**Why:** Line has 3 Codex Pro accounts (main, codex2, codex3) and wanted quota burned instead of wasted; Line dropped credits as too costly.
**How to apply:** when the hook says ON, follow the CLAUDE.md section; check `codex-acc.ps1 list` before each dispatch. See [[account-switcher]].
