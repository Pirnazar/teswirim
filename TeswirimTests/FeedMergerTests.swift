import Foundation
import XCTest
#if SWIFT_PACKAGE
@testable import TeswirimCore
#else
@testable import Teswirim
#endif

@MainActor
final class FeedMergerTests: XCTestCase {
    let base = Date(timeIntervalSince1970: 1_800_000_000)

    /// Teswirler: 5 items per page, one item per 7 minutes. Makalam: 20 items per page, one per minute.
    /// Different page sizes and densities; the merged list must always be an exact prefix of the true
    /// global order — never skipping a fresher post that one source hasn't delivered yet.
    func testMixedPaginationNeverSkipsFresherPosts() async {
        let teswirler = (0..<40).map { item(.teswirler, "t\($0)", minutesAgo: Double($0) * 7 + 0.5, base: base) }
        let makalam = (0..<120).map { item(.makalam, "m\($0)", minutesAgo: Double($0), base: base) }
        let truth = (teswirler + makalam).sorted(by: FeedMerger.newestFirst)
        let controller = FeedController(kind: .pikir, clients: [
            .teswirler: FakeClient(site: .teswirler, items: teswirler, pageSize: 5),
            .makalam: FakeClient(site: .makalam, items: makalam, pageSize: 20),
        ])
        controller.maxRoundsPerLoad = 1

        await controller.start()
        var lastCount = -1
        var rounds = 0
        while controller.canLoadMore && rounds < 200 {
            let visible = controller.visible
            XCTAssertEqual(visible.map(\.key), Array(truth.prefix(visible.count)).map(\.key), "round \(rounds) is not a prefix")
            XCTAssertGreaterThanOrEqual(visible.count, lastCount, "list must not shrink")
            lastCount = visible.count
            await controller.loadMore()
            rounds += 1
        }
        XCTAssertEqual(controller.visible.map(\.key), truth.map(\.key))
        XCTAssertEqual(Set(controller.visible.map(\.key.site)), [.makalam, .teswirler])
    }

    func testFilterOnlyWaitsForIncludedSources() async {
        let teswirler = (0..<30).map { item(.teswirler, "t\($0)", minutesAgo: Double($0) * 10, base: base) }
        let makalam = (0..<30).map { item(.makalam, "m\($0)", minutesAgo: Double($0) + 0.25, base: base) }
        let controller = FeedController(kind: .pikir, clients: [
            .teswirler: FakeClient(site: .teswirler, items: teswirler, pageSize: 5),
            .makalam: FakeClient(site: .makalam, items: makalam, pageSize: 10),
        ])
        await controller.start()
        controller.filter = .teswirler
        XCTAssertEqual(controller.visible.count, 5, "Teswirler-only view is not held back by Makalam")
        XCTAssertTrue(controller.visible.allSatisfy { $0.key.site == .teswirler })
        controller.filter = .makalam
        XCTAssertEqual(controller.visible.count, 10)
        controller.filter = .all
        XCTAssertTrue(controller.visible.allSatisfy { $0.publishedAt >= base.addingTimeInterval(-40 * 60) })
    }

    func testSameIDOnBothSitesStaysTwoItemsAndDuplicatesCollapse() {
        var merger = FeedMerger()
        let a = item(.makalam, "100", minutesAgo: 1, base: base)
        let b = item(.teswirler, "100", minutesAgo: 2, base: base)
        merger.ingest(SourcePage(items: [a], nextCursor: nil, hasMore: false), from: .makalam)
        merger.ingest(SourcePage(items: [b], nextCursor: nil, hasMore: false), from: .teswirler)
        XCTAssertEqual(merger.visible(for: .all).map(\.key), [a.key, b.key])

        var updated = a
        updated.likeCount = 9
        let added = merger.ingest(SourcePage(items: [updated], nextCursor: nil, hasMore: false), from: .makalam)
        XCTAssertEqual(added, 0, "same site + id is a duplicate")
        XCTAssertEqual(merger.visible(for: .all).count, 2)
        XCTAssertEqual(merger.items[a.key]?.likeCount, 9, "newer copy wins")
    }

    func testItemsAreOnlyAcceptedFromTheirOwnSite() {
        var merger = FeedMerger()
        let foreign = item(.teswirler, "1", minutesAgo: 1, base: base)
        merger.ingest(SourcePage(items: [foreign], nextCursor: nil, hasMore: false), from: .makalam)
        XCTAssertTrue(merger.items.isEmpty)
    }

    func testOneSourceDownShowsTheOtherAndRetryMergesIn() async {
        let teswirler = (0..<10).map { item(.teswirler, "t\($0)", minutesAgo: Double($0) * 3, base: base) }
        let makalam = (0..<10).map { item(.makalam, "m\($0)", minutesAgo: Double($0) * 2 + 1, base: base) }
        let failing = FakeClient(site: .makalam, items: makalam, pageSize: 4)
        failing.failReads = true
        let controller = FeedController(kind: .pikir, clients: [
            .teswirler: FakeClient(site: .teswirler, items: teswirler, pageSize: 4),
            .makalam: failing,
        ])
        await controller.start()
        XCTAssertEqual(controller.failedSites, [.makalam])
        XCTAssertNotNil(controller.failureMessage(.makalam))
        XCTAssertEqual(controller.visible.map(\.key.site), Array(repeating: .teswirler, count: 4), "the working source is shown")

        await controller.loadMore()
        XCTAssertEqual(controller.visible.count, 8, "paging continues for the working source")

        failing.failReads = false
        await controller.retry(.makalam)
        XCTAssertTrue(controller.failedSites.isEmpty)
        let visible = controller.visible
        XCTAssertTrue(visible.contains { $0.key.site == .makalam })
        XCTAssertEqual(visible, visible.sorted(by: FeedMerger.newestFirst))
    }

    func testRankedSourceLateNewerItemIsInsertedInOrder() {
        var merger = FeedMerger(chronological: [.makalam: false, .teswirler: true])
        let p1 = [item(.makalam, "a", minutesAgo: 30, base: base), item(.makalam, "b", minutesAgo: 5, base: base)]
        merger.ingest(SourcePage(items: p1, nextCursor: "2", hasMore: true), from: .makalam)
        merger.ingest(SourcePage(items: [], nextCursor: nil, hasMore: false), from: .teswirler)
        XCTAssertEqual(merger.visible(for: .all).map(\.key.id), ["b", "a"])
        let p2 = [item(.makalam, "c", minutesAgo: 10, base: base), item(.makalam, "d", minutesAgo: 60, base: base)]
        merger.ingest(SourcePage(items: p2, nextCursor: nil, hasMore: false), from: .makalam)
        XCTAssertEqual(merger.visible(for: .all).map(\.key.id), ["b", "c", "a", "d"])
    }

    func testEmptyPageWithCursorDoesNotLoopForever() async {
        var merger = FeedMerger()
        merger.ingest(SourcePage(items: [], nextCursor: "same", hasMore: true, oldestDate: nil), from: .makalam)
        XCTAssertFalse(merger.state(.makalam).hasMore)
    }

    func testRefreshKeepsListAndAddsNewPosts() async {
        var teswirler = (0..<6).map { item(.teswirler, "t\($0)", minutesAgo: Double($0 + 1), base: base) }
        let client = FakeClient(site: .teswirler, items: teswirler, pageSize: 3)
        let controller = FeedController(kind: .pikir, clients: [.teswirler: client])
        await controller.start()
        await controller.loadMore()
        XCTAssertEqual(controller.visible.count, 6)
        teswirler.insert(item(.teswirler, "new", minutesAgo: 0, base: base), at: 0)
        client.allItems = teswirler
        await controller.refresh()
        XCTAssertEqual(controller.visible.first?.key.id, "new")
        XCTAssertEqual(Set(controller.visible.map(\.key.id)).count, controller.visible.count, "no duplicates after refresh")
    }
}
