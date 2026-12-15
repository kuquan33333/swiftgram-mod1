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
9. **Build sai nhánh/bản cũ, thiếu file repo gốc**: workflow chỉ chạy tay
   (`workflow_dispatch`), bước đầu kiểm `CM_BRANCH` phải là `swiftgram-muse`
   và đủ file repo gốc (`versions.json`, `build_number_offset`,
   `build-system/Make/*`, fake-codesigning) rồi mới chạy preflight; thiếu là
   dừng trong vài giây. Artifact IPA/log khớp đường dẫn Make.py xuất ra và có
   `test -f …/Swiftgram.ipa` fail rõ nếu không ra IPA.
10. **Thiếu/sai secrets**: nhóm env `telegram` chứa `TELEGRAM_API_ID` (phải là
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
