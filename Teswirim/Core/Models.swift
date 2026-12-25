import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// The two independent sources. Every identifier in the app is scoped by `Site`.
public enum Site: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case makalam
    case teswirler

    public var id: String { rawValue }
    public var displayName: String { self == .makalam ? "Makalam" : "Teswirler" }
    public var webBase: URL { URL(string: self == .makalam ? "https://makalam.com" : "https://teswirler.com")! }
}

/// Composite identity: the same numeric/UUID id on two sites never collides.
public struct ItemKey: Hashable, Codable, Sendable, CustomStringConvertible {
    public let site: Site
    public let id: String
    public init(site: Site, id: String) { self.site = site; self.id = id }
    public var description: String { "\(site.rawValue):\(id)" }
}

public enum SiteFilter: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case all, makalam, teswirler
    public var id: String { rawValue }
    public func includes(_ site: Site) -> Bool {
        switch self {
        case .all: return true
        case .makalam: return site == .makalam
        case .teswirler: return site == .teswirler
        }
    }
    public var sites: [Site] { Site.allCases.filter(includes) }
}

public struct Author: Hashable, Codable, Sendable {
    public var id: String?
    public var username: String
    public var name: String
    public var avatarURL: URL?
    public var isVerified: Bool?

    public init(id: String? = nil, username: String, name: String, avatarURL: URL? = nil, isVerified: Bool? = nil) {
        self.id = id; self.username = username; self.name = name; self.avatarURL = avatarURL; self.isVerified = isVerified
    }

    public var displayName: String { name.isEmpty ? username : name }
}

public struct MediaImage: Hashable, Codable, Sendable {
    public var url: URL
    public var width: Int?
    public var height: Int?
    public var alt: String?
    /// `nil` means image (snapshots saved before videos were supported).
    public var kind: MediaKind?
    /// Smaller rendition for feed tiles (Makalam `small.url`).
    public var thumbURL: URL?
    /// Length of a voice message, in milliseconds.
    public var durationMs: Int?
    public init(url: URL, width: Int? = nil, height: Int? = nil, alt: String? = nil,
                kind: MediaKind? = nil, thumbURL: URL? = nil) {
        self.url = url; self.width = width; self.height = height; self.alt = alt
        self.kind = kind; self.thumbURL = thumbURL
    }
    public var isVideo: Bool { kind == .video }
    /// Width / height when the site sent both.
    public var aspectRatio: CGFloat? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return CGFloat(width) / CGFloat(height)
    }
}

/// Decided from each site's own API data (Teswirler: endpoint `/pikirler` vs `/blogs`;
/// Makalam: `post.article == null` vs an attached article object).
public enum ContentKind: String, Codable, Hashable, Sendable {
    case pikir
    case article
}

public struct FeedItem: Identifiable, Hashable, Codable, Sendable {
    public let key: ItemKey
    public var id: ItemKey { key }
    public var kind: ContentKind
    public var author: Author
    public var publishedAt: Date
    /// Post text for a pikir; excerpt for an article.
    public var text: String
    public var title: String?
    public var coverURL: URL?
    public var images: [MediaImage]
    public var likeCount: Int?
    public var replyCount: Int?
    public var readMinutes: Int?
    /// Canonical public web link used for sharing.
    public var webURL: URL
    /// Site-specific reference to load the detail (Teswirler pikir id / blog slug, Makalam path).
    public var detailRef: String
    public var isReply: Bool
    /// Shown because this user reposted it (Makalam `reposted_by`); `publishedAt` stays the post's own date.
    public var repostedBy: Author?
    public var repostedAt: Date?
    public var quote: QuotedPost?
    public var poll: Poll?
    public var link: LinkPreview?
    public var match: MatchCard?
    /// My state on the post (nil when the site did not say, e.g. signed out).
    public var likedByMe: Bool?
    public var repostedByMe: Bool?
    public var savedByMe: Bool?
    public var repostCount: Int?
    /// The site allows me to edit / delete it (Makalam `can_edit`, `can_delete`; Teswirler: my own post).
    public var canEdit: Bool?
    public var canDelete: Bool?
    /// Teswirler moderation metadata when confirmed by the API (nil when unknown).
    public var isRecommended: Bool?
    public var isHiddenByModeration: Bool?
    /// Timestamp when the post was last edited (nil when never edited or unknown).
    public var editedAt: Date?

    public init(key: ItemKey, kind: ContentKind, author: Author, publishedAt: Date, text: String,
                title: String? = nil, coverURL: URL? = nil, images: [MediaImage] = [],
                likeCount: Int? = nil, replyCount: Int? = nil, readMinutes: Int? = nil,
                webURL: URL, detailRef: String, isReply: Bool = false) {
        self.key = key; self.kind = kind; self.author = author; self.publishedAt = publishedAt
        self.text = text; self.title = title; self.coverURL = coverURL; self.images = images
        self.likeCount = likeCount; self.replyCount = replyCount; self.readMinutes = readMinutes
        self.webURL = webURL; self.detailRef = detailRef; self.isReply = isReply
    }
}

/// One page from one source. `oldestDate` covers *all* raw items on the page, including
/// ones filtered out (e.g. Makalam article posts in the pikir feed), so the merge horizon still advances.
public struct SourcePage: Sendable {
    public var items: [FeedItem]
    public var nextCursor: String?
    public var hasMore: Bool
    public var oldestDate: Date?
    public init(items: [FeedItem], nextCursor: String?, hasMore: Bool, oldestDate: Date? = nil) {
        self.items = items
        self.nextCursor = nextCursor
        self.hasMore = hasMore && nextCursor != nil
        self.oldestDate = oldestDate ?? items.map(\.publishedAt).min()
    }
}

public struct Comment: Identifiable, Hashable, Sendable {
    public let key: ItemKey
    public var id: ItemKey { key }
    public var author: Author
    public var text: String
    public var createdAt: Date?
    public var likeCount: Int?
    public var likedByMe: Bool?
    public var repostCount: Int?
    public var repostedByMe: Bool?
    public var replyCount: Int?
    public var images: [MediaImage]
    public var replyToUsername: String?
    public var editedAt: Date?
    public var canEdit: Bool?
    public var canDelete: Bool?
    /// Site-specific detail path when a reply can be opened as its own thread (Makalam replies are posts).
    public var detailRef: String?
    public var webURL: URL?
    public init(key: ItemKey, author: Author, text: String, createdAt: Date?, likeCount: Int? = nil,
                likedByMe: Bool? = nil, repostCount: Int? = nil, repostedByMe: Bool? = nil,
                replyCount: Int? = nil, images: [MediaImage] = [],
                replyToUsername: String? = nil, editedAt: Date? = nil,
                canEdit: Bool? = nil, canDelete: Bool? = nil,
                detailRef: String? = nil, webURL: URL? = nil) {
        self.key = key; self.author = author; self.text = text; self.createdAt = createdAt
        self.likeCount = likeCount; self.likedByMe = likedByMe
        self.repostCount = repostCount; self.repostedByMe = repostedByMe
        self.replyCount = replyCount; self.images = images
        self.replyToUsername = replyToUsername; self.editedAt = editedAt
        self.canEdit = canEdit; self.canDelete = canDelete
        self.detailRef = detailRef; self.webURL = webURL
    }

    /// Converts a reply into a full `FeedItem` when the site exposes replies as standalone posts (Makalam).
    public var asFeedItem: FeedItem? {
        guard let detailRef, let webURL else { return nil }
        var item = FeedItem(
            key: key, kind: .pikir, author: author, publishedAt: createdAt ?? Date(),
            text: text, images: images, likeCount: likeCount, replyCount: replyCount,
            webURL: webURL, detailRef: detailRef, isReply: true
        )
        item.likedByMe = likedByMe
        item.repostedByMe = repostedByMe
        item.repostCount = repostCount
        item.canEdit = canEdit
        item.canDelete = canDelete
        item.editedAt = editedAt
        return item
    }
}

public struct CommentPage: Sendable {
    public var comments: [Comment]
    public var nextCursor: String?
    public init(comments: [Comment], nextCursor: String?) { self.comments = comments; self.nextCursor = nextCursor }
}

/// Parent entry above a focused reply in a post thread (either a loadable post/article or an unavailable placeholder).
public enum ThreadAncestor: Identifiable, Hashable, Sendable {
    case post(FeedItem)
    case unavailable(id: String)

    public var id: String {
        switch self {
        case .post(let item): return item.key.description
        case .unavailable(let id): return "unavailable:\(id)"
        }
    }

    public var item: FeedItem? {
        if case .post(let item) = self { return item }
        return nil
    }
}

public struct PostThread: Sendable {
    public var post: FeedItem
    public var replies: CommentPage
    /// Parent posts leading up to `post` when `post` is a reply (oldest first, Makalam `thread.ancestors`).
    public var ancestors: [ThreadAncestor]
    public var ancestorsTruncated: Bool
    /// Author's follow-up self-thread posts directly attached after `post` (Makalam `thread.continuation`).
    public var continuation: [FeedItem]
    public init(post: FeedItem, replies: CommentPage, ancestors: [ThreadAncestor] = [],
                ancestorsTruncated: Bool = false, continuation: [FeedItem] = []) {
        self.post = post
        self.replies = replies
        self.ancestors = ancestors
        self.ancestorsTruncated = ancestorsTruncated
        self.continuation = continuation
    }
}

public struct ArticleDetail: Sendable {
    public var item: FeedItem
    public var html: String
    /// Ready when the article response already embeds its discussion (Makalam).
    public var embeddedComments: CommentPage?
    /// Id used for the comments endpoint (Teswirler blog UUID).
    public var commentsRef: String
    public init(item: FeedItem, html: String, embeddedComments: CommentPage?, commentsRef: String) {
        self.item = item; self.html = html; self.embeddedComments = embeddedComments; self.commentsRef = commentsRef
    }
}

// MARK: - Accounts, composing, chats

public struct Account: Codable, Hashable, Sendable {
    public var site: Site
    public var userID: String
    public var username: String
    public var name: String
    public var avatarURL: URL?
    /// Server-confirmed account role (nil for older saved sessions or sites without roles).
    public var role: AccountRole?
    public init(site: Site, userID: String, username: String, name: String, avatarURL: URL? = nil, role: AccountRole? = nil) {
        self.site = site; self.userID = userID; self.username = username; self.name = name; self.avatarURL = avatarURL; self.role = role
    }

    public var canModerateTeswirler: Bool {
        ModerationPolicy.canModerate(account: self, targetSite: .teswirler)
    }
}

public enum CapabilityStatus: Hashable, Sendable {
    /// Works through an API that was observed in use (site client or the working Teswirler bot).
    case available
    /// Request format found in the site's web client but not yet exercised with a test account.
    /// Disabled by default; can be enabled for verification in DEBUG builds.
    case unverified(String)
    /// No server interface exists for a native client.
    case unavailable(String)

    public var isAvailable: Bool { if case .available = self { return true }; return false }
}

public struct SiteCapabilities: Sendable {
    public var login: CapabilityStatus
    public var googleLogin: CapabilityStatus
    public var publish: CapabilityStatus
    public var photos: CapabilityStatus
    public var chats: CapabilityStatus
    /// `nil` when the site does not publish a client-side limit.
    public var textLimit: Int?
    public var maxImages: Int
    public var maxImageBytes: Int?
    public var lostResponseCheck: String
    /// Replies to posts (and to replies): how many photos one reply may carry (0 = text only).
    public var replies: CapabilityStatus = .unavailable("reply.unsupported")
    public var replyImages: Int = 0
    /// Chat extras the site's API accepts when sending.
    public var chatPhotos = false
    public var chatReplies = false
    public var chatMaxPhotos = 0
    /// Actions on posts and profiles the site offers.
    public var likes = false
    public var reposts = false
    public var bookmarks = false
    public var follow = false
    public var pollVoting = false
    public var editPosts = false
    public var deletePosts = false
    public var search = false
    /// Site exposes moderator/admin actions for authorized roles.
    public var moderation = false
    /// Chat message requests (accept / decline) and starting a chat from people search.
    public var chatRequests = false
    public var chatPeopleSearch = false
    /// Chat accepts videos (Teswirler: one mp4/mov up to `chatMaxVideoBytes`).
    public var chatVideos = false
    public var chatMaxVideoBytes: Int?
    /// Own messages can be deleted; reactions can be set (with the site's quick set); "typing…" is available.
    public var chatDelete = false
    public var chatReactions: [String] = []
    public var chatTyping = false
    /// Extended social, discovery & safety capabilities (Teswirler mobile API & Makalam REST API).
    public var quotePosts = false
    public var commentLikes = false
    public var deleteComments = false
    public var deleteConversations = false
    public var topics = false
    public var userSafety = false
    public var savedLists = false
    public var followersLists = false
    public var onlineUsers = false
    public var pushTokens = false
    public init(login: CapabilityStatus, googleLogin: CapabilityStatus, publish: CapabilityStatus,
                photos: CapabilityStatus, chats: CapabilityStatus, textLimit: Int?, maxImages: Int,
                maxImageBytes: Int?, lostResponseCheck: String) {
        self.login = login; self.googleLogin = googleLogin; self.publish = publish; self.photos = photos
        self.chats = chats; self.textLimit = textLimit; self.maxImages = maxImages
        self.maxImageBytes = maxImageBytes; self.lostResponseCheck = lostResponseCheck
    }
}

public struct PikirDraft: Codable, Hashable, Sendable {
    public var site: Site
    public var text: String
    /// JPEG data of attached photos (kept with the draft so a failure never loses them).
    public var photos: [Data]
    /// Stable per draft: reused on every retry so the server can de-duplicate (Makalam `key`).
    public var idempotencyKey: UUID
    public var updatedAt: Date
    public init(site: Site, text: String = "", photos: [Data] = [], idempotencyKey: UUID = UUID(), updatedAt: Date = Date()) {
        self.site = site; self.text = text; self.photos = photos; self.idempotencyKey = idempotencyKey; self.updatedAt = updatedAt
    }
    public var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && photos.isEmpty }
}

public enum PublishOutcome: Sendable, Equatable {
    case published(FeedItem)
    /// The server confirmed creation but returned no usable post object.
    case publishedWithoutItem
}

public struct ConversationKey: Hashable, Codable, Sendable, Identifiable {
    public let site: Site
    public let id: String
    public init(site: Site, id: String) { self.site = site; self.id = id }
    public var description: String { "\(site.rawValue):\(id)" }
}

public struct Conversation: Identifiable, Hashable, Sendable {
    public let key: ConversationKey
    public var id: ConversationKey { key }
    public var title: String
    public var peer: Author?
    public var lastMessageText: String?
    public var lastMessageAt: Date?
    public var lastMessageIsMine: Bool?
    /// `nil` when the site doesn't expose unread state.
    public var unreadCount: Int?
    public var hasUnread: Bool?
    public var isRequest: Bool
    public init(key: ConversationKey, title: String, peer: Author?, lastMessageText: String?, lastMessageAt: Date?,
                lastMessageIsMine: Bool? = nil, unreadCount: Int? = nil, hasUnread: Bool? = nil, isRequest: Bool = false) {
        self.key = key; self.title = title; self.peer = peer; self.lastMessageText = lastMessageText
        self.lastMessageAt = lastMessageAt; self.lastMessageIsMine = lastMessageIsMine
        self.unreadCount = unreadCount; self.hasUnread = hasUnread; self.isRequest = isRequest
    }
}

public struct ConversationPage: Sendable {
    public var conversations: [Conversation]
    public var nextCursor: String?
    public init(conversations: [Conversation], nextCursor: String?) { self.conversations = conversations; self.nextCursor = nextCursor }
}

public struct ChatMessage: Identifiable, Hashable, Sendable {
    public enum Delivery: Hashable, Sendable {
        case sending
        /// Server answered with the stored message.
        case sent
        case failed(String)
        /// Request was sent but no answer arrived; status unknown until history is reloaded.
        case unknown
    }

    public var id: String
    public var conversation: ConversationKey
    public var text: String
    public var createdAt: Date?
    public var isMine: Bool
    public var senderName: String?
    /// Makalam message sequence number, used for paging older history.
    public var seq: Int?
    public var clientID: String?
    public var delivery: Delivery
    public var attachments: [MediaImage]
    public var replyTo: ReplyPreview?
    public var reactions: [Reaction]
    public var isDeleted: Bool
    public var senderUsername: String?
    /// Link cards the site attached to the message (Makalam `link_cards`).
    public var linkCards: [LinkPreview] = []
    /// My message was seen by the other side (Teswirler `isRead` / participant `lastReadAt`,
    /// Makalam `seq <= peer_read_seq`).
    public var isReadByPeer = false
    /// A post shared into the chat (Makalam message kind `post`).
    public var sharedPost: QuotedPost?
    public init(id: String, conversation: ConversationKey, text: String, createdAt: Date?, isMine: Bool,
                senderName: String? = nil, seq: Int? = nil, clientID: String? = nil, delivery: Delivery = .sent,
                attachments: [MediaImage] = [], replyTo: ReplyPreview? = nil, reactions: [Reaction] = [],
                isDeleted: Bool = false, senderUsername: String? = nil) {
        self.id = id; self.conversation = conversation; self.text = text; self.createdAt = createdAt
        self.isMine = isMine; self.senderName = senderName; self.seq = seq; self.clientID = clientID; self.delivery = delivery
        self.attachments = attachments; self.replyTo = replyTo; self.reactions = reactions; self.isDeleted = isDeleted
        self.senderUsername = senderUsername
    }
}

extension ChatMessage {
    /// The same message marked as read by the other side when `read` is true (only meaningful for my messages).
    public func readByPeer(_ read: Bool) -> ChatMessage {
        var copy = self
        copy.isReadByPeer = copy.isReadByPeer || (read && isMine)
        return copy
    }
}

public struct MessagePage: Sendable {
    /// Oldest first.
    public var messages: [ChatMessage]
    public var olderCursor: String?
    public init(messages: [ChatMessage], olderCursor: String?) { self.messages = messages; self.olderCursor = olderCursor }
}
