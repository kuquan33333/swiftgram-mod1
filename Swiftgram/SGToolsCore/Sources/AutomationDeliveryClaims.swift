import Foundation

/// A bounded, durable claim journal. Persist the mutated value before doing
/// any side effect. A claimed event is never automatically retried, even
/// if the process dies before the action completes.
public struct AutomationDeliveryClaims: Codable {
    private struct Entry: Codable {
        let peerID: Int64
        let namespace: Int64
        let messageID: Int64
        let eventDate: Date
    }
    private var entries: [Entry] = []
    private var latestTime: Date?
    public static let maximumAge: TimeInterval = 300
    public static let maximumEntries = 10000
    public init() {}

    public mutating func claim(peerID: Int64, namespace: Int64, messageID: Int64,
                               eventDate: Date, now: Date) -> Bool {
        guard peerID != 0, messageID > 0,
              eventDate.timeIntervalSinceReferenceDate.isFinite,
              now.timeIntervalSinceReferenceDate.isFinite,
              eventDate <= now,
              now.timeIntervalSince(eventDate) <= Self.maximumAge,
              latestTime.map({ now >= $0 }) ?? true,
              entries.count <= Self.maximumEntries else { return false }
        // Prune only events that are too old to be accepted again. Reject a
        // backwards wall clock rather than reopening the replay window.
        entries.removeAll { now.timeIntervalSince($0.eventDate) > Self.maximumAge }
        guard !entries.contains(where: { $0.peerID == peerID && $0.namespace == namespace && $0.messageID == messageID }),
              entries.count < Self.maximumEntries else { return false }
        entries.append(Entry(peerID: peerID, namespace: namespace, messageID: messageID, eventDate: eventDate))
        latestTime = now
        return true
    }
}
