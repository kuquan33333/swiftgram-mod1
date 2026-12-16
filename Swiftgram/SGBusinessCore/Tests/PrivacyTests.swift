import XCTest
@testable import SGBusinessCore

final class PrivacyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: - Cài đặt

    func testDefaultsHideSwitcherAndCacheWithinRange() {
        let settings = SGPrivacySettings()
        XCTAssertFalse(settings.appLockEnabled)
        XCTAssertTrue(settings.hideInAppSwitcher)
        XCTAssertEqual(settings.mediaCacheLimitMB, 150)
        XCTAssertEqual(settings.historyRetention, .unlimited)
        XCTAssertEqual(settings.mediaCacheLimitBytes, 150 * 1_024 * 1_024)
    }

    func testMediaCacheLimitClampedTo100Through200MB() {
        XCTAssertEqual(SGPrivacySettings(mediaCacheLimitMB: 0).normalized().mediaCacheLimitMB, 100)
        XCTAssertEqual(SGPrivacySettings(mediaCacheLimitMB: 99).normalized().mediaCacheLimitMB, 100)
        XCTAssertEqual(SGPrivacySettings(mediaCacheLimitMB: 100).normalized().mediaCacheLimitMB, 100)
        XCTAssertEqual(SGPrivacySettings(mediaCacheLimitMB: 200).normalized().mediaCacheLimitMB, 200)
        XCTAssertEqual(SGPrivacySettings(mediaCacheLimitMB: 10_000).normalized().mediaCacheLimitMB, 200)
        // Kẹp cả khi đọc trần byte trực tiếp, không chỉ khi lưu.
        XCTAssertEqual(
            SGPrivacySettings(mediaCacheLimitMB: 10_000).mediaCacheLimitBytes,
            200 * 1_024 * 1_024)
    }

    func testSettingsDecodeToleratesMissingFields() throws {
        let decoded = try JSONDecoder().decode(
            SGPrivacySettings.self, from: Data("{}".utf8))
        XCTAssertEqual(decoded, SGPrivacySettings())

        let partial = try JSONDecoder().decode(
            SGPrivacySettings.self,
            from: Data(#"{"appLockEnabled":true,"mediaCacheLimitMB":200}"#.utf8))
        XCTAssertTrue(partial.appLockEnabled)
        XCTAssertEqual(partial.mediaCacheLimitMB, 200)
        XCTAssertTrue(partial.hideInAppSwitcher)
        XCTAssertEqual(partial.historyRetention, .unlimited)
    }

    func testSettingsRoundTrip() throws {
        let settings = SGPrivacySettings(
            appLockEnabled: true, lockDelay: .afterFiveMinutes,
            hideInAppSwitcher: false, mediaCacheLimitMB: 100,
            historyRetention: .days90)
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(
            try JSONDecoder().decode(SGPrivacySettings.self, from: data), settings)
    }

    // MARK: - Khoá

    func testLockDisabledNeverRequiresUnlock() {
        let settings = SGPrivacySettings(appLockEnabled: false)
        XCTAssertFalse(SGPrivacyPolicy.requiresUnlock(
            settings: settings, lastUnlockedAt: nil, backgroundedAt: nil, now: now))
    }

    func testLockEnabledRequiresUnlockOnFirstEntry() {
        let settings = SGPrivacySettings(appLockEnabled: true, lockDelay: .afterFifteenMinutes)
        XCTAssertTrue(SGPrivacyPolicy.requiresUnlock(
            settings: settings, lastUnlockedAt: nil, backgroundedAt: nil, now: now))
    }

    func testImmediateLockRelocksAtOnce() {
        let settings = SGPrivacySettings(appLockEnabled: true, lockDelay: .immediately)
        XCTAssertTrue(SGPrivacyPolicy.requiresUnlock(
            settings: settings, lastUnlockedAt: now, backgroundedAt: now, now: now))
    }

    func testLockDelayGracePeriodFromBackgrounding() {
        let settings = SGPrivacySettings(appLockEnabled: true, lockDelay: .afterFiveMinutes)
        let unlocked = now.addingTimeInterval(-3600)
        let backgrounded = now.addingTimeInterval(-120)
        // Rời app 2 phút < ân hạn 5 phút: không khoá lại, dù mở khoá từ lâu.
        XCTAssertFalse(SGPrivacyPolicy.requiresUnlock(
            settings: settings, lastUnlockedAt: unlocked,
            backgroundedAt: backgrounded, now: now))
        // Rời đúng 5 phút: khoá lại.
        XCTAssertTrue(SGPrivacyPolicy.requiresUnlock(
            settings: settings, lastUnlockedAt: unlocked,
            backgroundedAt: now.addingTimeInterval(-300), now: now))
    }

    func testClockGoingBackwardsRelocks() {
        let settings = SGPrivacySettings(appLockEnabled: true, lockDelay: .afterFifteenMinutes)
        XCTAssertTrue(SGPrivacyPolicy.requiresUnlock(
            settings: settings,
            lastUnlockedAt: now.addingTimeInterval(3600),
            backgroundedAt: now.addingTimeInterval(3600),
            now: now))
    }

    // MARK: - Che màn hình đa nhiệm

    func testCoverOnlyOutsideActive() {
        let settings = SGPrivacySettings(hideInAppSwitcher: true)
        XCTAssertFalse(SGPrivacyPolicy.shouldCover(
            settings: settings, visibility: .active, isLocked: false))
        XCTAssertTrue(SGPrivacyPolicy.shouldCover(
            settings: settings, visibility: .inactive, isLocked: false))
        XCTAssertTrue(SGPrivacyPolicy.shouldCover(
            settings: settings, visibility: .background, isLocked: false))
    }

    func testLockedSuiteCoveredEvenWhenHideToggleOff() {
        let settings = SGPrivacySettings(appLockEnabled: true, hideInAppSwitcher: false)
        XCTAssertTrue(SGPrivacyPolicy.shouldCover(
            settings: settings, visibility: .inactive, isLocked: true))
        XCTAssertFalse(SGPrivacyPolicy.shouldCover(
            settings: settings, visibility: .inactive, isLocked: false))
    }

    func testNoCoverWhenBothOff() {
        let settings = SGPrivacySettings(appLockEnabled: false, hideInAppSwitcher: false)
        XCTAssertFalse(SGPrivacyPolicy.shouldCover(
            settings: settings, visibility: .background, isLocked: false))
    }

    // MARK: - Trần cache

    func testCanStoreRejectsEmptyAndOversized() {
        XCTAssertFalse(SGMediaCachePolicy.canStore(sizeBytes: 0, limitBytes: 100))
        XCTAssertFalse(SGMediaCachePolicy.canStore(sizeBytes: 101, limitBytes: 100))
        XCTAssertTrue(SGMediaCachePolicy.canStore(sizeBytes: 100, limitBytes: 100))
    }

    func testEvictionIsLRUUntilUnderLimit() {
        let entries = [
            SGMediaCacheEntry(key: "new", kind: .avatar, sizeBytes: 60,
                              lastAccessAt: now),
            SGMediaCacheEntry(key: "old", kind: .avatar, sizeBytes: 60,
                              lastAccessAt: now.addingTimeInterval(-3600)),
            SGMediaCacheEntry(key: "mid", kind: .media, sizeBytes: 60,
                              lastAccessAt: now.addingTimeInterval(-60)),
        ]
        // Tổng 180, trần 100: xoá cũ nhất rồi tới giữa, giữ mới nhất.
        XCTAssertEqual(
            SGMediaCachePolicy.evictionKeys(entries: entries, limitBytes: 100),
            ["old", "mid"])
        XCTAssertEqual(
            SGMediaCachePolicy.evictionKeys(entries: entries, limitBytes: 180), [])
    }

    func testEvictionProtectsJustWrittenEntry() {
        let entries = [
            SGMediaCacheEntry(key: "just-written", kind: .media, sizeBytes: 90,
                              lastAccessAt: now.addingTimeInterval(-3600)),
            SGMediaCacheEntry(key: "other", kind: .avatar, sizeBytes: 90,
                              lastAccessAt: now),
        ]
        XCTAssertEqual(
            SGMediaCachePolicy.evictionKeys(
                entries: entries, limitBytes: 100, protecting: "just-written"),
            ["other"])
    }

    func testEvictionTieBreakIsDeterministic() {
        let entries = [
            SGMediaCacheEntry(key: "b", kind: .avatar, sizeBytes: 50, lastAccessAt: now),
            SGMediaCacheEntry(key: "a", kind: .avatar, sizeBytes: 50, lastAccessAt: now),
            SGMediaCacheEntry(key: "big", kind: .media, sizeBytes: 80, lastAccessAt: now),
        ]
        // Hoà tuổi: tệp lớn hơn trước, rồi theo key.
        XCTAssertEqual(
            SGMediaCachePolicy.evictionKeys(entries: entries, limitBytes: 50),
            ["big", "a"])
    }

    // MARK: - Retention

    func testRetentionCutoffs30And90Days() {
        XCTAssertNil(SGHistoryRetention.unlimited.cutoff(now: now))
        XCTAssertEqual(
            SGHistoryRetention.days30.cutoff(now: now),
            now.addingTimeInterval(-30 * 86_400))
        XCTAssertEqual(
            SGHistoryRetention.days90.cutoff(now: now),
            now.addingTimeInterval(-90 * 86_400))
        XCTAssertTrue(SGHistoryRetention.days30.isExpired(
            now.addingTimeInterval(-31 * 86_400), now: now))
        XCTAssertFalse(SGHistoryRetention.days30.isExpired(
            now.addingTimeInterval(-29 * 86_400), now: now))
        XCTAssertFalse(SGHistoryRetention.unlimited.isExpired(
            now.addingTimeInterval(-10_000 * 86_400), now: now))
    }

    // MARK: - Xoá toàn bộ

    func testWipeOnlyRemovesBusinessDefaultsKeys() {
        let keys = [
            "sg.business.flags.v1", "sg.business.privacy.v1",
            "sg.business.campaign-record.abc", "telegram.passcode",
            "sg.pro.icon", "AppleLanguages",
        ]
        XCTAssertEqual(
            SGBusinessDataWipe.defaultsKeysToRemove(from: keys),
            ["sg.business.campaign-record.abc", "sg.business.flags.v1",
             "sg.business.privacy.v1"])
    }

    func testWipeConfirmationPhrase() {
        XCTAssertTrue(SGBusinessDataWipe.isConfirmationValid("XOA DU LIEU"))
        XCTAssertTrue(SGBusinessDataWipe.isConfirmationValid("  xoa   du lieu "))
        XCTAssertFalse(SGBusinessDataWipe.isConfirmationValid("XOA"))
        XCTAssertFalse(SGBusinessDataWipe.isConfirmationValid(""))
        XCTAssertFalse(SGBusinessDataWipe.isConfirmationValid("XOA DU LIEU NGAY"))
    }
}
