import Foundation

/// One client per site. Clients never share sessions, cookies or tokens.
public protocol SiteClient: AnyObject, Sendable {
    var site: Site { get }
    var capabilities: SiteCapabilities { get }

    // Public reading (no sign-in)
    func pikirPage(cursor: String?) async throws -> SourcePage
    func articlePage(cursor: String?) async throws -> SourcePage
    func thread(for item: FeedItem) async throws -> PostThread
    func moreReplies(for item: FeedItem, cursor: String) async throws -> CommentPage
    func article(for item: FeedItem) async throws -> ArticleDetail
    func articleComments(_ detail: ArticleDetail, cursor: String?) async throws -> CommentPage

    // Session
    func restoredAccount() async -> Account?
    /// Refreshes account metadata (including server role) for an existing session.
    func refreshAccount() async throws -> Account?
    func signIn(identifier: String, password: String) async throws -> Account
    func signOut() async

    // Writing
    func publish(_ draft: PikirDraft) async throws -> PublishOutcome
    /// After an uncertain publish: looks for the post among the account's newest posts.
    func findPublished(_ draft: PikirDraft, since: Date) async throws -> FeedItem?

    // Chats
    func conversations(cursor: String?) async throws -> ConversationPage
    func messages(in conversation: ConversationKey, olderThan cursor: String?) async throws -> MessagePage
    func send(_ text: String, to conversation: ConversationKey, clientID: String) async throws -> ChatMessage
    func markRead(_ conversation: ConversationKey, upTo message: ChatMessage?) async
    /// Deletes my message on the site.
    func deleteMessage(_ message: ChatMessage) async throws
    /// Sets or removes my reaction; returns the message's reactions when the site sends them back.
    func react(to message: ChatMessage, emoji: String, on: Bool) async throws -> [Reaction]?
    /// Credentials for the realtime "typing…" channel of a conversation (Makalam).
    func typingCredentials(for conversation: ConversationKey) async throws -> TypingCredentials

    // Notifications (read-only; used for local alerts, the sites offer no push for native apps)
    func activity() async throws -> ActivitySummary

    // Actions on posts and profiles (signed in)
    func setLike(_ item: FeedItem, on: Bool) async throws -> PostState?
    func setRepost(_ item: FeedItem, on: Bool) async throws -> PostState?
    func setSaved(_ item: FeedItem, on: Bool) async throws -> PostState?
    func vote(_ item: FeedItem, option: String) async throws -> Poll?
    func deletePost(_ item: FeedItem) async throws
    func editPost(_ item: FeedItem, text: String) async throws -> FeedItem?
    func quotePost(_ item: FeedItem, text: String, photos: [Data]) async throws -> PublishOutcome
    func setFollow(_ profile: Profile, on: Bool) async throws -> FollowState

    // Comments (signed in)
    func setCommentLike(_ comment: Comment, on post: FeedItem, on: Bool) async throws -> CommentLikeState
    func deleteComment(_ comment: Comment, on post: FeedItem) async throws

    // Discovery, saved collections & relations
    func topics() async throws -> [Topic]
    func topicFeed(slug: String, kind: ContentKind, cursor: String?) async throws -> SourcePage
    func setTopicFollow(slug: String, on: Bool) async throws -> Bool
    func recommendedArticles(cursor: String?) async throws -> SourcePage
    func savedItems(kind: ContentKind, cursor: String?) async throws -> SourcePage
    func likedItems(kind: ContentKind, cursor: String?) async throws -> SourcePage
    func onlineUsers() async throws -> [Author]
    func followers(username: String, cursor: String?) async throws -> SearchPage
    func following(username: String, cursor: String?) async throws -> SearchPage

    // Safety, Google auth & push tokens
    func setPersonalBlock(_ username: String, on: Bool) async throws
    func setUserMuted(_ username: String, on: Bool) async throws
    func userRelations() async throws -> UserRelations
    func report(targetType: ReportTarget, targetID: String, reason: String, details: String?) async throws
    func signInWithGoogle(idToken: String) async throws -> Account
    func registerPushToken(_ token: String, platform: String) async throws
    func unregisterPushToken(_ token: String) async throws
    func deleteConversation(_ conversation: ConversationKey) async throws

    // Search and tags (public)
    func search(_ query: String, scope: SearchScope, cursor: String?) async throws -> SearchPage
    func tagPage(_ tag: String, cursor: String?) async throws -> SourcePage

    // Chat: requests and people search (signed in)
    func answerRequest(_ conversation: ConversationKey, accept: Bool) async throws
    func chatPeople(_ query: String) async throws -> [Author]

    // Notification list (signed in)
    func notificationPage(cursor: String?) async throws -> NotificationPage
    func markNotificationRead(_ notification: SiteNotification) async
    func markAllNotificationsRead(upTo latest: SiteNotification?) async

    // Profiles (public)
    func profile(username: String) async throws -> Profile
    func profileItems(username: String, tab: ProfileTab, cursor: String?) async throws -> SourcePage
    /// Opens (or creates) the conversation with this user.
    func startConversation(with profile: Profile) async throws -> Conversation

    // Replies and rich chat messages
    /// Publishes a reply on the post's own site; returns the stored reply when the server sends it back.
    func reply(_ draft: ReplyDraft) async throws -> Comment?
    /// Answers to one reply (any depth), paged.
    func commentReplies(of comment: Comment, on post: FeedItem, cursor: String?) async throws -> CommentPage
    /// Sends text with photos and/or a quoted message. Plain text goes through `send`.
    func send(_ message: OutgoingMessage, to conversation: ConversationKey, clientID: String) async throws -> ChatMessage

    // Moderation (Teswirler MODERATOR / ADMIN)
    func moderationRules() async throws -> [ModerationRule]
    func pendingReportsCount() async throws -> Int
    func moderateContent(_ item: FeedItem, action: ContentModerationAction, payload: ModerationActionPayload) async throws
    func setArticleRecommended(_ item: FeedItem, recommended: Bool) async throws
    func deleteModerationComment(_ comment: Comment, on post: FeedItem, payload: ModerationActionPayload) async throws
    func moderationUserStatus(username: String, userID: String?) async throws -> ModerationUserStatus?
    func setUserBlocked(_ userID: String, blocked: Bool, reason: String?) async throws
    func verifyContentModerationStatus(_ item: FeedItem) async throws -> ContentModerationStatus?
    func verifyCommentExists(_ comment: Comment, on post: FeedItem) async throws -> Bool?
}

public extension SiteClient {
    func refreshAccount() async throws -> Account? { await restoredAccount() }
    func moderationRules() async throws -> [ModerationRule] { throw APIError.notSupported("mod.unsupported") }
    func pendingReportsCount() async throws -> Int { throw APIError.notSupported("mod.unsupported") }
    func moderateContent(_ item: FeedItem, action: ContentModerationAction, payload: ModerationActionPayload) async throws {
        throw APIError.notSupported("mod.unsupported")
    }
    func setArticleRecommended(_ item: FeedItem, recommended: Bool) async throws {
        throw APIError.notSupported("mod.unsupported")
    }
    func deleteModerationComment(_ comment: Comment, on post: FeedItem, payload: ModerationActionPayload) async throws {
        throw APIError.notSupported("mod.unsupported")
    }
    func moderationUserStatus(username: String, userID: String?) async throws -> ModerationUserStatus? {
        throw APIError.notSupported("mod.unsupported")
    }
    func setUserBlocked(_ userID: String, blocked: Bool, reason: String?) async throws {
        throw APIError.notSupported("mod.unsupported")
    }
    func verifyContentModerationStatus(_ item: FeedItem) async throws -> ContentModerationStatus? {
        throw APIError.notSupported("mod.unsupported")
    }
    func verifyCommentExists(_ comment: Comment, on post: FeedItem) async throws -> Bool? {
        throw APIError.notSupported("mod.unsupported")
    }
    func activity() async throws -> ActivitySummary { throw APIError.notSupported("notif.unsupported") }
    func notificationPage(cursor: String?) async throws -> NotificationPage { throw APIError.notSupported("notif.unsupported") }
    func setLike(_ item: FeedItem, on: Bool) async throws -> PostState? { throw APIError.notSupported("action.unsupported") }
    func setRepost(_ item: FeedItem, on: Bool) async throws -> PostState? { throw APIError.notSupported("action.unsupported") }
    func setSaved(_ item: FeedItem, on: Bool) async throws -> PostState? { throw APIError.notSupported("action.unsupported") }
    func vote(_ item: FeedItem, option: String) async throws -> Poll? { throw APIError.notSupported("action.unsupported") }
    func deletePost(_ item: FeedItem) async throws { throw APIError.notSupported("action.unsupported") }
    func editPost(_ item: FeedItem, text: String) async throws -> FeedItem? { throw APIError.notSupported("action.unsupported") }
    func quotePost(_ item: FeedItem, text: String, photos: [Data]) async throws -> PublishOutcome { throw APIError.notSupported("action.unsupported") }
    func setFollow(_ profile: Profile, on: Bool) async throws -> FollowState { throw APIError.notSupported("action.unsupported") }
    func setCommentLike(_ comment: Comment, on post: FeedItem, on: Bool) async throws -> CommentLikeState {
        throw APIError.notSupported("action.unsupported")
    }
    func deleteComment(_ comment: Comment, on post: FeedItem) async throws { throw APIError.notSupported("action.unsupported") }
    func topics() async throws -> [Topic] { [] }
    func topicFeed(slug: String, kind: ContentKind, cursor: String?) async throws -> SourcePage {
        SourcePage(items: [], nextCursor: nil, hasMore: false)
    }
    func setTopicFollow(slug: String, on: Bool) async throws -> Bool { throw APIError.notSupported("action.unsupported") }
    func recommendedArticles(cursor: String?) async throws -> SourcePage {
        SourcePage(items: [], nextCursor: nil, hasMore: false)
    }
    func savedItems(kind: ContentKind, cursor: String?) async throws -> SourcePage {
        SourcePage(items: [], nextCursor: nil, hasMore: false)
    }
    func likedItems(kind: ContentKind, cursor: String?) async throws -> SourcePage {
        SourcePage(items: [], nextCursor: nil, hasMore: false)
    }
    func onlineUsers() async throws -> [Author] { [] }
    func followers(username: String, cursor: String?) async throws -> SearchPage { SearchPage(nextCursor: nil) }
    func following(username: String, cursor: String?) async throws -> SearchPage { SearchPage(nextCursor: nil) }
    func setPersonalBlock(_ username: String, on: Bool) async throws { throw APIError.notSupported("action.unsupported") }
    func setUserMuted(_ username: String, on: Bool) async throws { throw APIError.notSupported("action.unsupported") }
    func userRelations() async throws -> UserRelations { UserRelations() }
    func report(targetType: ReportTarget, targetID: String, reason: String, details: String?) async throws {
        throw APIError.notSupported("action.unsupported")
    }
    func signInWithGoogle(idToken: String) async throws -> Account { throw APIError.notSupported("action.unsupported") }
    func registerPushToken(_ token: String, platform: String) async throws { throw APIError.notSupported("action.unsupported") }
    func unregisterPushToken(_ token: String) async throws {}
    func deleteConversation(_ conversation: ConversationKey) async throws { throw APIError.notSupported("chat.action.unsupported") }
    func search(_ query: String, scope: SearchScope, cursor: String?) async throws -> SearchPage {
        throw APIError.notSupported("action.unsupported")
    }
    func tagPage(_ tag: String, cursor: String?) async throws -> SourcePage { throw APIError.notSupported("action.unsupported") }
    func answerRequest(_ conversation: ConversationKey, accept: Bool) async throws { throw APIError.notSupported("action.unsupported") }
    func chatPeople(_ query: String) async throws -> [Author] { throw APIError.notSupported("action.unsupported") }
    func markNotificationRead(_ notification: SiteNotification) async {}
    func markAllNotificationsRead(upTo latest: SiteNotification?) async {}
    func profile(username: String) async throws -> Profile { throw APIError.notSupported("profile.unsupported") }
    func profileItems(username: String, tab: ProfileTab, cursor: String?) async throws -> SourcePage {
        throw APIError.notSupported("profile.unsupported")
    }
    func startConversation(with profile: Profile) async throws -> Conversation { throw APIError.notSupported("chat.start.unsupported") }
    func reply(_ draft: ReplyDraft) async throws -> Comment? { throw APIError.notSupported("reply.unsupported") }
    func deleteMessage(_ message: ChatMessage) async throws { throw APIError.notSupported("chat.action.unsupported") }
    func react(to message: ChatMessage, emoji: String, on: Bool) async throws -> [Reaction]? {
        throw APIError.notSupported("chat.action.unsupported")
    }
    func typingCredentials(for conversation: ConversationKey) async throws -> TypingCredentials {
        throw APIError.notSupported("chat.action.unsupported")
    }
    func commentReplies(of comment: Comment, on post: FeedItem, cursor: String?) async throws -> CommentPage {
        throw APIError.notSupported("reply.unsupported")
    }
    func send(_ message: OutgoingMessage, to conversation: ConversationKey, clientID: String) async throws -> ChatMessage {
        guard message.isPlainText else { throw APIError.notSupported("chat.photos.unsupported") }
        return try await send(message.text, to: conversation, clientID: clientID)
    }
}

public enum ClientFactory {
    public static func make(store: SecretStore, makalamRESTEnabled: Bool = false,
                            makalamRegistration: MakalamClientRegistration? = nil) -> [Site: SiteClient] {
        let makalam: SiteClient
        if makalamRESTEnabled {
            let vault = SessionVault(store: store, site: .makalam, sessionVariant: "rest")
            makalam = MakalamRESTClient(vault: vault, registration: makalamRegistration)
        } else {
            makalam = MakalamClient(vault: SessionVault(store: store, site: .makalam))
        }
        return [
            .teswirler: TeswirlerClient(vault: SessionVault(store: store, site: .teswirler)),
            .makalam: makalam,
        ]
    }
}

/// Text normalisation used when matching a just-published post after a lost response.
public func normalizedPostText(_ s: String) -> String {
    s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
}
