# Phase 9 — Audit tổng thể (2026-12-14)

HEAD audit: `fa26a1a` trên `upgrade/business-suite`; `main` nguyên `ba70f1b1`.
Diff so với baseline: 51 file, +5.428 dòng (trước audit doc này).

## Kiểm tra đã chạy
- SGToolsCore: 43/43 XCTest pass Linux Swift 6.2.1, `-warnings-as-errors`.
- Syntax parse: SGBusinessToolsController, SGCRMPanel OK (không phải typecheck iOS).
- BUILD SGToolsCore dùng glob Sources nên file core mới tự vào build; đã thêm
  Bazel `SGToolsCoreTests` ios_unit_test theo mẫu NotificationService.
- Strings VI/EN: không khóa trùng.
- Quét secret trên diff: không có API key/hash thật; chỉ có tên trường password.
- Không sửa main, không force push/tag/release/merge, chưa chạy Actions.

## Đối chiếu requirement
| ID | Trạng thái | Ghi chú |
|---|---|---|
| ACC-01/02 | Partial/Tested core + UI | Roster/search/label/group; profile native còn lại |
| NET-01 | Partial/Tested | Bulk SOCKS5/MTProto, global scope, TCP latency; auth runtime iOS pending |
| CRM-01/02 | Partial/Tested | CRUD/history/consent/merge/import 4 định dạng/export/backup; UI consent/merge còn lại |
| INB-01 | Partial/Tested core | InboxStore; UI + event native còn lại |
| GRP-01/02 | Partial/Tested | Link check, managed channels, quyền/stats/config/policy; tạo/admin/invite UI còn lại |
| CNT-01/02 | Partial/Tested | Draft/template/calendar/preview; media picker UI còn lại |
| STY-01 | Partial/Tested core | Eligibility; Story UI/native còn lại |
| CMP-01 | Partial/Tested core | Consent recheck/job; worker gửi còn lại |
| BOT-01 | Partial/Tested core | Model/validate; Bot API worker còn lại |
| AUT-01/02 | Partial/Tested core | Rule engine/guards; foreground worker còn lại, NSE experimental |
| JOB-01 | Partial/Tested | Ledger/items/idempotency/receipt/recovery/Task Center UI đọc thật |
| ANL-01 | Partial/Tested core | Analytics tách unknown, CSV |
| SEC-01 | Partial/Tested | Bounded stores, fail-closed, Keychain AI key, redact, kill switch core |

## T01–T16 / D01–D09
- Đã có bằng chứng Linux cho logic core tương ứng; T06/T13/T15 và mọi kiểm thử
  iOS/simulator/iPhone thật vẫn **deferred** đến Phase 10 + device QA.
- Session/TData: Unsupported (không có đường migration chính thức an toàn).
- Proxy per-account: Unsupported với engine hiện tại; global/shared.
- Local automation 24/7: Unsupported; foreground chính, cloud/native cho 24/7.
- AI auto-send: tắt mặc định, cần ủy quyền rõ.
- Cloud: tắt mặc định, chưa deploy, cần duyệt chi phí/dịch vụ.

## Rủi ro còn lại trước release
1. Chưa typecheck/build iOS: UI dùng API native đã đối chiếu tại HEAD nhưng
   compiler iOS mới là bằng chứng cuối.
2. Worker gửi campaign/automation foreground chưa nối event native.
3. Consent/merge/inbox/group-admin/story UI chưa đầy đủ.
4. Cần QA iPhone thật: push/NSE, Keychain, App Group, Files picker/share,
   proxy auth, đăng bài, chuyển tài khoản.
5. Licensing/Telegram API compliance cần rà trước phân phối thương mại.

Kết luận: đủ gate để chạy **một lượt Actions tổng** Phase 10 (build IPA +
test target mới). Chưa release-ready.
