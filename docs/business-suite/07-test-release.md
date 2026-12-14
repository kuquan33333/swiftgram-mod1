# 07 — Kiểm thử và phát hành một lượt Actions

## Environment confirmed 2026-12-14
Linux x86_64, Swift 6.2.1, Python 3.13.5, Git 2.47.3, Node 22.16, PyYAML available. No xcodebuild/xcrun/Bazel on current PATH; no UIKit, iOS SDK/simulator, macOS runner or physical iPhone access. GitHub connector reads/writes branch; workflow dispatch capability not established. Phase 0 did not build or execute project tests. No personal production accounts used.

## Local test strategy during every phase
- Extract pure Foundation logic into testable core; run swift test via small SwiftPM harness matching shared source, not a second production implementation; explicit test targets, no UIKit stubs masquerading as native.
- Swift parser/typecheck only for compatible files; clearly distinguish syntax check from compiling linked app.
- Python checks for docs, fixtures, schema/data migrations and manifests, secret scan, path/BUILD deps static analysis; no secrets needed.
- Test case IDs, commands, exit code, counts, expected/actual; attach sanitized logs or record in 08. Regression fixes get tests. Any mocked transport test is not a live Telegram test.
- No live sending/inviting/AI billable requests in automated tests; deterministic fake transport with rights/errors, synthetic contacts/media.

## Matrix (initial status: pending)
| ID | Cases | Environment |
|---|---|---|
| T01 | feature off, core models, consent unknown/revoked, account scope, cross-account rejected | Linux Swift |
| T02 | state transitions, interruption, restart, duplicate event, cancellation, unknown remote result | Linux Swift |
| T03 | import CSV multiline/BOM/quoted, TXT, vCard, XLSX, malformed, huge, archive traversal/bomb, formula injection, no automatic sync | Linux where parser portable; Files picker iOS |
| T04 | backup native validation/unsupported formats, key redaction, proxy parser/scope/errors, no auth bypass | Linux fixtures + iOS Keychain |
| T05 | CRM CRUD, merge/dedupe, migrations, retention/export, opt-out, wrong account | Linux/storage where portable + native |
| T06 | group permissions, stats pagination, consent invites, link/join requests, reject unauthorized | Linux mock + native Telegram test account |
| T07 | rich text, media validation, draft, target permissions, content protected, scheduling DST, receipt/retry | Linux mock + iOS |
| T08 | story eligible/ineligible, privacy, upload cancel, multiple owned destinations, limits | Linux mock + iOS |
| T09 | campaign opt-in recheck, revoke mid-job, stop restrictions, error counts, analytics no fabricated read | Linux mock + iOS |
| T10 | automation priority, no bot/outgoing loop, takeover, quiet hours, duplicate push/webhook, expired event, key unavailable | Linux mock + iOS |
| T11 | AI opt-in, data minimization, timeout/cancel, prompt injection, provider errors, budget, no auto-send default | Linux mocked |
| T12 | bot webhook validation, rights/revoked, replay, dedupe, no session upload | Local mock; optional cloud integration only if configured |
| T13 | root tabs including hidden News/Calls/Contacts, account switch, restore settings, deeplinks, landscape/iPad, dark/VI/EN, VoiceOver | iOS Simulator/device |
| T14 | NotificationService existing recipient tests, normal push with flag off/on, locked/force quit/muted, multiple accounts, low power, expiry/DB busy, signing/app group | iOS real device/APNs for full matrix |
| T15 | auth QR/phone/2FA, logout, messaging/media, calls, search, native story, settings and existing mod regression | iOS test account/device |
| T16 | full Bazel/IPA, entitlements/signature inspection, install/run, app startup/memory, secure artifacts | macOS runner + signed device |

## Final Actions gate
At Phase 9 exit: no unexplained failing local test, review scope and diff vs baseline, native backlog complete with explicit expected results, known baseline suite issue verified. Existing build workflow is manual/tag and builds IPA, **does not by itself run all native tests**. Before final dispatch, on branch only, add or adapt a single manually dispatched consolidated workflow with supported macOS runner/Xcode, targeted Make.py test invocations (avoid dangling default Tests/AllTests until resolved), regression targets and release_arm64 build; collect logs even on failure, upload sanitized report/IPA only, no release/tag. Check exact commands against CLAUDE.md/Make.py and actual available simulator. Preserve base workflow behavior on main; no cost or external deployment without authorization. Final user request authorizes one consolidated Actions execution, but if dispatch tool unavailable give exact branch/workflow manual steps; do not pretend run occurred.

If build/test fails, mark fail, record log and fixes needed. One run cannot guarantee all issues; do not silently trigger second run. iPhone physical install, real APNs/sideload entitlement, locked/force-quit behavior and Telegram live permissions cannot be proven solely by runner. Mark native device gate pending until observed. Never claim release ready solely because IPA compiled.
