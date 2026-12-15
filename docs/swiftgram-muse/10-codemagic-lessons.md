# 10 — Bài học Codemagic từ các dự án trước, áp dụng cho Swiftgram Muse

Mục tiêu: không để build dài 60–180 phút mới chết vì lỗi rẻ có thể bắt trước.

## Lỗi đã gặp và cách phòng ở dự án này

1. **Thiếu SDKROOT, Xcode hiểu target macOS** (ZolaKit): dự án này dùng Bazel/Make.py của Swiftgram, không tạo Xcode project tay. Preflight + kiểm tra Xcode đúng bản trước build.
2. **Trùng ID file trong project, file mới bị Xcode bỏ qua** (ZolaKit ChatViews/ContactsViews): Bazel glob Sources, adapter `SGBusinessApp` link đủ module; preflight chặn module chưa link.
3. **Trùng decoder/khai báo, sai tên trường** (ZolaKit CRM): preflight chặn trùng khai báo public; test Linux warnings-as-errors trước push.
4. **API iOS 17 trong app iOS 16** (ZolaKit điều hướng): preflight quét API mới; code mới giữ tương thích thấp, availability rõ khi dùng API mới.
5. **Deployment target thư viện thấp hơn Xcode hỗ trợ, fmt không tương thích Xcode mới** (New Phim): không thêm thư viện ngoài/CocoaPods; chỉ Foundation/SwiftUI/SQLite hệ thống; ghim Xcode/Bazel theo versions.json và fail rõ nếu máy build không có.
6. **Bóc optional trên trường không optional, private xuyên file** (ZolaKit): parse + typecheck logic trên Linux, rà soát optional/private trước push, không báo xong chỉ bằng parse.
7. **Build lạnh lâu, submodule thiếu, cache trống**: Codemagic bật cache Bazel, copy nguồn rồi cập nhật submodule đệ quy, in phiên bản Xcode/Bazel ở đầu log.
8. **IPA unsigned/ESign cắt extension**: checklist sau ký kiểm tra NotificationService/Share/Widget/App Group/APNs/Keychain, không hứa push khi chưa chứng minh.

## Cổng kiểm tra trước mỗi lần nhờ build

- `python3 scripts/swiftgram-muse-preflight.py` phải OK.
- Test logic Linux warnings-as-errors phải xanh toàn bộ.
- Parse mọi file Swift mới/sửa, gồm SwiftUI/controller không typecheck được trên Linux.
- Đọc lại diff: optional, private xuyên file, tên trường, trùng khai báo, API theo phiên bản iOS.
- Push một commit rõ ràng, ghi commit để build đúng bản; không build bản cũ.
- Nếu Codemagic lỗi: sửa đúng lớp lỗi trong log, quét toàn bộ chỗ cùng lớp, thêm vào preflight/tài liệu này rồi mới nhờ build lại.
