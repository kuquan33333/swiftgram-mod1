import Foundation

/// Minimal workflow metadata for the explicitly opened multi-account inbox.
/// No message body, credentials or reply templates are included.
public struct InboxOverviewConversation: Equatable {
    public let accountID: Int64
    public let peerID: Int64
    public let status: InboxStatus
    public let activity: Date
    public let followUp: Date?
    public init(accountID: Int64, peerID: Int64, status: InboxStatus, activity: Date, followUp: Date?) {
        self.accountID = accountID; self.peerID = peerID; self.status = status
        self.activity = activity; self.followUp = followUp
    }
}

public enum InboxOverviewProjection {
    public static let perAccountLimit = 50
    public static let pageSize = 20

    public static func recent(_ conversations: [InboxOverviewConversation], accountID: Int64? = nil, status: InboxStatus? = nil) -> [InboxOverviewConversation] {
        conversations.filter { row in
            (accountID == nil || row.accountID == accountID) && (status == nil || row.status == status)
        }.sorted { lhs, rhs in
            if lhs.activity != rhs.activity { return lhs.activity > rhs.activity }
            if lhs.accountID != rhs.accountID { return lhs.accountID < rhs.accountID }
            return lhs.peerID < rhs.peerID
        }
    }

    public static func page(_ conversations: [InboxOverviewConversation], requested: Int) -> (rows: [InboxOverviewConversation], index: Int, count: Int) {
        let count = conversations.count
        let index = min(max(0, requested), count == 0 ? 0 : (count - 1) / pageSize)
        let start = index * pageSize
        return (Array(conversations[start..<min(start + pageSize, count)]), index, count)
    }
}
