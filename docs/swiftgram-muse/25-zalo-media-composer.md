# 25. Nối Zalo media transport vào composer/UI chat

Vòng này nối `SGZaloMediaTransport` (doc 20, trước đây chưa có UI/provider)
vào màn chat Zalo: chọn ảnh/video/file, xem trước, chú thích, gửi qua
hàng đợi job của nick, trạng thái lỗi/chưa rõ hiện rõ và không tự gửi lại.
Không push/build trong vòng này (staging).

## 1. Chọn file + quyền riêng tư

- Ảnh/video: `PHPickerViewController` (iOS 14+, deployment target 15).
  Trình chọn chạy ngoài tiến trình, người dùng tự chọn từng mục; app
  **không xin quyền thư viện ảnh** (đường này không cần
  `NSPhotoLibraryUsageDescription`), không dùng `PHPhotoLibrary`, không
  gắn `photoLibrary` nên không lấy asset ID. Info.plist của app gốc
  không nằm trong staging nên không kiểm chứng được chuỗi quyền ở đó;
  PHPicker/Files không phụ thuộc chuỗi đó.
- File: trình chọn Files (`fileImporter`, `.item`, chọn nhiều), đọc
  đúng file đã chọn qua security-scoped URL, không xin quyền thư mục.
- GIF giữ nguyên dữ liệu; JPEG/PNG/WebP giữ định dạng gốc; HEIC/HEIF
  (ảnh iPhone mặc định) chuyển JPEG 0.9 ngay trên máy vì transport chỉ
  nhận jpg/jpeg/png/webp là ảnh; định dạng ảnh lạ thử xuất JPEG.
  MP4 đi đường video của Zalo; MOV/M4V gửi như file đính kèm (preview
  ghi loại Video) — chưa chuyển mã video trong app.
- Ảnh/GIF bắt buộc width/height đọc từ dữ liệu; thiếu thì loại kèm lý do
  trước khi gửi, không chạm mạng.
- Trần an toàn bộ nhớ của app (không phải giới hạn Zalo): tối đa 10
  file/lô, 100 MB/file, 200 MB/lô. Giới hạn thật (số file, dung lượng,
  đuôi cấm) lấy từ `settings.features.sharefile` của server lúc gửi;
  vượt giới hạn thì job `failed` kèm lý do dịch sẵn trên bong bóng.

## 2. Composer + preview

- Menu đính kèm: Zalo đã nối media thì hiện "Ảnh hoặc video" + "File";
  Fanpage/Facebook cá nhân/Telegram hiện rõ chưa hỗ trợ, không mở trình
  chọn rồi bỏ đó. Ghi âm vẫn chưa hỗ trợ.
- Chọn xong vào dải preview trên ô nhập: thumbnail ảnh, biểu tượng +
  tên + dung lượng cho video/file, xoá từng file, tổng số file/dung
  lượng. Chữ trong ô nhập thành chú thích (placeholder đổi thành
  "Thêm chú thích…"). Huỷ chọn không xoá nội dung/preview đang có.
- Nick bị khoá gửi (cần đăng nhập lại/tạm dừng/proxy lỗi/hạn chế): vẫn
  chọn + xem trước được, nút gửi khoá kèm lý do hiện trên composer.
- Đóng sheet khi còn chữ/đính kèm chưa gửi: hỏi xác nhận như nội dung
  soạn dở trước đây.

## 3. Gửi qua provider/job

- Kênh job mới `SGJobChannel.zaloMedia`. Payload: người nhận, chú thích
  (`text`), `attachmentRef` = mã job, metadata `isGroup`/`mediaCount`/
  `mediaNames`. Dữ liệu file staged trong Application Support
  `sg-zalo-media-outbox/<jobUUID>/` (manifest + file, ghi thư mục tạm
  rồi đổi tên nguyên tử; ref chỉ nhận UUID, chống path traversal).
- `SGZaloWebClient.enqueueMediaSend` chặn đầu vào hỏng (tên file, đuôi,
  ảnh thiếu kích thước), trùng idempotency không ghi file mồ côi, xếp
  job hỏng thì xoá file staged.
- `processNext(transport:mediaSender:)` claim text + media dùng chung
  một cổng spacing 8–25 giây/circuit/trần theo nick; không cấp
  `mediaSender` thì chỉ claim text, job media nằm yên. Lease job media
  900 giây (upload + chờ `file_done` lâu hơn text). Drain ở tầng app
  cấp `transport.mediaTransport().sendMedia` của đúng nick (chung
  phiên/cookie jar/cổng proxy fail-closed/registry `file_done`).
- Restart/mở lại app hoặc đăng nhập lại nick: drain tiếp job `queued`;
  job `unknown` không bao giờ tự gửi lại.
- Provider ghi lịch sử bong bóng media (nhãn + tên file + chú thích,
  bền qua restart), tóm tắt hộp thư `[Ảnh] …`, đánh dấu nhân viên đã
  trả lời tay để automation không chen vào.

## 4. Trạng thái lỗi / ambiguous / gửi lại

- `rejected` (đuôi cấm, quá dung lượng/số file, Zalo từ chối, file
  staged mất): job `failed`, bong bóng hiện lý do cụ thể + nút Gửi lại.
  File staged được giữ: gửi lại trong phiên dùng dữ liệu đang giữ,
  mở lại app gửi lại từ file staged của job cũ (xếp job mới, xoá bản
  staged cũ sau khi xếp xong).
- `ambiguous` (mất mạng giữa upload, chờ `file_done` hết hạn, gửi một
  phần, caption đã gửi riêng rồi upload lỗi): job `unknown`, bong bóng
  hiện cảnh báo kiểm tra trên Zalo, **không có nút gửi lại** và provider
  chặn gửi lại job unknown. File staged giữ chờ xử lý tay trong mục
  tác vụ cần xử lý (đánh dấu đã gửi/xoá thì xoá file; đánh dấu chưa gửi
  giữ file để gửi lại từ bong bóng; xếp lại chuyển ref sang job mới và
  drain ngay).
- `notConnected` (cổng proxy/settings/phiên chưa sẵn sàng, chắc chắn
  chưa chạm mạng): retry backoff như tin chữ, hết lượt dead-letter
  thành bong bóng failed gửi lại tay được. Caption đã gửi riêng mà
  bước sau lỗi `notConnected` đã đổi thành ambiguous ở transport để
  không gửi trùng caption.
- Gửi thành công: xoá file staged ngay. Xoá nick/xoá toàn bộ dữ liệu
  Business: xoá file staged của nick/toàn bộ outbox.

## 5. Kiểm chứng đã chạy

- Harness Linux Swift 6.2.1 (ngoài staging) Core + ZaloWeb,
  `-warnings-as-errors`: test mới `MediaAttachmentDraftTests` 5,
  `ZaloMediaJobTests` 9, `ZaloMediaTransportTests` 9 (thêm ca caption
  đã gửi + upload lỗi = ambiguous) đều đạt. Toàn bộ harness 193 test có
  1 failure không thuộc vòng này:
  `CampaignCRMTests.testVietQRNoteLengthCountsUTF8Bytes`.
- Parse Swift 6.2.1 các file UI/App đã chạm: đạt. UI/App không
  typecheck được trên Linux (SwiftUI/UIKit/PhotosUI) — chỉ lộ ở
  Codemagic.
- Preflight staging: xem báo cáo vòng (chạy lại sau khi viết doc này).

## 6. Chưa chứng minh / giới hạn thật

- Chưa build Codemagic, chưa test iPhone/nick Zalo thật: PHPicker/Files
  trên máy thật, upload chunk, `file_done`, giới hạn sharefile thật,
  caption ảnh đơn/nhiều file đều chưa có bằng chứng thiết bị.
- Media đến vẫn hiện nhãn "chưa hiển thị được" (listener chưa cấp URL
  xem được); bong bóng media đã gửi hiện nhãn + tên file, chưa xem lại
  nội dung trong app.
- Fanpage/Facebook cá nhân/Telegram chưa gửi media trong app.
- File staged của job failed/unknown giữ tới khi gửi lại/xử lý tay/xoá
  nick/xoá dữ liệu; chưa có retention tự xoá riêng cho outbox.
