import Foundation

/// Merges independently paginated feeds into one list ordered newest-first.
///
/// Each source pages at its own size and cadence. An item may only be shown once no *pending*
/// source could still deliver something newer than it. For a chronological source the next page
/// can only contain items older than the oldest item it already delivered, so that oldest date is
/// the source's bound. The display horizon is the newest bound among included sources that still
/// have pages; everything at or above it is final. Sources that failed or are exhausted do not hold
/// the feed back, so one site being down never blocks the other.
///
/// Makalam's anonymous feed is ranked rather than chronological (see README); for such sources the
/// same bound is used, and a late item that turns out newer is inserted at its sorted position.
public struct FeedMerger: Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        case loading
        case failed(String)
    }

    public struct SourceState: Sendable {
        public var started = false
        public var cursor: String?
        public var hasMore = true
        public var phase: Phase = .idle
        /// Oldest timestamp seen on any page of this source (including filtered-out raw items).
        public var oldestSeen: Date?
        public var pagesLoaded = 0
        public var chronological: Bool

        public var isFailed: Bool { if case .failed = phase { return true }; return false }
        /// Still able to produce items that would need to be merged.
        public var isPending: Bool { hasMore && !isFailed }
        public var bound: Date {
            guard started else { return .distantFuture }
            return oldestSeen ?? .distantFuture
        }
    }

    public private(set) var sources: [Site: SourceState]
    public private(set) var items: [ItemKey: FeedItem] = [:]

    public init(chronological: [Site: Bool] = [.makalam: true, .teswirler: true]) {
        var s: [Site: SourceState] = [:]
        for site in Site.allCases { s[site] = SourceState(chronological: chronological[site] ?? true) }
        sources = s
    }

    public func state(_ site: Site) -> SourceState { sources[site]! }

    // MARK: Mutations

    public mutating func beginLoading(_ site: Site) {
        sources[site]!.phase = .loading
    }

    /// Adds a page; returns the number of new (not duplicate) items. Duplicates are identified by
    /// `site + id`, so equal ids from different sites are kept as distinct items.
    @discardableResult
    public mutating func ingest(_ page: SourcePage, from site: Site) -> Int {
        var added = 0
        for item in page.items where item.key.site == site {
            if items[item.key] == nil { added += 1 }
            items[item.key] = item // newer copy wins (counters change)
        }
        var state = sources[site]!
        state.started = true
        state.pagesLoaded += 1
        state.cursor = page.nextCursor
        // A page without a cursor ends the source; so does a page with no raw items at all,
        // which would otherwise allow an endless loop on a broken cursor.
        state.hasMore = page.hasMore && (page.oldestDate != nil || !page.items.isEmpty)
        if let oldest = page.oldestDate {
            state.oldestSeen = min(state.oldestSeen ?? oldest, oldest)
        }
        state.phase = .idle
        sources[site] = state
        return added
    }

    /// A source that will never deliver pages (no client configured).
    public mutating func disable(_ site: Site) {
        sources[site]!.started = true
        sources[site]!.hasMore = false
    }

    /// Inserts an item without changing pagination (own new post, items kept across refresh).
    public mutating func adopt(_ item: FeedItem) {
        if items[item.key] == nil { items[item.key] = item }
    }

    mutating func restoreState(_ state: SourceState, for site: Site, failure: Phase) {
        var restored = state
        restored.phase = failure
        sources[site] = restored
    }

    public mutating func fail(_ site: Site, message: String) {
        sources[site]!.phase = .failed(message)
    }

    /// Keeps already fetched items but restarts the source's pagination (pull to refresh).
    public mutating func resetPagination() {
        for site in Site.allCases {
            let chronological = sources[site]!.chronological
            sources[site] = SourceState(chronological: chronological)
        }
    }

    public mutating func removeAll() {
        items.removeAll()
        resetPagination()
    }

    // MARK: Queries

    /// `nil` means nothing holds the feed back (all included sources are exhausted or failed).
    public func horizon(for filter: SiteFilter) -> Date? {
        let pendingBounds = filter.sites.compactMap { site -> Date? in
            let s = sources[site]!
            return s.isPending ? s.bound : nil
        }
        return pendingBounds.max()
    }

    public func visible(for filter: SiteFilter) -> [FeedItem] {
        let limit = horizon(for: filter)
        return items.values
            .filter { filter.includes($0.key.site) }
            .filter { limit == nil || $0.publishedAt >= limit! }
            .sorted(by: FeedMerger.newestFirst)
    }

    /// Items fetched but not yet safe to display (waiting for a slower source).
    public func heldBack(for filter: SiteFilter) -> Int {
        items.values.filter { filter.includes($0.key.site) }.count - visible(for: filter).count
    }

    /// The source that currently limits the horizon (or has not started). Loading it is the only
    /// way to reveal more items, so infinite scroll always asks this source first.
    public func nextSourceToLoad(for filter: SiteFilter) -> Site? {
        let candidates = filter.sites.filter { sources[$0]!.isPending && sources[$0]!.phase != .loading }
        return candidates.max { sources[$0]!.bound < sources[$1]!.bound }
    }

    public func canLoadMore(for filter: SiteFilter) -> Bool {
        filter.sites.contains { sources[$0]!.isPending }
    }

    public func failedSites(for filter: SiteFilter) -> [Site] {
        filter.sites.filter { sources[$0]!.isFailed }
    }

    public static func newestFirst(_ a: FeedItem, _ b: FeedItem) -> Bool {
        if a.publishedAt != b.publishedAt { return a.publishedAt > b.publishedAt }
        if a.key.site != b.key.site { return a.key.site.rawValue < b.key.site.rawValue }
        return a.key.id > b.key.id
    }
}
