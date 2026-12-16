import Foundation
import SwiftUI
import UIKit
import Display
import LegacyUI
import SGSwiftUI
import SGBusinessCore
import TelegramPresentationData

/// Cầu nối mỏng vào điều hướng Swiftgram/Telegram.
/// Màn hình Business Suite mở từ Cài đặt, không đổi thanh tab gốc.
@available(iOS 14.0, *)
public func sgBusinessSuiteController(
    data: SGBusinessHomeData = SGBusinessHomeData(),
    actions: SGBusinessUIActions = SGBusinessUIActions(),
    presentationData: PresentationData? = nil
) -> ViewController {
    let theme = presentationData?.theme ?? (UITraitCollection.current.userInterfaceStyle == .dark ? defaultDarkColorPresentationTheme : defaultPresentationTheme)
    let strings = presentationData?.strings ?? defaultPresentationStrings

    let legacyController = LegacySwiftUIController(
        presentation: .navigation,
        theme: theme,
        strings: strings
    )
    legacyController.statusBar.statusBarStyle = theme.rootController.statusBarStyle.style
    legacyController.title = "Business Suite"
    // NavigationView SwiftUI bên trong tự vẽ thanh điều hướng + nút quay lại kiểu Telegram;
    // hiện thêm thanh của LegacyController sẽ thành hai thanh chồng nhau (mẫu SGProUI).
    legacyController.displayNavigationBar = false

    let swiftUIView = SGSwiftUIView<SGBusinessSuiteRootView>(
        legacyController: legacyController,
        manageSafeArea: true,
        content: {
            SGBusinessSuiteRootView(data: data, actions: actions, wrapperController: legacyController)
        }
    )
    let controller = UIHostingController(rootView: swiftUIView, ignoreSafeArea: true)
    legacyController.bind(controller: controller)
    return legacyController
}

/// Controller màn chat của đúng một hội thoại Zalo/Facebook, mở thẳng
/// từ tab Chat khi chạm dòng hội thoại đó — không qua trang chủ
/// Business Suite/Hộp thư chung.
///
/// Điều hướng: tầng gọi push controller này lên ngăn xếp của tab Chat;
/// quay lại một cấp (nút quay lại của wrapper trong
/// `SGExternalChatRootView`) là về thẳng tab Chat, không có cấp
/// Business Suite trung gian. Provider chat/mẫu nhanh/tên nick/lý do
/// khoá gửi/avatar lấy từ cùng `data`/`actions` như Business Suite
/// (`homeData()`/`uiActions()`), và vẫn qua cổng khoá Face ID/mật mã
/// nếu đang bật. Chỉ dùng cho hội thoại ngoài Telegram; hội thoại
/// Telegram mở màn chat gốc.
@available(iOS 14.0, *)
public func sgExternalChatController(
    summary: SGConversationSummary,
    data: SGBusinessHomeData = SGBusinessHomeData(),
    actions: SGBusinessUIActions = SGBusinessUIActions(),
    presentationData: PresentationData? = nil
) -> ViewController {
    let theme = presentationData?.theme ?? (UITraitCollection.current.userInterfaceStyle == .dark ? defaultDarkColorPresentationTheme : defaultPresentationTheme)
    let strings = presentationData?.strings ?? defaultPresentationStrings

    let legacyController = LegacySwiftUIController(
        presentation: .navigation,
        theme: theme,
        strings: strings
    )
    legacyController.statusBar.statusBarStyle = theme.rootController.statusBarStyle.style
    legacyController.title = summary.title.isEmpty
        ? summary.key.remoteConversationID : summary.title
    // Như Business Suite: NavigationView SwiftUI bên trong tự vẽ thanh
    // điều hướng (header avatar/tên + nút quay lại của wrapper), hiện
    // thêm thanh của LegacyController sẽ thành hai thanh chồng nhau.
    legacyController.displayNavigationBar = false

    let swiftUIView = SGSwiftUIView<SGExternalChatRootView>(
        legacyController: legacyController,
        manageSafeArea: true,
        content: {
            SGExternalChatRootView(
                summary: summary, data: data, actions: actions,
                wrapperController: legacyController)
        }
    )
    let controller = UIHostingController(rootView: swiftUIView, ignoreSafeArea: true)
    legacyController.bind(controller: controller)
    return legacyController
}

/// Thông báo khi lựa chọn tab CRM đổi; tầng root quan sát để thêm/ẩn tab
/// mà không dựng lại các tab gốc còn lại.
public extension Notification.Name {
    static let sgCRMTabPreferenceChanged = Notification.Name("sg.business.crmBottomTab.changed")
}

/// Controller cho tab CRM tuỳ chọn. Chỉ tầng root gắn vào thanh dưới khi
/// `SGCRMTabDescriptor.shouldShow` đúng; icon/chữ/badge đồng điệu tab gốc.
@available(iOS 14.0, *)
public func sgCRMTabController(
    data: SGBusinessHomeData = SGBusinessHomeData(),
    actions: SGBusinessUIActions = SGBusinessUIActions(),
    presentationData: PresentationData? = nil
) -> ViewController {
    let controller = sgBusinessSuiteController(data: data, actions: actions, presentationData: presentationData)
    let descriptor = SGCRMTabDescriptor(followUpCount: data.followUpCount)
    controller.tabBarItem.title = descriptor.title
    controller.tabBarItem.image = UIImage(systemName: descriptor.systemImage)
    controller.tabBarItem.selectedImage = UIImage(systemName: descriptor.systemImage)
    controller.tabBarItem.badgeValue = descriptor.badge > 0 ? "\(descriptor.badge)" : nil
    controller.tabBarItem.accessibilityLabel = descriptor.badge > 0
        ? "CRM, \(descriptor.badge) khách cần chăm sóc" : "CRM"
    return controller
}
