# Phase 3B — CRM import commit safety (partial)

Parent: ac8403e52d66d9f6cddf1d34ecae4f274122e0ca. Branch: upgrade/business-suite. Date: 2026-12-14.

## Implemented
- CRMStore.insertImported checks a reviewed CSV batch under the same process lock as load and atomic save. Rechecks account, revision, source, consent, peer identity and duplicates against the current persisted snapshot and earlier entries in the batch. A conflict rejects the whole batch; no automatic merge or permission grant.
- No schema change, dependency, Telegram request or workflow change. Still a single-process repository. The caller must explicitly review candidates, ensure current-account permission, and request confirmation; this method alone does not enforce UI confirmation.

## Evidence
Swift 6.2.1 Linux isolated harness with existing CRMStore and new CRMImportTests: swift test -Xswiftc -warnings-as-errors, 3 XCTest, 0 failures. Verified original CRMStore blob against Phase 3A. Tests cover duplicate introduced after preview, atomic rejection, internal duplicates, cross-account batch, consent/peer attachment. Tested new blobs: CRMStore.swift acc3d50b5685faaae3137227a88789b3eb42c8da; CRMImportTests.swift 47c2c29205c9243605a5ac5395e6bb9439297eb6. Previous 17 tests not rerun in this isolated harness. Native iOS build not run.

## Next
Native CRM entry, list/search/edit/delete and reviewed CSV picker; test account lifecycle, storage protection, and chat routing. XLSX/TXT/vCard, export UI, merge and INB-01 remain pending. No Actions, main untouched.
