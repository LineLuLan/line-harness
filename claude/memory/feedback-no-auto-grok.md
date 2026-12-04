---
name: feedback-no-auto-grok
description: "3/12 Line: Grok không sài nữa -> TẠM ẨN (khóa, giữ code để mở lại); trước đó 30/11 chỉ dùng Grok khi Line yêu cầu"
metadata:
  node_type: memory
  type: feedback
  originSessionId: ea625a11-9d35-4bcd-9eab-c3b3d804ee03
  modified: 2026-12-03T16:05:01.789Z
---

2026-12-03 Line: "Bỏ hẳn grok ra khỏi nha vì không sài nữa, tạm ẩn" -> chọn "Tạm ẩn": giữ code Grok, khóa -Engine grok / review grok, bỏ dòng grok trên statusline, bỏ Grok khỏi CLAUDE.md/docs, test grok báo SKIP. Mở lại được khi Line muốn.
- 2026-11-30 trước đó: "Bỏ tự động qua Grok nha và khi nào tôi yêu cầu mới sài Grok"; `~/.claude/state/engine.txt` = `codex`.
- Codex >= 95% -> đổi tài khoản Codex ít dùng nhất (codex-acc); cả 3 >= 95% -> Opus subagent worker + Fable L2, báo Line.

**Why:** Line không dùng Grok nữa; muốn harness gọn nhưng còn đường quay lại.
**How to apply:** không đề xuất Grok trong routing hay backlog; không bật lại trừ khi Line nói rõ. Việc ẩn Grok làm theo slice K16-G (xem handoff 03-dec). Liên quan [[grok-cli]], [[account-switcher]], [[bao-codex-mode]].
