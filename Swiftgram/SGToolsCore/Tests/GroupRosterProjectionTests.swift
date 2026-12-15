import XCTest
@testable import SGToolsCore

final class GroupRosterProjectionTests: XCTestCase {
    private struct Peer: Equatable {
        let id: Int64
        let title: String
        let member: Bool
        let admin: Bool
    }
    private func ordered(_ peers: [Peer]) -> [Peer] {
        GroupRosterProjection.orderedMembers(peers, id: { $0.id }, title: { $0.title }, isMember: { $0.member })
    }
    private func page(_ peers: [Peer], admin: Bool, index: Int) -> GroupRosterPage<Peer> {
        GroupRosterProjection.page(peers, adminOnly: admin, requestedPage: index, isAdmin: { $0.admin })
    }

    func testMergedListsExcludeNonmembersAndDuplicateIDs() {
        let a = Peer(id: 1, title: "Zeta", member: true, admin: true)
        let b = Peer(id: 2, title: "Alpha", member: true, admin: false)
        let outsider = Peer(id: 3, title: "Other", member: false, admin: true)
        XCTAssertEqual(ordered([a, outsider, b, a]), [b, a])
    }

    func testSameTitleUsesStableIDOrder() {
        let a = Peer(id: 2, title: "Same", member: true, admin: false)
        let b = Peer(id: 1, title: "Same", member: true, admin: false)
        XCTAssertEqual(ordered([a, b]), ordered([b, a]))
    }

    func testPagingAndAdminFilterClampBounds() {
        let peers = (0..<45).map { Peer(id: Int64($0), title: "Group \($0)", member: true, admin: $0 == 3) }
        let first = page(peers, admin: false, index: Int.min)
        XCTAssertEqual(first.rows.count, 20)
        XCTAssertFalse(first.hasPrevious)
        XCTAssertTrue(first.hasNext)
        let last = page(peers, admin: false, index: Int.max)
        XCTAssertEqual(last.rows.count, 5)
        XCTAssertEqual(last.index, 2)
        XCTAssertFalse(last.hasNext)
        let admins = page(peers, admin: true, index: 2)
        XCTAssertEqual(admins.rows.map(\.id), [3])
        XCTAssertEqual(admins.index, 0)
    }

    func testEmptyAndExactPageBoundary() {
        let empty = page([], admin: true, index: Int.max)
        XCTAssertEqual(empty.total, 0)
        XCTAssertEqual(empty.pageCount, 1)
        XCTAssertTrue(empty.rows.isEmpty)
        XCTAssertFalse(empty.hasNext)
        let peers = (0..<20).map { Peer(id: Int64($0), title: "Group \($0)", member: true, admin: true) }
        XCTAssertFalse(page(peers, admin: true, index: 1).hasNext)
    }
}
