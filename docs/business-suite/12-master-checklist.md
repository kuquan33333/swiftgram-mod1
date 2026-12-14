# Master checklist — cập nhật 2026-12-14 (audit lần 4)

Main `ba70f1b1` nguyên. Test Linux 60/60 (Muse report at parent 1f53cdb; independent native fixes not tested). Chưa Actions/IPA/iPhone.
Trạng thái: Implemented / Implementation pending / Native QA pending / Unsupported.

| ID | UI | Logic/Storage | Execution | Test | Trạng thái |
|---|---|---|---|---|---|
| ACC-01 | account list/label/group/search | AccountMetaStore, account gate | native loggedOut observer stops local controller work | unit prior; native QA pending | Implementation pending: all logout paths and cleanup |
| ACC-02 | backup preview | BackupPreview ZIP | preview only | unit | Implementation pending restore |
| NET-01 | proxy import/test/save | ProxyCore | shared list, TCP test | unit | Implemented global scope |
| CRM-01 | panel consent/follow/history/merge/open chat | CRMStore | native chat | unit | Implemented |
| CRM-02 | mapping/import/export | CSV/TXT/vCard/XLSX/ZIP | Files/share | unit | Implemented |
| INB-01 | sync/status/quick reply | InboxStore dedupe | coordinator inbound | regression | Implemented |
| GRP-01 | check/managed/create/invite/join/members/join-approval | GroupCore | native engine | unit | join list pending |
| GRP-02 | welcome/moderation config | GroupConfigStore | partial | unit | Implementation pending |
| CNT-01 | draft/template/media/calendar | ContentStore, media copy | preview | unit | Implemented |
| CNT-02 | publish multi destination verify group/channel | PublishCore | enqueue, unknown receipt | unit | album/poll pending |
| STY-01 | caption/privacy/duration | StoryPlanStore | eligibility | unit | upload native pending |
| CMP-01 | preview fingerprint/run/stop | CampaignWorker | consent recheck, unknown | regression | Implemented |
| BOT-01 | token Keychain/getMe/webhook/detach | BotAPICore | Bot API | unit | cloud pending hardening |
| AUT-01 | scoped keyword rule + preview | durable event claim, consent, legacy rule migration | one scripted keyword action, foreground candidate | isolated 9 assertions; XCTest/native pending | Implementation pending: lifecycle, other triggers, AI, takeover, full editor, native QA |
| AI-01 | provider/task/key/generate | AIContentCore, Keychain | HTTPS draft | unit | Implemented |
| AUT-02 | cloud receiver mẫu | worker.js | chưa deploy | — | Implementation pending |
| JOB-01 | task pause/cancel/retry/export | two-phase ledger cancellation | worker confirmation and receipt/retry pending | regression prior | Implementation pending |
| ANL-01 | analytics CSV | AnalyticsSummary | ledger thật | unit | Implemented |
| SEC-01 | Security controls, reachable kill switch | flags, account invalidation, account-scoped provider keys | local stop and stale provider callback guard | native QA pending | Implementation pending: all worker/callback coverage, purge |

## Independent audit checkpoint after 1f53cdb
- Native UI static fixes: corrected nonexistent scrollView reference and mixed UILabel/UIView list; module section containers now hide/show as a whole (not separate status labels), dashboard starts with sections hidden, Security includes flags and purge, emergency stop remains visible. This is still one native controller, not separate navigation controllers.
- Local logout observer uses existing account.loggedOut signal (same source used in ApplicationContext); invalidates this controller/account, blocks new gated work, stops observed subscriptions and provider requests, clears transient sensitive UI, and rejects stale provider callbacks by request identity. No change to Telegram authentication or automatic destructive purge. This is partial lifecycle integration: explicit logout/account-removal coverage, app-level ownership, all in-flight work, account cleanup and device QA remain pending.
- AI Keychain identity now account+provider; previous unscoped entry is not automatically copied or removed, owner must re-enter key per account. Bot and AI requests now tracked and canceled locally; no claim of remote revocation.
- Muse reports 60/60 core XCTest at parent; not independently rerun. New native UI changes inspected statically only; no iOS typecheck/build, no Actions. Remaining blockers include Story Premium falsely inferred from channel count, campaign worker cancellation confirmation, native receipts/retry, app-level coordinator, join requests, story upload, native album/poll, backup restore, cloud hardening and full lifecycle cleanup.
