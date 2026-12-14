# Audit tích hợp sâu sau fec382e (2026-12-14)

HEAD trước audit này: `3e9b7d9`; main `ba70f1b1` nguyên vẹn.
Diff baseline: 59 file, +7.169 dòng. Test 47/47 Linux, UI parse OK.
Chưa chạy Actions, chưa build iOS/IPA, chưa QA iPhone.

## Requirement: UI + logic + storage + thực thi
| ID | Đã nối thật | Còn lại / giới hạn có bằng chứng |
|---|---|---|
| ACC-01 | Roster/search/label/group, settings/security native, flags, purge/logout lifecycle | Sửa profile qua màn hình native gốc |
| ACC-02 | Backup ZIP preview an toàn, restore qua màn hình backup gốc | Session/TData Unsupported, không chuyển khóa |
| NET-01 | Bulk import/preview/dedupe/latency/lưu native | Scope global/shared; auth runtime cần iPhone |
| CRM-01/02 | CRUD/consent/merge/follow-up/history/open chat/import 4 dạng/export/backup | Mapping cột UI chưa có; Files QA iPhone |
| INB-01 | Sync CRM, trạng thái, quick reply, mở chat native | Event tin đến tự động chưa có API public an toàn |
| GRP-01/02 | Link check/managed/tạo kênh-nhóm/invite cần duyệt/join/members | Admin rights/join-request list UI còn lại |
| CNT-01/02 | Draft/template/media/calendar/preview/publish text | Album/poll/button/schedule server UI còn lại |
| STY-01 | Eligibility/privacy/duration/draft/kênh đủ quyền | Upload nền không API an toàn; camera native |
| CMP-01 | Worker foreground, consent recheck, receipt, stop | Media campaign, reply đo lường còn lại |
| BOT-01 | Bot API getMe/webhook/detach | Join-request handling trên server owner |
| AUT-01 | Rule create/enable/test/log, engine guards | Event source foreground native còn lại |
| AI-01 | 5 provider, Keychain, draft, limit, redact | Task selector UI, provider thật cần key/cost |
| AUT-02 | Business native qua Settings gốc; cloud webhook Bot API | Màn hình Business là component nội bộ |
| JOB-01 | Ledger/idempotency/receipt/recovery/pause/cancel | Retry UI cho failed còn lại |
| ANL-01 | Summary tách unknown, export CSV | Dashboard biểu đồ còn lại |
| SEC-01 | Flags/kill switch/purge/bounded/Keychain/redact | Device QA Keychain/App Group |

## T01–T16
Logic core tương ứng đã có test Linux 47/47. Mọi mục cần iOS compiler,
simulator, IPA, push/NSE, Files picker, proxy auth, Telegram API thật và
iPhone vật lý vẫn **native-pending** cho lượt Actions tổng + checklist
`17-phase10-actions-iphone-checklist.md`.

## Workflow
Patch thêm bước `SGToolsCoreTests` + upload log đã soạn trong checklist
Phase 10 nhưng integration bị GitHub 403 khi sửa workflow. Owner cần áp
patch trên GitHub hoặc cấp quyền workflows trước lượt Actions tổng.
