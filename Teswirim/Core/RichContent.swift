import Foundation

/// Image or video attached to a post or a chat message.
public enum MediaKind: String, Codable, Hashable, Sendable {
    case image, video
}

/// A post quoted inside another post (Makalam `post.quote`).
public struct QuotedPost: Hashable, Codable, Sendable {
    public var key: ItemKey
    public var author: Author
    public var text: String
    public var title: String?
    public var images: [MediaImage]
    public var publishedAt: Date?
    public var webURL: URL
    public var detailRef: String
    public var isArticle: Bool

    public init(key: ItemKey, author: Author, text: String, title: String? = nil, images: [MediaImage] = [],
                publishedAt: Date?, webURL: URL, detailRef: String, isArticle: Bool = false) {
        self.key = key; self.author = author; self.text = text; self.title = title; self.images = images
        self.publishedAt = publishedAt; self.webURL = webURL; self.detailRef = detailRef; self.isArticle = isArticle
    }

    /// Minimal feed item to open the quoted post in the detail screen.
    public var asFeedItem: FeedItem {
        FeedItem(key: key, kind: isArticle ? .article : .pikir, author: author, publishedAt: publishedAt ?? Date(),
                 text: text, title: title, images: images, webURL: webURL, detailRef: detailRef)
    }
}

/// Poll as the sites return it. Shown read-only: voting is a write route that was not verified.
public struct Poll: Hashable, Codable, Sendable {
    public struct Option: Hashable, Codable, Sendable {
        public var id: String
        public var text: String
        public var votes: Int?
        /// 0…100; computed from votes when the site sends counts only.
        public var percent: Double?
        public var isWinner: Bool
        public init(id: String, text: String, votes: Int? = nil, percent: Double? = nil, isWinner: Bool = false) {
            self.id = id; self.text = text; self.votes = votes; self.percent = percent; self.isWinner = isWinner
        }
    }

    public var options: [Option]
    public var totalVotes: Int?
    public var endsAt: Date?
    public var isEnded: Bool
    /// Results hidden until the reader votes (Makalam `results_visible == false`).
    public var resultsVisible: Bool
    public var myChoice: String?

    public init(options: [Option], totalVotes: Int?, endsAt: Date? = nil, isEnded: Bool = false,
                resultsVisible: Bool = true, myChoice: String? = nil) {
        self.options = options; self.totalVotes = totalVotes; self.endsAt = endsAt; self.isEnded = isEnded
        self.resultsVisible = resultsVisible; self.myChoice = myChoice
    }

    /// Fills `percent` from vote counts where missing.
    public func withPercentages() -> Poll {
        var copy = self
        let total = totalVotes ?? options.compactMap(\.votes).reduce(0, +)
        guard total > 0 else { return copy }
        copy.options = options.map { o in
            var o = o
            if o.percent == nil, let votes = o.votes { o.percent = Double(votes) * 100 / Double(total) }
            return o
        }
        return copy
    }
}

/// Link card under a post (Makalam `link_preview`).
public struct LinkPreview: Hashable, Codable, Sendable {
    public var url: URL
    public var domain: String?
    public var title: String?
    public var imageURL: URL?
    public init(url: URL, domain: String?, title: String?, imageURL: URL?) {
        self.url = url; self.domain = domain; self.title = title; self.imageURL = imageURL
    }
}

/// Football match attached to a Makalam post.
public struct MatchCard: Hashable, Codable, Sendable {
    public var competition: String?
    public var home: String
    public var away: String
    public var homeLogo: URL?
    public var awayLogo: URL?
    /// "45+1'", "01:00-da", or the status text, as the site formats it.
    public var statusLabel: String?
    public var isLive: Bool
    public var homeScore: Int?
    public var awayScore: Int?
    public init(competition: String?, home: String, away: String, homeLogo: URL?, awayLogo: URL?,
                statusLabel: String?, isLive: Bool, homeScore: Int? = nil, awayScore: Int? = nil) {
        self.competition = competition; self.home = home; self.away = away; self.homeLogo = homeLogo
        self.awayLogo = awayLogo; self.statusLabel = statusLabel; self.isLive = isLive
        self.homeScore = homeScore; self.awayScore = awayScore
    }
}

// MARK: - Profiles

public enum ProfileTab: String, CaseIterable, Hashable, Sendable {
    case posts, articles, replies, reposts
}

/// Public profile of a user on one site. Only public profile fields are kept (Teswirler's `/users/{name}`
/// also returns e-mail and birthday; the app ignores them).
public struct Profile: Hashable, Sendable {
    public var site: Site
    public var userID: String?
    public var username: String
    public var name: String
    public var avatarURL: URL?
    public var coverURL: URL?
    public var bio: String?
    /// Profession (Makalam) or place (Teswirler).
    public var subtitle: String?
    public var followers: Int?
    public var following: Int?
    public var posts: Int?
    public var articles: Int?
    public var badge: String?
    public var isPrivate: Bool
    public var canViewContent: Bool
    /// Existing conversation with this user (Makalam returns it when signed in).
    public var conversationID: String?
    /// The site allows starting a conversation (Makalam `privacy.can_message`).
    public var canMessage: Bool
    public var tabs: [ProfileTab]
    public var webURL: URL
    /// First page of the default tab when the profile request already carries it (Makalam).
    public var firstPage: SourcePage?

    public init(site: Site, userID: String?, username: String, name: String, avatarURL: URL?, coverURL: URL? = nil,
                bio: String? = nil, subtitle: String? = nil, followers: Int? = nil, following: Int? = nil,
                posts: Int? = nil, articles: Int? = nil, badge: String? = nil, isPrivate: Bool = false,
                canViewContent: Bool = true, conversationID: String? = nil, canMessage: Bool = true,
                tabs: [ProfileTab], webURL: URL, firstPage: SourcePage? = nil) {
        self.site = site; self.userID = userID; self.username = username; self.name = name
        self.avatarURL = avatarURL; self.coverURL = coverURL; self.bio = bio; self.subtitle = subtitle
        self.followers = followers; self.following = following; self.posts = posts; self.articles = articles
        self.badge = badge; self.isPrivate = isPrivate; self.canViewContent = canViewContent
        self.conversationID = conversationID; self.canMessage = canMessage; self.tabs = tabs; self.webURL = webURL; self.firstPage = firstPage
    }

    public var displayName: String { name.isEmpty ? username : name }

    public static func == (a: Profile, b: Profile) -> Bool { a.site == b.site && a.username == b.username }
    public func hash(into h: inout Hasher) { h.combine(site); h.combine(username) }
}

// MARK: - Chat extras

/// The message a chat message answers (Teswirler `parentMessage`).
public struct ReplyPreview: Hashable, Sendable {
    public var senderName: String?
    public var text: String
    public init(senderName: String?, text: String) { self.senderName = senderName; self.text = text }
}

public struct Reaction: Hashable, Sendable {
    public var emoji: String
    public var count: Int
    public var mine: Bool
    public init(emoji: String, count: Int, mine: Bool) { self.emoji = emoji; self.count = count; self.mine = mine }

    /// Groups raw reactions (`[{emoji, userId}]` or `[{emoji, count}]`) by emoji, keeping first-seen order.
    public static func grouped(_ raw: [JSONValue], me: String?) -> [Reaction] {
        var order: [String] = []
        var counts: [String: Int] = [:]
        var mine: Set<String> = []
        for r in raw {
            guard let emoji = r["emoji"]?.text ?? r.text, !emoji.isEmpty else { continue }
            if counts[emoji] == nil { order.append(emoji) }
            counts[emoji, default: 0] += r["count"]?.int ?? 1
            let user = r["userId"]?.text ?? r["user"]?["id"]?.text
            if (me != nil && user == me) || r["reactedByMe"]?.bool == true || r["mine"]?.bool == true { mine.insert(emoji) }
        }
        return order.map { Reaction(emoji: $0, count: counts[$0] ?? 1, mine: mine.contains($0)) }
    }
}
