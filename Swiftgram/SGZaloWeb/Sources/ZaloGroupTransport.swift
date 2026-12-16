import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SGBusinessCore

/// Transport quét/mời nhóm Zalo Web theo bằng chứng zca-js 2.4.0 local
/// (dist/apis): getAllGroups, getGroupInfo, getGroupLinkInfo,
/// addUserToGroup; giải mã response theo utils.js handleZaloResponse.
///
/// Giới hạn thật: chỉ thấy thành viên server trả về (hiển thị/phân
/// trang), không quét thành viên ẩn; mời là API không chính thức, có
/// rủi ro hạn chế nick. Chưa kiểm chứng request thật trên iPhone.
/// Mọi request đi qua performer của SGZaloWebTransport (cổng proxy +
/// cookie jar của nick, fail-closed) — file này không tự mở mạng.
public struct SGZaloGroupTransport: SGGroupTransport {
    public typealias Performer = @Sendable (URLRequest) async throws -> SGZaloHTTPResponse

    private let sessionProvider: @Sendable () -> SGZaloWebSession
    private let secretKeyProvider: @Sendable () -> String?
    private let perform: Performer
    private let crypto: any SGZaloCrypto

    public init(
        sessionProvider: @escaping @Sendable () -> SGZaloWebSession,
        secretKeyProvider: @escaping @Sendable () -> String?,
        perform: @escaping Performer,
        crypto: any SGZaloCrypto = SGZaloWebCrypto()
    ) {
        self.sessionProvider = sessionProvider
        self.secretKeyProvider = secretKeyProvider
        self.perform = perform
        self.crypto = crypto
    }

    // MARK: - Quét nhóm đã tham gia

    /// getAllGroups.js: GET {group_poll[0]}/api/group/getlg/v4, trả
    /// gridVerMap (chỉ ID + version, không tên). Tên/số thành viên lấy
    /// tiếp bằng getGroupInfo theo lô để UI hiện được.
    public func scanJoinedGroups() async throws -> [SGGroupSummary] {
        let session = sessionProvider()
        guard let url = serviceURL(session, key: "group_poll", path: "/api/group/getlg/v4") else {
            throw SGGroupTransportError.notConnected
        }
        let data = try await performDecoded(request(url: url, method: "GET"))
        guard let gridVerMap = data["gridVerMap"] as? [String: Any] else {
            throw SGGroupTransportError.ambiguous("getlg-no-gridVerMap")
        }
        let groupIDs = gridVerMap.keys.filter { !$0.isEmpty }.sorted()
        guard !groupIDs.isEmpty else { return [] }
        // Lô 50 nhóm/lượt để không gửi một params quá lớn.
        var summaries: [SGGroupSummary] = []
        for chunk in stride(from: 0, to: groupIDs.count, by: 50).map({
            Array(groupIDs[$0..<min($0 + 50, groupIDs.count)])
        }) {
            let infos = try await fetchGroupInfos(session: session, groupIDs: chunk)
            summaries.append(contentsOf: chunk.map { infos[$0] ?? SGGroupSummary(groupID: $0, name: "Nhóm \($0)") })
        }
        return summaries
    }

    // MARK: - Quét thành viên

    /// getGroupLinkInfo.js: GET {group[0]}/api/group/link/ginfo với
    /// params mã hoá {link, avatar_size, member_avatar_size, mpage}.
    /// Chỉ đọc thông tin link, KHÔNG tự tham gia nhóm.
    public func scanMembersByLink(_ link: URL) async throws -> SGGroupScanResult {
        guard SGGroupInvitePlanner.validatedGroupLink(link.absoluteString, platform: .zalo) != nil else {
            throw SGGroupTransportError.rejected("invalid-zalo-group-link")
        }
        let session = sessionProvider()
        let params: [String: Any] = [
            "link": link.absoluteString,
            "avatar_size": 120,
            "member_avatar_size": 120,
            "mpage": 1,
        ]
        let data = try await performEncryptedGET(
            session: session, key: "group", path: "/api/group/link/ginfo", params: params)
        guard let groupID = SGZaloWebTransport.stringValue(data["groupId"]), !groupID.isEmpty else {
            throw SGGroupTransportError.ambiguous("link-ginfo-no-groupId")
        }
        let summary = SGGroupSummary(
            groupID: groupID,
            name: SGZaloWebTransport.stringValue(data["name"]) ?? "Nhóm Zalo",
            totalMember: SGZaloWebTransport.intValue(data["totalMember"]),
            hasMoreMember: (SGZaloWebTransport.intValue(data["hasMoreMember"]) ?? 0) != 0)
        return SGGroupScanResult(group: summary, members: Self.members(from: data["currentMems"]))
    }

    /// getGroupInfo.js: POST {group[0]}/api/group/getmg-v2, params
    /// {gridVerMap: JSON {groupId: 0}}. Thành viên hiển thị ở
    /// currentMems; memberIds có thể đầy đủ hơn nhưng không có tên —
    /// chỉ trả người có tên hiển thị, kèm cờ hasMoreMember.
    public func scanGroupMembers(groupID: String) async throws -> SGGroupScanResult {
        let cleanID = groupID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else { throw SGGroupTransportError.rejected("empty-group-id") }
        let session = sessionProvider()
        let data = try await fetchGroupInfoData(session: session, groupIDs: [cleanID])
        guard let gridInfoMap = data["gridInfoMap"] as? [String: Any],
              let info = gridInfoMap[cleanID] as? [String: Any] else {
            throw SGGroupTransportError.rejected("group-not-found-or-no-access")
        }
        return SGGroupScanResult(
            group: Self.summary(groupID: cleanID, info: info),
            members: Self.members(from: info["currentMems"]))
    }

    // MARK: - Mời thành viên

    /// addUserToGroup.js: POST {group[0]}/api/group/invite/v2, params
    /// {grid, members, memberTypes: [-1...], imei, clientLang}.
    /// Response: {errorMembers, error_data}. Người không nằm trong
    /// errorMembers mới tính là đã mời; lỗi mạng giữa chừng =
    /// ambiguous, không tự mời lại.
    public func invite(memberIDs: [String], toGroupID groupID: String) async throws -> SGGroupInviteOutcome {
        let cleanGroupID = groupID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanMembers = memberIDs
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleanGroupID.isEmpty, !cleanMembers.isEmpty else {
            throw SGGroupTransportError.rejected("empty-invite")
        }
        let session = sessionProvider()
        let params: [String: Any] = [
            "grid": cleanGroupID,
            "members": cleanMembers,
            "memberTypes": cleanMembers.map { _ in -1 },
            "imei": session.imei,
            "clientLang": "vi",
        ]
        let data: [String: Any]
        do {
            data = try await performEncryptedPOST(
                session: session, key: "group", path: "/api/group/invite/v2", params: params)
        } catch let error as SGGroupTransportError {
            // notConnected/rejected chắc chắn chưa mời; còn lại không rõ.
            switch error {
            case .notConnected, .rejected: throw error
            case .ambiguous: throw error
            }
        }
        let failed = Set((data["errorMembers"] as? [Any] ?? [])
            .compactMap { SGZaloWebTransport.stringValue($0) })
        return SGGroupInviteOutcome(
            invitedMemberIDs: cleanMembers.filter { !failed.contains($0) },
            failedMemberIDs: cleanMembers.filter { failed.contains($0) })
    }

    // MARK: - Nền request/response (handleZaloResponse)

    private func serviceURL(_ session: SGZaloWebSession, key: String, path: String) -> URL? {
        guard let base = session.serviceMap[key]?.first, !base.isEmpty else { return nil }
        return SGZaloWebEndpoint.apiURL(
            base + path, apiType: session.apiType, apiVersion: session.apiVersion)
    }

    private func request(url: URL, method: String, body: Data? = nil) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("https://chat.zalo.me", forHTTPHeaderField: "Origin")
        request.setValue("https://chat.zalo.me/", forHTTPHeaderField: "Referer")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        return request
    }

    private func encryptedParams(_ params: [String: Any]) throws -> String {
        guard let key = secretKeyProvider(), !key.isEmpty else {
            throw SGGroupTransportError.notConnected
        }
        let json = try JSONSerialization.data(withJSONObject: params)
        do {
            return try crypto.encryptParams(json, secretKeyBase64: key)
        } catch {
            throw SGGroupTransportError.ambiguous("encrypt-params-failed")
        }
    }

    private func performEncryptedGET(
        session: SGZaloWebSession, key: String, path: String, params: [String: Any]
    ) async throws -> [String: Any] {
        guard let base = session.serviceMap[key]?.first, !base.isEmpty else {
            throw SGGroupTransportError.notConnected
        }
        let encrypted = try encryptedParams(params)
        guard let url = SGZaloWebEndpoint.apiURL(
            base + path, apiType: session.apiType, apiVersion: session.apiVersion,
            extra: ["params": encrypted]) else {
            throw SGGroupTransportError.rejected("bad-url")
        }
        return try await performDecoded(request(url: url, method: "GET"))
    }

    private func performEncryptedPOST(
        session: SGZaloWebSession, key: String, path: String, params: [String: Any]
    ) async throws -> [String: Any] {
        guard let url = serviceURL(session, key: key, path: path) else {
            throw SGGroupTransportError.notConnected
        }
        let encrypted = try encryptedParams(params)
        let body = Data(SGZaloWebTransport.formEncode([("params", encrypted)]).utf8)
        return try await performDecoded(request(url: url, method: "POST", body: body))
    }

    /// utils.js handleZaloResponse: error_code ngoài, giải mã AES data,
    /// error_code trong, lấy data trong. HTTP lỗi/mạng lỗi = ambiguous
    /// (trừ notConnected của cổng proxy giữ nguyên để biết chắc chưa chạy).
    private func performDecoded(_ request: URLRequest) async throws -> [String: Any] {
        guard let key = secretKeyProvider(), !key.isEmpty else {
            throw SGGroupTransportError.notConnected
        }
        let response: SGZaloHTTPResponse
        do {
            response = try await perform(request)
        } catch let error as SGZaloTransportError {
            switch error {
            case .notConnected: throw SGGroupTransportError.notConnected
            case .sessionExpired: throw SGGroupTransportError.rejected("session-expired")
            case .rejected(let reason): throw SGGroupTransportError.rejected(reason)
            case .ambiguous(let reason): throw SGGroupTransportError.ambiguous(reason)
            }
        } catch {
            throw SGGroupTransportError.ambiguous("network:\(type(of: error))")
        }
        guard (200..<300).contains(response.statusCode) else {
            throw SGGroupTransportError.ambiguous("http-\(response.statusCode)")
        }
        guard let json = SGZaloWebTransport.jsonObject(response.data) else {
            throw SGGroupTransportError.ambiguous("bad-json")
        }
        if let errorCode = SGZaloWebTransport.intValue(json["error_code"]), errorCode != 0 {
            throw SGGroupTransportError.rejected(
                "zalo-\(errorCode):\(SGZaloWebTransport.stringValue(json["error_message"]) ?? "")")
        }
        guard let dataString = SGZaloWebTransport.stringValue(json["data"]) else {
            throw SGGroupTransportError.ambiguous("no-data")
        }
        let decrypted: Data
        do {
            decrypted = try crypto.decryptResponse(dataString, secretKeyBase64: key)
        } catch {
            throw SGGroupTransportError.ambiguous("decrypt-failed")
        }
        guard let inner = SGZaloWebTransport.jsonObject(decrypted) else {
            throw SGGroupTransportError.ambiguous("inner-bad-json")
        }
        if let errorCode = SGZaloWebTransport.intValue(inner["error_code"]), errorCode != 0 {
            throw SGGroupTransportError.rejected(
                "zalo-\(errorCode):\(SGZaloWebTransport.stringValue(inner["error_message"]) ?? "")")
        }
        return (inner["data"] as? [String: Any]) ?? inner
    }

    // MARK: - getGroupInfo dùng chung

    private func fetchGroupInfoData(
        session: SGZaloWebSession, groupIDs: [String]
    ) async throws -> [String: Any] {
        let gridVerMap = Dictionary(uniqueKeysWithValues: groupIDs.map { ($0, 0) })
        let gridVerJSON = String(
            decoding: try JSONSerialization.data(withJSONObject: gridVerMap), as: UTF8.self)
        return try await performEncryptedPOST(
            session: session, key: "group", path: "/api/group/getmg-v2",
            params: ["gridVerMap": gridVerJSON])
    }

    private func fetchGroupInfos(
        session: SGZaloWebSession, groupIDs: [String]
    ) async throws -> [String: SGGroupSummary] {
        let data = try await fetchGroupInfoData(session: session, groupIDs: groupIDs)
        guard let gridInfoMap = data["gridInfoMap"] as? [String: Any] else { return [:] }
        var result: [String: SGGroupSummary] = [:]
        for (groupID, value) in gridInfoMap {
            if let info = value as? [String: Any] {
                result[groupID] = Self.summary(groupID: groupID, info: info)
            }
        }
        return result
    }

    private static func summary(groupID: String, info: [String: Any]) -> SGGroupSummary {
        SGGroupSummary(
            groupID: groupID,
            name: SGZaloWebTransport.stringValue(info["name"]) ?? "Nhóm \(groupID)",
            totalMember: SGZaloWebTransport.intValue(info["totalMember"]),
            hasMoreMember: (SGZaloWebTransport.intValue(info["hasMoreMember"]) ?? 0) != 0)
    }

    /// currentMems: [{id, dName, zaloName, ...}] (models/Group.d.ts).
    private static func members(from raw: Any?) -> [SGGroupMember] {
        guard let list = raw as? [Any] else { return [] }
        var seen = Set<String>()
        var result: [SGGroupMember] = []
        for item in list {
            guard let entry = item as? [String: Any],
                  let id = SGZaloWebTransport.stringValue(entry["id"]),
                  !id.isEmpty, seen.insert(id).inserted else { continue }
            let name = [entry["dName"], entry["zaloName"]]
                .compactMap { SGZaloWebTransport.stringValue($0) }
                .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? id
            result.append(SGGroupMember(remoteUserID: id, displayName: name))
        }
        return result
    }
}

public extension SGZaloWebTransport {
    /// Transport nhóm của chính nick này: dùng chung phiên, secretKey,
    /// cookie jar và cổng proxy fail-closed với gửi tin.
    func groupTransport() -> SGZaloGroupTransport {
        SGZaloGroupTransport(
            sessionProvider: { [weak self] in
                self?.session ?? SGZaloWebSession(
                    account: SGAccountKey(platform: .zalo, localAccountID: ""),
                    imei: "", userAgent: "", cookieRef: "")
            },
            secretKeyProvider: { [weak self] in self?.groupSecretKey },
            perform: { [weak self] request in
                guard let self else { throw SGZaloTransportError.notConnected }
                return try await self.groupPerform(request)
            },
            crypto: groupCrypto)
    }
}
