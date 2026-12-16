import XCTest
import SGBusinessCore
@testable import SGZaloWeb

/// Job media qua hàng đợi của nick: staged file bền vững, dùng chung
/// cổng spacing/trần, ambiguous -> unknown không gửi lại, failed giữ
/// file để gửi lại tay, thành công xoá file staged.
final class ZaloMediaJobTests: XCTestCase {
    private struct MediaJobStubTransport: SGZaloTransport {
        func requestQR() async throws -> (payload: String, expiresAt: Date) {
            ("qr", Date().addingTimeInterval(120))
        }
        func pollQR() async throws -> SGZaloQREvent { .scanned }
        func sendText(
            conversationID: String, isGroup: Bool, text: String
        ) async throws -> String { "m-text" }
    }

    private final class MediaRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var calls: [(String, Bool, String, [String])] = []
        var result: Result<[String], Error> = .success(["m-media"])
        func sender() -> SGZaloMediaSender {
            { [self] conversationID, isGroup, caption, attachments in
                let outcome = record(
                    conversationID: conversationID, isGroup: isGroup,
                    caption: caption, fileNames: attachments.map(\.fileName))
                return try outcome.get()
            }
        }

        private func record(
            conversationID: String, isGroup: Bool,
            caption: String, fileNames: [String]
        ) -> Result<[String], Error> {
            lock.lock(); defer { lock.unlock() }
            calls.append((conversationID, isGroup, caption, fileNames))
            return result
        }
    }

    private var tempDirectory: URL!

    override func setUpWithError() throws {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sg-media-job-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDirectory)
    }

    private func makeClient(
        jobStore: SGInMemoryJobStore = SGInMemoryJobStore()
    ) -> SGZaloWebClient {
        let client = SGZaloWebClient(
            accountKey: SGAccountKey(platform: .zalo, localAccountID: "shop1"),
            jobStore: jobStore,
            mediaOutbox: SGZaloMediaOutbox(baseDirectory: tempDirectory))
        let now = Date()
        _ = client.apply(.qrIssued(payload: "x", expiresAt: now.addingTimeInterval(60)), now: now)
        _ = client.apply(.authorized(remoteAccountID: "zalo-1"), now: now)
        return client
    }

    private func imageAttachment() -> SGZaloMediaAttachment {
        SGZaloMediaAttachment(
            fileName: "anh.jpg", data: Data(repeating: 7, count: 32),
            imageWidth: 800, imageHeight: 600)
    }

    func testEnqueueStagesFilesAndProcessSucceedsAndCleansOutbox() async throws {
        let client = makeClient()
        let now = Date()
        let job = try XCTUnwrap(client.enqueueMediaSend(
            conversationID: "u1", caption: "Ảnh sản phẩm",
            attachments: [imageAttachment()],
            priority: .customerWaiting,
            idempotencyKey: "media-1", now: now))
        XCTAssertEqual(job.state, .queued)
        XCTAssertEqual(job.payload?.channel, .zaloMedia)
        XCTAssertEqual(job.payload?.text, "Ảnh sản phẩm")
        let ref = try XCTUnwrap(job.payload?.attachmentRef)
        XCTAssertTrue(client.mediaOutbox.contains(ref: ref))
        // Trùng idempotency không xếp thêm và không ghi file mới.
        XCTAssertNil(client.enqueueMediaSend(
            conversationID: "u1", attachments: [imageAttachment()],
            idempotencyKey: "media-1", now: now))

        let recorder = MediaRecorder()
        let done = await client.processNext(
            transport: MediaJobStubTransport(), mediaSender: recorder.sender(),
            now: now, jitterUnit: 0)
        XCTAssertEqual(done?.state, .succeeded)
        XCTAssertEqual(recorder.calls.count, 1)
        XCTAssertEqual(recorder.calls.first?.0, "u1")
        XCTAssertEqual(recorder.calls.first?.2, "Ảnh sản phẩm")
        XCTAssertEqual(recorder.calls.first?.3, ["anh.jpg"])
        XCTAssertFalse(client.mediaOutbox.contains(ref: ref),
                       "Gửi xong phải xoá file staged")
    }

    func testMediaJobNotClaimedWithoutMediaSender() async {
        let client = makeClient()
        let now = Date()
        _ = client.enqueueMediaSend(
            conversationID: "u1", attachments: [imageAttachment()],
            idempotencyKey: "media-2", now: now)
        let processed = await client.processNext(
            transport: MediaJobStubTransport(), now: now, jitterUnit: 0)
        XCTAssertNil(processed)
        XCTAssertEqual(
            client.jobStore.jobs(account: client.accountKey, state: .queued).count, 1,
            "Không có mediaSender thì job media nằm yên, không bị đánh hỏng")
    }

    func testAmbiguousBecomesUnknownAndNeverResends() async throws {
        let client = makeClient()
        let now = Date()
        let job = try XCTUnwrap(client.enqueueMediaSend(
            conversationID: "u1", attachments: [imageAttachment()],
            idempotencyKey: "media-3", now: now))
        let recorder = MediaRecorder()
        recorder.result = .failure(SGZaloTransportError.ambiguous("upload-timeout"))
        let unknown = await client.processNext(
            transport: MediaJobStubTransport(), mediaSender: recorder.sender(),
            now: now, jitterUnit: 0)
        XCTAssertEqual(unknown?.state, .unknown)
        let ref = try XCTUnwrap(job.payload?.attachmentRef)
        XCTAssertTrue(client.mediaOutbox.contains(ref: ref),
                      "Unknown giữ file chờ xử lý tay")
        // Lần drain sau không được gửi lại job unknown.
        let again = await client.processNext(
            transport: MediaJobStubTransport(), mediaSender: recorder.sender(),
            now: now.addingTimeInterval(3600), jitterUnit: 0)
        XCTAssertNil(again)
        XCTAssertEqual(recorder.calls.count, 1)
    }

    func testRejectedBecomesFailedAndKeepsStagedFile() async throws {
        let client = makeClient()
        let now = Date()
        let job = try XCTUnwrap(client.enqueueMediaSend(
            conversationID: "u1",
            attachments: [SGZaloMediaAttachment(
                fileName: "bao-gia.exe", data: Data([1, 2, 3]))],
            idempotencyKey: "media-4", now: now))
        let recorder = MediaRecorder()
        recorder.result = .failure(
            SGZaloTransportError.rejected("restricted-extension-exe"))
        let failed = await client.processNext(
            transport: MediaJobStubTransport(), mediaSender: recorder.sender(),
            now: now, jitterUnit: 0)
        XCTAssertEqual(failed?.state, .failed)
        XCTAssertEqual(failed?.lastError, "restricted-extension-exe")
        let ref = try XCTUnwrap(job.payload?.attachmentRef)
        XCTAssertTrue(client.mediaOutbox.contains(ref: ref),
                      "Failed giữ file để gửi lại tay")
        let staged = try client.mediaOutbox.load(ref: ref)
        XCTAssertEqual(staged.first?.fileName, "bao-gia.exe")
    }

    func testNotConnectedRetriesWithBackoffThenSucceeds() async {
        let client = makeClient()
        let now = Date()
        _ = client.enqueueMediaSend(
            conversationID: "u1", attachments: [imageAttachment()],
            idempotencyKey: "media-5", now: now)
        let recorder = MediaRecorder()
        recorder.result = .failure(SGZaloTransportError.notConnected)
        let first = await client.processNext(
            transport: MediaJobStubTransport(), mediaSender: recorder.sender(),
            now: now, jitterUnit: 0)
        XCTAssertEqual(first?.state, .queued, "notConnected là lỗi tạm trước khi chạm mạng")
        XCTAssertGreaterThan(first?.notBefore ?? now, now)
        recorder.result = .success(["m-media"])
        let second = await client.processNext(
            transport: MediaJobStubTransport(), mediaSender: recorder.sender(),
            now: now.addingTimeInterval(3600), jitterUnit: 0)
        XCTAssertEqual(second?.state, .succeeded)
        XCTAssertEqual(recorder.calls.count, 2)
    }

    func testQueuedMediaSurvivesRestart() async {
        let store = SGInMemoryJobStore()
        let now = Date()
        let first = makeClient(jobStore: store)
        _ = first.enqueueMediaSend(
            conversationID: "g1", isGroup: true, caption: "Báo giá",
            attachments: [SGZaloMediaAttachment(
                fileName: "bao-gia.pdf", data: Data(repeating: 3, count: 16))],
            idempotencyKey: "media-6", now: now)
        // Client mới cùng job store + outbox như mở lại app.
        let restarted = makeClient(jobStore: store)
        let recorder = MediaRecorder()
        let done = await restarted.processNext(
            transport: MediaJobStubTransport(), mediaSender: recorder.sender(),
            now: now, jitterUnit: 0)
        XCTAssertEqual(done?.state, .succeeded)
        XCTAssertEqual(recorder.calls.first?.1, true)
        XCTAssertEqual(recorder.calls.first?.3, ["bao-gia.pdf"])
    }

    func testMissingStagedFileFailsWithoutTouchingNetwork() async throws {
        let client = makeClient()
        let now = Date()
        let job = try XCTUnwrap(client.enqueueMediaSend(
            conversationID: "u1", attachments: [imageAttachment()],
            idempotencyKey: "media-7", now: now))
        client.mediaOutbox.remove(ref: try XCTUnwrap(job.payload?.attachmentRef))
        let recorder = MediaRecorder()
        let failed = await client.processNext(
            transport: MediaJobStubTransport(), mediaSender: recorder.sender(),
            now: now, jitterUnit: 0)
        XCTAssertEqual(failed?.state, .failed)
        XCTAssertEqual(failed?.lastError, "media-outbox-missing")
        XCTAssertEqual(recorder.calls.count, 0)
        XCTAssertEqual(client.consecutiveSendFailures, 0,
                       "Lỗi file cục bộ không tính circuit của nick")
    }

    func testEnqueueRejectsImageWithoutDimensions() {
        let client = makeClient()
        XCTAssertNil(client.enqueueMediaSend(
            conversationID: "u1",
            attachments: [SGZaloMediaAttachment(
                fileName: "anh.jpg", data: Data([1]))],
            idempotencyKey: "media-8", now: Date()))
        XCTAssertTrue(client.jobStore.jobs(
            account: client.accountKey, state: nil).isEmpty)
    }

    func testOutboxRejectsPathTraversalRef() {
        let outbox = SGZaloMediaOutbox(baseDirectory: tempDirectory)
        XCTAssertThrowsError(try outbox.load(ref: "../ngoai"))
        XCTAssertFalse(outbox.contains(ref: "../../etc"))
        outbox.remove(ref: "../ngoai")
    }
}
