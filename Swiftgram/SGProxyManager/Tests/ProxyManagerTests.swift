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

private final class GatedTransport: SGProxyTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [CheckedContinuation<SGProxyProbeResult, Error>] = []
    var startedCount: Int { lock.lock(); defer { lock.unlock() }; return continuations.count }
    func probe(profile: SGProxyProfile) async throws -> SGProxyProbeResult {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock(); continuations.append(continuation); lock.unlock()
        }
    }
    func finish(index: Int, with result: Result<SGProxyProbeResult, Error>) {
        lock.lock(); let continuation = continuations[index]; lock.unlock()
        continuation.resume(with: result)
    }
}

extension ProxyManagerTests {
    func testPersistProfilesAssignmentsHealthAndPinAcrossRestart() async throws {
        let store = SGInMemorySafetyStateStore()
        let manager = SGProxyManager(store: store)
        try manager.upsert(SGProxyProfile(
            id: "p1", name: "VN-01", kind: .socks5, host: "proxy.example", port: 1080,
            username: "shop", secretRef: "proxy.p1.password"))
        try manager.assign(profileID: "p1", to: account)
        _ = await manager.checkHealth(
            profileID: "p1",
            transport: StubTransport(result: .success(
                SGProxyProbeResult(exitIP: "203.0.113.7", latencyMs: 42))))
        XCTAssertEqual(manager.profile(id: "p1")?.pinnedExitIP, "203.0.113.7")

        // Restart: manager mới cùng store phải thấy đủ profile/gắn/health/pin.
        let restarted = SGProxyManager(store: store)
        XCTAssertEqual(restarted.profile(for: account)?.id, "p1")
        XCTAssertEqual(restarted.profile(id: "p1")?.secretRef, "proxy.p1.password")
        XCTAssertEqual(restarted.profile(id: "p1")?.pinnedExitIP, "203.0.113.7")
        XCTAssertEqual(restarted.health(id: "p1").status, .healthy)
        XCTAssertTrue(restarted.canRun(account: account, requiresProxy: true))
        XCTAssertEqual(restarted.accounts(using: "p1"), [account])
    }

    func testRemoveProfileInUseBlockedUntilUnassign() throws {
        let store = SGInMemorySafetyStateStore()
        let manager = SGProxyManager(store: store)
        try manager.upsert(SGProxyProfile(id: "p1", name: "VN-01", kind: .http, host: "h", port: 8080))
        try manager.assign(profileID: "p1", to: account)
        XCTAssertThrowsError(try manager.removeProfile(id: "p1")) { error in
            XCTAssertEqual(error as? SGProxyError, .profileInUse("p1"))
        }
        // Bị chặn xoá thì assignment vẫn nguyên sau restart.
        XCTAssertEqual(SGProxyManager(store: store).profile(for: account)?.id, "p1")

        manager.unassign(account: account)
        try manager.removeProfile(id: "p1")
        XCTAssertNil(SGProxyManager(store: store).profile(id: "p1"))
    }

    func testExitIPChangeFailsClosedUntilResetPin() async throws {
        let manager = SGProxyManager(store: SGInMemorySafetyStateStore())
        try manager.upsert(SGProxyProfile(id: "p1", name: "VN-01", kind: .socks5, host: "h", port: 1080))
        try manager.assign(profileID: "p1", to: account)
        _ = await manager.checkHealth(
            profileID: "p1",
            transport: StubTransport(result: .success(
                SGProxyProbeResult(exitIP: "203.0.113.7", latencyMs: 10))))
        XCTAssertTrue(manager.canRun(account: account, requiresProxy: true))

        // IP thoát đổi: fail-closed, không chạy tiếp bằng IP lạ.
        let changed = await manager.checkHealth(
            profileID: "p1",
            transport: StubTransport(result: .success(
                SGProxyProbeResult(exitIP: "198.51.100.9", latencyMs: 10))))
        XCTAssertEqual(changed.status, .failed)
        XCTAssertEqual(changed.lastError, "exit-ip-mismatch")
        XCTAssertFalse(manager.canRun(account: account, requiresProxy: true))

        // Probe không trả IP khi đã ghim cũng bị chặn.
        let missing = await manager.checkHealth(
            profileID: "p1",
            transport: StubTransport(result: .success(SGProxyProbeResult(latencyMs: 10))))
        XCTAssertEqual(missing.status, .failed)

        // Xoá ghim rõ ràng -> probe lại ghim IP mới.
        try manager.resetPinnedExitIP(profileID: "p1")
        XCTAssertFalse(manager.canRun(account: account, requiresProxy: true))
        _ = await manager.checkHealth(
            profileID: "p1",
            transport: StubTransport(result: .success(
                SGProxyProbeResult(exitIP: "198.51.100.9", latencyMs: 10))))
        XCTAssertTrue(manager.canRun(account: account, requiresProxy: true))
        XCTAssertEqual(manager.profile(id: "p1")?.pinnedExitIP, "198.51.100.9")
    }

    func testStaleProbeDoesNotOverwriteProfileChangeOrMarkFailed() async throws {
        let manager = SGProxyManager(store: SGInMemorySafetyStateStore())
        try manager.upsert(SGProxyProfile(id: "p1", name: "VN-01", kind: .socks5, host: "old", port: 1080))
        try manager.assign(profileID: "p1", to: account)

        // Probe bắt đầu, giữa chừng sửa host: kết quả cũ bị bỏ.
        let gated = GatedTransport()
        let probeTask = Task { await manager.checkHealth(profileID: "p1", transport: gated) }
        while gated.startedCount < 1 { await Task.yield() }
        try manager.upsert(SGProxyProfile(id: "p1", name: "VN-01", kind: .socks5, host: "new", port: 1080))
        gated.finish(index: 0, with: .success(SGProxyProbeResult(exitIP: "203.0.113.7", latencyMs: 5)))
        let stale = await probeTask.value
        XCTAssertEqual(stale.status, .unknown)
        XCTAssertFalse(manager.canRun(account: account, requiresProxy: true))
        XCTAssertNil(manager.profile(id: "p1")?.pinnedExitIP)

        // Probe bắt đầu, giữa chừng markFailed từ lỗi gửi thật: healthy cũ
        // không được ghi đè lỗi.
        let gated2 = GatedTransport()
        let probeTask2 = Task { await manager.checkHealth(profileID: "p1", transport: gated2) }
        while gated2.startedCount < 1 { await Task.yield() }
        manager.markFailed(profileID: "p1", error: "send-failed")
        gated2.finish(index: 0, with: .success(SGProxyProbeResult(exitIP: "203.0.113.7", latencyMs: 5)))
        let stale2 = await probeTask2.value
        XCTAssertEqual(stale2.status, .failed)
        XCTAssertEqual(manager.health(id: "p1").lastError, "send-failed")
        XCTAssertFalse(manager.canRun(account: account, requiresProxy: true))
    }

    func testNewerProbeWinsOverOlderProbe() async throws {
        let manager = SGProxyManager(store: SGInMemorySafetyStateStore())
        try manager.upsert(SGProxyProfile(id: "p1", name: "VN-01", kind: .http, host: "h", port: 8080))
        try manager.assign(profileID: "p1", to: account)
        let gated = GatedTransport()
        let older = Task { await manager.checkHealth(profileID: "p1", transport: gated) }
        while gated.startedCount < 1 { await Task.yield() }
        let newer = Task { await manager.checkHealth(profileID: "p1", transport: gated) }
        while gated.startedCount < 2 { await Task.yield() }
        // Probe mới xong trước (healthy), probe cũ xong sau (lỗi) không đè.
        gated.finish(index: 1, with: .success(SGProxyProbeResult(exitIP: "203.0.113.7", latencyMs: 5)))
        let newerHealth = await newer.value
        XCTAssertEqual(newerHealth.status, .healthy)
        gated.finish(index: 0, with: .failure(StubError.down))
        _ = await older.value
        XCTAssertEqual(manager.health(id: "p1").status, .healthy)
        XCTAssertTrue(manager.canRun(account: account, requiresProxy: true))
    }

    func testRenameKeepsHealthButConnectionChangeResets() async throws {
        let manager = SGProxyManager(store: SGInMemorySafetyStateStore())
        try manager.upsert(SGProxyProfile(id: "p1", name: "VN-01", kind: .socks5, host: "h", port: 1080))
        try manager.assign(profileID: "p1", to: account)
        _ = await manager.checkHealth(
            profileID: "p1",
            transport: StubTransport(result: .success(
                SGProxyProbeResult(exitIP: "203.0.113.7", latencyMs: 5))))
        try manager.upsert(SGProxyProfile(id: "p1", name: "VN-01 renamed", kind: .socks5, host: "h", port: 1080))
        XCTAssertTrue(manager.canRun(account: account, requiresProxy: true))
        XCTAssertEqual(manager.profile(id: "p1")?.pinnedExitIP, "203.0.113.7")

        try manager.upsert(SGProxyProfile(id: "p1", name: "VN-01 renamed", kind: .socks5, host: "h", port: 1081))
        XCTAssertFalse(manager.canRun(account: account, requiresProxy: true))
        XCTAssertNil(manager.profile(id: "p1")?.pinnedExitIP)
    }
}

extension ProxyManagerTests {
    func testInvalidateHealthAfterCredentialChange() async throws {
        let manager = SGProxyManager(store: SGInMemorySafetyStateStore())
        try manager.upsert(SGProxyProfile(
            id: "p1", name: "VN-01", kind: .socks5, host: "proxy.example",
            port: 1080, username: "shop", secretRef: "proxy.p1.password"))
        try manager.assign(profileID: "p1", to: account)
        _ = await manager.checkHealth(
            profileID: "p1",
            transport: StubTransport(result: .success(
                SGProxyProbeResult(exitIP: "203.0.113.7", latencyMs: 10))))
        XCTAssertTrue(manager.canRun(account: account, requiresProxy: true))
        manager.invalidateHealth(profileID: "p1")
        XCTAssertFalse(manager.canRun(account: account, requiresProxy: true))
        XCTAssertEqual(manager.health(id: "p1").status, .unknown)
        XCTAssertNil(manager.profile(id: "p1")?.pinnedExitIP)
    }
}
