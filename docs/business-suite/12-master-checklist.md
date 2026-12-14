# Master checklist — cập nhật 2026-12-14 (audit lần 4)

Main `ba70f1b1` nguyên. Test Linux 51/51. Chưa Actions/IPA/iPhone.
Trạng thái: Implemented / Implementation pending / Native QA pending / Unsupported.

| ID | UI | Logic/Storage | Execution | Test | Trạng thái |
|---|---|---|---|---|---|
| ACC-01 | account list/label/group/search | AccountMetaStore | switch native, purge | unit | Implemented, logout hook pending |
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
| JOB-01 | task pause/cancel/retry/export | ToolsLedger | worker | regression | Implemented |
| ANL-01 | analytics CSV | AnalyticsSummary | ledger thật | unit | Implemented |
| SEC-01 | flags/kill/purge | LifecycleCore | gate mọi side effect | regression | Implemented |
