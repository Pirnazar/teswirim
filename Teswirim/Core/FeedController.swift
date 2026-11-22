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
    private var inFlight = false

    public init(kind: ContentKind, clients: [Site: SiteClient]) {
        self.kind = kind
        self.clients = clients
        self.merger = FeedController.makeMerger(clients: clients)
    }

    /// Makalam's anonymous listing is ranked, not chronological (README → "Makalam").
    /// Sites without a client are disabled so they never hold the horizon back.
    private static func makeMerger(clients: [Site: SiteClient]) -> FeedMerger {
        var merger = FeedMerger(chronological: [.makalam: false, .teswirler: true])
        for site in Site.allCases where clients[site] == nil { merger.disable(site) }
        return merger
    }

    public var visible: [FeedItem] { merger.visible(for: filter) }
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
        notify()
    }

    /// Pull to refresh: fetches fresh first pages into a new merger and swaps it in only after the
    /// answers arrive, so the current list stays on screen meanwhile. Already loaded items that the
    /// new pagination covers are kept; duplicates collapse by `site + id`.
    public func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        notify()
        var fresh = FeedController.makeMerger(clients: clients)
        for (site, result) in await firstPages() { apply(result, site: site, to: &fresh) }
        for item in merger.items.values {
            let state = fresh.state(item.key.site)
            if state.isFailed {
                fresh.adopt(item) // keep showing what we had for a source that is down now
            } else if !state.isPending || item.publishedAt >= state.bound {
                fresh.adopt(item)
            }
        }
        // A failed source keeps its previous pagination so "retry" continues where it was.
        for site in Site.allCases where fresh.state(site).isFailed && merger.state(site).started {
            fresh.restoreState(merger.state(site), for: site, failure: fresh.state(site).phase)
        }
        merger = fresh
        started = true
        isRefreshing = false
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
    public func loadMore() async {
        guard !inFlight else { return }
        inFlight = true
        defer { inFlight = false }
        if !started { await start(); return }
        for _ in 0..<maxRoundsPerLoad {
            guard let site = merger.nextSourceToLoad(for: filter), let client = clients[site] else { break }
            let before = visible.count
            let cursor = merger.state(site).started ? merger.state(site).cursor : nil
            merger.beginLoading(site)
            notify()
            let result = await Self.fetch(client, cursor: cursor, kind: kind)
            apply(result, site: site, to: &merger)
            notify()
            if visible.count > before || failedSites.contains(site) { break }
        }
    }

    /// Retry button of an unavailable source: continues that source from where it stopped.
    public func retry(_ site: Site) async {
        guard let client = clients[site] else { return }
        let state = merger.state(site)
        merger.beginLoading(site)
        notify()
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

    private func apply(_ result: Result<SourcePage, APIError>, site: Site, to merger: inout FeedMerger) {
        switch result {
        case .success(let page): merger.ingest(page, from: site)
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
