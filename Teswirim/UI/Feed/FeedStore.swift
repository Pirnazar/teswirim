import SwiftUI
import Observation

/// Observable wrapper around `FeedController` (core logic is platform-independent and unit-tested).
@MainActor
@Observable
final class FeedStore {
    let controller: FeedController
    private(set) var visible: [FeedItem] = []
    private(set) var failed: [Site] = []
    private(set) var isLoading = false
    private(set) var isRefreshing = false
    private(set) var canLoadMore = true
    /// Late rows waiting behind the "N more" pill.
    private(set) var heldCount = 0
    /// The list on screen is the saved top of the feed from the previous launch.
    private(set) var showingSnapshot = false

    var filter: SiteFilter = .all {
        didSet {
            guard filter != oldValue else { return }
            controller.filter = filter
            sync()
            if visible.isEmpty && canLoadMore { Task { await loadMore() } }
        }
    }

    var kind: ContentKind { controller.kind }

    init(kind: ContentKind, clients: [Site: SiteClient], snapshots: FeedSnapshotStore? = nil) {
        controller = FeedController(kind: kind, clients: clients, snapshots: snapshots)
        controller.onChange = { [weak self] in self?.sync() }
    }

    private func sync() {
        visible = controller.visible
        failed = controller.failedSites
        isLoading = controller.isLoading
        isRefreshing = controller.isRefreshing
        canLoadMore = controller.canLoadMore
        heldCount = controller.heldCount
        showingSnapshot = controller.showingSnapshot
    }

    func failureMessage(_ site: Site) -> String { controller.failureMessage(site) ?? "" }

    func start() async { await controller.start() }
    func refresh() async { await controller.refresh() }
    func loadMore() async { await controller.loadMore() }
    func retry(_ site: Site) async { await controller.retry(site) }
    func revealHeld() { controller.revealHeld() }
    func saveSnapshot() { controller.saveSnapshot() }
}
