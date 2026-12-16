import XCTest
import SGBusinessCore
@testable import SGProxyManager

private struct AuditStubTransport: SGProxyTransport {
    var result: Result<SGProxyProbeResult, Error>
    func probe(profile: SGProxyProfile) async throws -> SGProxyProbeResult {
        try result.get()
    }
}

final class ProxyAuditRegressionTests: XCTestCase {
    private let account = SGAccountKey(platform: .zalo, localAccountID: "shop1")

    func testInvalidHostsRejected() {
        for host in ["http://1.2.3.4", "1.2.3.4:8080", "user@host", "ho st", "a..b", ".host"] {
            let profile = SGProxyProfile(name: "x", kind: .http, host: host, port: 8080)
            XCTAssertFalse(profile.isValid, host)
        }
        XCTAssertTrue(SGProxyProfile(name: "x", kind: .socks5, host: "proxy.example.com", port: 1080).isValid)
        XCTAssertTrue(SGProxyProfile(name: "x", kind: .socks5, host: "2001:db8::1", port: 1080).isValid)
    }

    func testPinChangeResetsHealth() async throws {
        let manager = SGProxyManager()
        try manager.upsert(SGProxyProfile(id: "p1", name: "VN", kind: .socks5, host: "h.example", port: 1080))
        try manager.assign(profileID: "p1", to: account)
        _ = await manager.checkHealth(
            profileID: "p1",
            transport: AuditStubTransport(result: .success(
                SGProxyProbeResult(exitIP: "203.0.113.7", latencyMs: 10))))
        XCTAssertTrue(manager.canRun(account: account, requiresProxy: true))
        // Ghim IP khác: health cũ không còn chứng minh IP thoát khớp pin.
        try manager.upsert(SGProxyProfile(
            id: "p1", name: "VN", kind: .socks5, host: "h.example", port: 1080,
            pinnedExitIP: "198.51.100.9"))
        XCTAssertFalse(manager.canRun(account: account, requiresProxy: true))
    }

    func testInvalidExitIPNotHealthy() async throws {
        let manager = SGProxyManager()
        try manager.upsert(SGProxyProfile(id: "p1", name: "VN", kind: .socks5, host: "h.example", port: 1080))
        try manager.assign(profileID: "p1", to: account)
        let health = await manager.checkHealth(
            profileID: "p1",
            transport: AuditStubTransport(result: .success(
                SGProxyProbeResult(exitIP: "999.1.2.3", latencyMs: 10))))
        XCTAssertEqual(health.status, .failed)
        XCTAssertNil(manager.profile(id: "p1")?.pinnedExitIP)
        XCTAssertFalse(manager.canRun(account: account, requiresProxy: true))
    }

    func testPlausibleIPStrict() {
        XCTAssertTrue(SGProxyProbeBuilder.isPlausibleIP("203.0.113.7"))
        XCTAssertFalse(SGProxyProbeBuilder.isPlausibleIP("01.2.3.4"))
        XCTAssertFalse(SGProxyProbeBuilder.isPlausibleIP("+1.2.3.4"))
        XCTAssertTrue(SGProxyProbeBuilder.isPlausibleIP("2001:db8::1"))
        XCTAssertFalse(SGProxyProbeBuilder.isPlausibleIP(":::"))
        XCTAssertFalse(SGProxyProbeBuilder.isPlausibleIP("1:2:3"))
        XCTAssertFalse(SGProxyProbeBuilder.isPlausibleIP("abcd:ef"))
    }

    func testHTTPSProxyAuthKeysAndMissingPasswordFailClosed() async throws {
        let profile = SGProxyProfile(
            id: "p1", name: "VN", kind: .http, host: "h.example", port: 8080,
            username: "shop", secretRef: "proxy.p1.password")
        let dict = try SGProxyProbeBuilder.proxyDictionary(profile: profile, password: "pw")
        XCTAssertEqual(dict["HTTPSProxyUsername"] as? String, "shop")
        XCTAssertEqual(dict["HTTPSProxyPassword"] as? String, "pw")
        // Có secretRef mà Keychain không trả mật khẩu: không probe không auth.
        let probe = SGProxyURLSessionProbe(passwordProvider: { _ in nil })
        do {
            _ = try await probe.probe(profile: profile)
            XCTFail("expected invalidProfile")
        } catch let error as SGProxyProbeError {
            XCTAssertEqual(error, .invalidProfile)
        }
        // Endpoint IP thoát http thường bị chặn.
        let httpProbe = SGProxyURLSessionProbe(
            exitIPURL: URL(string: "http://api.ipify.org?format=json")!,
            passwordProvider: { _ in "pw" })
        do {
            _ = try await httpProbe.probe(profile: profile)
            XCTFail("expected invalidProfile")
        } catch let error as SGProxyProbeError {
            XCTAssertEqual(error, .invalidProfile)
        }
    }

    func testNoProxyOptionOnlyWhenUnassigned() throws {
        let manager = SGProxyManager()
        // Không gắn proxy + không bắt buộc = lựa chọn không proxy.
        XCTAssertTrue(manager.canRun(account: account, requiresProxy: false))
        XCTAssertFalse(manager.canRun(account: account, requiresProxy: true))
        // Đã gắn proxy mà chưa healthy thì kể cả requiresProxy=false
        // cũng dừng: không lặng lẽ chạy IP thật.
        try manager.upsert(SGProxyProfile(id: "p1", name: "VN", kind: .http, host: "h.example", port: 8080))
        try manager.assign(profileID: "p1", to: account)
        XCTAssertFalse(manager.canRun(account: account, requiresProxy: false))
    }
}
