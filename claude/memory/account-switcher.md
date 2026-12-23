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

- 2026-11-23: UAC 'sandbox setup' hỏi hoài = main và codex2 giữ 2 bản mật khẩu CodexSandbox* riêng, cài lại xen kẽ (7 lần 15:09-15:28). Sửa: codex2\.sandbox + .sandbox-secrets là junction về ~/.codex (bin/codex-sandbox-share.ps1); codex-acc.ps1 add giờ tạo junction thay vì copy. Đã kiểm: codex sandbox echo OK cả 2 home, không còn 'setup required'.
- 2026-12-23: thêm codex4 (<teammate A account>, Pro) bằng `codex-acc.ps1 add codex4` chạy nền, Line đăng nhập trên trình duyệt máy này. Lúc đó main 100% weekly -> đổi active sang codex3 (49%), rồi Line bảo dùng codex4 trước -> active = codex4. codex2 = gói free.
- 2026-11-30: thêm tài khoản codex3 (Pro) bằng 'codex-acc.ps1 add codex3 -NoLogin' + 'run -Account codex3 -- login --device-auth' (người giữ acc nhập mã trên máy họ; link OAuth thường chỉ chạy trên chính máy này vì redirect 127.0.0.1:1455). Dấu ! của Claude Code làm hỏng lệnh powershell -> Claude tự chạy nền.
