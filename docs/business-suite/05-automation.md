# 05 — Automation, AI và iOS lifecycle

## Execution modes
| Mode | Behavior | Guarantee |
|---|---|---|
| Local foreground | Authorized inbound Telegram event while app active -> evaluate rule -> local reply or AI draft/approved reply -> result | Test actual event source before claiming support |
| Local NSE experimental | Qualifying remote notification can invoke extension, not necessarily launch main app | Best-effort only; default off until verified, never delay/break normal notification |
| Telegram native | Official greeting/away/quick replies configured through supported Business features | Server-side configured behavior independent of app if account supports it |
| Cloud optional | Business bot webhook -> validated rule/AI -> Bot API permitted reply | Independent of phone if service running, subject to API rights, availability/cost |

NSE is for notification modification, not general-purpose guaranteed worker. No guarantee when app force quit, APNs absent, chat muted, device locked, low power, no internet, or extension stripped by sideload. No abuse of VoIP/keepalive or private API to keep app alive. iOS may terminate extension at ~30 seconds (existing code comment); actual remaining budget varies. Do not claim 24/7 local.

## Spike before background implementation
At exact implementation HEAD inspect didReceive, decryption, account record lookup, notification completion/expiration, Postbox locking and account lifecycle; confirm permitted extension-safe event source and send capability using official APIs/test account only. No full AccountContext assumption. Verify actual entitlements/app-group/Keychain behavior with re-signed IPA; if capability not present or sending unsupported, keep auto reply foreground + official Business modes and document. Preserve notification delivery priority; no blocking AI call or DB lock in notification path. Use minimal local rule subset only when safe; if time insufficient, defer/skip, never retry blindly. AI in NSE remains off unless policy, resource/latency and native tests justify it.

## Rule model and evaluation
Trigger types: incoming private customer message, first-contact/welcome, away hours, keyword/exact/contains, follow-up reminder, optional group moderation for owned group; input is account+chat+message ID, kind, timestamp, allowed metadata. Rules have enabled, priority, scope, schedule, allowed recipients, template/version, human handoff policy. Process only inbound non-service/non-outgoing, no bot loops, no self-reply, no cross-account; require eligible chat and explicit purpose. Deterministic highest-priority rule; AI fallback if enabled and permitted. One coordinator per account/mode; durable dedupe on stable event identity across push/foreground/webhook. Explicit consent/privacy gate, cooldown to avoid duplicate replies (not to bypass restrictions), manual takeover, stale event expiry, pause after error or user intervention.

UI: master switch; account selection; script/AI/hybrid; foreground/NSE experimental/native/cloud status; rules editor, preview against sample, schedule timezone, allowed chats, quiet hours, handoff, AI consent/auto-send separate opt-in, log/result/skip reason, manual emergency stop. Defaults automation off, AI draft/manual review on, no unattended cloud deploy.

## AI contract
Provider interface accepts purpose, approved/minimized prompt, selected model, timeout and cancellation; response is text draft only, no authority to send or change config. Validate length/format; no hidden actions or automatic purchases. Treat prompt injection as untrusted, no credentials in prompt. Cost budget, no network retry on cancellation, fallback to safe canned response or manual review. For customer auto-reply, opt-in and policy check; don't send personal chat data to providers unless expressly permitted. Unsupported policies -> manual template only.

## Cloud optional (no mandatory VPS)
Business Bot with official rights only; receive update events, verify webhook authenticity, dedupe by update/message identity, enforce connection permissions and recent-contact limits, handle revoke, enqueue permitted work, log redacted outcome. Telegram Business Bot docs at https://core.telegram.org/api/bots/connected-business-bots and https://core.telegram.org/bots/api. Cloudflare Workers is candidate only; validate queues/storage/plan quotas and AI charges at deployment; no assumption free forever, no user session upload, no external deployment in Phase 0. Mode exclusivity or shared dedupe required; if cannot reconcile across device/cloud, make mode mutually exclusive per account/chat.
