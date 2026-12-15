import Foundation

/// Local Inbox search. Normalize the query once per filter pass, not per row.
public struct InboxSearch {
    private let tokens: [String]

    public init(query: String) {
        tokens = Self.fold(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    private static func fold(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "vi_VN"))
            .replacingOccurrences(of: "đ", with: "d")
    }

    public func matches(name: String?, peerID: Int64, labels: [String]) -> Bool {
        guard !tokens.isEmpty else { return true }
        let fields = [name ?? "", String(peerID)] + labels
        let normalized = fields.map(Self.fold)
        return tokens.allSatisfy { token in normalized.contains { $0.contains(token) } }
    }
}
