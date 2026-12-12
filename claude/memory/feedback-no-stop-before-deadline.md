---
name: feedback-no-stop-before-deadline
description: "Khi Line giao chạy tới một giờ cụ thể, không dừng toàn bộ vì một lệnh nền bị harness tắt do RAM; làm tiếp việc khác"
metadata:
  node_type: memory
  type: feedback
  originSessionId: 66f303d5-2e3a-44c1-9887-b69a20c318f1
  modified: 2026-12-05T03:27:54.679Z
---

2026-12-05: Line giao "sửa tới 10h rồi lên PR". Lúc 05:00 Claude Code tắt 2 lệnh nền (gates/DB và watcher) vì RAM còn 0.33 GB. Claude dừng hết, tắt overnight mode và watchdog. Line bực: "tại sao không làm tiếp mà lại dừng, tôi bảo tới 10h mà".

**Why:** Line đã nói RAM thấp không phải lý do dừng ([[feedback-ram-no-worry]]). Harness chỉ cấm tự chạy lại đúng lệnh bị tắt, không cấm làm việc khác.

**How to apply:** Khi một lệnh nền bị tắt vì RAM: không chạy lại đúng lệnh đó, nhưng giữ overnight.on và watchdog. Làm tiếp các việc không phụ thuộc lệnh đó (đọc báo cáo worker, review, soạn commit, PR body). Ghi lệnh bị tắt vào handoff để Line quyết khi dậy. Khi Line hỏi "tại sao" sau đó: chỉ giải thích, KHÔNG tự chạy tiếp (10:23 5/12 Claude hiểu câu hỏi là lệnh làm tiếp, Line: "Tôi bảo không chạy chỉ giải thích cho tôi thôi"). Liên quan [[overnight-zombie-fix]].
