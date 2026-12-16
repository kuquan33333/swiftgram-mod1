# 10 — Bài học Codemagic từ các dự án trước, áp dụng cho Swiftgram Muse

Mục tiêu: không để build dài 60–180 phút mới chết vì lỗi rẻ có thể bắt trước.
Cổng rẻ nhất là `scripts/swiftgram-muse-preflight.py`: chạy vài giây ở máy dev
trước khi push, và Codemagic chạy lại nó ở bước đầu tiên của workflow.
`--self-test` tạo fixture tạm ngoài repo, cố tình gây từng lớp lỗi và chứng
minh preflight fail đúng; chạy lại mỗi khi sửa preflight.

## Lỗi đã gặp và cách phòng ở dự án này

1. **Thiếu SDKROOT, Xcode hiểu target macOS** (ZolaKit): dự án này dùng
   Bazel/Make.py của Swiftgram, không tạo Xcode project tay. Codemagic kiểm tra
   Xcode đúng bản theo `versions.json` trước build, thiếu là dừng rõ ràng.
2. **Trùng ID file trong project, file mới bị Xcode bỏ qua** (ZolaKit
   ChatViews/ContactsViews): Bazel glob Sources/Tests; preflight kiểm mọi file
   Swift đều nằm trong Sources/Tests và được glob trong BUILD bao phủ, file
   ngoài glob là FAIL ngay.
3. **Module chưa link** (file có trong repo nhưng target không link): preflight
   đối chiếu từng `import` với dep khai trong BUILD của module đó (dep bị
   comment-out không tính), và adapter `SGBusinessApp` phải link đủ module
   Muse, `SGSettingsUI` phải link adapter + UI.
4. **Trùng decoder/khai báo, sai tên trường** (ZolaKit CRM): preflight chặn
   trùng khai báo top-level trong cùng module+target (khác module trùng tên là
   hợp lệ, không chặn oan); test Linux warnings-as-errors trước push. Sai tên
   trường/optional preflight không bắt được — vẫn cần typecheck/test thật.
5. **API iOS 17 trong app iOS 16** (ZolaKit điều hướng): preflight quét pattern
   API iOS 16/17 (NavigationStack, ContentUnavailableView, @Observable…) đối
   chiếu deployment target lấy từ `minimum_os_version` trong BUILD; file có
   availability guard đúng bản thì không báo. Danh sách pattern không đầy đủ —
   dùng API mới vẫn phải tự kiểm availability.
6. **Deployment target thư viện thấp hơn Xcode hỗ trợ, fmt không tương thích
   Xcode mới** (New Phim): không thêm thư viện ngoài/CocoaPods; chỉ
   Foundation/SwiftUI/SQLite hệ thống; ghim Xcode/Bazel theo versions.json,
   máy build không có đúng bản thì fail-fast, và sau `xcode-select` còn verify
   `xcodebuild -version` đúng pin — không lặng lẽ dùng bản khác.
7. **Bóc optional trên trường không optional, private xuyên file** (ZolaKit):
   parse + typecheck logic trên Linux, rà soát optional/private trước push,
   không báo xong chỉ bằng parse. Preflight chỉ cảnh báo heuristic private
   top-level bị file khác nhắc tới, không chặn build và không bắt chắc được.
8. **Build lạnh lâu, submodule thiếu, cache trống**: Codemagic bật cache Bazel,
   copy nguồn rồi cập nhật submodule đệ quy và fail nếu còn submodule chưa
   init (dấu `-` trong `git submodule status`), in phiên bản Xcode ở đầu log.
9. **Build sai nhánh/bản cũ, thiếu file repo gốc**: workflow không khai
   `triggering` (build thủ công từ giao diện Codemagic; `workflow_dispatch`
   là của GitHub, không phải schema Codemagic), bước đầu kiểm `CM_BRANCH` phải là `swiftgram-muse`
   và đủ file repo gốc (`versions.json`, `build_number_offset`,
   `build-system/Make/*`, fake-codesigning) rồi mới chạy preflight; thiếu là
   dừng trong vài giây. Artifact IPA/log khớp đường dẫn Make.py xuất ra và có
   `test -f …/Swiftgram.ipa` fail rõ nếu không ra IPA.
10. **Thiếu/sai secrets**: nhóm env `telegram_api` chứa `TELEGRAM_API_ID` (phải là
    số) và `TELEGRAM_API_HASH`, kiểm tra rỗng/sai dạng ngay đầu build;
    preflight chặn ghi cứng api_id/api_hash và các dạng khoá phổ biến
    (sk-ant-, ghp_, AKIA, private key…) trong code/yaml.
11. **YAML sai mà chỉ lộ khi Codemagic đọc**: preflight parse `codemagic.yaml`
    bằng parser YAML thật (PyYAML) khi máy có sẵn, gồm bắt trùng khoá và tab
    thụt dòng; kiểm workflow/environment/triggering/cache/artifacts/
    max_build_duration. Runner không có PyYAML thì preflight cảnh báo rõ là
    mới kiểm bằng pattern — vì vậy phải chạy preflight ở máy dev trước push.
12. **IPA unsigned/ESign cắt extension**: checklist sau ký kiểm tra
    NotificationService/Share/Widget/App Group/APNs/Keychain, không hứa push
    khi chưa chứng minh.
13. **Comment `//` trong BUILD** (build `e6ff622` chết ~17 giây): Starlark
    chỉ nhận comment `#`. Preflight quét mọi BUILD dưới `Swiftgram/**` +
    overlay `submodules/TelegramUI/**` sau khi bỏ chuỗi (dep `//Swiftgram/...`
    hợp lệ) và comment `#`; thấy `//`/`/*` ngoài chuỗi là FAIL.
14. **Metal Toolchain tách riêng ở Xcode 27** (build `f6da06c`): sau
    `xcode-select` phải `xcodebuild -downloadComponent MetalToolchain` rồi
    verify `xcrun -sdk iphoneos metal --version` fail-fast (cấm `|| true`
    ở bước verify). Preflight kiểm thứ tự chọn Xcode → tải → verify → build.
15. **ccache/sysctl không có trong PATH hẹp của genrule td** (build
    `ecd2404`): shim ở `/usr/local/bin` phải phân loại tham số — `ccache
    --version/-s` không exec thành lệnh, lệnh biên dịch thì passthrough;
    `sysctl hw.ncpu` trả 4, khoá khác chuyển cho `/usr/sbin/sysctl` thật
    (echo 4 cho mọi khoá sẽ sai `hw.memsize`...). Preflight bắt shim mất
    passthrough.
16. **Ghim Xcode dạng float YAML**: `xcode: 27.1` không dấu nháy là số
    thực (27.10 → 27.1). Phải ghim chuỗi `"27.1"` và khớp `versions.json`
    khi file có mặt; verify sau `xcode-select` khớp cả dòng `Xcode 27.1`
    (grep tiền tố khớp oan `Xcode 27.10`). `max_build_duration` giữ
    90–120 (build thật ~55 phút mới qua thư viện nặng, trần 60 giết build
    cuối đoạn). Nếu khai `triggering` push phải giới hạn
    `branch_patterns: swiftgram-muse`.
17. **Cổng kiểm secret tự chết vì `set -u`**: kiểm rỗng bằng `"$VAR"` trần
    khi biến chưa đặt (thiếu env group) sẽ abort `unbound variable` trước
    thông báo hướng dẫn. Mọi cổng kiểm rỗng dùng `${VAR:-}`; preflight cấm
    dạng trần, cấm mọi xtrace (`set -x/-eux/bash -x`), `echo/printf` secret,
    `printenv/env/set` trần, `cat ci-configuration.json`, và cấm xuất
    artifact/cache file chứa `api_hash`.
18. **Slim/inject hậu xử lý IPA**: inject chạy trước slim, chèn cả
    `CFBundleIcons` lẫn `CFBundleIcons~iphone` + `NSFaceIDUsageDescription`,
    verify read-back cả hai khoá; danh sách `ICONS` trong inject phải khớp
    cổng biểu tượng trong `codemagic.yaml`. Slim giữ Share/Notification
    ưu tiên trước danh sách bỏ (Watch/Widget/Broadcast/Siri + locale ngoài
    vi/en/Base), tự verify read-back không mất appex Share/Notification của
    IPA gốc và cảnh báo slim >80 MB; cổng hậu slim trong Codemagic verify
    lại extension + Face ID + biểu tượng trên artifact cuối và in dung
    lượng gốc → slim. `|| true` nuốt lỗi ở các bước trọng yếu đều bị
    preflight cấm; mọi script block phải qua `bash -n` trong preflight.
    Tên appex thật có hậu tố Extension (`WatchExtension`,
    `BroadcastUploadExtension`, `WidgetExtension`): slim phải so
    `drop_ext` bằng chuỗi con sau khi keep-marker Share/Notification
    thắng, so exact/endswith sẽ giữ lại extension định bỏ; locale ngoài
    vi/en/Base trong appex được giữ (vd `Share.appex/ru.lproj`) cũng phải
    bị lọc, không return sớm ở `PlugIns/`. Entry icon có sẵn thiếu
    `CFBundleIconFiles` phải được inject bổ sung từng khoá và verify
    read-back cả khoá đó, không chỉ kiểm tên icon tồn tại.
19. **`sdk_frameworks` chỉ chặn BUILD Business mới** (screenshot Codemagic
    16/12/2026): `swift_library` không có attr `sdk_frameworks` (framework
    SDK đi qua `linkopts = ["-framework", "Tên"]`), nhưng
    `objc_library`/`objc_import` upstream như `submodules/MonotonicTime`
    dùng `sdk_frameworks` hợp lệ. Cổng quét toàn repo flag oan upstream
    và chết preflight trước build — cùng lớp PostboxImportCheck quét quá
    rộng. Preflight nay chỉ quét BUILD module Muse +
    `Swiftgram/SGBusiness*/**`, xét attr theo từng rule (whitelist
    `BUILD_RULE_ATTRS`: Business `swift_library` + `sdk_frameworks` FAIL,
    Business `objc_library` + `sdk_frameworks` PASS, upstream
    MonotonicTime PASS), kèm trùng tên target/dep, `module_name` khớp tên
    module, `linkopts -framework` thành cặp, import xét theo từng target
    (dep TestsLib không che Sources và ngược lại) và cycle dep giữa module
    Muse/SGSettingsUI. Self-test có ca mô phỏng cả ba chiều
    sdk_frameworks + import-che-target + cycle + module_name.

20. **`mapError` trên `NoError` + cache Bazel sai đường** (Codemagic
    16/12/2026): `NoError` là enum rỗng nên closure
    `mapError { (_: NoError) -> ... }` không bao giờ chạy — Swift cảnh
    báo "will never be executed", warnings-as-errors thành lỗi ở
    `SGBusinessIntegration.swift:215`. Nâng `Signal<T, NoError>` lên
    kênh lỗi khác phải chuyển tiếp next/completed qua
    `Signal { subscriber in ... }` + `putNext`/`putCompletion`.
    Cache cũ khai `$HOME/.cache/bazel` (đường Linux) +
    `/private/var/tmp/_bazel_containerhost` (Bazel ≤8, sai user) trong
    khi Bazel 9 macOS để output base ở
    `~/Library/Caches/bazel/_bazel_builder/<hash>` nên cache không bao
    giờ ăn. Không cache output base (symlink/trạng thái server, vượt
    giới hạn Codemagic 3GB cá nhân/10GB team, giữ 14 ngày, chỉ sinh từ
    build thành công đầu tiên): chỉ cache `disk_cache` (cap GC 2G) +
    `repository_cache` (tỉa ≤768MB) ở đường ổn định
    `~/Library/Caches/swiftgram-bazel/…`, cờ `.bazelrc` khớp đúng
    `cache_paths`, log restore/size trước build và `disk cache hit`
    trong tổng kết processes sau build. Preflight chặn cả hai lớp.

## Giới hạn của preflight (không hứa quá)

Preflight là kiểm tra tĩnh bằng pattern trên các module Muse, không thay
typecheck Bazel/Xcode, không bắt chắc: private xuyên file, sai tên
trường/optional, API mới ngoài danh sách, lỗi link native, nội dung submodule
hỏng, hành vi lúc chạy. Path thuộc repo gốc (`versions.json`,
`build-system/…`, dep `//submodules/…`, module Swiftgram gốc) không có trong
staging thì preflight ghi INFO và codemagic.yaml fail-fast lúc build nếu thiếu.

## Cổng kiểm tra trước mỗi lần nhờ build

- `python3 scripts/swiftgram-muse-preflight.py` phải OK, và
  `python3 scripts/swiftgram-muse-preflight.py --self-test` phải OK sau khi sửa preflight.
- Test logic Linux warnings-as-errors phải xanh toàn bộ.
- Parse mọi file Swift mới/sửa, gồm SwiftUI/controller không typecheck được trên Linux.
- Đọc lại diff: optional, private xuyên file, tên trường, trùng khai báo, API theo phiên bản iOS.
- Push một commit rõ ràng, ghi commit để build đúng bản; chọn đúng nhánh
  `swiftgram-muse` khi bấm build Codemagic, không build bản cũ.
- Nếu Codemagic lỗi: sửa đúng lớp lỗi trong log, quét toàn bộ chỗ cùng lớp,
  thêm vào preflight/tài liệu này rồi mới nhờ build lại.
