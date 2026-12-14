# Phase 3A — Local CRM foundation (partial)

Parent: f98e4ac79b9b8a79bbd31e04a44218cecf4888c3. Branch: upgrade/business-suite. Date: 2026-12-14.

## Source audit and integration map
SGToolsCore/BUILD uses Sources/**/*.swift glob; Package.swift targets Sources and Tests. Add two isolated Foundation-only files and XCTest without modifying native app navigation, Postbox, Phase 1/2 source or workflows. No new dependency. SGBusinessToolsController currently exposes task summary/accounts/proxy only; CRM is not wired into it yet. The next subphase must verify native navigation, account lifecycle and exact peer API before enabling CRM.

## Implemented
- CRMCustomer, CRMStage, CRMConsent (purpose-scoped, evidence, expiration), names/username/phone/source, labels, notes, follow-up timestamp, optional peer identifier, created/updated dates, optimistic revision.
- CRMStore: single-process, account-specific bounded version-1 JSON snapshots, CRUD/search/stage/label filtering, atomic batch write, unique UUID/peer within account, stale revision guard, fail closed on corruption or unknown version. Phone/username only duplicate suggestions, no automatic merge. Use a dedicated directory (not shared with other app files); iOS requests complete file protection and backup exclusion. This is an intermediate repository implementation, not the planned indexed/transactional SQL database or application-level encryption. No production data yet; verify protection, migration, retention, async execution and logout before UI activation.
- CRMCSV: UTF-8/BOM/quoted fields/CRLF and multiline notes; fixed header name, username, phone, notes (name required), preview valid records and duplicate/invalid record numbers (not physical lines), 2 MiB bound, formula-prefix mitigation on export. No automatic insert or consent grant. Export is partial (contact fields only), not backup/restore or lossless round-trip. Revalidate current account/duplicates at confirmation; use explicit user review. Spreadsheet applications differ in formula handling; native UX must warn before opening exported files.

## Evidence
Swift 6.2.1 Linux, isolated SwiftPM harness with exact manifest and new CRM source/test files: swift test -Xswiftc -warnings-as-errors, 6 XCTest passed, 0 failures. Cases CRUD/search/isolation/revision; batch atomicity/unique peer; corruption/future version preservation; purpose consent and expiry; CSV quotes/dedup/invalid rows; invalid CSV/size/formula export. Existing 11 tests were reported passing in Phase 2 but were not rerun in this isolated harness. Native iOS code path not typechecked. No Actions. Tested blob IDs: CRMStore.swift fa22f1292e990ec0cbe06c48a120e531659a71ab; CRMCSV.swift 620fd4234264fd8561a6e61bcf3afaaa8e91b76e; CRMTests.swift 7525c8e3f4e7d200d08dc689f7cb7c616786f41b.

## Remaining Phase 3 gates
CRM-01 partial: native VI/EN screens, consent UI, label management, history, follow-up notifications, paging, explicit merge, correct-account chat links, data protection, lifecycle and migration. CRM-02 partial: native Files preview/confirm/export, mapping, TXT/vCard/XLSX, full backup/restore, robust streaming and import race handling. INB-01 not started. No actual Telegram calls, no background or messages. Complete T05 and regression tests; T13/T15/T16 native gates remain pending. Phase 2 deferred register remains intact. Do not mark Phase 3 complete.
