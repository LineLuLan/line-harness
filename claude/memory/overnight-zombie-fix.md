---
name: overnight-zombie-fix
description: "4/12 Line: 2 phiên chạy qua đêm thành zombie 4-6 giờ; nguyên nhân + cơ chế chống (overnight.on, overnight-guard hook, wait-runs.ps1)"
metadata:
  node_type: memory
  type: feedback
  originSessionId: 82b631d0-2eac-4feb-9f2e-7144dc6ca5e1
  modified: 2026-12-05T11:33:51.617Z
---

Đêm 3-4/12/2026 hai phiên Claude đứng im nhiều giờ trong khi Line ngủ (Line: "2 session của tôi trở thành zombie và chạy 3 4 tiếng luôn, phí quá").
- ea625a11 đứng 02:28-08:11: gọi AskUserQuestion khi Line ngủ, hộp hỏi chặn cả phiên (thông báo run xong bị xếp hàng sau nó).
- 82b631d0 đứng 03:22-08:11: watcher `powershell -File watch-runs.ps1 -Runs a,b` nhận "a,b" là MỘT chuỗi nên lặp mãi; không có giới hạn thời gian.

**Why:** chạy qua đêm chỉ có giá trị khi phiên luôn tự thức dậy; một phiên chờ vô hạn phí cả đêm.
Từ 5/12/2026 (Line chọn): watchdog LUÔN BẬT, không chỉ qua đêm. Hook session-registry ghi mỗi phiên; phiên chết không qua SessionEnd (RAM khi chạy CI ~15 phút) được mở lại trong Windows Terminal bằng `--resume` + lời nhắc làm tiếp; đóng cửa sổ (X) có chạy SessionEnd nên không bị mở lại (đã thử thật cả conhost lẫn WT). Tắt: `~/.claude/state/watchdog.off`. Không chặn theo RAM (Line chọn mở ngay, thử lại mỗi ~10 phút).

**How to apply:** khi Line để máy chạy qua đêm: ghi `~/.claude/state/overnight.on` (giờ kết thúc ISO); task watchdog đã luôn bật; chờ run CHỈ bằng `bin/wait-runs.ps1 -Runs "id1,id2" -MaxMin 40` chạy nền; không bao giờ hỏi Line bằng hộp thoại khi Line ngủ (hook `overnight-guard.ps1` chặn) - chọn phương án đề xuất và ghi vào báo cáo sáng. Xóa flag khi Line quay lại (task vẫn bật). Xem [[bao-codex-mode]], [[background-task-keepalive]].
