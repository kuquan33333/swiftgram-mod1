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

    let swiftUIView = SGSwiftUIView<SGBusinessSuiteRootView>(
        legacyController: legacyController,
        manageSafeArea: true,
        content: {
            SGBusinessSuiteRootView(data: data, actions: actions)
        }
    )
    let controller = UIHostingController(rootView: swiftUIView, ignoreSafeArea: true)
    legacyController.bind(controller: controller)
    return legacyController
}
