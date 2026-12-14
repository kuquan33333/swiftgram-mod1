# Phase 10 — Một lượt Actions tổng + checklist iPhone

## Chạy Actions (đúng một lượt)
1. GitHub repo `kuquan33333/swiftgram-mod1` → Actions → **Build Modded IPA** → Run workflow.
2. Branch: `upgrade/business-suite`. Configuration: `debug_arm64` cho QA đầu tiên
   (hoặc `release_arm64` nếu muốn bản gần phát hành).
3. Workflow cần secrets `TELEGRAM_API_ID`/`TELEGRAM_API_HASH` đã có trong repo;
   bước đầu tiên sẽ báo lỗi rõ nếu thiếu.
4. Không tạo tag (tag sẽ tạo release). Artifact IPA nằm trong run.
5. Nếu fail: gửi link run/log cho Muse phân tích và sửa trên
   `upgrade/business-suite`; không tự chạy lượt thứ hai khi chưa thống nhất.

Lưu ý: workflow chính thức đã có core preflight và native test target. Actions #2 đạt 80/80 core, nhưng thiếu cả hai Secrets nên native chưa chạy.

## Checklist iPhone thật
- [ ] Cài IPA cạnh Telegram/Swiftgram, mở app, đăng nhập QR/phone chính thức.
- [ ] Tab Tools hiện, bật/tắt feature flag, kill switch không phá tab cũ.
- [ ] Chats/Contacts/Calls/News/Settings hoạt động như trước.
- [ ] Chuyển tài khoản: dữ liệu CRM/task/automation tách theo account.
- [ ] CRM: thêm/sửa/xóa khách, import CSV/TXT/vCard/XLSX qua Files, export share.
- [ ] Proxy: import bulk, preview che secret, lưu vào danh sách chung, test TCP,
      bật proxy native và kiểm tra kết nối thật SOCKS5/MTProto.
- [ ] Group: kiểm tra link công khai, danh sách kênh quản lý.
- [ ] AI: nhập key (Keychain), tạo draft, lưu draft; tắt app mở lại key còn.
- [ ] Publish: đăng text lên kênh/nhóm thử nghiệm có quyền.
- [ ] Task Center: refresh, trạng thái unknown không tự retry.
- [ ] Automation: tạo welcome rule (tắt), bật thử foreground, emergency stop.
- [ ] Push/NSE: nhận thông báo bình thường, force-quit rồi nhận push.
- [ ] Dark/light, Dynamic Type lớn, VoiceOver, VI/EN.
- [ ] Đăng xuất một tài khoản: dữ liệu Business Suite của account đó được xử lý
      đúng, tài khoản khác không ảnh hưởng.

## Chưa release-ready cho đến khi
Actions build pass + checklist trên đạt + worker campaign/automation nối event
native + UI consent/merge/inbox/group-admin/story hoàn thiện + rà licensing.

## Patch workflow cần áp dụng trước khi chạy
Integration hiện tại bị GitHub từ chối sửa `.github/workflows/build-ipa.yml`
(403 Resource not accessible by integration). Trước lượt Actions tổng, cần
thêm bước test vào workflow (owner sửa trực tiếp trên GitHub hoặc cấp quyền
workflows cho integration):

```yaml
      - name: Run Business Suite tests
        run: |
          set -o pipefail
          cd /Users/Shared/telegram-ios
          python3 -u build-system/Make/Make.py \
            --bazelUserRoot="/private/var/tmp/_bazel_containerhost" \
            test \
            --configurationPath="build-system/ci-configuration.json" \
            --codesigningInformationPath=build-system/fake-codesigning \
            --target="//Swiftgram/SGToolsCore:SGToolsCoreTests" 2>&1 | tee test.log | tail -200
```
Đặt bước này ngay trước bước Build, và thêm upload-artifact cho test.log/build.log với `if: always()`.

## Actual GitHub Actions evidence — 2026-12-14
- Manual run #2 https://github.com/kuquan33333/swiftgram-mod1/actions/runs/49289879124, source checkpoint 69af400 (application/core source from e340c15). macOS preflight PASSED: 80 XCTest executed, 0 failures, Swift warnings-as-errors; four UI source files syntax parsed (not native typecheck); 328 unique localization keys per EN/VI, 184 direct calls checked.
- Overall run FAILED after preflight: BOTH TELEGRAM_API_ID and TELEGRAM_API_HASH were unavailable. Native XCTest, iOS build and IPA collection were skipped. Optional log artifact upload also FAILED: GitHub artifact storage quota exceeded. Live job log was retrieved and used for this evidence; no artifact deletion, purchase, or secret changes performed.
- Workflow updated at 7e23af8: manual workflow_dispatch only; modes core_only (no Telegram credentials or artifacts), native_tests (requires Telegram credentials; no IPA build), test_and_build (full native tests and IPA, default). Optional log artifact errors no longer fail an otherwise successful job; IPA upload still required in full mode. Cache save only after restore step, optional. Log retention 1 day, IPA retention 3 days. No automatic rerun or release.
- No application code changed in this CI correction; actual evidence supports core preflight only, not native verification or 95% release readiness. Next gate: user supplies own application secrets via repository settings, frees artifact quota before IPA output, manually dispatches latest branch with native_tests or test_and_build. Connector cannot dispatch a new run. Re-running an old job uses its old SHA.
