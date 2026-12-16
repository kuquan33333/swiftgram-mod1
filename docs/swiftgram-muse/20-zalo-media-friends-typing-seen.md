# 20 — Zalo media/danh bạ/kết bạn/typing-seen (SGZaloWeb)

Ngày: 16/12/2026. Phạm vi: staging `swiftgram-muse-plan`, không
push, không build IPA. Toàn bộ endpoint/params đọc trực tiếp từ
zca-js 2.4.0 local (`chatone-muse/node_modules/zca-js/dist/apis`),
không suy đoán endpoint ngoài các file đã đọc. Chưa kiểm chứng
request thật trên iPhone/nick thật; giao thức có thể đã đổi sau
2.4.0. Mọi request qua performer của `SGZaloWebTransport` (cổng
proxy fail-closed + cookie jar từng nick), params mã hoá AES
secretKey, response giải mã theo `utils.js handleZaloResponse`.

## 1. File mới

| File | Nội dung |
|---|---|
| `SGZaloWeb/Sources/ZaloEncryptedAPI.swift` | Nền request/response mã hoá dùng chung (GET params trên query, POST form params, POST multipart thô), lỗi server giữ mã số để bắt riêng 216/112 |
| `SGZaloWeb/Sources/ZaloSocialTransport.swift` | Danh bạ, tìm SĐT, kết bạn, typing/seen/delivered gửi đi, parse sự kiện delivered/seen + kết bạn đến; factory `socialTransport()` |
| `SGZaloWeb/Sources/ZaloMediaTransport.swift` | Sharefile settings, upload chunk multipart, gửi ảnh/file/video/GIF, registry chờ `file_done`; factory `mediaTransport()` |
| `Tests/ZaloSocialTransportTests.swift`, `Tests/ZaloMediaTransportTests.swift` | Mock test giải mã params gửi đi để assert đúng giao thức |

Sửa nhỏ: `SGZaloRawMessage` thêm trường giao thức gốc
(cliMsgId/msgType/st/at/cmd/ts, mặc định nil) và listener điền
chúng để dựng được receipt ref; `SGZaloWebTransport` parse/persist
`settings.features.sharefile`, listener chuyển control payload
cho registry `file_done` (vẫn chuyển nguyên sự kiện cho tầng trên).

## 2. Danh bạ + kết bạn (bằng chứng dist/apis)

| Việc | Endpoint | Params/response |
|---|---|---|
| Danh bạ bạn bè | `getAllFriends.js`: GET `{profile[0]}/api/social/friend/getfriends` | `{incInvalid:1,page,count:20000,avatar_size:120,actiontime:0,imei}`; data mảng User |
| Tìm theo SĐT | `findUser.js`: GET `{friend[0]}/api/friend/profile/get` | `{phone (0->84),avatar_size:240,language:vi,imei,reqSrc:40}`; mã 216 -> nil |
| Gửi lời mời | `sendFriendRequest.js`: POST `{friend[0]}/api/friend/sendreq` | `{toid,msg,reqsrc:30,imei,language,srcParams:{uidTo}}`; 225 đã là bạn, 215 có thể bị chặn, 222 đối phương mời trước |
| Chấp nhận/từ chối/thu hồi | `acceptFriendRequest.js`/`rejectFriendRequest.js`/`undoFriendRequest.js`: POST `.../api/friend/accept|reject|undo` | `{fid,language?}` |
| Lời mời đã gửi | `getSentFriendRequest.js`: GET `{friend[0]}/api/friend/requested/list` | `{imei}`; map userId->info; mã 112 (chưa có) -> [] |

Lưu ý 216: ý định trong callback của `findUser.js` là không tìm
thấy thì trả data rỗng, nhưng `resolve()` của 2.4.0 ném lỗi trước
callback nên phía JS thực tế vẫn ném. Bản Swift theo ý định đã ghi
trong code đó (nil), ghi rõ tại chỗ.

## 3. Typing/seen/delivered

- Gửi typing: `sendTypingEvent.js` — 1-1 POST
  `{chat[0]}/api/message/typing` `{toid,destType:3,imei}`, nhóm
  POST `{group[0]}/api/group/typing` `{grid,imei}`.
- Gửi seen: `sendSeenEvent.js` — POST
  `{chat|group}/api/message|group/seenv2?nretry=0`,
  `msgInfos` JSON `{data:[{cmi,gmi,si,di,mt,st,at,cmd,ts}],
  senderId|grid}` (+imei nếu nhóm), tối đa 50 tin, cùng hội thoại.
- Gửi delivered: `sendDeliveredEvent.js` — `deliveredv2`,
  `msgInfos` thêm `seen:0|1`.
- Hành vi `st/at/cmd/ts` giữ đúng zca-js: trường có mặt -> 0, vắng
  mặt -> -1 (thứ tự toán tử trong `msg.st || 0 === msg.st ? 0 : -1`),
  không tự "sửa" thành giá trị thật khi chưa kiểm chứng server.
- Đến: listener đã có typing (602) + delivered/seen thô (502/522);
  thêm parser typed `SGZaloReceiptEvent` (delivereds/seens/
  groupSeens theo models Seen/DeliveredMessage) và
  `SGZaloFriendEvent` (control 601 act_type `fr`, bỏ `req` trùng
  `req_v2` như listen.js).

## 4. Media/file

- Giới hạn từ `settings.features.sharefile` (max_file,
  max_size_share_file_v3 MB, chunk_size_file, restricted_ext_file);
  chưa có settings -> fail-closed `notConnected`, không tự đặt số.
- Upload (`uploadAttachment.js`): POST multipart `chunkContent`
  tới `{file[0]}/api/{message|group}/photo_original/upload`
  (ảnh jpg/jpeg/png/webp) hoặc `asyncfile/upload` (mp4/file khác),
  query `type=2|11` + params mã hoá `{toid|grid,totalChunk,
  fileName,clientId,totalSize,imei,isE2EE:0,jxl:0,chunkId}`.
  Chunk chạy tuần tự (zca-js song song), lấy response chunk cuối.
  `fileId/photoId == "-1"` -> ambiguous (zca-js treo promise).
- Gửi (`sendMessage.js handleAttachment`): ảnh POST
  `photo_original/send?nretry=0` (photoId, desc chỉ khi một ảnh
  duy nhất, width/height, rawUrl/hdUrl/thumbUrl, hdSize, jcp,
  groupLayout khi nhiều ảnh); file/video POST `asyncfile/msg`
  (fileId, checksum MD5, `extention` đúng chính tả gốc, fileUrl).
- File/video phải chờ control `file_done` (listen.js) mới có
  fileUrl; registry giữ kết quả đến sớm (giới hạn 64) để WS về
  trước response upload không bị mất; hết hạn chờ 120 giây ->
  ambiguous, không tự gửi lại.
- GIF: `upthumb` (luôn đường message) rồi POST
  `{message|group}/gif?nretry=0&type=1` multipart + params query.
- Caption ngoài ảnh đơn: gửi text riêng trước như sendMessage.js
  qua `textSender` (factory nối `sendText` của nick); thiếu
  textSender thì rejected trước khi upload.
- Ảnh/GIF bắt buộc width/height từ tầng UI (zca-js bắt buộc
  imageMetadataGetter); thiếu -> rejected, không chạm mạng.
- Gửi một phần rồi lỗi -> ambiguous kèm số đã gửi, không tự gửi
  lại cả lô. Không có msgId trong response -> ambiguous.

## 5. Chưa nối / chưa chứng minh

1. **UI/provider tầng app chưa nối** (như transport nhóm doc 18):
   mới có `socialTransport()`/`mediaTransport()` trên
   `SGZaloWebTransport`; chưa sửa BusinessScreens, chưa có màn
   danh bạ/kết bạn, chưa gắn nút gửi media/typing/seen vào Chat.
   Tầng trên khi nối phải giữ consent + trần ngày cho kết bạn
   (rủi ro hạn chế nick), không gửi hàng loạt tự do.
2. Chưa chạy request thật nào: chunk cuối là kết quả upload,
   response send có msgId, file_done về đúng fileId, mã
   216/112/225... đều theo code zca-js, cần nick thật + iPhone
   kiểm chứng trước khi gọi là hoạt động.
3. Sticker/voice/video-note/link/card/reaction/thu hồi: ngoài
   phạm vi vòng này, chưa làm (có file zca-js tương ứng nhưng
   chưa đọc/kiểm chứng riêng).
4. Danh bạ chỉ là bạn bè Zalo (`getfriends`), không phải danh bạ
   điện thoại; đồng bộ danh bạ máy chưa có bằng chứng endpoint
   trong vòng này nên không làm.
