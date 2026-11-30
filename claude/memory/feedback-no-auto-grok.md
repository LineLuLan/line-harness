---
name: feedback-no-auto-grok
description: "30/11 Line: không tự chuyển sang Grok nữa; chỉ dùng Grok khi Line yêu cầu trong hội thoại hiện tại"
metadata:
  node_type: memory
  type: feedback
  originSessionId: ea625a11-9d35-4bcd-9eab-c3b3d804ee03
  modified: 2026-11-30T11:36:14.782Z
---

2026-11-30 Line: "Bỏ tự động qua Grok nha và khi nào tôi yêu cầu mới sài Grok".
- `~/.claude/state/engine.txt` = `codex` (đã đặt từ 27/11) nên codex-do và codex-review không bao giờ tự chọn Grok.
- CLAUDE.md đã sửa: Codex >= 95% -> đổi sang tài khoản Codex ít dùng nhất (codex-acc); cả 3 >= 95% -> Opus subagent worker + Fable L2, báo Line.

**Why:** Line muốn tự quyết khi nào dùng Grok (trước đó Grok không khả dụng với Line).
**How to apply:** chỉ thêm `-Engine grok` khi Line nói rõ dùng Grok trong hội thoại hiện tại; không đổi engine.txt sang auto/grok. Liên quan [[grok-cli]], [[account-switcher]], [[bao-codex-mode]].
