# 21 — Provider tầng app: chat Zalo/Fanpage + Nhóm

Cập nhật: 16/12/2026, staging, chưa push, chưa build IPA, chưa test iPhone.

## Đã nối

- `SGBusinessApp/Sources/ProviderWiring.swift` là điểm cấp provider duy
  nhất; `uiActions()` truyền `chatActions`, lý do khoá gửi và toàn bộ
  provider Nhóm vào `SGBusinessUIActions`. Business Suite có mục
  **Hộp thư chung** (chỉ Zalo/Fanpage; Telegram mở ở tab Chat gốc) mở
  `SGUnifiedInboxView` với `SGChatActions` thật, mẫu nhanh lấy từ
  `SGKeywordRule` hiện tại, và mục **Nhóm** nhận provider thật thay vì
  mặc định rỗng.
- Lịch sử tin bền vững trong SQLite `safety_state`
  (`chat-history.v1.<platform>.<nick>.<hội thoại mã hoá>`, tối đa 200
  tin gần nhất/hội thoại, chống trùng theo messageID): tin đến
  Zalo/Fanpage, tin gửi tay và tin automation đã xếp job đều ghi.
  Đọc-sửa-ghi có khoá riêng (`providerLock`) vì `safety_state` chỉ
  nguyên tử từng lệnh. Xoá nick Zalo dọn lịch sử/trần/báo cáo mời.
- Tin mới khi đang mở chat: màn chat nạp lặng mỗi 3 giây; Zalo lấy từ
  kho listener đã ghi, Fanpage poll relay có throttle 15 giây + chống
  chồng lượt. Trạng thái bong bóng đồng bộ theo job bền vững mỗi lần
  nạp (queued → sent/failed/unknown), kể cả job xong khi chat đóng.
- Gửi tay chỉ tin chữ, qua cùng hàng đợi job của automation (claim
  nguyên tử, spacing/circuit Zalo, cửa sổ 24 giờ + needsLogin
  Fanpage kiểm tra lúc xếp và lúc gửi), ghi takeover để automation
  không chen vào, cập nhật tóm tắt hộp thư ngay. Facebook cá nhân
  báo rõ chưa hỗ trợ, không dựng model Page bằng khoá cá nhân.
  Đính kèm đến dạng `[image]`/`[file]`… hiện nhãn "chưa hiển thị
  được", không giả vờ xem/gửi media; AI gợi ý từ chối suy diễn từ
  đính kèm chưa xem được.
- Nhóm: transport đúng nick Zalo đang active qua
  `SGZaloWebTransport.groupTransport()` (chung phiên/cookie/cổng
  proxy fail-closed), consent đúng `.groupInvite` của nick, map
  khách CRM theo identity của nick, `invitedToday` bền vững theo
  ngày (tính cả unknown, khoá tự hết hạn 2 ngày), báo cáo mời lưu
  nhật ký 100 lượt gần nhất kèm nhóm đích + danh sách
  invited/failed/unknown. Telegram/Fanpage trả nil để UI báo chưa nối.

## Kiểm chứng đã chạy

- Preflight staging + `--self-test`: đạt (98 file Swift, iOS 15).
- Test mới: báo cáo runner mang `targetGroupID`; phân loại đính kèm
  đến thành nhãn chưa hỗ trợ (`ProviderWiringTests`). Chưa chạy được
  XCTest ở staging (không có swiftc/Xcode) — chỉ lộ ở Codemagic.
- Audit compile-risk thủ công: import/dep (kể cả `SGUnifiedInbox`
  trong BusinessScreens), optional, Sendable, API iOS 15
  (`Task.sleep(nanoseconds:)`), precondition model Page.

## Còn thiếu / chưa chứng minh

- Chưa build Codemagic, chưa test iPhone/nick/Page thật: listener ghi
  lịch sử, poll relay khi mở chat, gửi tay Zalo/Fanpage, quét/mời
  nhóm thật đều chưa có bằng chứng thiết bị.
- Lịch sử chỉ giữ 200 tin gần nhất/hội thoại và chỉ từ lúc bản này
  ghi nhận; chưa kéo lịch sử cũ từ Zalo/Facebook, chưa phân trang.
- Gửi/xem media, typing/seen gửi đi, thu hồi tin (undo) xoá khỏi
  lịch sử: chưa làm ở provider này.
- AI gợi ý dùng tin chữ mới nhất của khách + catalog/tags, chưa đưa
  toàn bộ ngữ cảnh hội thoại vào prompt.
- Transport nhóm Telegram chờ engine gốc (doc 18); trần mời ngày là
  bộ đếm theo máy, relay/đa thiết bị chưa đồng bộ.
