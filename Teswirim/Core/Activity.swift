import Foundation

/// One entry of a site's own notification list (likes, replies, follows, messages…).
public struct SiteNotification: Hashable, Codable, Sendable {
    public let site: Site
    public let id: String
    /// The site's own type, e.g. Teswirler `LIKE`, `ANSWER`, `FOLLOW`, `MENTION`, `MESSAGE`.
    public let type: String
    public let actor: String?
    public let actorCount: Int
    public let text: String?
    public let createdAt: Date?
    public var isRead: Bool
    public let webURL: URL?
    public var actorUsername: String?
    public var actorAvatarURL: URL?
    /// The conversation a message notification belongs to.
    public var conversationID: String?

    public init(site: Site, id: String, type: String, actor: String?, actorCount: Int = 1, text: String?,
                createdAt: Date?, isRead: Bool, webURL: URL?, actorUsername: String? = nil, actorAvatarURL: URL? = nil,
                conversationID: String? = nil) {
        self.site = site; self.id = id; self.type = type; self.actor = actor; self.actorCount = actorCount
        self.text = text; self.createdAt = createdAt; self.isRead = isRead; self.webURL = webURL
        self.actorUsername = actorUsername; self.actorAvatarURL = actorAvatarURL; self.conversationID = conversationID
    }

    public var isMessage: Bool { ["MESSAGE", "NEW_MESSAGE"].contains(type.uppercased()) }
    public var key: ItemKey { ItemKey(site: site, id: id) }

    /// Kind used for the label and icon, normalised across the two sites' type names.
    public var category: NotificationCategory { NotificationCategory(type) }
}

/// Teswirler `LIKE`, `ANSWER`, `FOLLOW`… and Makalam `new_like`, `new_reply`, `new_follower`… map to one set.
public enum NotificationCategory: String, Sendable, CaseIterable {
    case like, reply, follow, mention, repost, quote, message, newPost, newArticle, poll, announcement, payment, other

    public init(_ type: String) {
        switch type.lowercased() {
        case "like", "new_like": self = .like
        case "answer", "reply", "comment", "new_reply": self = .reply
        case "follow", "new_follower", "follow_request", "follow_accepted": self = .follow
        case "mention", "new_mention": self = .mention
        case "repost", "new_repost": self = .repost
        case "quote", "new_quote": self = .quote
        case "message", "new_message": self = .message
        case "new_teswir", "new_idea": self = .newPost
        case "new_blog", "new_article": self = .newArticle
        case "poll", "poll_ended", "poll_voted_ended": self = .poll
        case "announcement", "welcome": self = .announcement
        case let t where t.hasPrefix("donation") || t.hasPrefix("withdrawal"): self = .payment
        default: self = .other
        }
    }

    public var labelKey: String {
        switch self {
        case .like: return "notif.type.like"
        case .reply: return "notif.type.answer"
        case .follow: return "notif.type.follow"
        case .mention: return "notif.type.mention"
        case .repost: return "notif.type.repost"
        case .quote: return "notif.type.quote"
        case .message: return "notif.type.message"
        case .newPost: return "notif.type.newPost"
        case .newArticle: return "notif.type.newArticle"
        case .poll: return "notif.type.poll"
        case .announcement: return "notif.type.announcement"
        case .payment: return "notif.type.payment"
        case .other: return "notif.type.other"
        }
    }
}

/// One page of a site's notification list, newest first.
public struct NotificationPage: Sendable {
    public var items: [SiteNotification]
    public var nextCursor: String?
    public init(items: [SiteNotification], nextCursor: String?) { self.items = items; self.nextCursor = nextCursor }
}

/// What a signed-in account has waiting on one site. A site may report only counts (Makalam's root loader)
/// or a list as well (Teswirler `/notifications`).
public struct ActivitySummary: Equatable, Sendable {
    public let site: Site
    public var unreadNotifications: Int?
    public var unreadChats: Int?
    /// Newest first; empty when the site only reports counts.
    public var recent: [SiteNotification]

    public init(site: Site, unreadNotifications: Int?, unreadChats: Int?, recent: [SiteNotification] = []) {
        self.site = site; self.unreadNotifications = unreadNotifications; self.unreadChats = unreadChats
        self.recent = recent
    }
}

/// A local notification to post (the app has no server-side push; see README → "Уведомления").
public struct LocalAlert: Equatable, Sendable {
    public enum Target: Equatable, Sendable {
        case chats(Site)
        case conversation(Site, id: String)
        case web(URL)
        case site(Site)
    }

    public let id: String
    public let site: Site
    public let title: String
    public let body: String
    public let target: Target

    public init(id: String, site: Site, title: String, body: String, target: Target) {
        self.id = id; self.site = site; self.title = title; self.body = body; self.target = target
    }
}

/// Remembers what was already announced, per site, so each event is announced once.
public struct ActivityState: Codable, Equatable, Sendable {
    public var seenIDs: [Site: [String]] = [:]
    public var unreadNotifications: [Site: Int] = [:]
    public var unreadChats: [Site: Int] = [:]
    public var initialized: Set<Site> = []

    public init() {}
    static let seenLimit = 200
}

/// Decides which local notifications a fresh `ActivitySummary` deserves. Pure and unit-tested.
public enum ActivityPlanner {
    /// At most this many separate alerts per site and check; the rest are folded into one summary.
    public static let maxSeparate = 3

    public static func plan(_ summary: ActivitySummary, state: inout ActivityState) -> [LocalAlert] {
        let site = summary.site
        let firstRun = !state.initialized.contains(site)
        var seen = Set(state.seenIDs[site] ?? [])
        var alerts: [LocalAlert] = []

        // 1. Listed notifications: every unread one not announced before (messages are counted below).
        let fresh = summary.recent.filter { !$0.isRead && !seen.contains($0.id) && !$0.isMessage }
        if !firstRun {
            for n in fresh.prefix(maxSeparate) {
                alerts.append(LocalAlert(id: "\(site.rawValue).n.\(n.id)", site: site,
                                         title: "\(site.displayName) · \(label(for: n.type))",
                                         body: body(for: n), target: n.webURL.map { .web($0) } ?? .site(site)))
            }
            if fresh.count > maxSeparate {
                alerts.append(LocalAlert(id: "\(site.rawValue).n.more.\(fresh[maxSeparate].id)", site: site,
                                         title: site.displayName,
                                         body: L10n.f("notif.more", fresh.count - maxSeparate), target: .site(site)))
            }
        }
        for n in summary.recent { seen.insert(n.id) }
        state.seenIDs[site] = Array(summary.recent.map(\.id) + (state.seenIDs[site] ?? []).filter { id in
            !summary.recent.contains { $0.id == id }
        }).prefix(ActivityState.seenLimit).map { $0 }

        // 2. Count-only sites (no list): announce growth of the unread counter.
        if summary.recent.isEmpty, let unread = summary.unreadNotifications {
            let before = state.unreadNotifications[site] ?? 0
            if !firstRun && unread > before {
                alerts.append(LocalAlert(id: "\(site.rawValue).count.\(unread)", site: site, title: site.displayName,
                                         body: L10n.f("notif.count", unread), target: .site(site)))
            }
        }
        if let unread = summary.unreadNotifications { state.unreadNotifications[site] = unread }

        // 3. Chats: growth of unread conversations.
        if let chats = summary.unreadChats {
            let before = state.unreadChats[site] ?? 0
            if !firstRun && chats > before {
                alerts.append(LocalAlert(id: "\(site.rawValue).chats.\(chats)", site: site,
                                         title: "\(site.displayName) · \(L10n.t("notif.type.message"))",
                                         body: L10n.f("notif.chats", chats), target: .chats(site)))
            }
            state.unreadChats[site] = chats
        }
        state.initialized.insert(site)
        return alerts
    }

    static func label(for type: String) -> String { L10n.t(NotificationCategory(type).labelKey) }

    static func body(for n: SiteNotification) -> String {
        var parts: [String] = []
        if let actor = n.actor, !actor.isEmpty {
            parts.append(n.actorCount > 1 ? L10n.f("notif.actorAndOthers", actor, n.actorCount - 1) : actor)
        }
        if let text = n.text?.split(whereSeparator: \.isWhitespace).joined(separator: " "), !text.isEmpty {
            parts.append(String(text.prefix(180)))
        }
        return parts.joined(separator: ": ")
    }
}

/// Persists `ActivityState` next to drafts.
public struct ActivityStateStore: Sendable {
    public let url: URL
    public init(directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("activity-state.json")
    }
    public func load() -> ActivityState {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(ActivityState.self, from: $0) } ?? ActivityState()
    }
    public func save(_ state: ActivityState) {
        if let data = try? JSONEncoder().encode(state) { try? data.write(to: url, options: .atomic) }
    }
    public func clear(_ site: Site) {
        var state = load()
        state.seenIDs[site] = nil
        state.unreadNotifications[site] = nil
        state.unreadChats[site] = nil
        state.initialized.remove(site)
        save(state)
    }
}
