import SwiftUI
import Observation

/// Conversations of both sites in one list. Keys are `site + conversation id`, so two chats with the
/// same nickname (or even the same numeric id) on the two sites always stay separate rows.
@MainActor
@Observable
final class ChatsStore {
    enum SourceState: Equatable {
        case idle
        case loading
        case loaded
        case signedOut
        /// No confirmed chat API for this site (String = localization key).
        case unavailable(String)
        case failed(String)
    }

    let clients: [Site: SiteClient]
    private(set) var conversations: [ConversationKey: Conversation] = [:]
    private(set) var states: [Site: SourceState] = [.makalam: .idle, .teswirler: .idle]
    private var cursors: [Site: String] = [:]
    var filter: SiteFilter = .all

    init(clients: [Site: SiteClient]) {
        self.clients = clients
    }

    var list: [Conversation] {
        conversations.values
            .filter { filter.includes($0.key.site) }
            .sorted { ($0.lastMessageAt ?? .distantPast, $0.key.id) > ($1.lastMessageAt ?? .distantPast, $1.key.id) }
    }

    var unreadTotal: Int {
        conversations.values.reduce(0) { $0 + ($1.unreadCount ?? (($1.hasUnread ?? false) ? 1 : 0)) }
    }

    func hasMore(_ site: Site) -> Bool { cursors[site] != nil }

    /// True while a site is loading for the first time (nothing of it on screen yet).
    var isFirstLoading: Bool { filter.sites.contains { states[$0] == .loading } }

    func loadAll() async {
        await withTaskGroup(of: Void.self) { group in
            for site in Site.allCases {
                group.addTask { await self.reload(site, signedIn: nil) }
            }
        }
    }

    /// `signedIn == nil` asks the client whether a session exists.
    func reload(_ site: Site, signedIn: Bool?) async {
        guard let client = clients[site] else { return }
        if case .unverified(let key) = client.capabilities.chats { states[site] = .unavailable(key); return }
        if case .unavailable(let key) = client.capabilities.chats { states[site] = .unavailable(key); return }
        let hasSession: Bool
        if let signedIn { hasSession = signedIn } else { hasSession = await client.restoredAccount() != nil }
        guard hasSession else { clear(site); states[site] = .signedOut; return }
        // Only the very first load shows a spinner; a refresh keeps the list (and its state) on screen.
        let previous = states[site] ?? .idle
        if previous != .loaded { states[site] = .loading }
        do {
            let page = try await client.conversations(cursor: nil)
            conversations = conversations.filter { $0.key.site != site }
            for c in page.conversations where c.key.site == site { conversations[c.key] = c }
            cursors[site] = page.nextCursor
            states[site] = .loaded
        } catch APIError.signInRequired {
            clear(site)
            states[site] = .signedOut
        } catch {
            // A refresh cancelled by leaving the screen (or a second load started meanwhile) is not an error.
            if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled {
                states[site] = previous == .loading ? .idle : previous
                return
            }
            // Keep showing loaded conversations when only a background refresh failed.
            states[site] = previous == .loaded ? .loaded : .failed(APIError.from(error).userMessage)
        }
    }

    func loadMore(_ site: Site) async {
        guard let client = clients[site], let cursor = cursors[site] else { return }
        do {
            let page = try await client.conversations(cursor: cursor)
            for c in page.conversations where c.key.site == site { conversations[c.key] = c }
            cursors[site] = page.nextCursor
        } catch {
            states[site] = .failed(APIError.from(error).userMessage)
        }
    }

    func clear(_ site: Site) {
        conversations = conversations.filter { $0.key.site != site }
        cursors[site] = nil
        states[site] = .signedOut
    }

    /// Local bookkeeping after the user read or answered a conversation.
    func update(_ key: ConversationKey, lastMessage: ChatMessage?, read: Bool) {
        guard var c = conversations[key] else { return }
        if let m = lastMessage {
            c.lastMessageText = m.text
            c.lastMessageAt = m.createdAt ?? Date()
            c.lastMessageIsMine = m.isMine
        }
        if read { c.unreadCount = c.unreadCount.map { _ in 0 }; c.hasUnread = c.hasUnread.map { _ in false } }
        conversations[key] = c
    }

    func delete(_ conversation: Conversation) async -> String? {
        guard let client = clients[conversation.key.site] else { return nil }
        let removed = conversations.removeValue(forKey: conversation.key)
        do {
            try await client.deleteConversation(conversation.key)
            return nil
        } catch {
            if let removed { conversations[conversation.key] = removed }
            return APIError.from(error).userMessage
        }
    }
}
