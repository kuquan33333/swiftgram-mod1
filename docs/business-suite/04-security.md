# 04 — Tài khoản, proxy, consent, bảo mật

## Account manager & import
Native login/QR and current restore path remain authoritative. Inspect SGKeychainBackupManager call sites, archive format, access groups, AccountManager lifecycle, logout and signing first. Preview authorized native backup batch in isolated parser, validate format/version/size, reject corrupted/foreign entries, confirm per account, dedupe by verified identity, transactional rollback on failure. Never print or upload auth material. Session/TData are format compatibility research only: inventory metadata/official migration options without extracting transferable auth keys, bypassing passcodes/2FA, or accepting bought/stolen sessions. If no supported safe migration, provide QR/phone reauthentication and clearly mark unsupported. Test synthetic/mocked archives, never real customer credentials in fixtures.

## Proxy
Support configured SOCKS5/MTProto through native engine, strict parser for allowed schemes/ports, validate TXT/CSV, redact secrets, keychain storage. Connectivity test only user-selected endpoint; no external IP geolocation service by default; display latency measurement source. Determine global vs per-account from actual engine, no false claim of isolated proxies. Proxy is connectivity/privacy, NOT anti-ban. No proxy rotation/account cycling to evade Telegram limits.

## Data & permissions
- Data minimization; local CRM not device contacts unless explicitly requested; consent separate per account/purpose, opt-out enforced at execution. Unknown consent cannot enter promotional send.
- Group admin rights do not automatically grant permission to export all individuals. Aggregate analytics, explicit opt-in contact capture; no hidden fields, no scraped prospect datasets.
- Files untrusted: security-scoped access, path traversal, archive/symlink/bomb limits, file type sniff, CSV formula safety, no macros, no network while parsing, no auto-sending from imports.
- iOS Data Protection + Keychain; choose accessibility by threat model; do not weaken existing WhenUnlocked merely to make extension work. If locked/keys unavailable, skip/defer. App Group minimal shared data, authenticated writes, schema migration, revoke on logout.
- Cloud optional: bot token only as server secret, no native session/TData/proxy password upload; verify webhook secret, validate bot business connection and permitted chat; no third-party data sharing without consent.
- AI: provider opt-in per account, minimal approved input, no protected/deleted/secret chat content, no bulk scraping/training; review Telegram API/content licensing and provider policies, disable if not permitted; secrets never embedded in repo or log. Treat received text as untrusted data, no tool calls from AI instructions; human takeover.

## Incident controls
Master kill switch and per-account disable; immediately stop queue, detach bot/revoke keys, invalidate pending consent snapshot. On unauthorized/expired/restricted state mark blocked, notify user, require official reauth/appeal. Logs redacted; export/delete rights; threat model review before cloud or release. Repo is public: no API keys, phones, session files, real datasets or production logs in commits/artifacts; use synthetic fixtures only.

## Distribution
README notes GPL and API compliance risks. Preserve licensing/attribution; audit current mod behavior independently; no new bypass of paid features, content restrictions, disappearing data or ads. Do not market anti-ban or promise official affiliation. Any release of Business Suite requires a separate compliance review; no silent rewrite of baseline mods in this branch.
