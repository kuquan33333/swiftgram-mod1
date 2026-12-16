import XCTest
import SGBusinessCore
@testable import SGZaloWeb
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Mock theo đúng hình dạng zca-js 2.4.0: response ngoài
/// {error_code:0, data:<AES>} giải mã ra {error_code:0, data:{...}}.
final class ZaloGroupTransportTests: XCTestCase {
    private let secretKey = Data(repeating: 7, count: 32).base64EncodedString()

    private final class Recorder: @unchecked Sendable {
        private(set) var requests: [URLRequest] = []
        private let lock = NSLock()
        func record(_ request: URLRequest) {
            lock.lock(); requests.append(request); lock.unlock()
        }
        var urls: [String] { requests.compactMap { $0.url?.absoluteString } }
    }

    private func makeSession() -> SGZaloWebSession {
        SGZaloWebSession(
            account: SGAccountKey(platform: .zalo, localAccountID: "shop1"),
            imei: "imei-1", userAgent: "UA", apiType: 30, apiVersion: 695,
            cookieRef: "cookies", secretKeyRef: "secret",
            serviceMap: [
                "group": ["https://group.example"],
                "group_poll": ["https://poll.example"],
                "profile": ["https://profile.example"],
            ])
    }

    private static func encryptedResponse(_ data: [String: Any], secretKey: String) throws -> SGZaloHTTPResponse {
        let crypto = SGZaloWebCrypto()
        let inner = try JSONSerialization.data(
            withJSONObject: ["error_code": 0, "data": data])
        let encrypted = try crypto.encryptParams(inner, secretKeyBase64: secretKey)
        let outer = try JSONSerialization.data(
            withJSONObject: ["error_code": 0, "data": encrypted])
        return SGZaloHTTPResponse(data: outer, statusCode: 200)
    }

    private func makeTransport(
        recorder: Recorder,
        handler: @escaping @Sendable (URLRequest) throws -> SGZaloHTTPResponse
    ) -> SGZaloGroupTransport {
        let session = makeSession()
        let key = secretKey
        return SGZaloGroupTransport(
            sessionProvider: { session },
            secretKeyProvider: { key },
            perform: { request in
                recorder.record(request)
                return try handler(request)
            })
    }

    func testScanJoinedGroupsUsesGetLgThenGetMg() async throws {
        let recorder = Recorder()
        let transport = makeTransport(recorder: recorder) { [secretKey] request in
            let url = request.url?.absoluteString ?? ""
            if url.contains("/api/group/getlg/v4") {
                return try Self.encryptedResponse([
                    "version": "1",
                    "gridVerMap": ["g2": "5", "g1": "3"],
                ], secretKey: secretKey)
            }
            if url.contains("/api/group/getmg-v2") {
                return try Self.encryptedResponse([
                    "gridInfoMap": [
                        "g1": ["name": "Nhóm Một", "totalMember": 12, "hasMoreMember": 0],
                        "g2": ["name": "Nhóm Hai", "totalMember": 300, "hasMoreMember": 1],
                    ],
                    "removedsGroup": [], "unchangedsGroup": [],
                ], secretKey: secretKey)
            }
            throw SGZaloTransportError.rejected("unexpected-url")
        }
        let groups = try await transport.scanJoinedGroups()
        XCTAssertEqual(groups.map(\.groupID), ["g1", "g2"])
        XCTAssertEqual(groups.first?.name, "Nhóm Một")
        XCTAssertEqual(groups.last?.totalMember, 300)
        XCTAssertEqual(groups.last?.hasMoreMember, true)
        XCTAssertTrue(recorder.urls.first?.contains("poll.example/api/group/getlg/v4") ?? false)
        XCTAssertTrue(recorder.urls.first?.contains("zpw_ver=695") ?? false)
        XCTAssertTrue(recorder.urls.last?.contains("group.example/api/group/getmg-v2") ?? false)
    }

    func testScanMembersByLinkParsesCurrentMems() async throws {
        let recorder = Recorder()
        let transport = makeTransport(recorder: recorder) { [secretKey] request in
            XCTAssertTrue(request.url?.absoluteString.contains("/api/group/link/ginfo") ?? false)
            XCTAssertTrue(request.url?.absoluteString.contains("params=") ?? false)
            return try Self.encryptedResponse([
                "groupId": "g9", "name": "Nhóm Link", "totalMember": 50,
                "hasMoreMember": 1,
                "currentMems": [
                    ["id": "u1", "dName": "An", "zaloName": "An Zalo"],
                    ["id": "u2", "dName": "", "zaloName": "Bình"],
                    ["id": "u1", "dName": "An trùng"],
                    ["id": "", "dName": "Rỗng"],
                ],
            ], secretKey: secretKey)
        }
        let result = try await transport.scanMembersByLink(
            XCTUnwrap(URL(string: "https://zalo.me/g/abc123")))
        XCTAssertEqual(result.group.groupID, "g9")
        XCTAssertEqual(result.group.totalMember, 50)
        XCTAssertTrue(result.group.hasMoreMember)
        XCTAssertEqual(result.members.map(\.remoteUserID), ["u1", "u2"])
        XCTAssertEqual(result.members.first?.displayName, "An")
    }

    func testScanMembersByLinkRejectsForeignLinkWithoutNetwork() async {
        let recorder = Recorder()
        let transport = makeTransport(recorder: recorder) { _ in
            throw SGZaloTransportError.rejected("must-not-call")
        }
        do {
            _ = try await transport.scanMembersByLink(
                XCTUnwrap(URL(string: "https://evilzalo.me/g/abc")))
            XCTFail("link miền giả mạo phải bị loại")
        } catch let error as SGGroupTransportError {
            XCTAssertEqual(error, .rejected("invalid-zalo-group-link"))
        } catch {
            XCTFail("sai loại lỗi: \(error)")
        }
        XCTAssertTrue(recorder.requests.isEmpty)
    }

    func testScanGroupMembersParsesGridInfoMap() async throws {
        let recorder = Recorder()
        let transport = makeTransport(recorder: recorder) { [secretKey] _ in
            try Self.encryptedResponse([
                "gridInfoMap": [
                    "g1": [
                        "name": "Nhóm Một", "totalMember": 3, "hasMoreMember": 0,
                        "currentMems": [["id": "u1", "dName": "An"]],
                    ],
                ],
            ], secretKey: secretKey)
        }
        let result = try await transport.scanGroupMembers(groupID: "g1")
        XCTAssertEqual(result.group.name, "Nhóm Một")
        XCTAssertEqual(result.members.map(\.remoteUserID), ["u1"])
    }

    func testInviteParsesErrorMembers() async throws {
        let recorder = Recorder()
        let transport = makeTransport(recorder: recorder) { [secretKey] request in
            XCTAssertTrue(request.url?.absoluteString.contains("/api/group/invite/v2") ?? false)
            XCTAssertEqual(request.httpMethod, "POST")
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            XCTAssertTrue(body.hasPrefix("params="))
            return try Self.encryptedResponse([
                "errorMembers": ["u2"],
                "error_data": ["u2": ["already-member"]],
            ], secretKey: secretKey)
        }
        let outcome = try await transport.invite(memberIDs: ["u1", "u2"], toGroupID: "g1")
        XCTAssertEqual(outcome.invitedMemberIDs, ["u1"])
        XCTAssertEqual(outcome.failedMemberIDs, ["u2"])
    }

    func testInviteServerErrorCodeIsRejected() async {
        let recorder = Recorder()
        let transport = makeTransport(recorder: recorder) { _ in
            let outer = try JSONSerialization.data(withJSONObject: [
                "error_code": 123, "error_message": "restricted",
            ])
            return SGZaloHTTPResponse(data: outer, statusCode: 200)
        }
        do {
            _ = try await transport.invite(memberIDs: ["u1"], toGroupID: "g1")
            XCTFail("error_code khác 0 phải bị từ chối")
        } catch let error as SGGroupTransportError {
            XCTAssertEqual(error, .rejected("zalo-123:restricted"))
        } catch {
            XCTFail("sai loại lỗi: \(error)")
        }
    }

    func testNotConnectedWhenNoSecretKeyOrServiceMap() async {
        let session = makeSession()
        let noKey = SGZaloGroupTransport(
            sessionProvider: { session },
            secretKeyProvider: { nil },
            perform: { _ in throw SGZaloTransportError.rejected("must-not-call") })
        do {
            _ = try await noKey.scanJoinedGroups()
            XCTFail("thiếu secretKey phải fail-closed")
        } catch let error as SGGroupTransportError {
            XCTAssertEqual(error, .notConnected)
        } catch {
            XCTFail("sai loại lỗi: \(error)")
        }

        var bareSession = makeSession()
        bareSession.serviceMap = [:]
        let frozenBareSession = bareSession
        let key = secretKey
        let noMap = SGZaloGroupTransport(
            sessionProvider: { frozenBareSession },
            secretKeyProvider: { key },
            perform: { _ in throw SGZaloTransportError.rejected("must-not-call") })
        do {
            _ = try await noMap.invite(memberIDs: ["u1"], toGroupID: "g1")
            XCTFail("thiếu service map phải fail-closed")
        } catch let error as SGGroupTransportError {
            XCTAssertEqual(error, .notConnected)
        } catch {
            XCTFail("sai loại lỗi: \(error)")
        }
    }

    func testProxyGateNotConnectedStaysNotConnected() async {
        let recorder = Recorder()
        let transport = makeTransport(recorder: recorder) { _ in
            throw SGZaloTransportError.notConnected
        }
        do {
            _ = try await transport.invite(memberIDs: ["u1"], toGroupID: "g1")
            XCTFail("cổng proxy đóng phải báo notConnected")
        } catch let error as SGGroupTransportError {
            XCTAssertEqual(error, .notConnected)
        } catch {
            XCTFail("sai loại lỗi: \(error)")
        }
    }
}
