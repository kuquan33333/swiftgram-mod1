import Foundation

public enum CRMListSort: CaseIterable, Equatable {
    case original, ascending, descending
}

/// Read-only list projection. The store remains the account-scoped source of truth.
public struct CRMListPage {
    public let rows: [CRMCustomer]
    public let total: Int
    public let index: Int
    public let hasPrevious: Bool
    public let hasNext: Bool
}

public enum CRMListProjection {
    public static let pageSize = 30

    public static func page(records: [CRMCustomer], stage: CRMStage?, sort: CRMListSort, requestedPage: Int) -> CRMListPage {
        let filtered = records.filter { stage == nil || $0.stage == stage }
        let ordered: [CRMCustomer]
        switch sort {
        case .original:
            ordered = filtered
        case .ascending, .descending:
            ordered = filtered.sorted { lhs, rhs in
                let comparison = lhs.name.localizedStandardCompare(rhs.name)
                if comparison == .orderedSame { return lhs.id.uuidString < rhs.id.uuidString }
                return comparison == (sort == .ascending ? .orderedAscending : .orderedDescending)
            }
        }
        let total = ordered.count
        let index = min(max(0, requestedPage), max(0, (total - 1) / pageSize))
        let start = min(index * pageSize, total)
        let end = min(start + pageSize, total)
        return CRMListPage(rows: Array(ordered[start..<end]), total: total, index: index,
                           hasPrevious: index > 0, hasNext: end < total)
    }
}
