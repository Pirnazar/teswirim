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
        ], chronological: [.makalam: true, .teswirler: true])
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

    /// A late ranked item that would land between rows already on screen is held (no jump under the
    /// reader's finger); revealing puts it at its sorted position. Older items are appended as usual.
    func testRankedLateItemAboveScreenIsHeldUntilRevealed() {
        var merger = FeedMerger(chronological: [.makalam: false, .teswirler: true])
        let p1 = [item(.makalam, "a", minutesAgo: 30, base: base), item(.makalam, "b", minutesAgo: 5, base: base)]
        merger.ingest(SourcePage(items: p1, nextCursor: "2", hasMore: true), from: .makalam)
        merger.ingest(SourcePage(items: [], nextCursor: nil, hasMore: false), from: .teswirler)
        XCTAssertEqual(merger.visible(for: .all).map(\.key.id), ["b", "a"])
        let onScreenLast = merger.visible(for: .all).last!.publishedAt
        let p2 = [item(.makalam, "c", minutesAgo: 10, base: base), item(.makalam, "d", minutesAgo: 60, base: base)]
        merger.ingest(SourcePage(items: p2, nextCursor: nil, hasMore: false), from: .makalam, holdingAbove: onScreenLast)
        XCTAssertEqual(merger.visible(for: .all).map(\.key.id), ["b", "a", "d"], "rows on screen keep their places")
        XCTAssertEqual(merger.heldCount(for: .all), 1)
        merger.revealHeld()
        XCTAssertEqual(merger.visible(for: .all).map(\.key.id), ["b", "c", "a", "d"])
        XCTAssertEqual(merger.heldCount(for: .all), 0)
    }

    /// The ranked Makalam stream must not hold back the chronological Teswirler stream: its "oldest seen"
    /// says nothing about later pages, and waiting for it made the feed slow.
    func testRankedSourceDoesNotHoldBackChronologicalOne() {
        var merger = FeedMerger(chronological: [.makalam: false, .teswirler: true])
        merger.ingest(SourcePage(items: [item(.makalam, "m", minutesAgo: 1, base: base)], nextCursor: "2", hasMore: true,
                                 oldestDate: base.addingTimeInterval(-60)), from: .makalam)
        let t = (0..<5).map { item(.teswirler, "t\($0)", minutesAgo: Double($0) * 60, base: base) }
        merger.ingest(SourcePage(items: t, nextCursor: "5", hasMore: true), from: .teswirler)
        XCTAssertEqual(merger.visible(for: .all).count, 6, "all Teswirler rows are visible although Makalam still has pages")
        XCTAssertEqual(merger.nextSourceToLoad(for: .all), .teswirler)
        // Makalam alone: it is the only source left, so it holds the horizon again.
        XCTAssertEqual(merger.nextSourceToLoad(for: .makalam), .makalam)
    }

    /// Infinite scroll asks the chronological source and tops up the ranked one in the same round.
    func testLoadMoreFetchesRankedSourceInParallelWhenItsBufferIsLow() async {
        let teswirler = (0..<30).map { item(.teswirler, "t\($0)", minutesAgo: Double($0) * 3, base: base) }
        let makalam = (0..<30).map { item(.makalam, "m\($0)", minutesAgo: Double($0) * 3 + 1, base: base) }
        let t = FakeClient(site: .teswirler, items: teswirler, pageSize: 5)
        let m = FakeClient(site: .makalam, items: makalam, pageSize: 5)
        let controller = FeedController(kind: .pikir, clients: [.teswirler: t, .makalam: m])
        await controller.start()
        XCTAssertEqual(t.pageCalls, 1)
        XCTAssertEqual(m.pageCalls, 1)
        await controller.loadMore()
        XCTAssertEqual(t.pageCalls, 2)
        XCTAssertEqual(m.pageCalls, 2, "ranked source was topped up in the same round")
        let visible = controller.visible
        XCTAssertEqual(visible, visible.sorted(by: FeedMerger.newestFirst), "list stays sorted")
        XCTAssertEqual(Set(visible.map(\.key)).count, visible.count)
    }

    /// The saved top of the feed is shown at launch and replaced by fresh pages without duplicates.
    func testSnapshotIsShownUntilFirstPagesArrive() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("snap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FeedSnapshotStore(directory: dir)
        let old = (0..<3).map { item(.teswirler, "t\($0)", minutesAgo: Double($0) + 10, base: base) }
        store.save(old, kind: .pikir)
        let fresh = [item(.teswirler, "new", minutesAgo: 1, base: base)] + old
        let client = FakeClient(site: .teswirler, items: fresh, pageSize: 10)
        let controller = FeedController(kind: .pikir, clients: [.teswirler: client], snapshots: store)
        XCTAssertTrue(controller.showingSnapshot)
        XCTAssertEqual(controller.visible.map(\.key.id), ["t0", "t1", "t2"], "snapshot visible before any request")
        await controller.start()
        XCTAssertFalse(controller.showingSnapshot)
        XCTAssertEqual(controller.visible.map(\.key.id), ["new", "t0", "t1", "t2"])
        XCTAssertEqual(store.load(.pikir).map(\.key.id), ["new", "t0", "t1", "t2"], "snapshot updated")
        XCTAssertTrue(store.load(.pikir, now: Date().addingTimeInterval(FeedSnapshotStore.maxAge + 1)).isEmpty,
                      "old snapshots are ignored")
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
