import SwiftUI
import UIKit
import Observation

enum AppTab: String, Hashable, CaseIterable {
    case pikirler, makalalar, hatlar, gozleg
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
    /// Topic feed (Teswirler Mowzuklar).
    case topic(Topic)
    /// Saved bookmarks across signed-in accounts.
    case saved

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
    /// Monotonic counter of successful sign-ins per site (re-signing into the same userID still increments it).
    private(set) var signInRevisions = SiteSignInRevision()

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
    /// Incremented when the user taps the already-selected tab at its root (triggers scroll-to-top & refresh).
    private(set) var tabReselectCounts: [AppTab: Int] = [:]
    /// Lightweight floating toast message (e.g. "Copied").
    var toast: String?
    private var toastTask: Task<Void, Never>?
    /// Site whose login sheet is shown.
    var loginSite: Site?
    var showAccounts = false
    var showCompose = false
    /// Full-screen photo / video viewer.
    var viewer: MediaViewerItem?
    /// In-app browser for web links that are not posts, articles or profiles of the two sites.
    var browser: BrowserLink?

    func showMedia(_ media: [MediaImage], at index: Int) {
        guard media.indices.contains(index) else { return }
        viewer = MediaViewerItem(media: media, index: index)
    }

    init() {
        let restEnabled = Bundle.main.object(forInfoDictionaryKey: "MakalamRESTEnabled") as? String == "YES"
        let clients = ClientFactory.make(store: KeychainStore(), makalamRESTEnabled: restEnabled)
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
        postActions.onQuotedPublished = { [unowned self] created in self.showPublished(created) }
        moderation.accounts = { [unowned self] in self.accounts }
        moderation.onAccountUpdated = { [unowned self] site, account in
            self.accounts[site] = account
        }
        moderation.onContentRemoved = { [unowned self] key in
            self.postActions.markRemoved(key)
        }
        moderation.signInSite = { [unowned self] site in self.loginSite = site }
    }

    func router(_ tab: AppTab) -> TabRouter {
        if let existing = routers[tab] { return existing }
        let created = TabRouter()
        routers[tab] = created
        return created
    }

    func reselectCount(_ tab: AppTab) -> Int {
        tabReselectCounts[tab] ?? 0
    }

    /// Standard iOS tab-tap behavior: pops to root if nested, otherwise triggers scroll-to-top & refresh.
    func reselectTab(_ tab: AppTab) {
        let tabRouter = router(tab)
        if !tabRouter.path.isEmpty {
            Haptics.light()
            tabRouter.path.removeAll()
        } else {
            tabReselectCounts[tab, default: 0] += 1
        }
    }

    /// Shows a brief floating toast pill that auto-dismisses.
    func showToast(_ message: String) {
        toastTask?.cancel()
        toast = message
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled else { return }
            if self.toast == message { self.toast = nil }
        }
    }

    /// Explicitly marks the navigation UI ready and drains any cold-start notification tap once on `@MainActor`.
    func markNavigationReady() {
        notifications.markNavigationReady { [weak self] destination in
            self?.open(destination)
        }
    }

    func openBrowser(_ url: URL) {
        if let link = BrowserLink(validating: url) {
            browser = link
        }
    }

    func restoreSessions() async {
        await withTaskGroup(of: (Site, Account?).self) { group in
            for (site, client) in clients {
                group.addTask { (site, await client.restoredAccount()) }
            }
            for await (site, account) in group {
                accounts[site] = account
            }
        }
        // Refresh Teswirler account metadata (including server role) without blocking startup.
        if accounts[.teswirler] != nil {
            Task { await refreshAccount(.teswirler) }
            Task { await postActions.loadRelations(.teswirler) }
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
    func signInRevision(_ site: Site) -> Int { signInRevisions.revision(for: site) }

    func signIn(_ site: Site, identifier: String, password: String) async throws {
        guard let client = clients[site] else { return }
        let account = try await client.signIn(identifier: identifier, password: password)
        accounts[site] = account
        postActions.clearSiteState(site)
        moderation.reset(site: site)
        prefetched = prefetched.filter { $0.key.site != site }
        // Increment right after saving the new account, before awaiting background reloads.
        signInRevisions.recordSignIn(for: site)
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

    /// System notification or in-app link target: opens the right screen inside the app.
    func open(_ target: LocalAlert.Target) {
        if let destination = NotificationRouting.resolve(target: target) {
            open(destination)
        }
    }

    /// Navigates to a resolved notification destination on `@MainActor` without waiting for feeds to load.
    func open(_ destination: NotificationDestination) {
        showAccounts = false
        showCompose = false
        viewer = nil
        if case .browser = destination {
            // keep browser presentation below
        } else {
            browser = nil
        }

        switch destination {
        case .chats(let site):
            chats.filter = site == .makalam ? .makalam : .teswirler
            selectedTab = .hatlar
            router(.hatlar).path = []
        case .conversation(let key, let fallbackTitle):
            chats.filter = key.site == .makalam ? .makalam : .teswirler
            selectedTab = .hatlar
            let conversation = chats.conversations[key] ?? Conversation(
                key: key,
                title: fallbackTitle ?? key.site.displayName,
                peer: nil,
                lastMessageText: nil,
                lastMessageAt: nil
            )
            let chatRouter = router(.hatlar)
            if case .conversation(let top) = chatRouter.path.last, top.key == key {
                return
            }
            chatRouter.path = [.conversation(conversation)]
        case .notifications(let site):
            notificationList.filter = site == .makalam ? .makalam : .teswirler
            let targetTab: AppTab = selectedTab == .makalalar ? .makalalar : .pikirler
            selectedTab = targetTab
            let tabRouter = router(targetTab)
            if tabRouter.path.last != .notifications {
                tabRouter.path.append(.notifications)
            }
        case .link(let siteLink):
            let route = AppLink.route(for: siteLink)
            let targetTab: AppTab = {
                if case .article = siteLink { return .makalalar }
                return .pikirler
            }()
            selectedTab = targetTab
            let tabRouter = router(targetTab)
            if tabRouter.path.last != route {
                tabRouter.path.append(route)
            }
        case .browser(let url):
            openBrowser(url)
        }
    }

    /// Handles tapping a row inside `NotificationsScreen`: marks read in background (errors never block navigation)
    /// and routes posts/articles/profiles/tags in the current stack, or chats/browser through unified routing.
    func openNotification(_ notification: SiteNotification, pushInCurrentStack: (@MainActor (Route) -> Void)?) {
        notificationList.markRead(notification)
        guard let destination = NotificationRouting.resolve(notification: notification) else { return }
        switch destination {
        case .link(let siteLink):
            let route = AppLink.route(for: siteLink)
            if let pushInCurrentStack {
                let current = router(selectedTab)
                if current.path.last != route {
                    pushInCurrentStack(route)
                }
            } else {
                open(destination)
            }
        case .notifications(let site):
            notificationList.filter = site == .makalam ? .makalam : .teswirler
        case .chats, .conversation, .browser:
            open(destination)
        }
    }

    /// Dismisses the compose sheet, inserts the new post into Pikirler, and opens it.
    func showPublished(_ item: FeedItem) {
        showCompose = false
        pikirler.controller.insert(item)
        selectedTab = .pikirler
        router(.pikirler).path = [.post(item)]
    }
}
