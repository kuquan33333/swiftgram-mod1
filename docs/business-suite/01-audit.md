# 01 — Audit baseline (Phase 0)

## Phạm vi và phương pháp
Baseline `ba70f1b1fcca46cd8b0c4f5fbf0f6da923c0caca`; đọc qua GitHub connector (không clone toàn bộ cây, không chạy ứng dụng). Kiểm tra README, CLAUDE.md, versions.json, workflow, root navigation, BUILD của SGSettingsUI/SGKeychainBackupManager/NotificationService, Info.plist, nguồn Keychain/AppGroup, API danh bạ/peer, ScheduledMessages, Stories và danh sách thư mục liên quan; đối chiếu NotificationService đã đọc ở phiên audit trước (3393 dòng, phải xác minh lại đúng HEAD khi sửa). Đây là audit kiến trúc có điểm kiểm chứng, **không phải review từng dòng toàn repo**. Audit chi tiết theo từng phase là gate bắt buộc.

## Bằng chứng tại baseline
| Đường dẫn | Phát hiện | Tích hợp/việc tiếp theo |
|---|---|---|
| README.md | Fork Swiftgram/Telegram-iOS, native iOS, đa tài khoản, mod, build IPA sideload | Không thay auth, transport hay các tab cũ; bảo toàn hành vi hợp lệ |
| versions.json | App 13.1.1, Xcode 27.1, Bazel 9.2.0, macOS 27 | Không đổi pin giữa phase |
| .github/workflows/build-ipa.yml | workflow_dispatch + push tag v*, runner xcode-27, secrets Telegram, Make.py, fake signing, upload IPA | Commit branch không trigger workflow này; chạy thủ công đúng branch cuối; xác minh runner/secrets |
| CLAUDE.md | Full app build; Make.py test --target; Tests/AllTests có dangling TgCallsTests theo tài liệu | Xác minh lại lỗi trước khi chọn test suite; không dùng suite mặc định mù quáng |
| submodules/TelegramUI/Sources/TelegramRootController.swift | setup khoảng L203–261, updateRootControllers L264–292; tab danh bạ/cuộc gọi/news tùy chọn; selectedIndex theo identity | Thêm tab bằng identity cả init/update, không giả định index; kiểm tra restore settings, deeplink, account switch, iPad |
| Swiftgram/SGSettingsUI/BUILD | swift_library, warnings-as-errors, deps TelegramCore/AccountContext | Feature flag/cài đặt, tránh dependency cycle |
| Swiftgram/SGKeychainBackupManager/Sources/SGKeychainBackupManager.swift | SecItemAdd/Update, service theo bundle id, kSecAttrAccessibleWhenUnlocked (L13–31) | Backup native chính chủ; không tự đổi accessibility để chạy nền; chưa chứng minh tương thích session/TData |
| Swiftgram/SGAppGroupIdentifier/Sources/SGAppGroupIdentifier.swift | suy ra base bundle id và group id cho appex/app | Kiểm chứng signing/app group thực tế, không suy diễn entitlement từ chuỗi |
| Telegram/NotificationService/BUILD + Info.plist | NSE target, TelegramCore/Postbox/MtProtoKit/AppLockState, ios_unit_test iPhone 17/26.5 | Tận dụng điểm nhận thông báo, cô lập, không thêm UI/AI nặng vào extension |
| Telegram/NotificationService/Sources/NotificationService.swift | giải mã payload, xác định account record, Postbox; không AccountContext trong extension; comment cảnh báo lock/time budget | Chưa chứng minh đường gửi; ưu tiên không chặn notification; spike và gate trên iPhone |
| Telegram/NotificationService/Tests/NotificationRecipientAccountTests.swift | Có test target nhận diện tài khoản | Mở rộng bằng test mới, không phá test hiện hữu |
| submodules/TelegramCore/Sources/TelegramEngine/Contacts/TelegramEngineContacts.swift | importContact, updateContactNote, searchRemotePeers/searchLocalPeers | CRM import local mặc định, sync riêng có duyệt |
| submodules/TelegramCore/Sources/TelegramEngine/Peers/TelegramEnginePeers.swift | adminedPublicChannels, channelsForStories, resolvePeerByName, chatOnlineMembers; createGroup/community | Permission adapter, search công khai, group admin; xem API hiện hành trước khi gọi |
| TelegramEngine/Peers/{ChannelParticipants,ChannelMembers,AddPeerMember,SearchGroupMembers}.swift | File tồn tại, chưa audit signature/permission | Chỉ dữ liệu được cấp quyền; lời mời tự nguyện, không harvest |
| TelegramEngine/Messages/{Stories,PendingStoryManager,ScheduledMessages,SearchMessages}.swift | Stories có EngineStoryPrivacy, StoriesUploadAvailability, pending manager; scheduled file có sendScheduledMessageNow nội bộ | Tái sử dụng flow sẵn có, kiểm tra API công khai; không hứa schedule story phía server |
| docs/ui-testing.md | XCUITest, --ui-test tách dữ liệu và dùng Telegram test servers | Dùng test account/fixture, không gửi thật tới khách |

## Rủi ro baseline / cần xác minh
- P0: main chưa bật protection theo metadata API; quy tắc thao tác branch là bảo vệ hiện tại, không tự đổi settings repo.
- P0: README ghi mod can thiệp read receipts, nội dung tự hủy, quảng cáo, Pro; cần rà soát API terms/license độc lập trước khi phát hành thương mại. Không mở rộng các bypass, không đưa nội dung bị bảo vệ vào CRM.
- P0: NSE và push trên IPA sideload phụ thuộc signing/provisioning/App Group/APNs; chưa xác minh trên thiết bị.
- P0: Keychain locked, DB busy, nhiều process, logout hoặc đổi tài khoản phải fail closed.
- P1: xác thực định dạng backup, proxy scope toàn app hay theo account, bot permissions, lịch gửi, giới hạn story, API layer; chưa đủ để chốt signatures.
- P1: runner xcode-27 và Xcode 27.1 có thể thiếu simulator tương ứng; không đọc secrets, không kiểm chứng runner khi chưa chạy.
- P1: không có baseline build/test chạy thật tại Phase 0. Cần so sánh regression với code nền và ghi lỗi tồn tại trước.

## Nguồn
- Repo: https://github.com/kuquan33333/swiftgram-mod1/tree/ba70f1b1fcca46cd8b0c4f5fbf0f6da923c0caca
- Apple NSE: https://developer.apple.com/documentation/usernotifications/modifying-content-in-newly-delivered-notifications
- Telegram API terms: https://core.telegram.org/api/terms
- Business: https://core.telegram.org/api/business
- Connected bots: https://core.telegram.org/api/bots/connected-business-bots
- Bot API: https://core.telegram.org/bots/api
- Tham chiếu sản phẩm (yêu cầu người dùng, không sao chép mã/UI): https://teleweb.app/ ; không có quyền kiểm tra backend riêng tư, không tuyên bố parity 100%.
