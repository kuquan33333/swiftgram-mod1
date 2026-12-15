# 13 — Handover (đọc file này + commit mới nhất là tiếp tục được)

## Trạng thái hiện tại

- Repo: https://github.com/kuquan33333/swiftgram-mod1
- Main (bất biến, không chạm): `ba70f1b1fcca46cd8b0c4f5fbf0f6da923c0caca`
- Nhánh duy nhất: `upgrade/business-suite`
- HEAD khi tiếp quản 2026-12-14: `48692a886c74adc10b1c9a81085e3ceef80fbbe7` (6 commit trước main, behind 0)
- Phase 0–1 xong nền; Phase 2 partial; Phase 3A–3C partial; Phase 4–10 chưa triển khai.
- Chưa chạy Actions, chưa build IPA, chưa nghiệm thu iPhone.

## Đọc theo thứ tự

1. `12-master-checklist.md` — requirement matrix, lỗi đã biết, thứ tự làm.
2. `08-status.md` — sổ tiến độ/evidence, deferred D01–D09.
3. `14-test-ledger.md` — lệnh test, exit code, số pass/fail thật.
4. `15-decisions.md` — quyết định kiến trúc/bảo mật đã chốt.
5. `01`–`11` — audit, sản phẩm, kiến trúc, bảo mật, automation, roadmap, test/release, từng phase.

## Code hiện có (toàn bộ diff so với baseline: 32 file, +1691 dòng)

- `Swiftgram/SGToolsCore/` — Foundation-only, test được trên Linux: `ToolsCore.swift` (authorization, state machine, ToolsLedger JSON), `AccountTools.swift` (roster + parse 1 proxy SOCKS5), `CRMStore.swift`, `CRMCSV.swift`; Tests 20 case; BUILD swift_library (glob Sources), Package.swift SwiftPM harness cùng source.
- `submodules/TelegramUI/Sources/SGBusinessToolsController.swift` — tab Công cụ (flag tắt mặc định), roster/switch, link Settings/backup/security/proxy native, import 1 proxy, summary ledger.
- `submodules/TelegramUI/Sources/SGCRMPanel.swift` — CRM local CRUD/search/stage/labels/notes, phân trang 30.
- Tích hợp: `TelegramRootController.swift` (tab theo identity, giữ News/Contacts/Calls/Chats/Settings), `SGSimpleSettings.businessToolsEnabled` (mặc định false, cần restart), toggle trong `SGSettingsController`, strings VI/EN `BusinessTools.*`/`BusinessCRM.*`, TelegramUI BUILD dep SGToolsCore.

## Môi trường kiểm thử

- Linux x86_64, Swift 6.2.1 (tải chính thức từ download.swift.org nếu máy chưa có swift).
- Regression: `cd Swiftgram/SGToolsCore && swift test -Xswiftc -warnings-as-errors --scratch-path /tmp/sgtools-build`
- Syntax UI (không phải typecheck): `swiftc -frontend -parse <file>`
- Không có Xcode/iOS SDK/simulator/iPhone trong môi trường này: mọi native build/QA ghi deferred, không ghi pass.

## Quy tắc không được phá

- Không sửa/commit/push/merge main; không force push; không tag/release; không Actions giữa phase; đúng một lượt Actions tổng ở Phase 10.
- Không dữ liệu giả, không nút chết, không báo xong khi chưa test.
- Không retry tác vụ remote chưa rõ kết quả (unknown phải reconcile).
- Không Session/TData extraction, không bỏ qua 2FA, không proxy chống khóa, không spam/invite người không đồng ý, không harvest thành viên.
- Secret không vào repo/log; fixture tổng hợp; AI mặc định chỉ draft; cloud tắt mặc định, không tự deploy/phát sinh chi phí.
- Kiểm tra API signature tại HEAD thật trước khi tích hợp native; không suy đoán.

## Việc tiếp theo ngay

1. Phase 1 nền: bound kích thước ledger, JobItem/idempotency/receipt/attempt/error, migration snapshot, retry an toàn, retention, purge logout, master kill switch + flag theo module (core + test).
2. Phase 2: bulk proxy TXT/CSV + preview/dedupe/lỗi từng dòng, nhóm proxy, account search/filter/labels/groups (core + UI), ghi rõ scope global.
3. Phase 3: sửa preview notes, contract import chung, TXT/vCard/XLSX + mapping, export đầy đủ, backup/restore, merge/history/follow-up/consent, inbox core, UI import/export.
4. Sau đó Phase 4–8 theo 12-master-checklist, Phase 9 audit, Phase 10 Actions một lượt.

## Sau mỗi checkpoint

Cập nhật 08-status, 12-master-checklist, 13-handover (mục trạng thái/việc tiếp theo), 14-test-ledger, 15-decisions nếu có quyết định mới; ghi commit SHA, file thay đổi, test command + kết quả, blocker/deferred; xác minh main SHA không đổi.

## Cập nhật 2026-12-14 sau audit độc lập fec382e
HEAD mới nhất xem `18-deep-integration-audit.md`. Không chạy Actions cho đến khi owner áp patch workflow test (integration 403) và đồng ý lượt tổng.

## Cập nhật 2026-12-14 tối
HEAD 213293f, 57/57 test. Đã có: cancel hai giai đoạn theo item, takeover store bền, CRM backup UI, story eligibility không hardcode premium. Còn implementation pending: dashboard màn hình riêng thật, coordinator app-level, logout hook native, join request list, album/poll, story upload, cloud hardening. Workflow tổng: build-ipa-full.yml, chưa chạy Actions.

## 2026-12-14 chiều muộn
HEAD fe4b50f, 58/58. Dashboard module screens, account gate wiring automation, takeover bền, cancel theo item, CRM backup. Còn: coordinator app-level, logout hook native, join list, album/poll, story upload, cloud hardening.

## Independent audit checkpoint after 1f53cdb
- Native UI static fixes: corrected nonexistent scrollView reference and mixed UILabel/UIView list; module section containers now hide/show as a whole (not separate status labels), dashboard starts with sections hidden, Security includes flags and purge, emergency stop remains visible. This is still one native controller, not separate navigation controllers.
- Local logout observer uses existing account.loggedOut signal (same source used in ApplicationContext); invalidates this controller/account, blocks new gated work, stops observed subscriptions and provider requests, clears transient sensitive UI, and rejects stale provider callbacks by request identity. No change to Telegram authentication or automatic destructive purge. This is partial lifecycle integration: explicit logout/account-removal coverage, app-level ownership, all in-flight work, account cleanup and device QA remain pending.
- AI Keychain identity now account+provider; previous unscoped entry is not automatically copied or removed, owner must re-enter key per account. Bot and AI requests now tracked and canceled locally; no claim of remote revocation.
- Muse reports 60/60 core XCTest at parent; not independently rerun. New native UI changes inspected statically only; no iOS typecheck/build, no Actions. Remaining blockers include Story Premium falsely inferred from channel count, campaign worker cancellation confirmation, native receipts/retry, app-level coordinator, join requests, story upload, native album/poll, backup restore, cloud hardening and full lifecycle cleanup.

## Tiếp quản aeb5e4b
60/60 test, parse OK. Sửa isPremium dùng context.isPremium thật; confirmCancelJob nối đường kết thúc campaign/task. HEAD e2e3542. Còn native pending: coordinator app-level, join list, story composer/upload, album/poll posting, cloud hardening.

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
