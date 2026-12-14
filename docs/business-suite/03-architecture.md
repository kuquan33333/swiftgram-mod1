# 03 — Kiến trúc, dữ liệu, hợp đồng và task engine

## Module dự kiến (chưa tồn tại)
Giữ Swiftgram/Telegram-iOS và Bazel. Tạo module theo ranh giới phụ thuộc, không nhất thiết một BUILD cho mỗi màn hình:
- SGToolsCore: value types, validation, rule evaluation, state machine, capability/policy; Foundation-only để chạy Swift Linux.
- SGToolsStorage: repository + migration + encrypted sensitive fields, account scope; không chỉnh schema Postbox. Chọn SQLite/API sẵn có sau spike, không thêm lib lớn vô cớ.
- SGToolsTelegramAdapter: bọc TelegramEngine/AccountContext; ánh xạ lỗi/quyền/peer; UI không gọi raw transport. Chưa chốt signature đến khi audit code đúng HEAD.
- SGToolsUI: dashboard, CRM, account/proxy, group, content, story, campaigns, tasks, analytics; UIKit/Display/ItemList/presentation patterns của repo, localization SGStrings.
- SGToolsAutomation: rules, coordinator foreground; shared minimal extension-safe subset; không phụ thuộc UI.
- SGToolsAI: provider, request cancellation, consent, redaction, draft; API secrets outside DB.
- Optional Cloud business-bot service (tách riêng, không bắt buộc build/deploy).

Dependency: UI -> use cases/core -> repository/transport protocols <- adapters. Native TelegramUI là composition root; adapter không import UI; core không import TelegramCore/UIKit. NSE chỉ dùng subset đã kiểm tra extension-safe, không import full UI. Tạo BUILD/deps rõ, kiểm tra cycles.

## Dữ liệu (schema logical v1)
| Entity | Khóa & trường chính |
|---|---|
| AccountRef | accountRecordId stable, peerId optional, display label, capability, enabled; không chứa auth key |
| Customer | UUID, accountRecordId, peerId optional, displayName, normalized phone optional, username, source, status, notesRef, created/updated |
| Consent | customerId, accountRecordId, purpose, status unknown/granted/revoked, evidence/source, timestamp, expiry optional |
| Tag / CustomerTag | account scope, uuid, name/color; unique relationship |
| GroupRef | accountRecordId, peerId, type, permission snapshot, fetchedAt, aggregate metrics |
| Draft / MediaRef | uuid, account scope, content/entity, owned media handle, checksum, rights state |
| Campaign / Recipient | UUID, revision, sender account, frozen target snapshot, purpose/consent ref, job item ref |
| Job / JobItem | UUID, account scope, kind, state, target, revision, scheduledAt UTC, timezone display, idempotency key, attempt, lastError redacted, remote receipt optional |
| AutomationRule | UUID, account scope, enabled, allowed peers/purpose, trigger, conditions, action, schedule, revision |
| AutomationEvent | account+peer+message stable identity, event kind, decision, receipt, processedAt; no raw message by default |
| ProxyProfile | UUID, protocol, host/port, secretRef, lastCheck, scope |
| AIConfig | provider, model, keyRef, scope, permission, limits |
| AuditLog | timestamp, account/job ID, action type, result, redacted metadata |

Unique customer peer within account; phone/username are mutable and only dedupe suggestions, never merge across accounts automatically. DB writes transactional; schema versioned, forward migration tested with fixture, rollback via encrypted backup, not destructive reset. File import streaming bounded, temp cleanup; secrets Keychain, no raw credentials in shared defaults. Record retention/delete/export by scope. Cross-process App Group access only if entitlement and lock/protection verified.

## Task state contract
Draft -> validated -> queued -> running -> succeeded/failed/unknown; queued/running -> paused/cancelRequested; cancelled when confirmed stopped; scheduled separate from actual server acceptance. Partial success aggregates item states. No auto retry of unknown result without reconciliation. Retry transient errors only if idempotency is supported and rights/consent still valid. Flood/account restriction stops relevant work and honors server response; no account/proxy swapping. Cancel prevents subsequent sends; cannot undo remote side effect, offer explicit delete when permitted.

Before every side effect: master flag -> account still active -> capabilities -> permission -> consent/purpose -> content review -> quota/server restriction -> dedupe. Revalidate when resuming, when membership/rights change, after logout. Store stable operation ID before execution, receipt after; avoid promising exactly-once when transport lacks remote idempotency. Use per-account serialization and bounded concurrency for resource protection; no bypassing limits. Jobs persisted, interrupted -> reconcile. UTC timestamps; preview local timezone/DST; differentiate local scheduled pending from confirmed remote schedule.

## Navigation, runtime
Add tab via controller identity in setup/updateRootControllers; preserve optional News and existing selection/deep link; feature flag default off until final QA. Deep link CRM -> chat with explicit account context. Account switch does not mutate active job sender. Local mode no new server; foreground worker starts/stops with lifecycle. Native scheduling when API supports; local queues clearly state next app/runtime window. Cloud mode uses Bot API separate from native session. See 05.

## Performance and observability
Paginate lists, no full chat history copies, bounded import/media cache, cancellation, no synchronous DB on main thread, no long DB transaction around network, avoid NSE locks. Log counts/latency/error category, never full text/phone/key/proxy password; no telemetry upload without opt-in. Measure launch time, memory, scroll, notification latency before release, compare baseline where possible; no invented measurements.
