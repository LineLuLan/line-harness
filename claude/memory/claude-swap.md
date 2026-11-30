---
name: claude-swap
description: "claude-swap 1.1.0 (cswap) installed 2026-11-18 to switch Claude Code accounts without logout; risks, commands, statusline hook"
metadata:
  node_type: memory
  type: reference
  originSessionId: ea625a11-9d35-4bcd-9eab-c3b3d804ee03
  modified: 2026-11-19T16:48:57.541Z
---

- Installed 2026-11-18 at Line's request: `uv tool install claude-swap==1.1.0` (pinned; upgrade by hand), exe `~/.local/bin/cswap.exe`, `updates.check=false`. Source reviewed first by a Fable subagent (static): only Anthropic hosts (platform.claude.com OAuth, api.anthropic.com usage/profile) + PyPI update check; no telemetry, no daemon on Windows.
- 2026-11-19: account 1 (dang.bui@) removed at Line's request; accounts now 2 = thu@ (Team Joi), 3 = <Claude account 3> (IGOT AI JSC). `cswap remove` asks y/N: answer via `cmd /c "echo y| cswap remove N"` (a PowerShell pipe is read as Cancelled). Earlier: Account 1 = dang.bui@ (Team Joi). Line adds more: `/login` other account, then `! cswap add`. Switch: `! cswap switch [n|email]`; dashboard `cswap list`; parallel without switching: `cswap run N`.
- Risks: tokens stored base64-only in `~/.claude-swap-backup/credentials/` (treat as secret store; never back it up to agent-coding/line-harness or cloud); each slot keeps a full copy of `~/.claude.json`. A switch moves ALL running default-profile sessions to the new account on their next message - do not switch while supervisor/workers are mid-task. Never `/logout` between accounts (may revoke the stored refresh token). Open upstream bugs can force an occasional re-login.
- 2026-11-19 lesson: account 1 (dang.bui@) died after Line ran `/login` for a NEW account while dang.bui@ was active. Claude Code rotates the refresh token while an account is active; cswap's stored copy was from the last switch (18/11 16:26), and `/login` overwrote `.credentials.json` before cswap captured the newest token, so the stored one was already rotated out (inference from the cswap log). Safe flow for adding an account: `! cswap add` (re-captures the current account's latest token) -> `/login` new account -> `! cswap add`. Switching between stored accounts with `cswap switch` is safe (it captures first).
- Pre-install backup: `D:\Backups\claude-swap-before\` (.claude.json, .credentials.json).
- Statusline: `freshClaude()` treats Claude usage/account caches older than `~/.claude/.credentials.json` as stale, so a switch shows the new account on the next render. Related: [[ultrathink-statusline]], [[account-switcher]].
