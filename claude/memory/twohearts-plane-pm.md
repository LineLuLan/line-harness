---
name: twohearts-plane-pm
description: "11/12 Line: PM TwoHearts theo dõi việc trên Plane tự host (<internal plane host>, workspace twohearts-pm); MCP plane đã nối; Line muốn theo dõi + chỉnh workspace ngay trong Claude; tự ghi: bình luận + đổi state, còn lại hỏi"
metadata:
  node_type: memory
  type: project
  originSessionId: ea625a11-9d35-4bcd-9eab-c3b3d804ee03
  modified: 2026-12-11T10:09:14.589Z
---

TwoHearts PM theo dõi mọi việc TwoHearts trên Plane tự host `https://<internal plane host>`, workspace `twohearts-pm`. Projects (2026-12-11): PM, CHATOS, TWOHEARTS, TINYFISH, BEDELIVERY.

**Why:** Line muốn Claude đọc và cập nhật việc trên Plane khi làm TwoHearts; token Line để ở `D:\01_Workspaces\TwoHearts\.env.local` (PLANE_ACCESS_TOKEN) - không chép ra chỗ khác.

**How to apply:** dùng MCP `plane` (user scope, launcher `~/.claude/bin/plane-mcp.py`). Đọc thì cứ đọc; mọi lệnh ghi (tạo, sửa, xóa, bình luận, đổi state) đi qua hộp hỏi Line của hook `plane-write-guard.ps1`, trừ loại có trong `~/.claude/plane-auto-writes.json`. Worker Codex không có MCP: supervisor đọc Plane rồi dán dữ kiện vào packet. `workitem count` không có project_id trả 404. Bản Plane này không hỗ trợ PQL (lọc phía client). Project TWOHEARTS (Twohearts website) trả 403 khi list work item/member (2026-12-11, đã kiểm qua MCP): account `line` là workspace Admin (role 20; trang Settings > Members xác nhận, ảnh Line 2026-12-11; menu workspace ghi nhầm "Member"), project public (network 2) nhưng `is_member: false`. Bản self-host này KHÔNG cho admin đọc work item của project chưa join (docs mới nói có - khác bản). ĐÃ XỬ LÝ 2026-12-11: Line bấm Join, MCP đọc được TWOHEARTS. Project mới sau này trả 403 -> nhắc Line Join trước. MCP không có action join/add member -> Line bấm Join trên web một lần. Cloudflare chặn script Python gọi API thẳng (error 1010); không giả User-Agent, đọc qua MCP.

Line (2026-12-11): "track và điều chỉnh workspace tại đây, không cần vào trang" -> Claude là nơi chính để xem/chỉnh Plane. `plane-auto-writes.json` = `workitem_comment.create` + `workitem.update.state_only` (tự chạy, không hỏi); mọi lệnh ghi khác vẫn hỏi. Xem [[twohearts-pr-target-rule]].
