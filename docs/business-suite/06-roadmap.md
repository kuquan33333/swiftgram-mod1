# 06 — Lộ trình thực hiện và phase gates

Mọi phase: đọc code target tại HEAD -> ghi integration map -> implement small cohesive changes -> local tests/review -> update 08-status -> commit branch. Không chạy Actions giữa phase, không đổi main, không tag. Nếu test cần macOS/iOS, ghi deferred theo test ID và lệnh/thiết bị; không ghi pass. Chỉ triển khai tính năng đạt quyền/khả năng, không placeholder báo hoàn thành.

| Phase | Deliverables | Gate |
|---|---|---|
| 0 | baseline audit, branch, docs, backlog | Main unchanged, docs-only commit, no CI |
| 1 | SGToolsCore + flags + storage contract + task state machine + native tools tab, localization | Swift Linux tests for policy/state, navigation audit; deferred device tab QA |
| 2 | Account manager, authorized backup import/compat research, proxy manager, security storage | parser fixture, keychain boundary mocks, no secrets, account scope; format unsupported clearly |
| 3 | CRM CRUD/labels/notes/consent/inbox basics, import/export formats, chat entry | tests validation, migration, dedupe, delete/export, invalid files; verify XLSX library before dependency |
| 4 | Group Manager, public search/link, aggregate stats, permissions, opt-in invite and join requests | mock permission/opt-in/negative paths, no harvesting; deferred native API |
| 5 | AI provider + Content Studio, draft/media/template, preview, localization | mocked provider/timeout/consent; native media format deferred |
| 6 | Multi-target authorized posts, forward, schedule, Story Studio, edit/delete/report | capability, privacy, receipt/unknown, duplicate and cancel tests; native Story and scheduling deferred |
| 7 | CRM campaigns + complete task center, inbox multi-account, reports | consent at run, opt-out, account isolation, restrictions halt, unknown no duplicate |
| 8 | Rule engine, local foreground, native Business settings, NSE spike and optional Business Bot design/integration where supported | deterministic rule/loop/handoff, scope/revoke; NSE on-device gate; cloud off by default |
| 9 | Security/performance/regression audit, accessibility, error UX, docs, reconcile all requirement IDs | no high-risk open errors, code/tests reviewed, fixtures synthetic, no fake functionality |
| 10 | Consolidated native test + IPA build in one manual Actions run on branch; device acceptance afterwards | collect actual logs, no main/tag; if fail, report honestly and fix on branch; additional run only after explicit approval |

## Work sequencing
Foundation before business modules; account scope before CRM/task, permission/consent before external side effects, AI before content/automation, task ledger before multi-target publish/campaign. Build provider adapters only after exact signatures verified. Keep new feature flags off until tested; enable selectively via UI. Preserve existing app behavior when off, including optional news tab.

## Deferred items and blocker policy
Session/TData supported migration may not exist; don't block entire release for unsafe/unsupported format. Per-account proxy depends on engine; show scope. Local automation background and schedule Story may not be possible reliably. Cloud optional; do not deploy external resources or pay AI fees without user decision. Document these as conditional/unsupported until evidenced. Native runner/simulator mismatch must be resolved in final workflow plan, not ignored. If baseline has independent defects, record and do not silently refactor.

## Commit/verification
One logical commit or small series per phase; check branch head/parent lease and main SHA before/after. No force push. Keep status file evidence and exact changed paths, tests and blockers; use direct GitHub commits (or local branch if available). Never write source code to main. No tags, PR auto-merge or workflow dispatch before final gate.
