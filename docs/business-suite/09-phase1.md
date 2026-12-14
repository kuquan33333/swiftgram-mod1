# Phase 1 — Foundation implementation

Parent: 6c36dc777b5822ea2406ec76c44dd4647a11c044. Branch: upgrade/business-suite. Date: 2026-12-14.

## Implemented
- SGToolsCore: Foundation-only Swift library (Bazel BUILD + SwiftPM harness using same source); typed permission gate, account scope, explicit consent for reply/invitation/campaign, state transitions and local schedule validation.
- ToolsLedger: versioned account-separated JSON metadata, UUID dedupe, atomic writes, process-wide NSLock; no credentials, contact information, message content or actual Telegram network operations. Missing file returns empty; corrupted or incompatible snapshot fails without overwrite. iOS complete file protection requested; native behavior unverified. Maximum 10000 jobs per account. This is a narrow ledger, NOT the CRM database or multi-process scheduler.
- Explicit unknown state after interruption, no automatic restart from unknown. Caller must establish remote outcome before acknowledge/reconcile; actual receipt storage and transport reconciliation remain future work. Recovery API implemented and exercised in tests; not wired to lifecycle because no worker exists.
- Tools screen integrated into existing TelegramUI module (avoids another UI dependency now). Actual read-only ledger counts, refresh/error/disabled state, async disk reads, account record ID, theme/localization VI/EN. No fictitious data or inactive marketing buttons.
- Settings > Swiftgram > Tabs > Business Tools switch, false by default; existing restart pattern. Root creates controller only when enabled; inserts before Settings in both setup and updates, preserving News/Contacts/Calls/Chats and existing identity fallback. No background engine, push hook, app group or native API changes.
- All business actions remain unavailable until their phases. Off does not create the tools controller or access ledger. No cross-account data access, no real sends.

## Evidence
Local Linux Swift 6.2.1, command: cd Swiftgram/SGToolsCore && swift test --scratch-path /tmp/sgtools-phase1-build
6 XCTest cases passed, 0 failures, exit 0: policy denials; start authorization; schedule/pause/resume; cancel/unknown; persistence/isolation/recovery; corrupt snapshot preservation. This is the T01/T02 subset, not full native test matrix.
UI file: swiftc -frontend -parse submodules/TelegramUI/Sources/SGBusinessToolsController.swift passed (syntax only). Existing integration edits applied by exact unique anchors on parent; no full local checkout because DNS access to GitHub is unavailable in container. Connector used for remote writes. Native type-check, dependency resolution and signing unverified.
Expected tested blob IDs (Git SHA-1): ToolsCore.swift bcf841d31cbae939424397df24bd1c7f42ba2cac; ToolsCoreTests.swift bec6c33f344a00962b1ae93900a9739cb985ab46; Package.swift 595eb4a4dbc029c031e7146e99d44ef773f30433; UI syntax-only blob 61da527e0b7dca30c9962cd82fbf8a2c403fab6e. Verify after commit.

## Deferred gates
- T13: native root/tab count/layout, dynamic font, iPad, VI/EN, theme, settings restart, account switching, restore/deeplinks, hidden tab and News combinations; no regression when flag off. Add XCUITest in final consolidated suite. Check SF Symbol sizing and native theme/layout API signatures in native build.
- T15/T16: full Bazel build/link, native app launch and existing functionality. No Actions dispatch before final phase.
- Storage: add durable remote receipt/idempotency contract, per-job target/purpose/consent identity, file-size bounds and stronger migration/retention before accepting real jobs; enforce data-protection/backup policy and process-safe DB for CRM/NSE before storing sensitive data. No actual scheduler or CRM data yet.
- Phase 2: audit native account/proxy adapters and authorized backups, then implement supported capabilities; do not make claims about unsupported formats.

Requirement coverage: partial JOB-01, SEC-01, UI foundation; all other requirement IDs pending. No app version bump, no tag, no main changes. Phase 1 local foundation implemented, native acceptance explicitly deferred.
