import XCTest
import SGBusinessCore
import SGProxyManager

private struct StubTransport: SGProxyTransport {
    var result: Result<SGProxyProbeResult, Error>
    func probe(profile: SGProxyProfile) async throws -> SGProxyProbeResult {
        try result.get()
    }
}

private enum StubError: Error { case down }

final class ProxyManagerTests: XCTestCase {
    private let account = SGAccountKey(platform: .zalo, localAccountID: "shop1")

    func testFailClosedUntilHealthy() async throws {
        let manager = SGProxyManager()
        let profile = SGProxyProfile(id: "p1", name: "VN-01", kind: .socks5, host: "1.2.3.4", port: 1080)
        try manager.upsert(profile)
        try manager.assign(profileID: "p1", to: account)
        // Chưa kiểm tra sức khoẻ: không được chạy, không fallback IP thật.
        XCTAssertFalse(manager.canRun(account: account, requiresProxy: true))
        XCTAssertThrowsError(try manager.assertCanRun(account: account, requiresProxy: true))

        let health = await manager.checkHealth(
            profileID: "p1",
            transport: StubTransport(result: .success(SGProxyProbeResult(exitIP: "1.2.3.4", latencyMs: 38)))
        )
        XCTAssertEqual(health.status, .healthy)
        XCTAssertTrue(manager.canRun(account: account, requiresProxy: true))
    }

    func testProxyFailureStopsAccount() async throws {
        let manager = SGProxyManager()
        try manager.upsert(SGProxyProfile(id: "p1", name: "VN-01", kind: .http, host: "1.2.3.4", port: 8080))
        try manager.assign(profileID: "p1", to: account)
        _ = await manager.checkHealth(
            profileID: "p1",
            transport: StubTransport(result: .success(SGProxyProbeResult(latencyMs: 10)))
        )
        XCTAssertTrue(manager.canRun(account: account, requiresProxy: true))

        _ = await manager.checkHealth(
            profileID: "p1",
            transport: StubTransport(result: .failure(StubError.down))
        )
        XCTAssertFalse(manager.canRun(account: account, requiresProxy: true))
    }

    func testRequiredProxyMissingAndInvalidProfile() throws {
        let manager = SGProxyManager()
        XCTAssertFalse(manager.canRun(account: account, requiresProxy: true))
        XCTAssertTrue(manager.canRun(account: account, requiresProxy: false))
        XCTAssertThrowsError(
            try manager.upsert(SGProxyProfile(name: "bad", kind: .http, host: "", port: 0))
        )
    }
}
