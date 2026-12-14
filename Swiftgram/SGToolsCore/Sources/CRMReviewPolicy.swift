import Foundation

/// Local review rules: a merge must not silently move a verified identity.
enum CRMReviewPolicy {
    static func allowsMerge(primaryPeerID: Int64?, duplicatePeerID: Int64?) -> Bool {
        duplicatePeerID == nil || primaryPeerID == duplicatePeerID
    }

    static func retainsPrimaryGrant(peerID: Int64?) -> Bool {
        guard let peerID = peerID else { return false }
        return peerID != 0
    }

    /// Clamp before adding, so even Int.max cannot overflow an offset.
    static func pageRange(count: Int, offset: Int, limit: Int) -> Range<Int> {
        let safeCount = max(0, count)
        let start = min(max(0, offset), safeCount)
        return start..<(start + min(max(0, limit), safeCount - start))
    }
}
