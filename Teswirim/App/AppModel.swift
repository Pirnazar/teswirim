import SwiftUI
import UIKit
import Observation

enum AppTab: String, Hashable, CaseIterable {
    case pikirler, makalalar, yaz, hatlar
}

/// Navigation destinations. Every value carries its site, so a detail always loads from its own source.
enum Route: Hashable {
    case post(FeedItem)
    case article(FeedItem)
    case conversation(Conversation)
    /// Public profile, loaded from its own site.
    case profile(Site, String)
    /// Notifications of both signed-in accounts.
    case notifications
    /// Search on both sites.
    case search
    /// Posts with a hashtag on both sites.
    case tag(String)

    static func open(_ item: FeedItem) -> Route { item.kind == .article ? .article(item) : .post(item) }
}

/// Per-tab navigation state, owned by the app model so it survives tab switches. (Scroll position is kept
/// by the tab's list itself, which `TabView` keeps alive.)
@Observable
final class TabRouter {
    var path: [Route] = []
}

@MainActor
@Observable
final class AppModel {
    let clients: [Site: SiteClient]
    private(set) var accounts: [Site: Account] = [:]

    let pikirler: FeedStore
    let makalalar: FeedStore
    let compose: ComposeModel
    let chats: ChatsStore
    let notifications: NotificationService
    /// The notifications page (list of both sites); `notifications` posts the local alerts.
    let notificationList: NotificationsStore
    /// Likes, reposts, bookmarks, votes, edits, deletions and follows, shared by all screens.
    let postActions: PostActions
    /// Teswirler moderation state (content hide/restore/delete, article recommend, comment delete, user block).
    let moderation: ModerationStore

    var selectedTab: AppTab = .pikirler
    var routers: [AppTab: TabRouter] = Dictionary(uniqueKeysWithValues: AppTab.allCases.map { ($0, TabRouter()) })
    /// Site whose login sheet is shown.
    var loginSite: Site?
    var showAccounts = false
    /// Full-screen photo / video viewer.
    var viewer: MediaViewerItem?
    /// In-app browser for web links that are not posts, articles or profiles of the two sites.
    var browser: BrowserLink?

    func showMedia(_ media: [MediaImage], at index: Int) {
        guard media.indices.contains(index) else { return }
        viewer = MediaViewerItem(media: media, index: index)
    }

    init() {
        let clients = ClientFactory.make(store: KeychainStore())
        self.clients = clients
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let snapshots = FeedSnapshotStore(directory: support.appendingPathComponent("Feeds", isDirectory: true))
        pikirler = FeedStore(kind: .pikir, clients: clients, snapshots: snapshots)
        makalalar = FeedStore(kind: .article, clients: clients, snapshots: snapshots)
        notifications = NotificationService(clients: clients,
                                            state: ActivityStateStore(directory: support.appendingPathComponent("Activity", isDirectory: true)))
        let drafts = DraftStore(directory: support.appendingPathComponent("Drafts", isDirectory: true))
        compose = ComposeModel(clients: clients, drafts: drafts)
        chats = ChatsStore(clients: clients)
        notificationList = NotificationsStore(clients: clients)
        postActions = PostActions(clients: clients)
        moderation = ModerationStore(clients: clients)
        postActions.accounts = { [unowned self] in self.accounts }
        postActions.signInSite = { [unowned self] site in self.loginSite = site }
        moderation.accounts = { [unowned self] in self.accounts }
        moderation.onAccountUpdated = { [unowned self] site, account in
            self.accounts[site] = account
        }
        moderation.onContentRemoved = { [unowned self] key in
            self.postActions.markRemoved(key)
        }
        moderation.signInSite = { [unowned self] site in self.loginSite = site }
    }

    func router(_ tab: AppTab) -> TabRouter { routers[tab]! }

    func restoreSessions() async {
        for (site, client) in clients {
            accounts[site] = await client.restoredAccount()
        }
        // Refresh Teswirler account metadata (including server role) without blocking startup.
        if accounts[.teswirler] != nil {
            Task { await refreshAccount(.teswirler) }
        }
    }

    /// Updates saved account details (including Teswirler role via `GET /auth/me`).
    func refreshAccount(_ site: Site) async {
        guard let client = clients[site], let previous = accounts[site] else { return }
        do {
            if let refreshed = try await client.refreshAccount(), accounts[site]?.userID == previous.userID {
                accounts[site] = refreshed
                if site == .teswirler && previous.role != refreshed.role && !refreshed.canModerateTeswirler {
                    moderation.reset(site: .teswirler)
                }
            }
        } catch let error as APIError where error == .signInRequired {
            guard accounts[site]?.userID == previous.userID else { return }
            accounts[site] = nil
            postActions.clearSiteState(site)
            moderation.reset(site: site)
        } catch {
            // Keep cached session on transient offline / server errors.
        }
    }

    func account(_ site: Site) -> Account? { accounts[site] }

    func signIn(_ site: Site, identifier: String, password: String) async throws {
        guard let client = clients[site] else { return }
        let account = try await client.signIn(identifier: identifier, password: password)
        accounts[site] = account
        postActions.clearSiteState(site)
        moderation.reset(site: site)
        prefetched = prefetched.filter { $0.key.site != site }
        await chats.reload(site, signedIn: true)
        await notificationList.reload(site)
        await notifications.check()
    }

    func signOut(_ site: Site) async {
        await clients[site]?.signOut()
        accounts[site] = nil
        postActions.clearSiteState(site)
        moderation.reset(site: site)
        prefetched = prefetched.filter { $0.key.site != site }
        chats.clear(site)
        notifications.forget(site)
        notificationList.clear(site)
    }

    /// Right after launch: both feeds start together (they share Makalam's pages) and signed-in chats load,
    /// so switching tabs shows content instead of a spinner.
    func prewarm() async {
        async let posts: Void = pikirler.start()
        async let articles: Void = makalalar.start()
        _ = await (posts, articles)
        async let chatList: Void = chats.loadAll()
        async let inbox: Void = notificationList.reload() // the bell shows unread counts from the start
        _ = await (chatList, inbox)
    }

    // MARK: Article prefetch

    private var prefetched: [ItemKey: (at: Date, detail: ArticleDetail)] = [:]
    private var prefetching: Set<ItemKey> = []
    static let prefetchLifetime: TimeInterval = 300

    /// Loads an article the reader is looking at in the list, so opening it is instant.
    func prefetchArticle(_ item: FeedItem) async {
        guard item.kind == .article, prefetchedArticle(item) == nil, !prefetching.contains(item.key),
              prefetching.count < 2, let client = clients[item.key.site] else { return }
        prefetching.insert(item.key)
        defer { prefetching.remove(item.key) }
        guard let detail = try? await client.article(for: item) else { return }
        prefetched[item.key] = (Date(), detail)
        if prefetched.count > 20, let oldest = prefetched.min(by: { $0.value.at < $1.value.at })?.key {
            prefetched[oldest] = nil
        }
    }

    func prefetchedArticle(_ item: FeedItem) -> ArticleDetail? {
        guard let entry = prefetched[item.key], Date().timeIntervalSince(entry.at) < Self.prefetchLifetime else { return nil }
        return entry.detail
    }

    /// App went to the background: keep the top of both feeds for an instant next launch.
    func saveForNextLaunch() {
        pikirler.saveSnapshot()
        makalalar.saveSnapshot()
    }

    /// Notification tapped: open the place it is about.
    func open(_ target: LocalAlert.Target) {
        switch target {
        case .chats(let site):
            chats.filter = site == .makalam ? .makalam : .teswirler
            selectedTab = .hatlar
        case .site:
            // An alert about likes, replies or follows opens the notifications page.
            selectedTab = .pikirler
            if router(.pikirler).path.last != .notifications { router(.pikirler).path.append(.notifications) }
        case .web(let url):
            UIApplication.shared.open(url)
        }
    }

    /// Opens a just-published post in the compose tab and adds it to the Pikirler feed.
    func showPublished(_ item: FeedItem) {
        pikirler.controller.insert(item)
        router(.yaz).path = [.post(item)]
    }
}
