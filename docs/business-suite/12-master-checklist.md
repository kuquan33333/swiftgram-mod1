# 12 — Master checklist (nguồn sự thật tiến độ)

Cập nhật: 2026-12-14 (tiếp quản). Baseline main bất biến: `ba70f1b1fcca46cd8b0c4f5fbf0f6da923c0caca`.
Nhánh duy nhất: `upgrade/business-suite`. HEAD khi tiếp quản: `48692a886c74adc10b1c9a81085e3ceef80fbbe7` (trước main 6 commit, behind 0; đã xác minh bằng `git ls-remote` + clone).
Quy tắc: không sửa/commit/push/merge main; không force push; không tag/release; không Actions giữa các phase; một lượt Actions tổng ở Phase 10 khi đủ gate.

Trạng thái: `Implemented` = code xong; `Tested` = có test chạy thật ghi ở 14-test-ledger.md; `Native pending` = chờ macOS/Xcode/iPhone; `Conditional` = phụ thuộc quyền/API/runtime; `Unsupported` = không có đường an toàn/chính thức; `Blocked` = chờ quyết định/quyền.

## Requirement matrix (02-product.md)

| ID | Phase | Trạng thái tại tiếp quản | Việc còn lại chính |
|---|---|---|---|
| ACC-01 | 2 | Partial/Tested (roster, switch, link Settings native, meta nhãn/nhóm core) | UI tìm kiếm/lọc/sửa nhãn; hồ sơ qua native API; phiên/bảo mật; logout hủy jobs/purge |
| ACC-02 | 2 | Partial (backup Keychain native có sẵn) | Preview/dedupe/lỗi từng mục cho backup được hỗ trợ; Session/TData = Unsupported (không có migration chính thức an toàn), hướng QR/phone |
| NET-01 | 2 | Partial/Tested (bulk TXT/CSV SOCKS5+MTProto, preview/dedupe/lỗi dòng, lưu native không kích hoạt, scope global rõ) | Sửa/xóa/nhóm trong UI, test kết nối/latency thật, credential storage native hiện hữu (chưa claim Keychain mới) |
| CRM-01 | 3 | Partial/Tested (CRUD/search/stage/labels/notes local) | Consent UI, history, follow-up/nhắc, merge preview, sort/pagination API, mở chat đúng account, mở từ chat/peer info |
| CRM-02 | 3 | Partial/Tested (CSV preview + insertImported atomic) | Mapping cột, TXT/vCard/XLSX, export đầy đủ CSV/XLSX, backup/restore, chống formula/traversal/bomb |
| INB-01 | 3/7 | Chưa triển khai | Inbox đa tài khoản, trạng thái xử lý, nhãn/lọc, quick reply, CRM link, follow-up |
| GRP-01 | 4 | Chưa triển khai | Tìm công khai, kiểm tra link, danh sách quản lý, thống kê tổng hợp, admin/quyền |
| GRP-02 | 4 | Chưa triển khai | Link mời, duyệt join request, welcome, moderation, mời người đã đồng ý |
| CNT-01 | 5 | Chưa triển khai | Content Studio draft/template/media/preview, AI hỗ trợ |
| CNT-02 | 6 | Chưa triển khai | Lịch đăng server vs local, forward/repost được phép, thống kê thật |
| STY-01 | 6 | Chưa triển khai | Story Studio theo eligibility/Premium/boost/quota native |
| CMP-01 | 7 | Chưa triển khai | Campaign opt-in, recheck consent khi chạy, pause/cancel, báo cáo từng người |
| BOT-01 | 8 | Chưa triển khai | Bot chính chủ, quyền, welcome/away/quick replies, revoke/detach, token Keychain |
| AUT-01 | 8 | Chưa triển khai | Rule builder foreground, chống loop/trùng, quiet hours, manual takeover, emergency stop |
| AI-01 | 5 | Chưa triển khai | Provider abstraction OpenAI/Gemini/Claude/DeepSeek/compatible, key an toàn, timeout/cancel/budget, draft mặc định |
| AUT-02 | 8 | Chưa triển khai | Telegram Business native; Cloud Business Bot tùy chọn, tắt mặc định, không tự deploy |
| JOB-01 | 1/7 | Partial/Tested (state machine + ledger JSON) | JobItem, idempotency, remote receipt, recovery/reconciliation, retention, Task Center UI |
| ANL-01 | 7 | Chưa triển khai | Dashboard số liệu thật, export, phân biệt accepted/sent/read/reply |
| SEC-01 | 1/9 | Partial (1 flag mặc định tắt) | Master kill switch, flag theo module, data protection, retention, diagnostics redacted |

## Phase gates

- [x] Phase 0 audit/docs (`6c36dc77`)
- [x] Phase 1 foundation core (`4af75303` + checkpoint nền 2026-12-14: flags/kill switch, JobItem/idempotency/receipt/migration/bound/retry/retention/purge, 25/25 test) — nối UI/worker thuộc Phase 7/8, native QA deferred
- [~] Phase 2 account/proxy (`f98e4ac7`) — partial, xem 10-phase2.md
- [~] Phase 3A/3B/3C CRM (`ac8403e`, `4caf504`, `48692a8`) — partial, xem 11-phase3*.md
- [ ] Phase 4 Group & Channel
- [ ] Phase 5 AI & Content Studio
- [ ] Phase 6 Publishing & Story
- [ ] Phase 7 Campaign/Task Center/Analytics
- [ ] Phase 8 Bot & Automation
- [ ] Phase 9 audit tổng thể (T01–T16, D01–D09)
- [ ] Phase 10 một lượt Actions tổng + IPA + checklist iPhone

## Lỗi/thiếu sót phát hiện khi tiếp quản (2026-12-14)

1. ~~`ToolsLedger.load()` không giới hạn kích thước~~ ĐÃ SỬA 2026-12-14: bound 8 MiB fail-closed + test.
2. ~~`ToolsJob` thiếu JobItem/idempotency/receipt~~ ĐÃ SỬA 2026-12-14 (xem 08-status).
3. ~~Retry/retention/purge/kill switch/flags core~~ ĐÃ SỬA 2026-12-14 ở core; nối kill switch vào UI native còn chờ Phase 7/8.
4. `CRMCSV.preview` không kiểm tra độ dài notes (≤8192) nên batch có thể qua preview rồi bị `insertImported` từ chối toàn bộ — preview phải báo lỗi từng dòng.
5. `insertImported` khóa cứng `source == "csv"` — cần contract import chung cho TXT/vCard/XLSX.
6. CRMStore JSON v1 single-process: chưa có migration, history, merge, backup/restore; chưa dùng cho đa process/NSE.
7. Proxy import mới 1 endpoint, không credential/MTProto/nhóm/latency; account chưa tìm kiếm/lọc/nhóm/nhãn.
8. SGToolsCore chưa có Bazel test target (chỉ swift_library + SwiftPM harness) — Phase 10 cần target test native hoặc chạy SwiftPM trên runner macOS.
9. UI CRM chưa có consent/follow-up/import/export/merge/mở chat; chưa mở CRM từ chat/peer info.

## Thứ tự triển khai

Hoàn thiện 01–03 (nền + account/proxy + CRM/inbox) → 04 → 05 → 06 → 07 → 08 → 09 → 10.
Checkpoint nhỏ, test sau mỗi hạng mục, commit + push nhánh nâng cấp, cập nhật 08/12/13/14/15.
