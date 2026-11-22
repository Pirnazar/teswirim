import Foundation

/// Drives one merged feed (Pikirler or Makalalar): first pages from both sites in parallel,
/// infinite scroll that always asks the source limiting the horizon, per-source retry and refresh.
/// Platform-independent so it can be unit-tested; the SwiftUI store observes `onChange`.
@MainActor
public final class FeedController {
    public let kind: ContentKind
    public private(set) var merger: FeedMerger
    public private(set) var isRefreshing = false
    public private(set) var started = false
    public var filter: SiteFilter = .all { didSet { if filter != oldValue { notify() } } }
    public var onChange: (() -> Void)?
    /// Upper bound of page requests per `loadMore` call (Makalam's article stream is sparse).
    public var maxRoundsPerLoad = 6

    private let clients: [Site: SiteClient]
    private let snapshots: FeedSnapshotStore?
    private var inFlight = false
    /// Last list saved on disk, shown instantly at launch until the first pages arrive.
    private var snapshot: [FeedItem] = []
    /// True once the first pages answered (or failed); before that the snapshot is shown.
    public private(set) var firstPagesArrived = false

    /// Which sources page in date order. Makalam's anonymous `for_you` feed is ranked (README → "Makalam").
    public nonisolated static let defaultOrdering: [Site: Bool] = [.makalam: false, .teswirler: true]
    private let ordering: [Site: Bool]

    public init(kind: ContentKind, clients: [Site: SiteClient], snapshots: FeedSnapshotStore? = nil,
                chronological: [Site: Bool] = FeedController.defaultOrdering) {
        self.kind = kind
        self.clients = clients
        self.snapshots = snapshots
        self.ordering = chronological
        self.merger = FeedController.makeMerger(clients: clients, chronological: chronological)
        self.snapshot = snapshots?.load(kind) ?? []
    }

    /// Sites without a client are disabled so they never hold the horizon back.
    private static func makeMerger(clients: [Site: SiteClient], chronological: [Site: Bool]) -> FeedMerger {
        var merger = FeedMerger(chronological: chronological)
        for site in Site.allCases where clients[site] == nil { merger.disable(site) }
        return merger
    }

    public var visible: [FeedItem] {
        if showingSnapshot { return snapshot.filter { filter.includes($0.key.site) } }
        return merger.visible(for: filter)
    }
    /// True while the list on screen is the saved snapshot from the previous launch.
    public var showingSnapshot: Bool { !firstPagesArrived && !snapshot.isEmpty }
    /// Late items kept off screen until `revealHeld()`.
    public var heldCount: Int { merger.heldCount(for: filter) }
    public var failedSites: [Site] { merger.failedSites(for: filter) }
    public var canLoadMore: Bool { merger.canLoadMore(for: filter) }
    public var isLoading: Bool { filter.sites.contains { merger.state($0).phase == .loading } }

    public func failureMessage(_ site: Site) -> String? {
        if case .failed(let message) = merger.state(site).phase { return message }
        return nil
    }

    private func notify() { onChange?() }

    /// Loads the first page of every site concurrently. Safe to call repeatedly.
    public func start() async {
        guard !started else { return }
        started = true
        for site in Site.allCases where clients[site] != nil { merger.beginLoading(site) }
        notify()
        for (site, result) in await firstPages() { apply(result, site: site, to: &merger) }
        // Snapshot rows the new pagination covers stay; older ones come back through paging.
        for item in snapshot { keepOld(item, in: &merger) }
        snapshot = []
        firstPagesArrived = true
        saveSnapshot()
        notify()
    }

    private func keepOld(_ item: FeedItem, in merger: inout FeedMerger) {
        let state = merger.state(item.key.site)
        if state.isFailed || !state.isPending || item.publishedAt >= state.bound { merger.adopt(item) }
    }

    /// Saves the top of the current list for the next launch.
    public func saveSnapshot() {
        guard firstPagesArrived else { return }
        snapshots?.save(Array(merger.visible(for: .all).prefix(FeedSnapshotStore.limit)), kind: kind)
    }

    /// Merges late items held off screen (the "N more" pill).
    public func revealHeld() {
        guard merger.heldCount(for: .all) > 0 else { return }
        merger.revealHeld()
        notify()
    }

    /// Pull to refresh: fetches fresh first pages into a new merger and swaps it in only after the
    /// answers arrive, so the current list stays on screen meanwhile. Already loaded items that the
    /// new pagination covers are kept; duplicates collapse by `site + id`.
    public func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        notify()
        var fresh = FeedController.makeMerger(clients: clients, chronological: ordering)
        for (site, result) in await firstPages() { apply(result, site: site, to: &fresh) }
        // Keep what we had where the new pagination covers it (a source that is down now keeps all
        // its rows). Held items come back in place: refresh starts from the top anyway.
        for item in merger.items.values { keepOld(item, in: &fresh) }
        for item in snapshot { keepOld(item, in: &fresh) }
        // A failed source keeps its previous pagination so "retry" continues where it was.
        for site in Site.allCases where fresh.state(site).isFailed && merger.state(site).started {
            fresh.restoreState(merger.state(site), for: site, failure: fresh.state(site).phase)
        }
        merger = fresh
        started = true
        firstPagesArrived = true
        snapshot = []
        isRefreshing = false
        saveSnapshot()
        notify()
    }

    private func firstPages() async -> [(Site, Result<SourcePage, APIError>)] {
        let kind = self.kind
        let pairs = Site.allCases.compactMap { site in clients[site].map { (site, $0) } }
        return await withTaskGroup(of: (Site, Result<SourcePage, APIError>).self) { group in
            for (site, client) in pairs {
                group.addTask { (site, await FeedController.fetch(client, cursor: nil, kind: kind)) }
            }
            var out: [(Site, Result<SourcePage, APIError>)] = []
            for await r in group { out.append(r) }
            return out
        }
    }

    /// Fetches pages until at least one more item becomes visible for the current filter
    /// or nothing more can be loaded.
    ///
    /// Each round asks the source limiting the horizon and, in parallel, tops up ranked sources whose
    /// look-ahead buffer runs low, so a slow ranked site never adds a sequential round trip.
    public func loadMore() async {
        guard !inFlight else { return }
        inFlight = true
        defer { inFlight = false }
        if !started { await start(); return }
        guard firstPagesArrived else { return }
        for _ in 0..<maxRoundsPerLoad {
            guard let primary = merger.nextSourceToLoad(for: filter) else { break }
            let round = [primary] + merger.companionsToLoad(with: primary, for: filter)
            let before = visible.count
            // Rows already on screen must not move: late items newer than the last row are held.
            let holdingAbove = visible.last?.publishedAt
            var requests: [(Site, SiteClient, String?)] = []
            for site in round {
                guard let client = clients[site] else { continue }
                requests.append((site, client, merger.state(site).started ? merger.state(site).cursor : nil))
                merger.beginLoading(site)
            }
            guard !requests.isEmpty else { break }
            notify()
            let results = await Self.fetchAll(requests, kind: kind)
            for site in round {
                if let result = results[site] { apply(result, site: site, to: &merger, holdingAbove: holdingAbove) }
            }
            notify()
            if visible.count > before || failedSites.contains(primary) { break }
        }
    }

    nonisolated static func fetchAll(_ requests: [(Site, SiteClient, String?)], kind: ContentKind) async
        -> [Site: Result<SourcePage, APIError>] {
        await withTaskGroup(of: (Site, Result<SourcePage, APIError>).self) { group in
            for (site, client, cursor) in requests {
                group.addTask { (site, await FeedController.fetch(client, cursor: cursor, kind: kind)) }
            }
            var out: [Site: Result<SourcePage, APIError>] = [:]
            for await (site, result) in group { out[site] = result }
            return out
        }
    }

    /// Retry button of an unavailable source: continues that source from where it stopped.
    public func retry(_ site: Site) async {
        guard let client = clients[site] else { return }
        let state = merger.state(site)
        merger.beginLoading(site)
        notify()
        // The retry banner sits at the top of the list, so the reader is there: merge in place.
        let result = await Self.fetch(client, cursor: state.started ? state.cursor : nil, kind: kind)
        apply(result, site: site, to: &merger)
        notify()
    }

    /// Adds a post the user just published (it is the newest, so it is always visible).
    public func insert(_ item: FeedItem) {
        guard item.kind == kind else { return }
        merger.adopt(item)
        notify()
    }

    private func apply(_ result: Result<SourcePage, APIError>, site: Site, to merger: inout FeedMerger,
                       holdingAbove: Date? = nil) {
        switch result {
        case .success(let page): merger.ingest(page, from: site, holdingAbove: holdingAbove)
        case .failure(let error): merger.fail(site, message: error.userMessage)
        }
    }

    nonisolated static func fetch(_ client: SiteClient, cursor: String?, kind: ContentKind) async -> Result<SourcePage, APIError> {
        do {
            let page = kind == .pikir ? try await client.pikirPage(cursor: cursor) : try await client.articlePage(cursor: cursor)
            return .success(page)
        } catch {
            return .failure(APIError.from(error))
        }
    }
}
