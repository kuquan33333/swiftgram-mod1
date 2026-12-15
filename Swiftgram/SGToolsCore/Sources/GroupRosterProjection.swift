import Foundation

/// Read-only projection of already-loaded chat peers. Never queries members
/// or treats a bounded chat-list snapshot as a complete account inventory.
public struct GroupRosterPage<Value> {
    public let rows: [Value]
    public let total: Int
    public let index: Int
    public let pageCount: Int
    public var hasPrevious: Bool { index > 0 }
    public var hasNext: Bool { index + 1 < pageCount }
}

public enum GroupRosterProjection {
    public static let pageSize = 20

    public static func orderedMembers<Value>(_ values: [Value], id: (Value) -> Int64,
                                             title: (Value) -> String, isMember: (Value) -> Bool) -> [Value] {
        var seen = Set<Int64>()
        return values.filter { isMember($0) && seen.insert(id($0)).inserted }.sorted {
            let order = title($0).localizedStandardCompare(title($1))
            return order == .orderedSame ? id($0) < id($1) : order == .orderedAscending
        }
    }

    public static func page<Value>(_ ordered: [Value], adminOnly: Bool,
                                    requestedPage: Int, isAdmin: (Value) -> Bool) -> GroupRosterPage<Value> {
        let filtered = adminOnly ? ordered.filter(isAdmin) : ordered
        let count = filtered.count
        let pages = max(1, count / pageSize + (count % pageSize == 0 ? 0 : 1))
        let index = min(max(0, requestedPage), pages - 1)
        let start = index * pageSize
        return GroupRosterPage(rows: Array(filtered[start..<min(count, start + pageSize)]),
                               total: count, index: index, pageCount: pages)
    }
}
