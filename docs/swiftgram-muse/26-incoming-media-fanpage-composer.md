# 26. Media đến trong chat Zalo/Fanpage + composer Fanpage/Telegram

Vòng này bổ sung hiển thị media đến (trước đây chỉ nhãn "chưa hiển
thị được", doc 25 mục 6) và gửi media Fanpage. Không push/build
(staging). Không chạm CRM đối soát/vận chuyển, không chạm route
thông báo (push/APNs/local notification giữ nguyên; relay chỉ thêm
trường `attachments` vào sự kiện lưu trữ, preview push không đổi).

## 1. Model + link an toàn (SGBusinessCore)

- `SGIncomingMediaAttachment` (kind image/video/audio/file/sticker/
  gif/link/other, title, url, thumbnail, width/height, size,
  duration) dùng chung Zalo/Fanpage/UI/lịch sử chat.
- Cổng link: chỉ https + host có dấu chấm (hoặc localhost), không
  user/password nhúng, không khoảng trắng/ký tự điều khiển, trần
  4096 ký tự. Áp cả lúc tạo lẫn lúc decode lịch sử cũ: link
  http/javascript/data/file bị bỏ, nhãn vẫn hiện, không có nút mở
  giả. File không tự tải về máy; thumbnail do UI tải qua
  AsyncImage (cache hệ thống, chưa gắn trần cache media riêng).
- `SGStagedMediaStore`: kho file staged dùng chung (ref UUID chống
  path traversal, ghi tạm + đổi tên nguyên tử, manifest kiểm dung
  lượng) cho job media Fanpage, mirror outbox Zalo.
- `SGMediaAttachmentDraft.facebookAttachmentType` +
  `facebookBatchValidationError`: trần Messenger 25 MB/file chặn
  trước khi xếp job; WebP đi dạng file (Meta không nhận là ảnh).

## 2. Media đến Zalo

- Listener bóc `content` dict theo `msgType` (chat.photo/video/
  voice, share.file/link, gif, sticker) với khoá phòng thủ
  href/normalUrl/hdUrl/oriUrl/rawUrl/fileUrl, thumb/thumbUrl,
  title/fileName, desc/description/msg, width/height,
  totalSize/fileSize (kể cả trong `params` JSON), duration.
  Thiếu khoá thì trường nil, UI hiện nhãn/biểu tượng.
- `SGZaloRawMessage.attachments` + `caption`; `text` giữ
  placeholder "[image]" để automation không trả lời dựa trên
  caption khi chưa xem media. Tóm tắt hộp thư "[Ảnh] chú thích".

## 3. Media đến Fanpage

- Webhook parser + poll relay bóc `attachments[].type` +
  `payload.url` (+ title fallback). Relay JS lọc https/trần
  10 mục/4096 ký tự trước khi lưu KV; Swift kiểm tra lại.
  Relay cũ không gửi attachments thì tin giữ placeholder như cũ.
- Tóm tắt hộp thư "[Video]/[File] …"; lịch sử chat lưu
  attachments bền qua restart (bản ghi cũ vẫn decode).

## 4. Bong bóng chat

- Thumbnail 220×160 (ảnh/video/GIF/nhãn dán/link có thumb), video
  có biểu tượng phát, nhãn + tên file/dung lượng/thời lượng,
  file/link hiện host đích. Chạm mở URL https đã kiểm tra;
  riêng liên kết khách gửi phải xác nhận kèm host trước khi mở
  ngoài app. Không URL an toàn: chỉ nhãn, không nút mở.
- Chú thích hiện dưới đính kèm; placeholder không hiện lại.
- AI gợi ý vẫn chặn tin media mới nhất (chưa phân tích nội dung).

## 5. Composer Fanpage (khả thi, đã nối thật)

- Menu đính kèm mở PHPicker/Files cho Zalo + Fanpage (preview,
  chú thích, xoá từng file như cũ); trần 25 MB báo ngay lúc chọn.
- Kênh job mới `facebookMedia`: file staged, claim nguyên tử,
  kiểm cửa sổ 24h/token lúc xếp và lúc gửi, lease 900 giây,
  không cấp mediaSender thì job nằm yên không bị đánh hỏng,
  file staged mất = failed trước mạng, gửi xong xoá staged,
  failed giữ staged để gửi lại tay, unknown không gửi lại.
- Graph Send API multipart từng đính kèm
  (`message[attachment][type]` image/video/audio/file +
  `filedata`), chú thích là tin chữ riêng gửi trước (Messenger
  không gắn chữ vào tin attachment); gửi một phần rồi lỗi =
  ambiguous → job unknown, không gửi trùng. Token trong header.
- Mở chat Fanpage drain job đang xếp (restart không nằm chờ);
  xử lý tác vụ unknown/dead-letter xoá staged/requeue + drain;
  xoá toàn bộ dữ liệu Business xoá cả kho staged Fanpage.

## 6. Telegram

- Hội thoại Telegram mở màn chat gốc (route hộp thư chung), nên
  composer media khả thi đúng là composer gốc của Telegram —
  không dựng composer trùng trong màn chat ngoài. Màn chat ngoài
  nếu bị mở với Telegram sẽ báo rõ đường đó. Automation/campaign
  Telegram vẫn chỉ chữ qua sender gốc (không đổi vòng này).

## 7. Kiểm chứng đã chạy

- Harness Linux Swift 6.2.1 trên bản sao /tmp (bản sao sửa một
  lỗi cú pháp sẵn có `public var isDuplicate(of:)` ở
  `PaymentShipping.swift` — lane CRM đối soát, staging không
  chạm): Core/ZaloWeb/FacebookPage typecheck
  `-warnings-as-errors` đạt; 54 test đạt gồm test mới
  IncomingMedia 6, ZaloIncomingMedia 4, FacebookMedia 5 và test
  media/job/relay cũ liên quan.
- Relay `node --test`: 20/20 đạt (thêm ca attachments/https).
- Parse Swift các file UI/App đã chạm: đạt. UI/App không
  typecheck được trên Linux (SwiftUI/UIKit/PhotosUI).
- Preflight staging: OK 124 file Swift/10 module.

## 8. Chưa chứng minh / giới hạn thật

- Chưa build Codemagic, chưa test iPhone/nick Zalo/Page thật:
  payload media Zalo thật (khoá href/thumb theo từng loại),
  CDN thumbnail có cần cookie hay không, Graph multipart
  attachment thật + giới hạn loại file của Meta, AsyncImage
  trong bong bóng đều chưa có bằng chứng thiết bị.
- Video/ghi âm chưa phát trong app: chạm mở URL ngoài app.
  Ảnh chưa có trình xem phóng to trong app.
- Thumbnail tải thẳng từ CDN khách gửi (IP máy lộ tới CDN đó,
  như mở link); chưa qua proxy của nick, chưa gắn trần cache
  media của mục riêng tư.
- Bong bóng media đã gửi (Zalo/Fanpage) vẫn nhãn + tên file,
  chưa xem lại nội dung; echo media từ app gốc hiện như media
  đến nếu payload mang URL.
- Relay phải deploy bản mới thì attachments Fanpage mới về app;
  app với relay cũ chỉ hiện nhãn như trước.
