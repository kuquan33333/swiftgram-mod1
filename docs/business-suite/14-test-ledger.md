# 14 — Test ledger (chỉ ghi kết quả chạy thật)

Môi trường tiếp quản: Linux x86_64 (Ubuntu 24.04), Swift 6.2.1 chính thức, không Xcode/Bazel/iOS SDK/simulator/iPhone.
Parse syntax ≠ typecheck ≠ native build. Mock/fixture ≠ live Telegram.

| Ngày | Hạng mục | Lệnh | Kết quả |
|---|---|---|---|
| 2026-12-14 | Xác minh HEAD/main | `git ls-remote https://github.com/kuquan33333/swiftgram-mod1.git HEAD refs/heads/main refs/heads/upgrade/business-suite` | main `ba70f1b1…`, upgrade `48692a88…`, khớp bàn giao; exit 0 |
| 2026-12-14 | Regression SGToolsCore tại HEAD (toàn bộ, lần đầu chạy chung) | `cd Swiftgram/SGToolsCore && swift test -Xswiftc -warnings-as-errors --scratch-path /tmp/sgtools-head-build` | **20/20 pass, 0 fail, exit 0** (ToolsCore 6, AccountTools 5, CRM 6, CRMImport 3) |
| 2026-12-14 | Syntax UI | `swiftc -frontend -parse submodules/TelegramUI/Sources/SGBusinessToolsController.swift` và `SGCRMPanel.swift` | Cả hai parse OK, exit 0 (syntax only) |

## Lịch sử trước tiếp quản (theo docs phase, chưa chạy lại từng phần riêng)

- Phase 1: 6/6 XCTest Linux; UI parse only.
- Phase 2: 11/11 XCTest Linux (5 mới + 6 regression); UI parse only.
- Phase 3A: 6/6 isolated; 3B: 3/3 isolated; 3C: parse only. Các số này nay đã được bao phủ bởi regression chung 20/20 ở trên.

## Deferred native (chưa chạy, không ghi pass)

- T13 root tab/iPad/dark/VI-EN/VoiceOver/account switch/deeplink: simulator/iPhone.
- T14 push/NSE/force quit/lock/App Group/Keychain sideload: iPhone thật + APNs.
- T15 auth QR/phone/2FA, messaging/media/calls/search/story/settings regression: test account + thiết bị.
- T16 Bazel/IPA/entitlements/install/startup/memory: macOS runner (Phase 10, một lượt Actions).
- T04/T06–T12 phần live Telegram/AI/cloud: chỉ chạy khi có test account/quyền và được phê duyệt chi phí nếu có.

## Quy tắc ghi ledger

Mỗi checkpoint ghi: ngày, phase/requirement, commit cha, lệnh nguyên văn, exit code, pass/fail, phạm vi, deferred còn lại. Test fail ghi nguyên nhân và cách sửa, không xóa dòng fail.
| 2026-12-14 | Phase 1 nền: flags/kill switch, JobItem/idempotency/receipt, migration v1→v2, bound 8 MiB, retry, retention, purge | `swift test -Xswiftc -warnings-as-errors --scratch-path /tmp/sgtools-build` | **25/25 pass, 0 fail, exit 0** (5 test mới FoundationTests + 20 regression) |
| 2026-12-14 | Phase 2 bulk proxy + account meta core | `swift test -Xswiftc -warnings-as-errors` | **28/28 pass, 0 fail, exit 0** (3 test mới ProxyBulkTests) |
| 2026-12-14 | Syntax UI bulk proxy | `swiftc -frontend -parse SGBusinessToolsController.swift` | Parse OK (syntax only) |
| 2026-12-14 | Syntax UI account search/meta + proxy TCP test | `swiftc -frontend -parse SGBusinessToolsController.swift` | Parse OK (syntax only, chưa chạy iOS) |
| 2026-12-14 | Phase 3 CRM import/merge/backup/inbox core | `swift test -Xswiftc -warnings-as-errors` | **33/33 pass, 0 fail, exit 0** (2 fail trung gian đã sửa: cell CSV dài, hàng XLSX thiếu cột) |
| 2026-12-14 | Syntax UI import/export CRM | `swiftc -frontend -parse SGBusinessToolsController.swift` | Parse OK (syntax only) |
| 2026-12-14 | Phase 4 Group core + UI link/managed | `swift test -Xswiftc -warnings-as-errors`; parse UI | **36/36 pass, exit 0**; parse OK |
| 2026-12-14 | Phase 5 AI/Content core + UI draft | `swift test -Xswiftc -warnings-as-errors`; parse UI | **38/38 pass, exit 0**; parse OK |
| 2026-12-14 | Phase 6 Publish/Story core + UI post | `swift test -Xswiftc -warnings-as-errors`; parse UI | **40/40 pass, exit 0**; parse OK |
| 2026-12-14 | Phase 7 Campaign/Task/Analytics | `swift test -Xswiftc -warnings-as-errors`; parse UI | **41/41 pass, exit 0**; parse OK |
| 2026-12-14 | Phase 8 Automation/Bot core + NSE audit | `swift test -Xswiftc -warnings-as-errors`; parse UI | **43/43 pass, exit 0**; parse OK |
| 2026-12-14 | Flags/lifecycle integration | `swift test -Xswiftc -warnings-as-errors`; parse UI | **45/45 pass, exit 0**; parse OK |
| 2026-12-14 | Tích hợp sâu flags/CRM/inbox/group/content/story/campaign/bot/backup | `swift test -Xswiftc -warnings-as-errors`; parse UI | **47/47 pass, exit 0**; parse OK |
| 2026-12-14 | P0 regression + automation/bot/content | `swift test -Xswiftc -warnings-as-errors`; parse UI | **50/50 pass**; parse OK |
| 2026-12-14 | audit 4 regression | swift test warnings-as-errors | **51/51 pass** |

| 2026-12-14 | Independent audit: AutomationDeliveryClaims isolated exact source blob | `swiftc -warnings-as-errors AutomationDeliveryClaims.swift main.swift` + executable | 9 assertions pass; 3 added XCTest cases and full suite pending; no iOS parse/build |
| 2026-12-14 | tiếp quản d05b17f | swift test warnings-as-errors | **54/54 pass** |
| 2026-12-14 | cancel hai giai đoạn + takeover | swift test warnings-as-errors | **55/55**, rồi **57/57 pass** |
| 2026-12-14 | dashboard/gate/poll | swift test warnings-as-errors | **59/59 pass** |

| 2026-12-14 | Technical Lead after a54d7a1 | CRMRestoreReviewTests (2 new XCTest cases) | Added, NOT RUN; parent 60/60 reported by Muse. No native build. |

| 2026-12-14 | AccountMediaLibrary exact source blob 49933ff | swiftc -warnings-as-errors AccountMediaLibrary.swift main.swift; execute | 10 isolated assertions PASS; added 2 XCTest cases not run in full suite |

| 2026-12-14 | Technical Lead after ade2c11 | CRMReviewedLinkTests | One new XCTest added, NOT RUN; native UI not typechecked |

| 2026-12-14 | Technical Lead account quiescence | 2 new XCTest cases, NOT RUN | Native integration not typechecked |

| 2026-12-14 | Technical Lead local Content Studio | ContentReviewTests (2 XCTest) | Added, NOT RUN; native UI not typechecked |

| 2026-12-14 | Native Story handoff | AccountContext interface + TelegramRootController call path reviewed | Native typecheck/build/device QA NOT RUN |

| 2026-12-14 | PrivateExportFile exact blob e1cfa96 | swiftc -warnings-as-errors PrivateExportFile.swift main.swift; execute | 9/9 isolated checks PASS; 2 new XCTest cases not run in full suite |

| 2026-12-14 | Native group administration handoff | Reviewed InviteLinksUI and rights source; native typecheck/build/device QA NOT RUN |

| 2026-12-14 | Local Story review | StoryReviewTests (1 XCTest) | Added, NOT RUN; native integration untested |

| 2026-12-14 | AIEndpointPolicy exact blob aa80fc3 | swiftc -warnings-as-errors + 17 assertions | PASS 17/17; AIPrivacyTests (2 XCTest) added NOT RUN; native integration pending |

| 2026-12-14 | Account-local storage and independent erase | 2 LifecycleTests added | NOT RUN; native integration pending |

| 2026-12-14 | Metadata integrity / local preflight | 7/7 isolated Swift checks; 3/3 synthetic script checks; 299 EN/VI keys, 177 direct calls | PASS isolated/static; 2 new XCTest not run in full suite |

| 2026-12-14 | Read-only Task Center | 323 unique EN/VI keys, no parity mismatch | Static only; native integration NOT RUN |

| 2026-12-14 | ToolsFlagsStore exact blob 5924045 | swiftc -warnings-as-errors, isolated 17 assertions | PASS 17/17; 2 FeatureStopTests added NOT RUN; native integration NOT RUN |

| 2026-12-14 | GitHub Actions #2, 69af400 | macOS preflight: 80/80 XCTest, syntax parse, 328 EN/VI keys each, 184 direct calls | PASS core; native skipped (both secrets absent), optional artifact quota failure | https://github.com/kuquan33333/swiftgram-mod1/actions/runs/49289879124 |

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

## Codemagic Metal preflight correction — 2026-12-15
- User-supplied build_and_collect_qa_ipa.log: workflow reached IPA build; Bazel analyzed 1,410 packages and 77,636 targets, then five MetalCompile actions failed because Xcode 27.1 lacked Metal Toolchain. No IPA produced. Earlier test steps appear to have completed according to the sequential workflow; exact test counts must be checked in their own logs.
- New ci/ensure-metal-toolchain.sh checks actual iOS Metal compilation and metallib linking with a tiny shader. Only when the check fails, run Apple's xcodebuild -downloadComponent MetalToolchain, clear xcrun cache, and repeat the smoke test. Any failure stops the workflow before core/native/Bazel build. Codemagic runs this after environment validation and saves ci-logs/metal.log. No change to application source, Xcode, SDK minimum, signing, workflow trigger or publication.
- Helper exact blob 18b6e37e8a2123487287e5dbdf3f9228d57d2741: bash -n PASS and four Linux shell tests with mocked xcrun/xcodebuild PASS (already available skips download; missing installs and rechecks; broken after install fails; download failure fails). Real macOS toolchain installation and build not verified. No Codemagic or GitHub Actions run started here.
- Apple reference: https://developer.apple.com/documentation/xcode/downloading-and-installing-additional-xcode-components

## Codemagic TDLib build correction — 2026-12-15
- User build_and_collect_qa_ipa(1).log, build number 3830: Metal shaders compile, Opus builds and installs; Bazel analyzes 77,636 targets, but //third-party/td:td_build fails. sysctl and ccache missing from restricted genrule PATH; make exits 127. Framework link failure is downstream. No IPA produced. Core/native stages were passed in sequential workflow, but individual test counts are not in this log.
- Pinned TDLib e894536b2f46caad93f997448d2daff9431b19dd CMakeLists.txt lines 61–69 uses optional find_program(CCACHE_FOUND ccache), then invokes ccache by name. Explicitly set CCACHE_FOUND:BOOL=OFF in both configure phases. Use /usr/sbin/sysctl with fallback 2 and cap nested parallel jobs at 4; obtain SDK paths using xcrun for device, simulator and macOS. Preserve architectures, minimum OS, dependency revisions, target tde2e and compiler flags. No extra package install, no app logic changes.
- Exact script blob 93e265f3709e1ec8411b09b97186124dae1c2c68: sh -n PASS; four mocked shell cases (device/simulator/macOS/invalid arch) PASS; real Linux CMake test with fake ccache present confirms BOOL OFF prevents discovery, PASS. Actual TDLib native compilation still requires Codemagic. No new CI run triggered, no main changes.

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
