# 08 — Sổ tiến độ và bằng chứng

Baseline: `ba70f1b1fcca46cd8b0c4f5fbf0f6da923c0caca`. Branch: `upgrade/business-suite`. Updated 2026-12-14.

| Phase | Trạng thái | Evidence |
|---|---|---|
| 0 | Đặc tả/audit kiến trúc | Branch tạo từ baseline; docs; đọc file ở 01; environment probes ở 07; chưa build |
| 1 | Implemented foundation; native integration pending | 09-phase1.md; local XCTest 6/6, syntax parse UI only |
| 2 | Partial implementation; native QA and unsupported formats pending | 10-phase2.md; 11/11 XCTest on Linux |
| 3 | Partial: CRM local core / CSV; no native integration | 11-phase3a.md; isolated 6/6 XCTest; 11-phase3b.md import transaction 3/3; 11-phase3c.md initial native panel, QA pending |
| 4–9 | Chưa triển khai | Backlog 02/06 |
| 10 | Chưa chạy | Actions và physical-device acceptance deferred |

## Decisions
- Local-first, Tools tab (không xóa News/Calls/Contacts), feature flag default off trước nghiệm thu.
- Scope rộng theo yêu cầu nhưng official permissions, consent, privacy; proxy không anti-ban; Session/TData research safe migration only.
- Nền iOS không guarantee 24/7; native Business/optional Cloud Bot cho reliable service; NSE experimental, không cản thông báo.
- Không thay main, không tag, không Actions giữa phases; một consolidated run cuối khi đủ gate; physical device separate.
- Chưa chọn database library, XLSX parser, exact native API signatures, cloud deployment; các quyết định đó cần spike trước code.

## Test ledger
E0: GitHub fetch baseline/branch, source inspection (static; không phải test).
E1: môi trường Linux Swift 6.2.1; Xcode/Bazel absent (probe only).
E2: workflow triggers verified from source; không dispatch.
T01–T16: pending, xem 07-test-release.md. Không có số test pass giả định.

## Deferred register
D01 Full source call-graph review theo phase; chưa clone/build.
D02 Native compilation and simulator tests (T13, T15, T16).
D03 Real push/NSE/sideload entitlements, force quit/lock (T14).
D04 Safe backup format compatibility and account-scoped proxy (T04).
D05 Actual Telegram API capabilities/story/schedule/rights (T06–T09).
D06 Optional Cloud Bot provider/cost/permission verification (T12).
D07 Existing mod/API terms & license review before distribution.
D08 Runner/secrets/simulator + targeted test plan and dispatch capability before final Action.
D09 No final version bump or release tag until native acceptance.

## Template for future phase
Date / phase / commit parent / changed files / requirement IDs / test command+exit+counts / static review / deferred test IDs+why / defects+resolution / main SHA verification / next gate.

## Phase 1 evidence
See [09-phase1.md](09-phase1.md). T01/T02 foundation subset: 6 XCTest pass on Linux. T13/T15/T16 remain pending. No native build, no Actions. Full CRM storage, actual task runner, Telegram transport, receipts, and cross-process support are later-phase work.

## Phase 2 evidence
See [10-phase2.md](10-phase2.md). Actual account roster/switch, native backup/privacy/proxy entry points, one credential-free SOCKS5 endpoint import with explicit preview/save. 11 XCTest pass (5 new + 6 regression). Native typecheck, picker and switching/backup/proxy QA pending. External credential imports, custom grouping and per-account proxy not implemented. No Actions.

## Phase 3A evidence
See [11-phase3a.md](11-phase3a.md). CRM core and CSV preview/export added without native UI or dependencies. 6/6 new isolated XCTest; previous 11 not rerun. Phase 3 remains partial; no Actions.

## Phase 3B evidence — import transaction
See [11-phase3b.md](11-phase3b.md). Atomic confirm-time revalidation added; isolated 3/3 XCTest. Native integration remains pending. No Actions.

## Phase 3C evidence — native CRM panel
See [11-phase3c.md](11-phase3c.md). Initial local CRUD/search UI, native validation pending. CSV picker/export, chat routing and inbox still pending. No Actions.

## Tiếp quản 2026-12-14 (HEAD 48692a88)
- Xác minh bằng ls-remote + clone: main `ba70f1b1fcca46cd8b0c4f5fbf0f6da923c0caca` nguyên vẹn, `upgrade/business-suite` tại `48692a886c74adc10b1c9a81085e3ceef80fbbe7`, trước main 6 commit/behind 0. Đã đọc toàn bộ docs/business-suite (01–11 + README) và code SGToolsCore/UI hiện có (diff baseline: 32 file, +1691 dòng).
- Regression chạy lại tại HEAD, toàn bộ cùng lúc: `swift test -Xswiftc -warnings-as-errors` (Swift 6.2.1 Linux) — **20/20 pass, 0 fail, exit 0**. Parse syntax SGBusinessToolsController + SGCRMPanel OK (syntax only, chưa typecheck/build native).
- Tạo bổ sung 12-master-checklist.md, 13-handover.md, 14-test-ledger.md, 15-decisions.md làm nguồn sự thật chống mất ngữ cảnh; requirement matrix và 9 lỗi/thiếu sót phát hiện khi tiếp quản nằm ở 12.
- Trạng thái không đổi: Phase 2–3 partial, Phase 4–10 chưa triển khai, chưa Actions/IPA/iPhone QA. Việc tiếp theo: hoàn thiện nền Phase 1, rồi Phase 2–3, sau đó 04→10 theo thứ tự đã phê duyệt.

## Phase 1 nền hoàn thiện (core, 2026-12-14)
- `ToolsFeatureFlags`: master kill switch + flag theo 13 module, mặc định tắt toàn bộ.
- `ToolsJob` mở rộng: items (`ToolsJobItem` targetRef/idempotency/receipt/attempt/error), idempotencyKey, remoteReceipt, attempt, lastError, purpose, revision, createdAt/updatedAt. Decode tương thích job v1; snapshot ledger v1 migrate trong bộ nhớ, ghi v2 ở lần sửa tiếp theo, không xóa file cũ.
- `ToolsLedger`: bound đọc/ghi 8 MiB fail-closed (sửa lỗi 1 ở 12), dedupe idempotency, `recordReceipt`, `updateItem` (unknown chỉ reconcile sang terminal), recovery job+item → unknown, `pruneTerminal` retention (không bao giờ xóa unknown/active), `purgeAccount` khi logout, `summary`.
- Retry chỉ từ failed đã biết kết quả + idempotency, re-authorize khi start; unknown không retry.
- Test: 25/25 pass Linux Swift 6.2.1. Chưa nối kill switch/flags vào UI native (flag tab hiện tại vẫn là cổng chính), chưa worker/transport thật — thuộc Phase 7/8; native QA deferred T13/T15/T16.

## Phase 2 tiếp tục (2026-12-14)
- Bulk proxy import core `ToolsProxyBulk`: TXT/CSV tối đa 256 KiB/500 dòng; định dạng host:port, host:port:user:pass, CSV host,port[,username,password[,group]], host,port,mtproto,secret[,group], socks5://, mtproto://?secret=, tg://proxy và t.me/proxy; preview valid/trùng/lỗi theo dòng, dedupe theo kind+host+port+username/secret, `redactedDescription` không lộ password/secret.
- UI: chọn file → preview tối đa 10 dòng đã che credential + số trùng/lỗi → xác nhận lưu tất cả vào native shared proxy list (SOCKS5 username/password, MTProto secret Data), không đổi enabled/activeServer/useForCalls, không tự kết nối. Scope global ghi rõ trong strings VI/EN; không cam kết chống khóa.
- Account meta core `ToolsAccountMetaStore`: nhãn/nhóm theo account record id, JSON bounded 256 KiB/500 entries, atomic, iOS complete file protection, search diacritic-insensitive. UI tìm kiếm/lọc/sửa nhãn và test latency/kết nối thật chưa nối — còn lại của Phase 2.
- Session/TData giữ Unsupported; backup native Keychain giữ nguyên. Test 28/28 Linux; native typecheck/picker/proxy QA deferred T04/T13/T15/T16.
- UI Phase 2 bổ sung: tìm kiếm/lọc tài khoản theo tên/nhãn/nhóm, sửa nhãn/nhóm tài khoản hiện tại (lưu local account-meta), nút kiểm tra kết nối proxy trong preview bằng NWConnection TCP timeout 5 giây hiển thị latency ms/thất bại (chứng minh endpoint nhận kết nối, chưa chứng minh xác thực SOCKS5/MTProto — native engine kiểm tra khi chọn). Parse syntax OK; native QA deferred.

## Phase 3 tiếp tục (2026-12-14)
- CRM core: history chăm sóc, consent set/revoke có history, merge preview + merge atomic (revoked thắng, stage cao thắng, labels/notes/history gộp), backup/restore account-scoped validate trước khi ghi, sort/pagination, allLabels, followUpDue, purgeAccount. Customer decode tương thích snapshot trước khi có history.
- Import: sửa preview notes quá dài báo lỗi từng dòng (không hỏng cả file); mapping cột CSV; export CSV đầy đủ stage/labels/source/follow_up + chống formula; TXT, vCard, XLSX (ZIP reader chống traversal/bomb/encryption, inflate DEFLATE thuần Swift, shared strings + inline strings, đệm hàng thiếu cột), export XLSX thật. `insertImported` nhận source csv/txt/vcard/xlsx, vẫn atomic revalidate, không cấp consent, không tạo Telegram contact.
- Inbox core `InboxStore`: entry account+peer, unanswered/inProgress/done, nhãn, follow-up, customer link, quick replies `{name}`, không sao chép lịch sử chat.
- UI: import CRM qua Files picker theo đuôi file, preview số lượng/trùng/lỗi, xác nhận mới ghi; export CSV/XLSX qua share sheet. Consent UI, merge UI, inbox UI, mở chat/peer info còn lại.
- Test: 33/33 Linux (5 test Phase 3 mới, gồm fixture XLSX deflate tạo bằng Python). UI parse syntax OK; native QA deferred.

## Phase 4 (2026-12-14)
- Audit API native tại HEAD: `engine.peers.adminedPublicChannels`, `channelsForStories`, `resolvePeerByName`, `createChannel/createSupergroup/createGroup`, `channelMembers`, `searchGroupMembers`, invitation links/join requests nội bộ trong TelegramCore.
- Core `GroupCore`: parse link t.me/@username/invite hash, mô hình quyền theo hành động, thống kê tổng hợp (không thu gom thành viên), cấu hình welcome/moderation theo nhóm account-scoped, chính sách invite chỉ khi consent granted, duyệt join request mặc định manual review.
- UI: kiểm tra link/username công khai qua `resolvePeerByName`, danh sách kênh quản lý qua `channelsForStories`. Tạo nhóm/kênh, admin/quyền, link mời, duyệt join, moderation native UI còn lại; không harvest dữ liệu thành viên.
- Test 36/36 Linux; UI parse OK; native QA deferred T06/T13/T15.

## Phase 5 (2026-12-14)
- AI core: provider OpenAI/Gemini/Claude/DeepSeek/compatible, request builder HTTPS-only, parse response 3 định dạng, redact key trong lỗi, giới hạn output/ngày, task draft/rewrite/translate/caption/hashtag/bio/customerReply/label/contentPlan/reportSummary. Auto-send mặc định tắt; core không chứa API key.
- Content Studio core: draft/template/calendar/media refs/link/poll/buttons/preview, hashtag normalize, store account-scoped bounded.
- UI: chọn provider, model/base URL/key (Keychain WhenUnlockedThisDeviceOnly), tạo draft qua URLSession có timeout/hủy khi đóng, lưu draft. Chưa test provider thật (không có key/cost approval), native QA deferred.
- Test 38/38 Linux; UI parse OK.

## Phase 6 (2026-12-14)
- Audit: `enqueueMessages` native, scheduled messages server-side tồn tại; Story native qua PendingStoryManager/Stories (UI đầy đủ cần native QA).
- Core `PublishCore`: plan đa đích kiểm tra quyền post/trùng/account, lịch immediate/serverScheduled/localQueue phân biệt rõ (local không hứa 24/7), job 1 item/đích với idempotency ổn định, Story eligibility Premium/boost/quyền, edit/delete/forward policy.
- UI: đăng text lên @kênh/@nhóm công khai qua resolve + `enqueueMessages`. Đa đích UI, media/album, lịch UI, Story UI còn lại.
- Test 40/40 Linux; UI parse OK; native QA deferred.

## Phase 7 (2026-12-14)
- Campaign core: chỉ khách consent granted đúng purpose + có peer, recheck lúc chạy, skip có đếm lý do, template {name}, job idempotency theo khách; restriction dừng campaign, không rotate account/proxy.
- Task Center model: pause/resume/cancel/retry theo state, unknown cần đối soát; UI đọc ledger thật + recoverInterrupted + analytics.
- Analytics: succeeded/failed/unknown/cancelled tách biệt, success rate chỉ trên kết quả đã biết, export CSV, reply rate.
- Test 41/41 Linux; UI parse OK; worker gửi thật + native QA còn lại.

## Phase 8 (2026-12-14)
- Audit NSE: `Telegram/NotificationService` dùng App Group + Postbox/TelegramCore, BUILD không có SGToolsCore. Quyết định: không sửa NSE trong phase này để không phá thông báo; NSE automation là best-effort/experimental/tắt mặc định, cần thiết kế App Group store + device QA riêng.
- Core `AutomationCore`: rule keyword/welcome/away/followUp/autoTag, scripted/AI draft/AI auto-send (cần ủy quyền rõ)/hybrid, quiet hours, peer scope, manual takeover, emergency stop, chống loop/trùng/outgoing/bot/service/wrong-account, log có giới hạn, mode foreground/NSE/native/cloud (cloud tắt mặc định, local không 24/7).
- Bot Manager model: chỉ bot của user, validate username/token shape; token ở Keychain tầng UI, không lưu core.
- UI: ghi rõ giới hạn, tạo welcome rule mặc định tắt.
- Test 43/43 Linux; UI parse OK; foreground worker nối event native + device QA còn lại.

## Phase 9 (2026-12-14)
Audit tại `16-phase9-audit.md`: 43/43 test, parse UI OK, BUILD glob + Bazel test target mới, strings không trùng, không secret trong diff, main nguyên. Đủ gate Phase 10 một lượt Actions; chưa release-ready.

## Phase 10 chuẩn bị (2026-12-14)
Workflow `build-ipa.yml` dispatch thủ công đã sẵn, cần secrets Telegram API của repo. Connector hiện không có quyền dispatch Actions nên lượt chạy tổng cần owner bấm Run workflow trên `upgrade/business-suite` theo `17-phase10-actions-iphone-checklist.md`. Chưa chạy Actions, chưa có IPA, chưa QA iPhone.

## Tích hợp sâu 1 — flags/lifecycle (2026-12-14, sau audit độc lập fec382e)
- `ToolsFlagsStore` bền vững + UI master/module switches, kill switch hủy AI/group task đang chạy, moduleEnabled gate.
- `AccountLifecycle.prepareLogout` hủy job active, `purge` xóa mọi store Business Suite đúng account, không chạm dữ liệu Telegram; UI xóa 2 bước xác nhận.
- Test 45/45 Linux; UI parse OK. Actions vẫn chưa chạy theo lệnh owner.
- CRM UI tích hợp: consent grant/revoke theo purpose, follow-up mai/7 ngày/xóa, thêm/xem history, merge chọn trùng + preview + xác nhận, mở chat native theo peerID hoặc resolve username đúng account.
- Inbox UI: đồng bộ từ khách CRM có peerID, danh sách trạng thái, đổi trạng thái, mở chat native đúng account; gate theo module flag inbox. Nguồn sự kiện tin đến native đang audit Postbox chatListView.
- Group admin UI: tạo channel/supergroup, link mời cần duyệt, join, đếm thành viên qua engine.peers native; gate module group; lỗi quyền hiển thị rõ.
- Content Studio UI: lưu draft/template, đính media qua Files, lên lịch local ngày mai, preview, liệt kê draft/template/calendar 30 ngày; gate module content.
- Story Studio UI: caption/privacy/thời lượng, eligibility theo Premium/boost/quyền, kênh đủ quyền qua channelsForStories, lưu draft. Upload story nền không có API an toàn đã xác minh nên đăng qua camera native, ghi rõ trong UI.
- Audit Postbox: không có `chatListView` public trong Postbox tại HEAD; nguồn sự kiện automation cần đường khác (xem checkpoint automation).
- Campaign worker foreground: preview eligible/skipped, job ledger authorized start, gửi tuần tự enqueueMessages, recheck consent từng khách, receipt từng item, stop giữa chừng, inbox outbound. Task Center pause/cancel job active, export analytics CSV share.
- Bot Manager: Bot API chính thức getMe/setWebhook/deleteWebhook, token không log, webhook HTTPS + secret, detach xóa token. Automation UI: tạo/bật keyword rule, test evaluate + log. Nguồn sự kiện tin đến foreground native chưa có API public an toàn đã xác minh; rule engine sẵn sàng nối khi có event source được duyệt.
- Workflow Actions tổng: thêm bước chạy `//Swiftgram/SGToolsCore:SGToolsCoreTests` qua Make.py test trước build IPA, upload test.log/build.log luôn. Chưa chạy Actions theo lệnh owner.
- Backup ZIP preview an toàn (không giải nén ra đĩa, không nhập credential), quick reply UI lưu InboxStore.

## Audit tích hợp sâu (2026-12-14)
HEAD `3e9b7d9`, 47/47 test, parse OK, main nguyên. Chi tiết `18-deep-integration-audit.md`. Chỉ còn native-pending: Actions/IPA/iPhone, event source automation, một số UI phụ (mapping cột, admin rights, album/poll, retry) và patch workflow cần quyền workflows.

## Audit lần 3 (2026-12-14)
P0 inbox/campaign/authorization/task/flags đã sửa + regression; automation coordinator notificationMessages; bot Keychain/cloud receiver; media copy/StoryPlan/multi-publish/AI tasks. Test 50/50. Chi tiết `19-final-implementation-audit.md`, workflow đầy đủ `build-ipa-full.yml`.

## Audit lần 4 (2026-12-14)
Automation scope đóng mặc định + isBot thật + auto-tag CRM + AI draft thật; campaign preview fingerprint; publish chỉ nhóm/kênh; dashboard điều hướng 8 nhóm; master checklist viết lại. Test 51/51.

## Independent audit checkpoint (parent 82c3543)
- Added bounded, account-scoped durable event claims in the AutomationStore snapshot, fail closed before enqueue, 5-minute freshness window and clock rollback guard. No automatic resend after uncertain completion. Rule decode handles older schemas and disables unscoped rules. Native UI now requires an explicitly linked CRM peer with current purpose `reply` consent and selects only one deterministic, scoped scripted keyword action for active foreground human text. Other triggers/AI modes are implementation pending rather than pretending to work; notification source coverage and native compile/QA remain pending.
- Local Linux: compiled the exact AutomationDeliveryClaims.swift blob 310ed8261ee95836b7e77be996f4b1a8a5f5a7c3 with swiftc -warnings-as-errors and ran 9 assertions (pass). Added 3 XCTest cases; full suite and native UI not run here (container DNS cannot clone GitHub). No Actions. Main unchanged. Remaining: full integration tests, native send outcome/restriction handling, lifecycle/purge and manual takeover, complete rule editor/AI, other requirement gaps, workflow owner install.

## 2026-12-14 tối
HEAD 213293f, 57/57. CRM backup, takeover bền, cancel theo item.

## Dashboard module screens
Nav mở màn hình module riêng (chỉ hiện nhóm đó + nút quay lại), không còn anchor cuộn. HEAD 1668241, 57/57.

## 60/60
Album/poll validation, dashboard module screens, account gate. HEAD a89bb2b.

## Independent audit checkpoint after 1f53cdb
- Native UI static fixes: corrected nonexistent scrollView reference and mixed UILabel/UIView list; module section containers now hide/show as a whole (not separate status labels), dashboard starts with sections hidden, Security includes flags and purge, emergency stop remains visible. This is still one native controller, not separate navigation controllers.
- Local logout observer uses existing account.loggedOut signal (same source used in ApplicationContext); invalidates this controller/account, blocks new gated work, stops observed subscriptions and provider requests, clears transient sensitive UI, and rejects stale provider callbacks by request identity. No change to Telegram authentication or automatic destructive purge. This is partial lifecycle integration: explicit logout/account-removal coverage, app-level ownership, all in-flight work, account cleanup and device QA remain pending.
- AI Keychain identity now account+provider; previous unscoped entry is not automatically copied or removed, owner must re-enter key per account. Bot and AI requests now tracked and canceled locally; no claim of remote revocation.
- Muse reports 60/60 core XCTest at parent; not independently rerun. New native UI changes inspected statically only; no iOS typecheck/build, no Actions. Remaining blockers include Story Premium falsely inferred from channel count, campaign worker cancellation confirmation, native receipts/retry, app-level coordinator, join requests, story upload, native album/poll, backup restore, cloud hardening and full lifecycle cleanup.

## Technical Lead implementation after a54d7a1
- CRM-02: reviewed additive JSON restore (same account only), rejects stale review, skips duplicates and existing records, never overwrites later revocations, never restores old peer bindings or granted consent. Retains revoked consent and historical CRM fields. Actual Files picker, review count and explicit confirmation; backup share uses protected unique temporary file and removes it when share completes. Legacy restoreBackup now additive, not destructive replacement.
- AUT-01: explicit manual takeover/resume controls for a selected linked CRM peer; resume requires current reply consent; takeover lookup error fails closed. Removed outgoing notification inference (scheduled messages are not proof of manual replies). Automatic detection of human sends and app-level coordinator still pending.
- BOT-01: detach clears local token only after confirmed deleteWebhook success. No remote revocation claimed on failure.
- Added two CRM restore regression tests, NOT RUN. Parent 60/60 reported by Muse; native integration not typechecked here. No Actions or deployment. Main unchanged.
- Remaining: account-level service ownership, full logout/removal cleanup and cancellation coverage, native joins/admin, actual media/album/poll/Story execution, Task Center resume/reconciliation, other product requirements. Do not label these complete or mere device QA.

## Technical Lead local media isolation checkpoint after fbdbb00
- Added AccountMediaLibrary with account-specific directories, opaque UUID names, bounded imports (64 MiB/file, 512 MiB/account, 200 files; provisional limits), rejects empty/non-regular/symlink files and invalid references, atomic protected iOS writes and excluded-from-backup directory. Content picker uses the library on a utility queue, reports rejected file count and honors account invalidation before new import and UI result. Explicit manual purge includes the account media directory; local controller is invalidated first and must be reopened before further use. Does not delete or silently migrate old shared legacy media, which may require re-selection. Native media publishing remains unimplemented.
- Exact source blob 49933ffc216242bb349e0867a6008520cc50ba0a compiled locally with swiftc -warnings-as-errors; isolated executable passed 10 assertions for import/isolation/path traversal/invalid input/purge. Two additional XCTest cases added but full suite not run. iOS UI/typecheck/device QA pending. No Actions or deployment.

## Technical Lead reviewed CRM peer linking checkpoint after ade2c11
- CRM-01: added a native username resolution preview and explicit confirmation for linking a saved CRM customer to a private peer (not own account), with revision and account checks, duplicate peer rejection and clearing old granted permissions when identity changes. Existing grants for unchanged peer are preserved. CRM UI now requires a linked peer and entered evidence before recording a grant. Merge confirmation uses the reviewed revisions instead of silently substituting newer revisions. No automatic grants or outgoing messages in this feature.
- Added CRMReviewedLinkTests (one new XCTest case). Not run; native resolver/UI also not typechecked. Latest full-suite evidence remains Muse's 60/60 at earlier checkpoint; do not claim 65/65. No Actions, no deployment.
- Remaining limitations: native build/QA, full app-level lifecycle and service ownership, receipt/retry workers, approved native publishing, Story composer, group management, remaining requirements. This checkpoint is not release-ready.

## Technical Lead: atomic cancellation and account quiescence (parent 43f1653)
- State machine now blocks new in-flight items after pause/cancel and rejects concurrent item starts. Atomic cancel confirmation checks in-flight items and marks unissued items cancelled while preserving unknown. Pause followed by crash recovers unresolved items. Account quiescence records uncertain transport outcomes and cancels unissued work; does not assert remote revocation.
- Local logout observer and kill switch stop tracked requests then persist quiescence; master OFF uses same stop path. Campaign completion UI reports unknown instead of done when only locally enqueued. Failure writing ledger stops further work. This is a partial controller-level integration, not complete app-level ownership or native receipt observation.
- Added AccountQuiescenceTests (2 XCTest cases). Tests NOT RUN on this checkpoint; native UI not typechecked. No Actions. Main untouched. Full suite last reported 60/60 by Muse at earlier checkpoint; added tests not counted as passing.

## Technical Lead: local Content Studio editor and calendar (parent 2df2e50)
- CNT-01/CNT-02: separate local draft editor from publish text; reopen and edit reviewed drafts, preserve their identities and existing plan, create a new draft, select actual local date/time, remove local plan, load templates as new drafts, review/delete selected draft/template, paginate drafts/templates (20/page) with calendar entries sorted and dated. Explicit local calendar label, no automatic Telegram scheduling. Media remains retained on draft deletion. Template editing is via new copy, not overwrite.
- ContentStore adds reviewed save/delete with optimistic equality checks and account/duplicate validation on snapshot load. Adds two ContentReviewTests; tests NOT RUN in this checkpoint. Native typecheck/build/device QA pending. Remaining: native Story/media/poll publishing, app-level service ownership, full lifecycle, group management, receipts/resume and other open requirements. No Actions, main untouched.

## Technical Lead: native Story editor handoff (parent 6e1d030)
- Business Suite opens the existing TelegramRootController.openStoryCamera with explicit personal target and native transition coordinator; the user selects media and confirms posting in Telegram. Existing native upload pipeline is reused, not modified. Local plans are not automatically transferred. Local preliminary checks use context.isPremium and do not infer channel permissions from channel count. Channel selection/rights, local draft transfer, native receipt and device QA remain pending. Native typecheck/build not run; no Actions. Main untouched.

## Technical Lead: private export and local erasure coverage (parent 26ba629)
- CRM JSON/CSV/XLSX and Analytics CSV use per-export UUID directories, protected iOS writes, cleanup on share completion, and cleanup when a CRM export result can no longer be presented. Copies saved by the user and orphan exports after a crash are not automatically erased.
- Explicit account purge now includes StoryPlanStore, TakeoverStore, account metadata, and account-scoped AI/Bot Keychain entries. Keychain errors are reported rather than claiming complete success; native Telegram data and remote credentials/sessions are not revoked. Account lifecycle still requires app-level ownership and native logout/purge race testing. Legacy unscoped provider keys/shared media are not silently removed.
- Story and takeover stores serialize reads/writes/purge and bound file reads. Story draft saves validate fields and size; reviewed delete API added. No new outgoing messaging capability.
- PrivateExportFile exact blob e1cfa96c36370b2c3174ff77a5534e225b394788 compiled with swiftc -warnings-as-errors; isolated executable 9/9 checks passed. Added one purge and one export XCTest (full suite NOT RUN). iOS typecheck/QA pending. Git clone still fails DNS. No Actions/deployment.

## Technical Lead: native group administration handoff (parent 7d9dcf3)
- Added explicit native group/channel information and join-request list entry points. Uses existing InviteLinksUI.inviteRequestsController and SharedAccountContext.makePeerInfoController; TelegramUI BUILD already depends on InviteLinksUI. Locally checks membership and creator/invite admin rights before opening requests. The native UI/server handles actual authorization and user decisions. No new automated approval/invite workflow.
- Group peer resolution callback now rechecks group module. channelsForStories list is labeled accurately, not advertised as all managed chats. All-group roster, private-link resolution, other group requirements and native integration QA remain pending.
- Native signatures and rights checked against source at parent; iOS build/runtime not run. No Actions or deployment. Main untouched.

## Technical Lead: reviewed local Story draft management (parent 4897b13)
- Added local personal Story draft create/open/edit/delete with reviewed snapshot equality, pagination, separate media references, explicit attach/clear from Content Studio, localized privacy labels and count of plans not editable in this screen. Native Story handoff remains user-driven; no automatic transfer or posting. Existing files retained on draft deletion. Channel plans and selected-recipient privacy are not silently converted.
- Added StoryReviewTests (one XCTest, not run here); full suite and native typecheck/build/device QA still pending. Main unchanged; no Actions.

## Technical Lead: AI provider privacy and module stop (parent 1140240)
- Fixed built-in AI providers to their declared HTTPS base URLs. Custom endpoint requires explicit entry; custom keys are not loaded from or written to Keychain. Reject userinfo, query/fragment, encoded/traversal path, nonstandard port, invalid Gemini model path and control characters in API key. Ephemeral AI session denies redirects and does not persist cookies/cache/credentials. Generic transport errors avoid leaking credentials. Native session delegate not yet typechecked.
- Provider change clears prior output/key and resets endpoint. Native Keychain update checks result before sending; no destructive replacement. Disabling AI/Bot cancels tracked request and clears stale callbacks; disabling CRM closes panel and clears pending review/import. No expansion of sending capability. Global lifecycle still partial.
- AI usage counter now uses bounded read, validates version/account/count, fails closed for corruption or clock rollback, UTC day boundary, iOS protected atomic write. Existing day format kept; UTC boundary behavior changed.
- AIEndpointPolicy source blob aa80fc3115c92f963f2f9ce87003664687d5e7b1 compiled on Linux with swiftc -warnings-as-errors; 17/17 standalone assertions passed. Two AIPrivacyTests added, not run in full suite. Git clone remains blocked by DNS, no native build or Actions. Main unchanged.

## Technical Lead: independent local erase and guarded local storage (parent 7805c85)
- Explicit account erase now attempts each independent store even if another store fails; returns named failed stores without secret or raw error content. Not a transaction, does not claim remote revocation. A corrupt ledger does not prevent a user-requested erase.
- AccountGate.withLocalAccess serializes admitted synchronous local storage operations with invalidation; applied to CRM panel operations and account metadata save, with stale callback gate. This covers these controller-local paths only, not global/native logout ownership or every asynchronous operation. Never use the gate closure for network/UI work. Native responsiveness and integration QA pending.
- Added LifecycleTests for independent erase failure handling and account-gated storage. Not executed in the full suite. Native build, IPA and Actions not run; main unchanged.

## Technical Lead: metadata integrity and repeatable local preflight (parent 6ebb6f5)
- Split account metadata storage into AccountMetadata.swift without changing proxy implementation or file format. Reject noncanonical numeric keys before conversion and duplicate aliases without trapping or rewriting damaged data. Metadata isolation/normalization/removal preserved. Exact source blob f285f66785381d5c08f07dd2b91717e9efb33606 compiled with swiftc -warnings-as-errors using the unchanged ToolsStoreError declaration, 7/7 isolated assertions passed. Two XCTest cases added, not run in full suite.
- Corrected duplicate RuleNone localization key; list empty and preview empty now have distinct labels. Static audit: 299 unique keys each in EN/VI, 177 direct literal calls covered, no missing or duplicate keys. Dynamic keys and translation quality require review.
- Added Swiftgram/SGToolsCore/verify-local.py: offline localization preflight, native syntax parse, temporary Swift package for core XCTest with warnings-as-errors. Run `python3 Swiftgram/SGToolsCore/verify-local.py` from repo root (Python 3 + Swift installed). Script exact blob e93ae33b17355f85a4bd2375d8b9cf535915483c passed syntax and 3/3 synthetic localization checks. Full script on actual checkout not executed here because Git clone DNS failed. Native typecheck/build/device QA remain unverified. No Actions.

## Technical Lead: read-only Task Center review (parent 5838538)
- Task Center now pages through local job records without changing state, displaying recorded outcome, receipt absence and unresolved status separately. No recipient references or raw error/receipt values displayed. Async read result is gated by request identity and account/module availability; cleared on disable/logout. Explicit local-only status and no-resend notice for unconfirmed outcomes. Retry UI disabled because native outcome reconciliation is not implemented. Existing pause/cancel controls unchanged; no new transport, requeue or automatic send capability.
- Added EN/VI status/kind labels; static parity check 323 unique Business Suite keys per language, no duplicate or missing parity keys. Native source integration not typechecked or run on iPhone. Native outcome reconciliation remains implementation pending, not just QA pending.
- No Actions, IPA, deployment or main changes. Progress estimate must not be treated as a release gate. Full core suite remains unverified since earlier Muse report.

## Technical Lead: consolidated lifecycle, emergency stop and manual native composer (parent 783b57a)
- Explicit root-owned local shutdown added before the three existing ApplicationContext logout call sites (remote loggedOut, completed GDPR deletion, confirmed drop-auth logout) and when the Business Suite tab is replaced/removed. Does not change native auth APIs or perform automatic data purge. Controller shutdown also releases account/logout subscriptions, clears account rows and sensitive editor state, and closes tracked publication lookup. Account-local media imports now use the existing local access gate. Native call sites inspected, not typechecked or tested on device; synchronous local gate/ledger latency and other logout routes still require QA. This is shutdown ownership, not a new app-level automation runner.
- ToolsFlagsStore moved to its own file; emergency stop now atomic under one lock. A per-path process latch fails closed on flag read/write failure; stale module edits cannot turn master back on. Only explicit master enable can do so. UI reloads flags on appearance, blocks activation when account is inactive, stops tracked local requests on write failure, and attempts ledger shutdown even if persisting flags fails. Latch does not guarantee persistence across restart if disk write failed. No new automatic-send or retry path.
- Replaced the old multi-destination direct publish action (previously resolved up to 50 names and enqueued without confirmed receipts) with a manual native composer handoff for one explicitly chosen group/channel the account belongs to. Actual posting authorization, media selection, poll/album creation and sending remain in Telegram's user-driven UI. No automatic local draft transfer, scheduling, or posting. This is a deliberate scope/safety correction; not a claim that automated publishing is complete.
- Standalone Swift test of exact ToolsFlagsStore blob 592404567f4583c9ec8d0bac3ae4c99214dd3a1f with unchanged supporting type declarations: 17/17 assertions PASS, swiftc -warnings-as-errors. Two FeatureStopTests added, full suite NOT RUN. EN/VI key parity: 328 unique keys each. Preflight now parses ApplicationContext.swift too. Git clone retried and still fails DNS; native SDK unavailable. No Actions, IPA, deployment, main changes.
- Release remains blocked by full current core suite, native typecheck/build/device QA, complete lifecycle coverage and actual remaining requirement review. Do not assign 95% based on these changes alone.

## Actual GitHub Actions evidence — 2026-12-14
- Manual run #2 https://github.com/kuquan33333/swiftgram-mod1/actions/runs/49289879124, source checkpoint 69af400 (application/core source from e340c15). macOS preflight PASSED: 80 XCTest executed, 0 failures, Swift warnings-as-errors; four UI source files syntax parsed (not native typecheck); 328 unique localization keys per EN/VI, 184 direct calls checked.
- Overall run FAILED after preflight: BOTH TELEGRAM_API_ID and TELEGRAM_API_HASH were unavailable. Native XCTest, iOS build and IPA collection were skipped. Optional log artifact upload also FAILED: GitHub artifact storage quota exceeded. Live job log was retrieved and used for this evidence; no artifact deletion, purchase, or secret changes performed.
- Workflow updated at 7e23af8: manual workflow_dispatch only; modes core_only (no Telegram credentials or artifacts), native_tests (requires Telegram credentials; no IPA build), test_and_build (full native tests and IPA, default). Optional log artifact errors no longer fail an otherwise successful job; IPA upload still required in full mode. Cache save only after restore step, optional. Log retention 1 day, IPA retention 3 days. No automatic rerun or release.
- No application code changed in this CI correction; actual evidence supports core preflight only, not native verification or 95% release readiness. Next gate: user supplies own application secrets via repository settings, frees artifact quota before IPA output, manually dispatches latest branch with native_tests or test_and_build. Connector cannot dispatch a new run. Re-running an old job uses its old SHA.

## Native runner correction — 2026-12-14
- Actions #3 attempt 3 (da6f71f): both Telegram secrets check PASS; macOS preflight 80/80 PASS; Bazel compiled and linked SGToolsCoreTests and signed the test bundle. Simulator launch FAILED before test execution: configured iOS 26.5 unavailable; runner reports 27.0, 27.1, 27.2. Native test results and application build still pending.
- Set SGToolsCoreTestRunner os_version to 27.1, matching versions.json Xcode 27.1 and the reported available simulator runtimes. Preserve iPhone 17 device type and minimum_os_version 15.0. No production code change. Native execution of corrected runner not yet verified.
- Artifact quota still exceeded (optional log upload only); live logs available. Full IPA artifact upload remains required and blocked until quota is available.
- Evidence: https://github.com/kuquan33333/swiftgram-mod1/actions/runs/49293958583/attempts/3. New manual dispatch required to test changed commit; rerun old attempt would reuse old BUILD. No automatic Actions trigger.

## Native runner readiness fix — 2026-12-14
- Actions #4 attempt 2 at 955da47: core 80/80 and both secrets PASS; native test bundle up-to-date, simulator iPhone 17 / iOS 27.1 creation reported, but xctestrunner exited 15 (SIM_ERROR), no XCTest output. Not an assertion failure; exact underlying exception was swallowed by legacy runner. IPA skipped. Optional artifact quota remains blocked.
- Verified pinned rules_apple submodule 485016e and xctestrunner source 4c6f493: the runner template supports --destination=platform=ios_simulator,id=UUID and selects the existing-device test path instead of simulator_test. CI now explicitly creates and boots a dedicated simulator, checks bootstatus with 240s timeout, passes the UUID as a Bazel test_arg in temporary .bazelrc, restores rc and deletes only that simulator on EXIT. All test failures remain fatal; no skip or fake PASS. This is a targeted workaround for legacy simulator lifecycle, not proof that native execution is fixed. Next manual run needed on new SHA. Source app, minimum OS and native test target unchanged.
- Log: https://github.com/kuquan33333/swiftgram-mod1/actions/runs/49306468544/attempts/2 . No auto trigger, no main edits or release.

## CRM identity-safe review and pagination — 2026-12-14
- Merge refuses to absorb a linked duplicate into a different/unlinked primary; keep the linked record as primary. Duplicate grants never transfer. Unlinked primary grants are removed, revocations retained and duplicate revocations win. Pagination clamps before addition (including Int.max). Existing metadata merge otherwise unchanged.
- Exact new CRMReviewPolicy.swift blob cebac18b8edeba0ff7505413f91f7516a3f0e8ac and CRMReviewPolicyTests.swift blob 08ed6ba9c20366856c1c650ed356c0c81ca85383 compiled and ran in isolated Linux SwiftPM package, Swift 6.2.1, warnings-as-errors: 3/3 XCTest PASS. Added three CRMMergePrivacyTests integration cases, not executed. Prior 80/80 full core evidence applies to earlier source, not this new integration. Git clone fails DNS in current execution environment; no native SDK.
- User reports GitHub Actions 2,000-minute quota exhausted. No further Actions dispatched; no paid build, no main edit, no release. Native test runtime and IPA still pending; do not claim 95%.

### Additional verified CRM regression result (81aa420)
- Reconstructed the exact repository CRMStore.swift (7e1c6aa603de130e8814aa3ec78cbee6fa5d3225), CRMReviewPolicy.swift (cebac18b8edeba0ff7505413f91f7516a3f0e8ac), CRMReviewPolicyTests.swift (08ed6ba9c20366856c1c650ed356c0c81ca85383), CRMMergePrivacyTests.swift (09d95b96f9af8cf8a350f0eda7788680d1f6de1b), CRMReviewedLinkTests.swift (52941e4835a3693682e5d96392bb1ecff7b25c1e), CRMRestoreReviewTests.swift (c93d9c249596efa47692333b7eb016ad875a59ad). All six Git blob hashes matched exactly. Linux Swift 6.2.1 temporary SwiftPM target, `swift test -Xswiftc -warnings-as-errors`: **9/9 XCTest PASS** (six new tests plus three earlier review tests); zero failures. This supersedes the earlier note that the three new integration tests had not run. Not a full current SGToolsCore regression; the previous 80/80 full-suite result was at the earlier application checkpoint. No new GitHub Actions run and no native/device build.

## Temporary export privacy and abandoned share cleanup — 2026-12-14
- PrivateExportFile serializes creation/removal/expiry, uses POSIX 0700 directories and 0600 files while retaining iOS completeFileProtection. When creating a new export, it attempts to remove abandoned generated temporary export directories older than 24 hours. Both directory and file timestamps must qualify. Current-process active exports are excluded; unrelated names, unexpected files and symlinks are not removed. User-saved copies are unaffected. Expiry is opportunistic, not guaranteed at app startup or across multiple processes; iOS sharing/permissions and lifecycle still require device QA.
- Exact source blob 3acb33a7588d8a9b63cab63edc54b556ed5afb4f and test blob 8cb91247c31c45b0efc38676d65b90809320939c: isolated SwiftPM Linux 6.2.1 `swift test -Xswiftc -warnings-as-errors` 3/3 XCTest PASS, including two new regression tests. No current full-suite result, iOS build, new Actions, or paid CI. Full checkout still blocked by DNS.

## Content Studio attachment editor — 2026-12-14
- Additive local attachments, capped at 10 per draft. Failed/partial import no longer replaces existing references. Count always visible; clear detaches editor references only and requires saving to apply to a persisted draft. No deletion of library files or other draft/Story references, no native transfer or automatic sending.
- Picker identity guards callbacks against module disable, master stop, logout or switching editor before selection. Running import is allowed to finish the already admitted local file read; stale result is not applied. Existing gate remains; no claim of global worker cancellation. File copies left after cancelled selection remain until explicit account erase. Native UI/typecheck and device QA pending.
- Static EN/VI parity: 330 keys each, direct controller calls present. No native build, full-suite rerun, Actions, or paid CI. Earlier 80/80 macOS core evidence is not a current full build.

## Codemagic build #4 recovery and faster QA — 2026-12-15
- Build #4 on 2aac1af failed after 47m41s (37m32.718s Bazel); 11 unique compile-error sites in SGBusinessToolsController.swift. Commit 47f6bda repairs all five reported error categories against current Telegram/Display APIs, with no Postbox import bypass. Native iOS compilation remains unverified.
- Commits 31008e0, b3e9ca9 and f4dc276 add a Fast Check, default compile_only device-framework mode within the existing workflow, workflow-private device disk cache with 2200M GC target, and known API regression guards. Full IPA mode retains native XCTest and icon checks. No new CI runs, auto triggers, publishing, main edits or paid build.
- Exact YAML/shell blobs match; YAML parse/structure and bash -n PASS; mocked shell workflow cases 10/10, targeted API pattern fixture cases 8/8, current controller structural checks 8/8. BusinessTools/BusinessCRM EN/VI key parity 330 each, 185 direct keys, no missing/duplicates. Full current core/native suite and device QA have not been executed. Linux lacks Xcode; full checkout unavailable. First successful compile-only run is needed to establish cache; duration and cache effectiveness remain unknown.
- See [20-codemagic-qa.md](20-codemagic-qa.md) for exact blob hashes, safety limits and next manual run instructions. Select compile_only=true first; false only for full QA IPA.

## Build #5 / faster internal IPA workflow — 2026-12-15
- Evidence: run_device_framework_compile_check.log, build number 3840. Bazel 3404.457s (56m44s), critical path 1936.80s; 73,639 configured targets, 7,665 processes (1,606 internal, 5,299 local, 760 worker), no cache hits reported; cache 5.2G despite previous idle-GC target. Single reported Swift error: SGBusinessToolsController.swift:1815, EngineMessage.Flags has no member .incoming. No successful IPA or native verification.
- b790af7 fixes .Incoming using actual declaration in submodules/Postbox/Sources/Message.swift (MessageFlags.Incoming = rawValue 4, distinct from CountedAsIncoming). Existing incoming-only gate preserved. 7b9f1ae adds targeted regression guard. Linux Swift 6.2.1 isolated fixture with equivalent flag declarations: 4/4 assertions pass; not full iOS typecheck.
- 681a80b and eab0e2a supersede the previous recommended two-run sequence. Same workflow ID, compile_only defaults false, native_tests defaults false for early QA IPA. Both OFF: mandatory core preflight, Metal check and one device IPA build with icon verification; no separate framework build or simulator. native_tests=true with compile_only=false restores the existing native XCTest gate for full QA. compile_only=true is optional diagnostics only, fail-fast instead of --keep_going. Never claim skipped native tests passed. Fast Check remains manual, separate, no IPA. No release, no main changes, no auto CI.
- 439a4ab adds private gzip archive helper; raw Bazel AC/CAS on runner, pack after successful build and Bazel shutdown, persist only compressed archive <=2.65 GB and toolchain fingerprint, not entire output root. 8GB working idle GC target is not the persisted quota. Reject malformed paths, symlinks/hardlinks and oversized expanded archive; restore staged then renamed. Oversized new archive preserves previous one if present; no guarantee cache is available. Cache contains compiled outputs and must stay private. No remote service or additional cost configured. Bazel profile artifact added for measuring the actual bottleneck. Codemagic only initializes cache after a successful run; 3GB personal quota. Cold builds can still take considerable time; no speedup measured.
- Exact local Git blob matches: cache helper 21641d6ffd21b42ca4c57c8c42f92032e50f8203; shell 126980dcb08511fbbcfd71b050f9f9f4ac8dfb66; YAML 5742f279ce4e02b8ce6d25565ca6e2910af519a4. Python syntax, Bash syntax, YAML defaults and manual-only assertions PASS. Cache tests: round trip, exclusion of tmp/symlinks, fingerprint mismatch, refuses overwrite, oversize preserves old cache, four invalid archive entries, corrupt archive leaves no partial output all PASS on Linux. Mocked device routes confirmed direct IPA, full native+IPA, compile diagnostics, compile with native flag ignored PASS. Further mocked failure scenarios did not finish within local execution time limit; full suite/native SDK/Codemagic unverified.
- Next manual run: refresh branch/workflow, choose Business Suite - Test + Build IPA, leave both Optional diagnostics and Run additional native iOS XCTest switches OFF for internal IPA. Send build.log, cache.log and profile on failure or slow run. Full QA still required before release. No CI dispatched.
References: https://docs.codemagic.io/knowledge-codemagic/caching/ ; https://bazel.build/versions/9.2.0/remote/caching

## On-device QA feedback and workspace redesign checkpoint — 2026-12-15

User installed the 609 MB debug IPA, enabled the existing Business Suite feature flag, and confirmed the Tools tab appears. Device screenshots show the old flat prototype UI, combined long forms, and unclear disabled states. The user has not functionally tested the modules. Icon switching remains unresolved; IPA size still needs release-mode measurement. Do not treat this internal IPA as final acceptance.

Original plan reconciliation: follow 02-product.md, 03-architecture.md and 06-roadmap.md. Keep native Telegram tabs and account-scoped feature/permission/consent gates. No fake metrics, unsupported session migration, spam or bypasses. Exact original image/mockup was not recovered; the written product/navigation specification is the basis.

Implemented on upgrade/business-suite:
- 8aad1f1, 26233b4, 17911ed: independent scrollable pages for 14 tools under the same root account/lifecycle owner; four dashboard categories, selected account and actual ledger summary, module state and settings link, emergency stop accessible from dashboard and module header, improved controls and layout margins/theme. All 136 original controls preserved; two analytics summary/refresh controls added; no original target registrations removed. CRM controls now honor the CRM flag and busy state; opening the CRM page loads the list when enabled, stale panel callbacks cannot open chats after navigation. These are separate page views, not a complete migration to independent navigation controllers.
- f9df933, 5c96405: CRM customer list/profile editor separation, search submit, stage filter, name sort, empty state and bounded 30-row paging. Existing CRUD, import/export, reviewed peer link, consent, follow-up, history, merge and confirmed deletion use existing handlers and stores. New unsaved profiles hide existing-record-only actions; back explicitly discards unsaved edits. No automatic sends added.
- 705d722, 9c0376d: pure CRMListProjection and four XCTest cases. Local Linux Swift 6.2.1 temporary package using exact production helper and test blobs (2b7ee415daf34102a17f04adcd7dd2611e9b6ae7, d2690b5a99d0dcb3041529083d9dc20ac35cac23) and a minimal CRMCustomer/CRMStage API fixture: swift test -Xswiftc -warnings-as-errors, 4/4 PASS. Not the full core suite or native UI typecheck.
- Static checks of current remote sources: 14 unique pages, four groups, all original controls present/no duplicate module controls, no removed target registrations; EN/VI 372 keys each, 193 direct and 18 dynamic screen/group keys checked, no duplicates or missing keys. No device screenshots of this redesigned UI yet.
- Remaining implementation (not merely QA): complete native account/authorized backup/proxy management; CRM chat/peer-info integration and richer workflow, multi-account inbox; group/channel roster and administration; native content/media/scheduling and Story channel workflows; consented campaigns with native receipts, task recovery/reconciliation; account-owned automation lifecycle, rule editing and supported official business bot integration; analytics, accessibility and security/performance audit. Continue through requirement IDs in 12-master-checklist.md. Keep unsupported items explicit. Do not claim all original features complete.
- Device QA still required for screen navigation, keyboard/safe area, Dynamic Type, VoiceOver, dark theme, iPad, module switch/kill behavior, all CRM CRUD/import/export and native handoffs. Release-size optimization and icon change device diagnostics remain separate open defects. No Codemagic/Actions triggered; no main edits or release.

## Device QA blocker: functionality, size and thermal performance — 2026-12-15

User reports installed debug IPA (~609 MB vs original ~78 MB), lag/heat, prototype UI and non-working/disabled features. Treat this as failed device acceptance, not a successful product milestone. User target 70–80 MB compressed IPA, working native features per 02-product.md / 06-roadmap.md, responsive UI and minimized CI usage. Do not ask for another incremental build until a coherent implementation checkpoint is ready. No guarantee of byte size, runtime performance or build minutes without measurement.

Implemented on upgrade/business-suite:
- 93e4253, 38973cf, f8afb04: Codemagic uses release_arm64 (same upstream optimization configuration as original main; no change to Make.py optimization flags or app features). Required IPA invocation and icon check remain. New private release-specific disk cache/archive v3, same existing archive quota and fingerprint checks; cold Release build may take longer and cannot reuse Debug objects. report-ipa-size.py reads ZIP directory only, prints compressed/uncompressed size per component and largest files, warns above 80,000,000 bytes, writes ci-logs/ipa-size.log. Warning is intentionally not a build failure; size acceptance is separate. No actual new IPA measurement.
- 536bf3b: attach module scroll hierarchy only on first visit, not all 14 at startup; controls are still allocated by existing controller, so not full lazy module construction. Avoid rebuilding account rows outside their page; account search only refreshes account list. Minimum button height in hidden stack uses priority 999. Gate existing incoming-message subscription on active account + Inbox/Automation module flags, dispose when both disabled or master stop. Does not implement app-level lifecycle owner or move all event/store I/O off main thread; those remain open.
- 3658a49: proxy open/import/confirm/test require .proxy consistently; previously some incorrectly required .account or only toolsActive. Account, group, automation and analytics button state now matches handler gates; discard pending proxy previews on disable/stop. No automatic switching of IP or bypass of Telegram restrictions. Native proxy CRUD and actual connection validation still open.
- 3a80791: avoid re-render of CRM rows on unchanged theme colors. 2694dce (+ localization commits): editable customer source using existing CRMCustomer.source field; explicit local follow-up date/time using existing revision-checked store update, calendar-aware day shortcuts; clear old profile's pending history/purpose when changing records. Local follow-up does not imply a scheduled notification or remote action. Existing permissions and default-off feature flags retained.
- Validation: exact report helper blob eb437a366f9d4459e874fbe7dafe0d4f0d21c2bf copied to Linux; five synthetic ZIP cases PASS (component grouping, target met, warning, missing app, multiple app roots). Current remote-source checks 16/16 PASS (release config/cache/required IPA/diagnostic guard, lazy pages, idle subscription, proxy gates, account refresh, CRM changes, localization); 377 unique EN/VI keys each and 196 direct call keys checked, no duplicate/missing keys. No full checkout (GitHub DNS failed in local runtime), full core suite, Xcode typecheck, iOS build or new device QA executed here.
- Next implementation priorities remain ACC-01/02 and NET-01 native integration, CRM-01/02 and INB-01 real workflows, then GRP/CNT/STY/CMP/JOB/AI/BOT/AUT/ANL/SEC requirement gates. No placeholder or automatic enable of untested modules. Original documented conditional/unsupported operations remain conditional. Icon change still open, requires device/API error evidence. Performance acceptance: compare release baseline to release Business Suite on same iPhone, cold/warm launch, idle and active CPU/RAM/thermal/energy, scrolling, account switch, module off/kill and no extra network when off. Further work: isolate synchronous JSON work from main queue and complete lifecycle ownership, then run consolidated native/IPA tests with actual user approval. No main writes, no CI dispatched.

## CRM / Inbox implementation checkpoint — 2026-12-15

Continues the failed-device-acceptance recovery from 847c757, specifically CRM-01, INB-01 and SEC-01. Not final acceptance.

- 7195221: InboxStore.syncCustomers synchronizes the complete current-account CRM customer list in one read and at most one atomic snapshot write; idempotent if links unchanged. Rejects wrong-account and duplicate peers before writes. Detaches removed CRM links while preserving existing conversation status, labels and real inbound metadata. New linked conversations are inProgress without fabricating an incoming message. No schema migration.
- 5f0c89c, 13b35ef and localization commits: current-account Inbox loads real local records, explicit CRM sync, filter by unanswered/inProgress/done, 30-row paging, explicit status menu, native chat handoff, clear empty vs failure states. Saved quick replies can be selected, edited by stable UUID, saved as new or copied manually; no automatic sending. Local work runs on a utility queue with account gate, persistent flag check and request-token protection; revision conflicts surface as errors. Clear UI state on module disable, emergency stop or account invalidation. Hidden Inbox menus are not rebuilt on every other module refresh.
- a8a5345 adds four production XCTest cases for sync and account isolation. Full suite is not executed in this environment. Isolated Linux Swift compiler test (warnings as errors) copied the exact 1513-byte syncCustomers method, FNV-1a e594010f matched remote source; used an in-memory store/model fixture (not native or full persistence tests). 5/5 scenarios PASS: one batch write/no fake inbound, idempotence, unlink preserves status/metadata, rejects wrong account, rejects duplicate peer. Remote static assertions 15/15 PASS, 392 unique VI/EN keys per language and 207 direct keys checked, no missing/duplicates.
- Remaining INB-01: selected multi-account inbox aggregation, label/follow-up editing and notifications, native outgoing-state reconciliation, contact/chat integration, quick reply deletion, native verification. Existing incoming notification storage path may still perform synchronous JSON I/O on main; must address in subsequent performance work without claiming full lag/thermal fix. Existing unsupported features remain unsupported. Release_arm64 unchanged; actual size and speed not measured. No build/CI run, no main write. Full GitHub checkout unavailable (DNS failure) and Linux has no Xcode. Do not ask user to rebuild after this isolated checkpoint.

## Inbox notification performance checkpoint — 2026-12-15

Continues 57d044c. User asks to continue and estimate real remaining scope. Qualitative estimate 55–60% implementation only, not release readiness: 19 product requirement IDs, approximate rubric 6 relatively advanced (NET-01, CRM-01/02, INB-01, BOT-01, ANL-01) at 0.75 each, 11 partial at 0.5, 2 early/conditional (ACC-02, AUT-02) at 0.25; 10.5/19 = ~55%. This subjective equal-weight estimate is not a tested completion metric, and even advanced groups have unmet acceptance gates. No release-ready claim.

- f37c6f0: InboxStore.InboundEvent stores metadata only; recordInboundBatch deduplicates and updates a single loaded snapshot, saves at most once, rejects oversized input. Existing recordInbound uses same helper; older inbound timestamps no longer replace newer inbound metadata or reopen completed conversations. History remains bounded to 500 IDs per peer.
- d82c28e and 33d6558: existing native notification callback collects inbound metadata and persists through a serial utility queue, chunks of up to 256 events. Rechecks persisted Inbox flag and account gate per transaction, releases gate between chunks; no main-thread synchronous Inbox JSON writes in this path, no additional chat content copied, no change to automatic send authorization or feature scope. Errors surfaced when Inbox is visible. Already-admitted local transactions can finish; pending work after a quick disable/re-enable and full app lifecycle require device review. Existing automation evaluation may still perform synchronous I/O; not a full thermal fix.
- a5cf55d adds four production XCTest cases, not run in full suite. Local Swift compiler -warnings-as-errors isolated fixture executed 8/8 scenarios PASS using exact 3783-character production method block, FNV-1a 5af94cff, verified against remote core blob 744c7a1debee7371378d649daa9d63c28eaefa56. Fixture uses in-memory snapshot and minimal supporting types, not full persistence/native integration. Tested one read/write, duplicate replay, delayed event, newer event, single-event customer link, empty batch, history bound, oversized rejection. Remote static checks 14/14 PASS, controller blob 6ac007c74cfa93888e1aae854a865fb7a96126cc, test blob 87c9b1ccfd7fa123fde861e851db179fc9cdc209.
- Next: complete account and native proxy integration; Inbox multi-account scope, labels/follow-up and quick reply management, CRM native peer/chat integration; group/channel roster/admin; native content media/scheduling/Story; campaign receipts and task reconciliation; AI/Bot/automation lifecycle; UX/accessibility/security/performance and consolidated Release QA. Icon bug still open. 70–80 MB size and temperature/build time require actual Release measurements. Full repository checkout blocked by DNS; Linux lacks Xcode. No full current suite, iOS typecheck/build/device QA or CI dispatched. Main verified at ba70f1b1fcca46cd8b0c4f5fbf0f6da923c0caca. Continue implementing before requesting another IPA build.

## Implementation checkpoint and progress reconciliation — 2026-12-15

User challenges inconsistent earlier 82% technical estimate versus recent 55–60% product-scope estimate and requests all remaining work in one turn. These used different subjective rubrics; neither is measured completion or release acceptance. Do not assign a new percentage. Track each requirement ID, implementation and test evidence separately. Installed 609 MB Debug IPA failed user acceptance (lag, heat, prototype UI and unusable controls). Release size target remains 70–80 MB, not measured. Exact original 82% formula was not recovered; do not retrospectively invent one.

Implemented since 6e6f4ab:
- e6ec576: consistent InboxStore.workspaceSnapshot returns sorted real conversations + saved replies in one decoded snapshot; deterministic tie-break; deleteReviewedQuickReply checks the exact reviewed version, refuses stale/missing templates.
- 8683304 plus localization commits: current-account inbox supports editing labels, choosing local follow-up tomorrow/next week/clear, due-only filter, dates and labels shown in row, explicit confirmed saved-template deletion. Revision/account/module checks preserved. No system notification scheduled and no automatic send; no multi-account aggregation yet.
- f191c95, 2d004e6, a39b727: Bot API management now uses ephemeral URLSession, rejects redirects, checks HTTP/API response, does not log transport credentials, cancels session on stop. Preserve previous Keychain item on update failure; only save a token after successful API response; surface secure storage failure; prevent simultaneous requests and mismatched detach target. Remote webhook changes may already be accepted if storage fails, no claim of remote rollback. Automation screen now receives its own nine previously misrouted status writes (rather than invisible Bot page); no expanded automatic-send behavior or cloud deployment.
- 05da022 adds two production InboxWorkspaceTests, not executed as a full suite. Local Swift compiler with warnings-as-errors executed 4/4 assertions against exact 1139-character method block (FNV-1a e52760d2), temporary JSON-backed fixture, not full production store or native SDK. Confirmed single read, ordering, stale rejection, deletion preserving conversation data, missing rejection. Remote source checks 18/18 PASS; VI/EN 407 unique keys each, 221 direct keys checked, no duplicates/missing. Core blob e9b0973e4f5667df2549b0be0e9c854e5255fc78; controller f11633112a023c16bc741a58810e89034c13e924; tests 268fc20987237a7684d0c8ef9c52e15f36c0f4f5.
- Reviewed AppDelegate.swift and ThemeSettingsController.swift alternate-icon request path. Prior changes check bundled Info.plist and UIKit result and log NSError domain/code, but no actual failing device error supplied; no new speculative fix or claim that icon bug is resolved.
- Full checkout still blocked by GitHub DNS in Linux runtime (retried), no Xcode. Current full regression, native typecheck, Release IPA and device QA not executed. No CI, cloud, paid resource, or main writes; main verified at ba70f1b1fcca46cd8b0c4f5fbf0f6da923c0caca.

Remaining product gates (implementation, not just tests):
| ID | Outstanding |
|---|---|
| ACC-01 | Native account management integration and all removal paths; device lifecycle tests |
| ACC-02 | Authorized native backup restore workflow; supported login migration only |
| NET-01 | Actual native proxy CRUD/connection validation, explicit global scope; per-account only if supported |
| CRM-01/02 | Native chat/peer integration, end-to-end CRUD and file imports/exports |
| INB-01 | Multi-account selection, exact scheduling/reminder support, native outgoing reconciliation |
| GRP-01/02 | Complete roster/admin and authorized management/report workflow |
| CNT-01/02 | Native draft/media/poll/album, authorized scheduling, receipts, edit/delete |
| STY-01 | Native draft transfer/channel eligibility and management |
| CMP-01/JOB-01 | Native outcome reconciliation and safe resume; no unknown resend |
| BOT-01/AI-01/AUT-01/02 | Native business integration, app-owned lifecycle, rule editing, approved provider workflows; optional cloud only with authorization |
| ANL-01/SEC-01 | Scoped analytics, audit, protection, retention and stop coverage |
| UI/UX & release | Finish visual and accessibility requirements, resolve icon, measure size/thermal/build time; consolidated QA |

Do not call this a complete implementation. Keep unsupported items explicit (no auth bypass, spam, ban evasion or guaranteed iOS background execution). Do not run another incremental IPA solely for this checkpoint.

## Selected task controls, analytics and account profile checkpoint — 2026-12-15

Continues 23c0da3; user requests faster implementation. No new completion percentage. Device acceptance remains failed on the old Debug IPA. Release 70–80 MB target remains unmeasured.

- 083f06f: ToolsLedger.stopReviewedJob checks exact selected job UUID and revision under the existing ledger lock, then applies only pause/cancel. No silent change to latest job; unknown/terminal/missing/stale requests rejected, running cancellation remains cancelRequested pending owner confirmation. No automatic resume, retry, new sends or remote cancellation guarantee.
- 2509214: Task Center reads the current-account ledger on a utility queue with account and persisted flag checks, sorts once and caches for local state filter and 20-row previous/next pagination. Explicit selection on current page, confirmation before local stop, stale revision recheck, status/unknown/receipt-presence display retained. Selection resets on refresh/filter/page. Retry still unavailable pending verified native reconciliation. Actual transport cancellation and receipts remain open.
- 7cc1208: Analytics CSV export off UI queue, explicit analytics module gate, single in-flight request, errors on its own page, protected temporary file cleanup on stale navigation/disabled state or share completion. No report generation from unverified remote data.
- 8bfaec2: current account profile edit uses existing TelegramRootController.openSettings(edit: true) (verified native source invokes activateEdit), keeps original settings entry. Native privacy/security handoff no longer requires unrelated Account module; active account still required. Account label/group save uses existing protected store, flag/gate and request identity; busy input controls and visible local result; no-match account search empty state. Logout/kill clears transient metadata request and analytics result. No authentication changes, session import, account creation, or proxy rotation.
- Localization commits: d93a34e, 86c08f3, 66d2f57, 02d497b. Added three production ReviewedTaskStopTests in 293196c (not executed as full suite). Local Linux Swift 6.2.1 compiled exact stopReviewedJob method with -warnings-as-errors and FNV-1a 7a8d7c86 matched remote; temporary JSON fixture models applicable state transitions. 10/10 assertions PASS: selected job pause, unrelated unchanged, stale rejected/no write, paused cancellation, running and paused in-flight remain unresolved, unknown/missing rejected, rejected actions do not write. Not complete production ledger or native integration testing. Remote source checks 19/19 PASS; 419 unique VI/EN keys each, 241 direct/dynamic keys checked, no missing/duplicates. Core blob c7bf159b2cf3db79c2ecd2d27df81e0be8b67428, controller f5d1e446afcea3cb9e009eed208c0e042d297e4c, tests f1782247c5da9bb13643b32a954248a276867ace.
- Remaining: actual native transport reconciliation, account lifecycle coverage, supported backup restore, multi-account Inbox/native CRM entry points, group roster/admin, media/content/Story native integration, automation lifecycle, AI/Bot and UI/UX, icon device failure, performance/size and consolidated native QA. No claim of complete product. git ls-remote retried and DNS failed; Linux lacks Xcode; full current suite, native typecheck, Release build, CPU/RAM/thermal acceptance not performed. No CI dispatch or deployment; main verified ba70f1b1fcca46cd8b0c4f5fbf0f6da923c0caca.

## Content / Story Studio checkpoint — 2026-12-15

Continues c7d78b8, requirements CNT-01/CNT-02/STY-01. User requests faster completion. No new percentage or release claim; installed 609 MB Debug IPA remains failed acceptance. Release target 70–80 MB unmeasured.

- edcd577: Content Studio can copy current editor body to publish text, resolve one public group/channel username, check membership, and present explicit confirmation naming the destination. Text handoff uses existing native NavigateToChatControllerParams(updateTextInputState: ChatTextInputState(...)) after warning it can replace the existing Telegram draft. Open-chat-only remains available. Native signatures inspected in AccountContext.swift and TelegramRootController.swift; no automatic enqueue/send/schedule, no claim of native permission bypass. Native media/poll/album/scheduling and receipt verification still pending. Lookup identity/text/destination/module checks and navigation cleanup preserved.
- Story Studio independently selects image/video files via existing protected account media library (maximum 10 refs); content and Story refs stay separate. Per-file persisted module/account checks, request identity and busy UI. Caption copy is explicit, device-local pasteboard with 5-minute expiry. Actual Story upload remains via native personal composer; selected local media is not automatically transferred. Channel Story and permissions remain open.
- a573390, 7ca183f, 8d8da5f, 33e20b0: ContentStore.workspaceSnapshot reads drafts and templates once; deterministic draft ordering. Reviewed template update requires matching UUID and exact baseline, validates nonblank fields/bounds. Separate update control; new template copies preserve selected draft identity. Content/Story list reads and reviewed create/update/delete writes run on utility queue with account/persisted flags/request identity. Cache loaded snapshots for 20-row previous/next paging, update cache after own writes; clear cached lists/requests on module off, logout/stop. Local calendar remains local, not server scheduling. No new package dependencies.
- b9f327f adds two production StudioWorkspaceTests (not run full suite). Linux Swift 6.2.1 swiftc -warnings-as-errors compiled exact 1428-character methods (FNV-1a 2384d3d4) in temporary JSON-backed fixture; 10/10 checks PASS: one snapshot read, deterministic order, shared snapshot, stable identity, stale/blank/mismatched/missing baseline rejection, no rejected write, unrelated data preserved. Not native SDK or complete production store tests. 21/21 remote source assertions PASS, 431 unique VI/EN keys each and 239 direct/selected dynamic keys checked. Core blob aa6e4088df43ebe343d0f361cfe11699fa07bbf7; controller 3e5fab8dd53363a8f4278580f1952c0d1162fd95; tests a380a94e7a14f01be6d9f5350d212173771fd50e.
- Remaining: native attachment/Story handoff and eligibility, real post scheduling/receipts, multi-account Inbox, native CRM integration, authorized account/backup management, group roster/admin, automation lifecycle, task reconciliation, UI/UX and icon issue. Device performance/size/build timing and native regression still required. git ls-remote still DNS failure; Linux no Xcode. No full checkout, current full XCTest, native typecheck or IPA built. Release configuration and manual CI unchanged; main verified ba70f1b1fcca46cd8b0c4f5fbf0f6da923c0caca. Do not request a new incremental IPA on this checkpoint alone.

## Group Manager and request isolation checkpoint — 2026-12-15

Continues 01a2a10 (GRP-01/02 and shared-request lifecycle defect). User requests faster completion. No new subjective percentage; prior Debug IPA failed device acceptance, Release 70–80 MB remains unmeasured.

- e168f7f and 1b9d69b: read-only current-account group/channel roster from existing Telegram engine chatListPeers(.root/.archive), each bounded to 200 chats, one-shot subscription, membership filter, dedupe, deterministic title/ID sort, admin-only filter and 20-row bidirectional paging. Clearly disclose local and bounded scope/earlierIndex flag; not a full Telegram membership inventory. Row opens native peer info, including existing private groups in loaded chats. No new member enumeration, export, or automatic invitations.
- Replaced misleading first-64-member sample count with native cached ParticipantCount; missing counts explicitly unavailable (not zero, not fresh server statistic). Group creation and invite-link creation require explicit confirmation. Invite/join-request configuration requires current resolved membership and relevant invite rights; Telegram retains server authorization. Join/leave via native chat UI rather than falsely reporting join success on any response; private invite hash resolution still pending. Existing manual native join-request administration preserved. Invite copy is explicit, local-only pasteboard with 5-minute expiry. No automatic approvals or targeting added.
- Separate group request, CRM peer lookup, and existing campaign disposable ownership; previously shared object could cancel another module's work. Group request identity and MetaDisposable guard delayed results, busy controls, off/stop/logout cleanup; UI navigation checks module selection. Already accepted remote mutations cannot be rolled back by disposing subscriptions. This is not comprehensive campaign reconciliation or application-level lifecycle ownership.
- 027f093 and 426666d: GroupRosterProjection.swift and four XCTest cases. Exact complete production helper blob c5d39a3ff85c8245965e32302d0c2b0c84e280b1 and test blob 6511cd713b612fb7deb8935d7f7220b7ebca3584 copied to temporary Swift package, git hash-object verified both. Ran swift test -Xswiftc -warnings-as-errors, Swift 6.2.1 Linux: 4 tests, 0 failures. Tests cover dedupe/exclusion, stable title tie-break, filter/paging extremes and empty/exact-boundary. Synthetic peer inputs; native EnginePeer integration not compiled. Remote structural checks 22/22 PASS, VI/EN 446 unique keys each, 250 direct/selected dynamic references, no duplicates/missing. Controller blob 10c59810acf0de951ed8c80b52ed4f58ce2ddac7.
- Remaining GRP-01/02: beyond bounded local roster, private link resolution, richer native statistics/search/report and permission-based moderation workflows, device tests. Still outstanding native media/Story scheduling and handoff, multi-account Inbox, chat/peer CRM integration, supported account backup restore, task outcome reconciliation, application-owned automation lifecycle, UI/accessibility/icon defect and performance acceptance. Linux has no Xcode, git ls-remote failed DNS again; full current core suite/native build/device QA not executed. No package dependencies, CI dispatch, deployment or main writes. Main verified ba70f1b1fcca46cd8b0c4f5fbf0f6da923c0caca. Continue implementation before another incremental IPA.

## Reviewed Inbox / CRM navigation checkpoint — 2026-12-15

Continues a5fee74, CRM-01 / INB-01 / SEC-01. User asks to continue. No new percentage or release acceptance.

- 762801d: CRMStore.customerForReviewedLink reads the latest account-scoped snapshot under its store lock, requires exact customer UUID and nonzero matching peer ID. Rejects stale, missing or mismatched links without writing.
- c5f121a, 11754e2, 68bd5d5, f47b848, 097ffd8: Inbox opens the linked CRM profile in the existing account workspace. Both module gates and account identity are checked; CRM panel also checks persisted CRM flag inside its local access gate before storage operations. Fresh review is required before native private chat handoff; removed unreviewed username fallback, require explicit existing link review first. Native handoff checks current account, CloudUser namespace, not own account, visible CRM module. Back to list reloads current records. Explicit recovery message for unavailable reviewed link. This is Inbox-to-CRM navigation, not a direct native chat/peer-info entry point, multi-account aggregation or application-owned automation lifecycle.
- f3c5e68 adds one production XCTest (not run as full suite). Local Swift 6.2.1 compiled exact reviewed-link method (FNV-1a 1e01d46c verified against current remote core) with warnings-as-errors and a minimal JSON-backed store fixture; 7/7 assertions PASS: exact link, wrong customer, zero peer, changed peer, updated link, separate account file, deleted record. This is not full production CRM persistence or native integration testing. Remote source checks 17/17 PASS, EN/VI 450 unique keys each, 245 direct/selected dynamic references checked, no duplicates/missing. Controller blob 8bc3420f1334973d27973ec31346971aefc008c2; panel 2076bd28e2338faf2d0cfd512b0f4a5e89084c62; core 0d6a38e13db354c74549e0e16a1107e50a395e24; test 2d5cee2c4aac7e0c9d1de774ed7d0c75ec165113.
- Remaining: multi-account Inbox, native chat/peer CRM entry point, app-owned automation lifecycle, authorized backup/restore, media and Story native handoff, full task reconciliation, UI/accessibility/icon, Release size and performance measurements. No new dependencies, no CI dispatch, no main changes. Main verified ba70f1b1fcca46cd8b0c4f5fbf0f6da923c0caca. Linux lacks Xcode; native typecheck, complete core suite and new IPA/device QA not executed. Release target 70–80 MB unmeasured. Do not treat this checkpoint as final product completion.
