import SwiftUI
import Observation

/// Notifications of every signed-in account, merged newest first. Each site pages on its own; a site that is
/// signed out or failing shows its own state and never hides the other site's list.
@MainActor
@Observable
final class NotificationsStore {
    enum SourceState: Equatable {
        case idle, loading, loaded, signedOut
        case failed(String)
    }

    private let clients: [Site: SiteClient]
    private(set) var items: [ItemKey: SiteNotification] = [:]
    private(set) var states: [Site: SourceState] = [:]
    private var cursors: [Site: String] = [:]
    var filter: SiteFilter = .all

    init(clients: [Site: SiteClient]) { self.clients = clients }

    var list: [SiteNotification] {
        items.values.filter { filter.includes($0.site) }
            .sorted { ($0.createdAt ?? .distantPast, $0.key.description) > ($1.createdAt ?? .distantPast, $1.key.description) }
    }

    var unreadCount: Int { items.values.filter { !$0.isRead }.count }
    func unread(_ site: Site) -> Int { items.values.filter { $0.site == site && !$0.isRead }.count }
    func hasMore(_ site: Site) -> Bool { cursors[site] != nil }

    /// First pages of both sites at the same time.
    func reload() async {
        await withTaskGroup(of: Void.self) { group in
            for site in Site.allCases where clients[site] != nil {
                group.addTask { await self.reload(site) }
            }
        }
    }

    /// True while a site loads for the first time (one spinner for the whole list).
    var isFirstLoading: Bool { filter.sites.contains { states[$0] == .loading } }

    func reload(_ site: Site) async {
        guard let client = clients[site] else { return }
        let previous = states[site] ?? .idle
        if previous != .loaded { states[site] = .loading }
        do {
            let page = try await client.notificationPage(cursor: nil)
            items = items.filter { $0.key.site != site }
            for n in page.items { items[n.key] = n }
            cursors[site] = page.nextCursor
            states[site] = .loaded
        } catch APIError.signInRequired {
            clear(site)
            states[site] = .signedOut
        } catch APIError.notSupported {
            states[site] = .signedOut
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled {
                states[site] = previous == .loading ? .idle : previous
                return
            }
            states[site] = previous == .loaded ? .loaded : .failed(APIError.from(error).userMessage)
        }
    }

    func loadMore(_ site: Site) async {
        guard let client = clients[site], let cursor = cursors[site] else { return }
        do {
            let page = try await client.notificationPage(cursor: cursor)
            for n in page.items where items[n.key] == nil { items[n.key] = n }
            cursors[site] = page.nextCursor
        } catch {
            states[site] = .failed(APIError.from(error).userMessage)
        }
    }

    func clear(_ site: Site) {
        items = items.filter { $0.key.site != site }
        cursors[site] = nil
        states[site] = .signedOut
    }

    /// Marks it read locally at once and on its own site in the background.
    func markRead(_ notification: SiteNotification) {
        guard !notification.isRead, var stored = items[notification.key] else { return }
        stored.isRead = true
        items[notification.key] = stored
        if let client = clients[notification.site] {
            Task { await client.markNotificationRead(notification) }
        }
    }

    /// "Read all" for the sites shown by the current filter.
    func markAllRead() async {
        for site in filter.sites {
            guard let client = clients[site] else { continue }
            let mine = items.values.filter { $0.site == site }
            guard mine.contains(where: { !$0.isRead }) else { continue }
            let latest = mine.max { ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast) }
            for n in mine where !n.isRead { var r = n; r.isRead = true; items[n.key] = r }
            await client.markAllNotificationsRead(upTo: latest)
        }
    }
}
