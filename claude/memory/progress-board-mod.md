---
name: progress-board-mod
description: "2026-12-23 mod progress-board (Line yêu cầu): khung checklist tiến độ + status line + run Codex ở mọi phiên; tool mcp__progress-board__progress"
metadata:
  node_type: memory
  type: project
  originSessionId: 0954970a-83a1-4ae7-be15-bdbadc7e1015
  modified: 2026-12-23T19:01:39.549Z
---

Line muốn nhìn tiến độ từng phiên mà khỏi hỏi (2026-12-23). Đã làm mod `progress-board`: repo `D:\01_Workspaces\line-harness\claude\mods\progress-board` (chưa commit), cài ở `~/.claude/mods/progress-board`, nạp qua `CLAUDE_CODE_PLUGIN_DIRS` (ngăn cách `;`) cạnh auto-compact.

- Tool `mcp__progress-board__progress`: set_plan / set_task / update / wait_add / wait_done / clear. Khung "Progress" (`/progress` mở lại): Kế hoạch, Đang làm, Chờ Line, Codex runs (run.json `claudeSession` = CLAUDE_CODE_SESSION_ID, codex-do ghi từ 2026-12-23).
- **How to apply:** mọi task 3+ bước gọi set_task rồi update từng bước; hỏi Line thì wait_add, Line trả lời thì wait_done.
- Giao diện v2 (Line chê bản 1 "xấu", 2026-12-23): ô vuông ☐ ▣ ☑ ☒ (Line đòi hình vuông), mỗi mục một khung viền tròn có màu, thanh █░ tự vẽ (bỏ `Progress` vì terminal vẽ thành cả dòng xanh), bấm tiêu đề để thu/mở mục, dải 1 dòng trên ô nhập có nút "Mở bảng / Ẩn bảng". Terminal không cho khung nổi kéo đi chỗ khác; chỉ kéo được độ rộng dock.
- Dòng tóm tắt (☑ task n/m · ⏳ chờ Line) nằm DƯỚI CÙNG status line (Line đòi, 2026-12-23): hook `ui.render` StatusLine nối vào `text`, hết hàng (maxRows) thì nối vào hàng cuối; bỏ `$.ui.status` (engine vẽ nó phía trên, có dấu ⚠).
- v3 (2026-12-23, Codex run 20261223-100407-addd): màu portfolio LineLuLan dark (kafka #D08BE0 task, nebula #8FA8FF plan, mars #FF9A6B chờ/chặn, rose #F28BB4 codex, muted #B4AFC4, aurora #6FD3A8 bar), dòng trống quanh thanh bar, ngắt chữ theo từ, mục CÔNG CỤ đếm tool + skill theo task (reset khi set_task), dải hiện "⚙ tool đang chạy". Line chọn: việc xong GIỮ tới khi có task mới; màu chỉ cho khung, không đổi theme Warp.
- Terminal của Line là Warp (TERM_PROGRAM=WarpTerminal), không phải Windows Terminal. Cài đặt: `%LOCALAPPDATA%\warp\Warp\config\settings.toml`; 2026-12-23 đổi font JetBrains Mono (cài cho user) + line_height_ratio 1.35, bản sao `settings.toml.bak-2026-12-23`; cùng ngày Line chê khoảng trống dưới "auto mode on" nên trả về 1.2. Thanh usage statusline đổi ▓░ -> ━─ vì Warp kéo ký tự khối cao kín dòng làm các thanh dính nhau.
- Board chỉ đổi khi Claude gọi tool progress: mỗi lượt có 3+ bước PHẢI set_task trước tiên (Line phàn nàn không thấy cập nhật real time khi quên).
- Bẫy: hook `prompt.compose` của mod bị bỏ qua vì cc-plugin-sec-default chạy trước, nên lời nhắc nằm trong mô tả tool. 23/12 tối (Line: "lúc hiện lúc không"): thêm dòng `[PROGRESS]` vào mỗi prompt qua `hooks/edit-delegation-guard.ps1 -Mode reset` (JSON additionalContext, chỉ phiên chính; test edit-budget 103/103).
- v4 ĐÃ CÀI 23/12 (run 20261223-223252-533b + supervisor sửa turn.start bỏ qua meta/command/thẻ `<task-notification>`; 105/105 test, tsc ok). Store thật: `~/.claude/plugins/store/progress-board_inline-89bda1b6801c.json`; đã thử `claude -p --resume` giữ id và nạp lại plan. Phiên mở trước khi cài phải `claude --resume` mới chạy v4 (CLAUDE_CODE_PLUGIN_DIRS không hot reload). Nội dung v4: thẻ ASK tự ghi yêu cầu mới nhất của Line (prompt.submit + turn.start dự phòng, done khi turn.complete), band luôn hiện nút, quét WORKERS 5 s, lưu board vào `$.store` key `board:<sessionId>` để mở lại không mất ROADMAP (Line gửi ảnh mất roadmap sau khi load lại: `$.state` không sống qua process mới).
- **v5 24/12: thẻ ASK ĐÃ GỠ HẲN** (Line: "không muốn cái mục ask, hiện ra rất phiền và khó chịu"; run 20261224-010557-e92f; 80/80 test, tsc ok). Không còn nhắc lại prompt của Line ở pane, band hay status line; board cũ có trường `ask` vẫn nạp được (bỏ qua). Đừng thêm lại kiểu echo prompt. Backup v4: scratchpad `pb-v4-installed`.
- **v6 24/12: board không còn chỉ trông vào model** (Line: "vài session không cập nhật board, tôi nhắc mới làm"; đo trên máy: 4/21 lượt 4+ tool bỏ qua dù có dòng `[PROGRESS]`). Lượt chính có 3+ tool mà chưa gọi progress -> thẻ AUTO tự hiện các tool gần nhất (mô tả lệnh, tên file) + band "◌ ..."; đúng tool thứ 3 thì gắn nhắc `[PROGRESS]` vào kết quả tool (1 lần/lượt, qua `context` của tool.call). Không đếm subagent, không lưu store. Run 20261224-015327-683b, 95/95 test, tsc ok. Backup v5: scratchpad `pb-v5-installed`. Lệnh rác: tsc -p trên bản repo SINH file .js cạnh .tsx -> luôn dùng `--noEmit`.
- **English only (Line, 2026-12-23):** tên mục là ROADMAP / NOW / NEEDS LINE / TOOLS (n calls) / WORKERS (n running), nút Show board / Hide board. Title, item, note, wait text gọi tool cũng viết tiếng Anh ngắn, dù chat bằng tiếng Việt (đã ghi vào mô tả tool).
- Mod nạp ở mọi phiên qua env user settings; phiên mở trước khi thêm env phải mở lại (claude --resume).
- poteto (Lauren Tan, MIT): 23/12 đã đưa Attack the Premise vào Review Gate; ORACLE + SAFETY FACT (sharpen, blast-radius) qua packet B; verify skill backend còn chờ. Related: [[line-harness-repo]].
