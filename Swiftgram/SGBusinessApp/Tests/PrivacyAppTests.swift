import XCTest
@testable import SGBusinessApp
import SGBusinessCore

final class PrivacyAppTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "sg-privacy-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    func testSettingsPersistAcrossManagerInstances() {
        let defaults = makeDefaults()
        let manager = SGBusinessPrivacyManager(defaults: defaults)
        XCTAssertEqual(manager.settings, SGPrivacySettings())

        var updated = manager.settings
        updated.hideInAppSwitcher = false
        updated.mediaCacheLimitMB = 999
        updated.historyRetention = .days30
        updated.lockDelay = .afterFiveMinutes
        let saved = manager.updateSettings(updated)
        // Trần cache bị kẹp 200MB ngay khi lưu.
        XCTAssertEqual(saved.mediaCacheLimitMB, 200)

        let reopened = SGBusinessPrivacyManager(defaults: defaults)
        XCTAssertEqual(reopened.settings, saved)
    }

    func testUpdateSettingsCannotSilentlyDisableLock() throws {
        let defaults = makeDefaults()
        // Ghi thẳng cài đặt đã bật khoá (đường bật thật phải xác thực,
        // không test được trên Linux) rồi lưu cài đặt khác.
        var locked = SGPrivacySettings()
        locked.appLockEnabled = true
        defaults.set(
            try JSONEncoder().encode(locked),
            forKey: "sg.business.privacy.v1")
        let manager = SGBusinessPrivacyManager(defaults: defaults)
        XCTAssertTrue(manager.settings.appLockEnabled)
        XCTAssertTrue(manager.lockRequiredAtEntry())

        var other = manager.settings
        other.appLockEnabled = false
        other.mediaCacheLimitMB = 100
        let saved = manager.updateSettings(other)
        XCTAssertTrue(saved.appLockEnabled)
        XCTAssertEqual(saved.mediaCacheLimitMB, 100)
    }

    func testResetAfterWipeReturnsToDefaults() {
        let defaults = makeDefaults()
        let manager = SGBusinessPrivacyManager(defaults: defaults)
        var updated = manager.settings
        updated.hideInAppSwitcher = false
        updated.historyRetention = .days90
        manager.updateSettings(updated)
        manager.resetAfterWipe()
        XCTAssertEqual(manager.settings, SGPrivacySettings())
        XCTAssertFalse(manager.lockRequiredAtEntry())
    }

    func testAuthenticationUnavailableOffDevice() async {
        // Linux/không LocalAuthentication: báo lỗi rõ, không giả vờ
        // xác thực thành công và không cho bật khoá.
        #if !canImport(LocalAuthentication)
        let manager = SGBusinessPrivacyManager(defaults: makeDefaults())
        XCTAssertNil(manager.authenticationLabel())
        let unlockError = await manager.authenticate(reason: "test")
        XCTAssertNotNil(unlockError)
        let enableError = await manager.setAppLockEnabled(true)
        XCTAssertNotNil(enableError)
        XCTAssertFalse(manager.settings.appLockEnabled)
        #endif
    }
}
