# 23 — Transport nhóm Telegram qua engine gốc

Ngày: 16/12/2026. Phạm vi: staging `swiftgram-muse-plan`, **không push,
không build IPA, chưa test iPhone**. Tiếp nối doc 18 (transport nhóm
Zalo + Telegram chờ engine) và doc 21 (provider Nhóm tầng app).

## Bằng chứng API (đọc trực tiếp nhánh đích `swiftgram-muse`)

Repo `kuquan33333/swiftgram-mod1`, đọc bằng GitHub `get_file_contents`
(`search_code` vẫn rỗng/incomplete, không dùng). File đã đọc:
`TelegramCore/.../Peers/{TelegramEnginePeers,AddPeerMember,
ChannelMembers,ChannelParticipants,JoinLink,ResolvePeerByName,
SearchGroupMembers,Peer}.swift`, `TelegramCore/.../Data/PeersData.swift`,
`TelegramCore/.../SyncCore/SyncCore_{TelegramChannel,TelegramGroup}.swift`,
`Postbox/Sources/ChatListView.swift` (`ChatListFilterPredicate`).

| Việc | API engine đã xác minh |
|---|---|
| Nhóm đã tham gia | `engine.peers.getChatListPeers(filterPredicate:)`; predicate tự dựng được (`include` closure nhận `Peer`), lọc `TelegramGroup.membership == .Member` + `TelegramChannel.info == .group && participationStatus == .member` |
| Thành viên supergroup | `engine.peers.channelMembers(peerId:category:.recent(.all),offset:limit:hash:)` -> `[RenderedChannelParticipant]?` (nil = không được xem), phân trang offset |
| Thành viên nhóm thường | `engine.peers.searchGroupMembers(peerId:query:"")` -> thành viên đã cache trong Postbox (chưa cache thì rỗng) |
| Link username | `engine.peers.resolvePeerByName(name:referrer:)` phát `.progress` rồi `.result(EnginePeer?)` |
| Link mời | `engine.peers.joinLinkInformation(hash)` -> `.invite/.alreadyJoined/.peek/.invalidHash`, lỗi `.flood/.generic`; chỉ xem trước, không tham gia |
| Mời nhóm thường | `engine.peers.addGroupMember(peerId:memberId:)` lỗi `groupFull/privacy/notMutualContact/tooManyChannels/generic` |
| Mời supergroup | `engine.peers.addChannelMember(peerId:memberId:)` lỗi `restricted/notMutualContact/limitExceeded/tooMuchJoined/kicked/bot.../generic` |
| Tổng thành viên | `engine.data.get(EngineData.Item.Peer.ParticipantCount(id:))` (cache, có thể nil); nhóm thường có `TelegramGroup.participantCount` |

Không dùng API nào ngoài bảng này. Định danh như sender: nick
`String(account.id.int64)`, peer `peer.id.toInt64()`/`PeerId(peerID)`.

## Đã code

1. `SGBusinessApp/Sources/TelegramGroupTransport.swift` (mới, glob tự vào):
   - `SGTelegramGroupLink.parse`: `t.me/<username>`, `t.me/+<hash>`,
     `t.me/joinchat/<hash>`; loại link tin nhắn, đường hệ thống
     (`share/proxy/...`), miền giả mạo, http.
   - `SGTelegramGroupEngine`: điểm nối trung lập, tầng TelegramUI
     triển khai; module Business không import TelegramCore.
   - `SGTelegramGroupTransport: SGGroupTransport`: trần quét
     500 nhóm / 200 thành viên mỗi lượt, loại trùng/ID hỏng, mời
     tuần tự dừng ở lỗi đầu tiên, `rejected` -> failed + dừng,
     `ambiguous/notConnected` ném lên cho runner ghi unknown/dừng.
   - Đăng ký engine + `telegramGroupTransport(for:)` chỉ khi nick
     Telegram đang active và engine đã đăng ký.
2. `ProviderWiring.groupTransport`: Telegram nay trả transport thật
   (trước đây nil); consent `.groupInvite`, `invitedToday` bền vững,
   báo cáo mời dùng chung đường Zalo — consent/trần cứng 50/nick/ngày
   ở planner, giãn cách 5 giây + dừng khi lỗi ở runner, không đổi.
3. `submodules/TelegramUI/Sources/SGBusinessIntegration.swift`:
   `SGTelegramNativeGroupEngine` bọc API ở bảng trên, bản đồ nick từ
   `activeAccountContexts` như sender, đăng ký/huỷ đăng ký cùng vòng
   đời sender trong `SGBusinessIntegration`. Signal -> async có
   timeout 30 giây -> `.ambiguous`; flood-wait/từ chối -> `.rejected`.
   Thêm `import Postbox` (dep đã có trong BUILD overlay) — bản đầu
   thiếu import này nên Codemagic 16/12/2026 chết
   `ChatListFilterPredicate not in scope` (type Postbox, TelegramCore
   không re-export) kèm `Timer ambiguous` (Foundation vs
   SwiftSignalKit) ở `refreshTimer`; đã sửa staging: import Postbox
   + khai file trong `submodules/Postbox/AllowedImporters.txt`
   (cổng PostboxImportCheck) + `Foundation.Timer` cả khai báo lẫn
   `scheduledTimer`. Preflight rule 9c chặn lặp cả hai lớp.
4. `SGGroupCapabilities.telegram.transportImplemented = true` + note
   giới hạn; UI báo nick chưa sẵn sàng thay vì "chưa nối".
5. Test mock `TelegramGroupTransportTests` (6 ca): parse link,
   trần/loại trùng quét nhóm, trần thành viên + link mời không bịa
   groupID, mời dừng khi rejected, ambiguous ném cho runner,
   consent + trần ngày chặn trước khi chạm engine. Cập nhật khẳng
   định capabilities trong `GroupToolsTests`.

## Giới hạn thật / rủi ro

- **Chưa typecheck/build/iPhone**: máy staging không có swiftc.
  Rủi ro compile tập trung ở overlay: chữ ký `Signal.start(next:
  error:completed:)`, operator `map/mapError`, pattern
  `.alreadyJoined/.peek` gộp một case, `ChatListFilterPredicate`
  init. Preflight tĩnh không bắt được các lớp này.
- Nhóm đã lưu trữ (archive) không hiện trong quét nhóm đã tham gia
  (chỉ chat list root); kênh broadcast bị loại khỏi mọi đường nhóm.
- Thành viên nhóm thường chỉ có khi đã cache; supergroup quét tối
  đa 200 thành viên hiển thị/lượt, nhóm ẩn thành viên (quyền riêng
  tư) trả `telegram-members-unavailable`, không quét thành viên ẩn.
- Link mời chưa tham gia chỉ có thành viên xem trước (có thể rỗng)
  và không có groupID đích; mời người chỉ thấy qua xem trước có thể
  fail `invite-rejected` nếu peer chưa có trong Postbox
  (`addGroupMember/addChannelMember` cần peer đã cache).
- Mời hàng loạt vẫn có rủi ro hạn chế nick/flood-wait: trần cứng
  50/nick/ngày + consent `.groupInvite` + giãn cách 5 giây + dừng
  ngay khi bị từ chối là giảm rủi ro, không phải bảo đảm an toàn.
- Cần Codemagic build bước nhỏ + test iPhone: quét nhóm đã tham
  gia, quét link username/link mời, quét thành viên supergroup/
  nhóm thường, mời 1 khách đã đồng ý vào nhóm đích, flood/privacy
  dừng đúng, đổi nick/đăng xuất thì transport báo chưa sẵn sàng.
