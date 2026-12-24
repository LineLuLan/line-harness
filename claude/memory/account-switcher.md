---
name: account-switcher
description: Codex multi-account switcher codex-acc.ps1 (built 2026-09-28) and Claude-side findings; why auth snapshots fail
metadata:
  node_type: memory
  type: project
  originSessionId: 9735a2d7-8039-4e01-be5c-698d96e69807
  modified: 2026-12-23T02:08:59.823Z
---

Codex side DONE 2026-09-28: `~/.claude/bin/codex-acc.ps1` (+ `codex-acc-lib.ps1`). One CODEX_HOME per account under `~/.codex-accounts/<name>`; main = `~/.codex` (<team shared account> Pro). `add` copies config/AGENTS/.sandbox/.sandbox-bin + junctions skills/rules, then `codex login` in that home. `use` writes `~/.codex-accounts/active`; codex-do/codex-review read it or take `-Account`; statusline shows `codex [name]`. Backup of pre-install scripts: `D:\Backups\acc-switcher-pre-20260928-1840`.

Line's choices: manual switching only (no auto threshold); only Line's own accounts (acc1 = [teammate A]'s, excluded; acc2 = stale devteam copy, never use). Names main/acc1/acc2 reserved.

Why: auth.json snapshots die — OpenAI rotates refresh tokens (acc1 got 401 invalid_refresh_token 28/9).

Claude side NOT built (Line: "Codex first"). Findings: `CLAUDE_CONFIG_DIR` isolates login (tested: fresh dir = "Not logged in"). No documented in-session account switch. Feasible design: per-account config dir sharing projects/settings/hooks/skills via junctions, switch = exit + `claude --resume <id>` under the other dir (~5-10 s, context kept). Do not hot-swap `.credentials.json` in a live session.

**How to apply:** Line adds accounts with `codex-acc.ps1 add <name>` (browser login once). When Line asks for the Claude side, start from the design above. Related: [[codex-gpt6-astra]], [[codex-sandbox-acl-corruption]].

- 2026-11-23: UAC kept asking for 'sandbox setup'. main and codex2 kept 2 separate copies of the CodexSandbox* passwords and took turns reinstalling them (7 times, 15:09-15:28). The fix made codex2\.sandbox and .sandbox-secrets junctions to ~/.codex (bin/codex-sandbox-share.ps1). codex-acc.ps1 add now creates junctions instead of copying. Verified that codex sandbox echo returned OK in both CODEX_HOME directories. No more 'setup required'.
- 2026-12-23: Added codex4 (<teammate A account>, Pro) with `codex-acc.ps1 add codex4` in the background. Line signed in through the browser on this machine. At the time, main had used 100% of its weekly quota, so the active account switched to codex3 (49%). Line then asked to use codex4 first, so active = codex4. codex2 uses the free plan.
- 2026-11-30: Added the codex3 account (Pro) with 'codex-acc.ps1 add codex3 -NoLogin' + 'run -Account codex3 -- login --device-auth'. The account holder entered the code on their machine. The usual OAuth link only works on this machine because it redirects to 127.0.0.1:1455. The ! in Claude Code broke the powershell command, so Claude ran it in the background.
