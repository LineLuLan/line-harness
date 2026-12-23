# Workflow A đến Z trên máy Line

Cập nhật 2026-12-24. Standard-A dùng `gpt-6.2-sol` high. Standard-B, Important và Critical dùng `gpt-6.3-astra` high. Khi khám phá, Sol high tìm thông tin trước. Astra xhigh tổng hợp sau. Luna không còn làm worker. Astra đọc trước packet Important và Critical ở chế độ chỉ đọc. Opus 5.5 high kiểm chứng ở lớp 3 cho mọi tier.

Bản tóm tắt này dựa trên `~/.codex/AGENTS.md` và `~/.claude/CLAUDE.md`. Quy tắc chung của nhóm nằm trong bản 1.0 và phụ lục mục 15.

## Vai trò

| Vai | Ai | Model | Làm gì |
| --- | --- | --- | --- |
| Line | người | - | Ra ý định, quyết định fork, duyệt tier Critical, ra lệnh commit và push |
| Supervisor | Claude Code | Opus 5.5 high | Làm rõ yêu cầu, chia việc và viết packet. Đọc kết quả kiểm tra và quyết định khi nào áp dụng thay đổi. |
| Worker | Codex CLI | Skip và Standard-A dùng `gpt-6.2-sol` high. Standard-B, Important và Critical dùng `gpt-6.3-astra` high. Nếu high thất bại, thử Astra xhigh một lần. Nếu vẫn thất bại, lập lại kế hoạch. | Viết mã trong sandbox và tự kiểm tra. Trả diff và kết quả VALIDATE. |
| Khám phá | Codex CLI | `gpt-6.2-sol` high rồi `gpt-6.3-astra` xhigh | Sol tìm thông tin. Astra tổng hợp bằng chứng từ nhiều module. |
| Đọc trước packet | Codex CLI | `gpt-6.3-astra` high | Đọc packet Important và Critical ở chế độ chỉ đọc trước khi giao việc. |
| Lớp 1, cổng máy móc | Script `codex-review.ps1` | Không có model | Typecheck, lint, quét secret, quét console.log. Chạy trước mọi review |
| Lớp 2, kiểm tra diff | Codex CLI, phiên mới | `gpt-6.3-astra` high | Đối chiếu diff với từng tiêu chí. Bắt buộc với Important và Critical. Có thể dùng cho Standard khi diff vượt khoảng 150 dòng. |
| Lớp 2, kiểm tra bổ sung | Claude subagent, phiên mới | Fable 5.2 high | Với Important, chỉ kiểm tra khi Astra trả FAIL hoặc UNKNOWN. Với Critical, kiểm tra diff cuối một lần sau khi Astra trả PASS. |
| Lớp 3, supervisor kiểm chứng | Claude Code | Opus 5.5 high | Đối chiếu từng tiêu chí với diff. Chạy lại VALIDATE và chạy thử thay đổi trên thực tế ở mọi tier. |

## Các bước

1. Nhận yêu cầu. Supervisor xác nhận thư mục và project, đọc `AGENTS.md` gần nhất và `.handoff/` mới nhất, route qua `team-router`. Việc TwoHearts đi qua `twohearts-engineering-standards` trước.
2. Interview khi có fork thật, việc lớn, hoặc hai cách đọc. 2 đến 4 câu, mỗi câu có lựa chọn, lựa chọn khuyên dùng đứng đầu. Việc rõ và nhỏ thì bỏ qua bước này.
3. Chọn tier Skip, Standard-A, Standard-B, Important hoặc Critical. Tier quyết định các lớp kiểm tra và yêu cầu phê duyệt.
4. Chạy `bin/packet-pitfalls.ps1 -Tier <tier> -Type <type> -Dir <repo>`. Viết packet theo mẫu ở mục 4. Ghi `TYPE:` ở đầu packet và dán khối `KNOWN PITFALLS:` vào packet. Với Important và Critical, thêm `ORACLE:` và `SAFETY FACT:`. Supervisor đưa dữ kiện bên ngoài vào packet vì worker không có MCP.
5. Với Important và Critical, cho Astra đọc trước packet bằng `codex-do.ps1 -Sandbox read-only -Model gpt-6.3-astra`. In toàn bộ packet trước khi gọi worker.
6. Gọi worker. Việc một lần: `codex-do.ps1 -Dir <repo> -SpecFile <packet>`. Việc dài: plugin `codex-rescue` chạy nền, theo dõi `.job.updatedAt`. Worker chỉ ghi trong `-Dir`. Home directory thì worker làm trong bản chép ở scratchpad, supervisor chép về sau khi kiểm chứng.
7. Worker tự chạy VALIDATE và trả diff cộng kết quả. STOP RULES bắt worker dừng và báo khi thiếu tiền đề, mơ hồ, hoặc chỉ còn cách hack.
8. Chạy lớp 1 và lớp 2 theo bảng dưới đây. Worker không tự duyệt thay đổi của mình.
9. Ở lớp 3, supervisor đối chiếu diff với từng dòng trong SUCCESS CRITERIA. Supervisor tự chạy lại VALIDATE và chạy thử thay đổi ít nhất một lần. Không giao lớp này cho Codex.

| Tier | Điều kiện | Viết code | Lớp 1 cổng máy móc | Lớp 2 review session mới | Lớp 3 supervisor | Line |
| --- | --- | --- | --- | --- | --- | --- |
| Skip | dưới 20 dòng, cấu hình, lỗi gõ, đổi tên, tài liệu | Sol high hoặc supervisor | không | không | Opus 5.5 high | không |
| Standard-A | 1 đến 2 file, VALIDATE chạy được, logic một nhánh, packet có ví dụ đầu vào và đầu ra | Sol high | có, `codex-review.ps1 -SkipModel` | Tùy chọn khi diff vượt khoảng 150 dòng. Ghi lý do vào sổ theo dõi. | Opus 5.5 high | không |
| Standard-B | từ 3 file, chuỗi lệnh dài, phải tự tìm ngữ cảnh trong repo, VALIDATE mơ hồ, hoặc Sol từng STOP hay FAIL ở việc tương tự | Astra high | có, `-SkipModel` | như Standard-A | Opus 5.5 high | không |
| Important | nhiều file, hợp đồng API, module dùng chung | Astra high | có | Bắt buộc dùng Astra high trong phiên mới. Chỉ gọi Fable 5.2 khi Astra trả FAIL hoặc UNKNOWN. | Opus 5.5 high | không |
| Critical | bảo mật, thanh toán, xác thực, chuyển đổi dữ liệu | Astra high | có | Astra high kiểm tra thiết kế, mã và mọi lần sửa. Sau khi Astra trả PASS, Fable 5.2 kiểm tra diff cuối một lần. | Opus 5.5 high | duyệt bằng văn bản |

   Lớp 1 chạy tsc, lint và quét diff theo mẫu. Ở Standard, Sol hoặc Astra viết mã. Opus kiểm chứng ở lớp 3. Ghi tier con và lý do vào đầu packet.

10. Sau lần FAIL đầu tiên có lỗi P0 hoặc P1, viết giả định của cách sửa trong một câu. Kiểm tra giả định trước khi viết packet sửa lỗi. Khi cần sửa, quay lại bước 6 rồi kiểm tra trong phiên mới. Dừng và báo Line sau hai lần FAIL ở Important hoặc Critical. Với Standard, dừng sau ba lần FAIL. Không tính lượt chỉ có lỗi P2 hoặc P3.
11. Ship: supervisor chép file vào chỗ thật, chạy kiểm tra cuối, báo cáo theo Completion Contract §14 với nhãn Verified, Static review only, hoặc Not verified. Không commit, không push, trừ khi Line ra lệnh đích danh.
12. Learn: ghi memory cho điều không suy ra được từ code, cập nhật handoff khi gần hết context hoặc kết thúc phiên. Ghi một dòng vào `~/.claude/state/review-ledger.log`: ngày, tier, lớp 2 có chạy không, số lỗi từng lớp bắt được. Sau 20 dòng, tổng kết và chỉnh tier bằng số.

## Context window

- Statusline ghi phần trăm context của phiên ra file cache mỗi lần vẽ.
- Hook `context-guard.ps1` đọc file đó ở mỗi lượt Line gửi tin; dưới 85% im lặng.
- Từ 85% supervisor tự cập nhật file handoff mới nhất trong im lặng và tiếp tục làm việc; compaction xử lý phiên dài.
- Delegation giữ output worker ngoài context supervisor: worker tiêu 82.000 token, supervisor chỉ nhận 40 đến 60 dòng cuối.

## Cửa an toàn

- Không đụng DB production, auth, payment, secrets, deploy, GitHub write lớn nếu Line không yêu cầu bằng chữ.
- Không đọc giá trị secret. Chỉ kiểm tra tên biến có tồn tại.
- Song song hai worker chỉ khi phạm vi file hoàn toàn rời nhau.
- Job không cập nhật timestamp 5 phút là zombie. Job chậm nhưng còn nhịp thì để chạy.

## Hiệu quả, số đo được

| Số | Giá trị | Nguồn |
| --- | --- | --- |
| Khởi động worker lean so với có MCP | 12.6 giây so với 48.7 giây | đo 2026-08-01 |
| Một lượt lớp 2, diff nhỏ | 17.713 token Codex, 8 đến 13 giây | đo 2026-09-08 |
| Lớp 1 ở Standard | vài giây, 0 token | đo 2026-09-08 |
| Hook context | dưới 300 ms mỗi lượt | đo 2026-09-08 |
| Task statusline hôm nay | worker 54k token, một lượt, supervisor kiểm chứng đạt 5/5 tiêu chí | 2026-09-07 |
| Task codex-review.ps1 | worker 82k token, một lượt code, supervisor vá 2 chỗ parse verdict sau khi thử thật | 2026-09-08 |
| Mục tiêu tỷ lệ việc | supervisor 30, worker 70 | AGENTS.md §1 |

Ledger 3 task đầu (7 đến 8/9): lớp 3 bắt 2 lỗi, lớp 1 và lớp 2 bắt 0. Hạn mức Codex: Astra ăn 6,5 điểm mỗi triệu token so với Sol 5,1; sáng 8/9 lên 13,5 sau khi OpenAI reset cửa sổ, nên Line rút Astra về chỉ Critical. Chưa đo: tỷ lệ FAIL, số lần làm lại, lỗi lọt production. Ledger ghi tiếp từ giờ.

## Đây có phải harness do Line tự dựng không

Có. Nền là hai sản phẩm có sẵn: Claude Code và Codex CLI. Mọi thứ nối chúng thành một quy trình là do Line và supervisor dựng trên máy này:

- Luật: `AGENTS.md`, `CLAUDE.md`, mẫu packet, tier, review gate.
- Script gồm `codex-do.ps1`, `codex-review.ps1`, `edit-delegation-guard.ps1`, `context-guard.ps1`, các hook kiểm tra chất lượng và statusline UltraThink.
- Kho skill dùng chung tại `D:\01_Workspaces\SKILLs-repository`.
- Memory và handoff để phiên sau tiếp tục.
- Backup tại `D:\01_Workspaces\agent-coding`.

Đây là harness cá nhân, dùng chung một phần với team qua kho skill. Không phải sản phẩm đóng gói, và không có ai bảo trì ngoài Line.
