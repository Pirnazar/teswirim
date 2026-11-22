import SwiftUI
import Observation

/// DEBUG-only switch that enables Makalam write routes reconstructed from its web client.
enum DevFlags {
    static let unverifiedMakalamKey = "dev.allowUnverifiedMakalamWrites"
}

enum AppTab: String, Hashable, CaseIterable {
    case pikirler, makalalar, yaz, hatlar
}

/// Navigation destinations. Every value carries its site, so a detail always loads from its own source.
enum Route: Hashable {
    case post(FeedItem)
    case article(FeedItem)
    case conversation(Conversation)
}

/// Per-tab navigation and scroll state, owned by the app model so it survives tab switches.
@Observable
final class TabRouter {
    var path: [Route] = []
    var scrollAnchor: ItemKey?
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

    var selectedTab: AppTab = .pikirler
    var routers: [AppTab: TabRouter] = Dictionary(uniqueKeysWithValues: AppTab.allCases.map { ($0, TabRouter()) })
    /// Site whose login sheet is shown.
    var loginSite: Site?
    var showAccounts = false

    static var allowUnverifiedMakalam: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: DevFlags.unverifiedMakalamKey)
        #else
        return false
        #endif
    }

    init() {
        let clients = ClientFactory.make(store: KeychainStore(), allowUnverifiedWrites: AppModel.allowUnverifiedMakalam)
        self.clients = clients
        pikirler = FeedStore(kind: .pikir, clients: clients)
        makalalar = FeedStore(kind: .article, clients: clients)
        let drafts = DraftStore(directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Drafts", isDirectory: true))
        compose = ComposeModel(clients: clients, drafts: drafts)
        chats = ChatsStore(clients: clients)
    }

    func router(_ tab: AppTab) -> TabRouter { routers[tab]! }

    func restoreSessions() async {
        for (site, client) in clients {
            accounts[site] = await client.restoredAccount()
        }
    }

    func account(_ site: Site) -> Account? { accounts[site] }

    func signIn(_ site: Site, identifier: String, password: String) async throws {
        guard let client = clients[site] else { return }
        let account = try await client.signIn(identifier: identifier, password: password)
        accounts[site] = account
        await chats.reload(site, signedIn: true)
    }

    func signOut(_ site: Site) async {
        await clients[site]?.signOut()
        accounts[site] = nil
        chats.clear(site)
    }

    /// Opens a just-published post in the compose tab and adds it to the Pikirler feed.
    func showPublished(_ item: FeedItem) {
        pikirler.controller.insert(item)
        router(.yaz).path = [.post(item)]
    }
}
