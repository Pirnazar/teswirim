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
/// Makalam's anonymous feed is ranked rather than chronological (see README). Its pages mix dates, so its
/// "oldest seen" says nothing about what later pages hold, and waiting for it only slows the feed down.
/// Ranked sources therefore hold the horizon only when no chronological source is still pending.
/// A late ranked item that would land above rows already on screen is *held* instead of being inserted
/// under the reader's finger; `revealHeld()` (the "N more" pill or pull to refresh) merges held items
/// at their sorted positions. The displayed list is always sorted newest-first and only grows at the end.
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
    /// Fetched, but kept off screen until `revealHeld()` (see type comment).
    public private(set) var held: Set<ItemKey> = []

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
    /// `holdingAbove`: date of the last row currently on screen. New items newer than it would be inserted
    /// among displayed rows, so they are held (nil = nothing on screen yet, insert everything).
    @discardableResult
    public mutating func ingest(_ page: SourcePage, from site: Site, holdingAbove: Date? = nil) -> Int {
        var added = 0
        for item in page.items where item.key.site == site {
            if items[item.key] == nil {
                added += 1
                if let limit = holdingAbove, item.publishedAt > limit { held.insert(item.key) }
            }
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

    /// Shows every held item at its sorted position.
    public mutating func revealHeld() {
        held.removeAll()
    }

    public mutating func removeAll() {
        items.removeAll()
        held.removeAll()
        resetPagination()
    }

    // MARK: Queries

    /// `nil` means nothing holds the feed back (all included sources are exhausted or failed).
    /// Sources whose bounds decide the horizon: pending chronological ones, or the pending ranked ones
    /// when no chronological source is left for this filter.
    private func horizonHolders(_ sites: [Site]) -> [Site] {
        let chronological = sites.filter { sources[$0]!.chronological }
        return chronological.isEmpty ? sites : chronological
    }

    public func horizon(for filter: SiteFilter) -> Date? {
        let pending = filter.sites.filter { sources[$0]!.isPending }
        return horizonHolders(pending).map { sources[$0]!.bound }.max()
    }

    public func visible(for filter: SiteFilter) -> [FeedItem] {
        let limit = horizon(for: filter)
        return items.values
            .filter { filter.includes($0.key.site) && !held.contains($0.key) }
            .filter { limit == nil || $0.publishedAt >= limit! }
            .sorted(by: FeedMerger.newestFirst)
    }

    /// Items fetched but not yet safe to display (waiting for a slower source or held).
    public func heldBack(for filter: SiteFilter) -> Int {
        items.values.filter { filter.includes($0.key.site) }.count - visible(for: filter).count
    }

    /// Late items waiting for `revealHeld()` (the "N more" pill).
    public func heldCount(for filter: SiteFilter) -> Int {
        held.filter { filter.includes($0.site) }.count
    }

    /// Fetched items of `site` that are neither on screen nor held: the source's look-ahead buffer.
    public func buffered(_ site: Site, for filter: SiteFilter) -> Int {
        let limit = horizon(for: filter)
        return items.values.filter { $0.key.site == site && !held.contains($0.key) && limit != nil && $0.publishedAt < limit! }.count
    }

    /// The source that currently limits the horizon (or has not started). Loading it is the only
    /// way to reveal more items, so infinite scroll always asks this source first.
    public func nextSourceToLoad(for filter: SiteFilter) -> Site? {
        let candidates = filter.sites.filter { sources[$0]!.isPending && sources[$0]!.phase != .loading }
        return horizonHolders(candidates).max { sources[$0]!.bound < sources[$1]!.bound }
    }

    /// Ranked sources worth fetching alongside `primary` in the same round: they do not limit the horizon,
    /// so they are only topped up when their look-ahead buffer runs low.
    public func companionsToLoad(with primary: Site, for filter: SiteFilter, lowWater: Int = 5) -> [Site] {
        guard sources[primary]!.chronological else { return [] }
        return filter.sites.filter { site in
            let s = sources[site]!
            return site != primary && !s.chronological && s.isPending && s.phase != .loading
                && buffered(site, for: filter) < lowWater
        }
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
