# Audit lần 3 — sửa P0 và tích hợp (2026-12-14)

HEAD trước audit: xem git log; main `ba70f1b1` nguyên. Test 50/50 Linux
warnings-as-errors, UI parse OK. Chưa Actions/IPA/iPhone.

## P0 đã sửa
1. Inbox: `linkCustomer` không tạo inbound giả; `recordInbound` chỉ từ
   sự kiện thật, dedupe messageID; regression sync CRM không mở lại done.
2. Campaign: enqueue = item unknown chờ đối soát, không báo sent;
   `finalizeJob` aggregate unknown>failed>succeeded; không inbox outbound giả.
3. Authorization: `AuthorizationPolicy` từ flags/preview/consent/account;
   chưa preview thì start bị chặn (test).
4. Task: refresh read-only, recovery không chạy khi refresh; pause running
   thật; resume qua startJob re-authorize.
5. Flags: mọi side effect gate moduleEnabled; kill switch dừng campaign
   worker, hủy AI, xóa token/key fields.
6. Lifecycle: purge/prepareLogout có sẵn; tích hợp logout native chưa có
   call site an toàn đã xác minh — còn lại, không giả lập.

## Automation/Bot/Content
- Coordinator foreground subscribe `account.stateManager.notificationMessages`,
  gate flag tại event, inbox thật, rule reply enqueue, log skip/reply.
  Giới hạn: nguồn này là notification messages, chưa chứng minh bao phủ
  mọi tin đến; cần device QA. NSE giữ tắt.
- Bot token Keychain theo account, webhook secret hiện cho owner, receiver
  mẫu `cloud-bot/worker.js` verify secret + dedupe + takeover.
- Media copy vào Application Support SGToolsMedia-v1; StoryPlanStore lưu
  privacy/duration/media; publish nhiều destination; AI task selector 10 task.

## Còn lại thật
Logout native hook, CRM mapping UI, group admin rights/join list, album/poll
publish, story upload native, proxy edit/delete UI, dashboard điều hướng
tách màn hình, device QA. Workflow YAML hoàn chỉnh:
`docs/business-suite/build-ipa-full.yml` (owner thay
`.github/workflows/build-ipa.yml` một lần vì integration 403).

## Audit lần 4 bổ sung
- `git grep` engine: không có public logout/account-removal hay join-request
  list API trong TelegramEngine; logout hook và join list giữ Implementation
  pending, không đoán API.
- Cloud worker: xử lý business_connection (không tự reply), business_message.

## Independent audit checkpoint (parent 82c3543)
- Added bounded, account-scoped durable event claims in the AutomationStore snapshot, fail closed before enqueue, 5-minute freshness window and clock rollback guard. No automatic resend after uncertain completion. Rule decode handles older schemas and disables unscoped rules. Native UI now requires an explicitly linked CRM peer with current purpose `reply` consent and selects only one deterministic, scoped scripted keyword action for active foreground human text. Other triggers/AI modes are implementation pending rather than pretending to work; notification source coverage and native compile/QA remain pending.
- Local Linux: compiled the exact AutomationDeliveryClaims.swift blob 310ed8261ee95836b7e77be996f4b1a8a5f5a7c3 with swiftc -warnings-as-errors and ran 9 assertions (pass). Added 3 XCTest cases; full suite and native UI not run here (container DNS cannot clone GitHub). No Actions. Main unchanged. Remaining: full integration tests, native send outcome/restriction handling, lifecycle/purge and manual takeover, complete rule editor/AI, other requirement gaps, workflow owner install.

## Cập nhật cuối 2026-12-14
HEAD 7d5a76f, 60/60 test. Dashboard module screens, account gate, takeover bền, cancel theo item, CRM backup/mapping, poll/album validation. Còn implementation pending có bằng chứng: coordinator app-level, logout hook (ApplicationContext logoutFromAccount), join request list (không public API), story upload native, cloud hardening. Chưa Actions/IPA/iPhone.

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
