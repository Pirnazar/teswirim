import Foundation
import XCTest
#if SWIFT_PACKAGE
@testable import TeswirimCore
#else
@testable import Teswirim
#endif

private final class BundleToken {}

func fixture(_ name: String) throws -> Data {
    #if SWIFT_PACKAGE
    let bundle = Bundle.module
    #else
    let bundle = Bundle(for: BundleToken.self)
    #endif
    let url = bundle.url(forResource: name, withExtension: nil, subdirectory: "Fixtures")
        ?? bundle.url(forResource: name, withExtension: nil)
    return try Data(contentsOf: XCTUnwrap(url, "missing fixture \(name)"))
}

func item(_ site: Site, _ id: String, minutesAgo: Double, kind: ContentKind = .pikir, base: Date) -> FeedItem {
    FeedItem(key: ItemKey(site: site, id: id), kind: kind, author: Author(username: "u", name: "U"),
             publishedAt: base.addingTimeInterval(-minutesAgo * 60), text: "\(site.rawValue) \(id)",
             webURL: site.webBase.appendingPathComponent(id), detailRef: id)
}

/// Deterministic in-memory site used to simulate pagination, failures and writes.
final class FakeClient: SiteClient, @unchecked Sendable {
    let site: Site
    var capabilities: SiteCapabilities
    var allItems: [FeedItem]            // newest first
    var pageSize: Int
    var failReads = false
    var publishBehaviour: (PikirDraft) throws -> PublishOutcome = { _ in .publishedWithoutItem }
    var foundAfterUncertain: FeedItem?
    var sendBehaviour: ((String, ConversationKey, String) throws -> ChatMessage)?
    var history: [ConversationKey: [ChatMessage]] = [:]
    private(set) var publishCalls: [PikirDraft] = []
    private(set) var sendCalls: [(String, ConversationKey)] = []
    private(set) var replyCalls: [ReplyDraft] = []
    private(set) var richSendCalls: [(OutgoingMessage, ConversationKey)] = []
    private(set) var pageCalls = 0

    init(site: Site, items: [FeedItem], pageSize: Int) {
        self.site = site
        self.allItems = items.sorted(by: FeedMerger.newestFirst)
        self.pageSize = pageSize
        self.capabilities = SiteCapabilities(login: .available, googleLogin: .unavailable("x"), publish: .available,
                                             photos: .available, chats: .available, textLimit: site == .makalam ? 500 : nil,
                                             maxImages: 4, maxImageBytes: nil, lostResponseCheck: "x")
        capabilities.replies = .available
        capabilities.replyImages = 1
        capabilities.chatPhotos = true
        capabilities.chatReplies = true
        capabilities.chatMaxPhotos = 4
    }

    func pikirPage(cursor: String?) async throws -> SourcePage {
        pageCalls += 1
        if failReads { throw APIError.offline }
        let start = Int(cursor ?? "0") ?? 0
        let slice = Array(allItems.dropFirst(start).prefix(pageSize))
        let next = start + slice.count < allItems.count ? String(start + slice.count) : nil
        return SourcePage(items: slice, nextCursor: next, hasMore: next != nil)
    }

    func articlePage(cursor: String?) async throws -> SourcePage { try await pikirPage(cursor: cursor) }
    func thread(for item: FeedItem) async throws -> PostThread { PostThread(post: item, replies: CommentPage(comments: [], nextCursor: nil)) }
    func moreReplies(for item: FeedItem, cursor: String) async throws -> CommentPage { CommentPage(comments: [], nextCursor: nil) }
    func article(for item: FeedItem) async throws -> ArticleDetail { ArticleDetail(item: item, html: "", embeddedComments: nil, commentsRef: item.key.id) }
    func articleComments(_ detail: ArticleDetail, cursor: String?) async throws -> CommentPage { CommentPage(comments: [], nextCursor: nil) }
    func restoredAccount() async -> Account? { Account(site: site, userID: "me", username: "me", name: "Me") }
    func signIn(identifier: String, password: String) async throws -> Account { Account(site: site, userID: "me", username: identifier, name: "") }
    func signOut() async {}

    func publish(_ draft: PikirDraft) async throws -> PublishOutcome {
        publishCalls.append(draft)
        return try publishBehaviour(draft)
    }

    func findPublished(_ draft: PikirDraft, since: Date) async throws -> FeedItem? { foundAfterUncertain }

    func conversations(cursor: String?) async throws -> ConversationPage { ConversationPage(conversations: [], nextCursor: nil) }

    func messages(in conversation: ConversationKey, olderThan cursor: String?) async throws -> MessagePage {
        MessagePage(messages: history[conversation] ?? [], olderCursor: nil)
    }

    func reply(_ draft: ReplyDraft) async throws -> Comment? {
        replyCalls.append(draft)
        return Comment(key: ItemKey(site: site, id: "r\(replyCalls.count)"), author: Author(username: "me", name: "Me"),
                       text: draft.text, createdAt: Date(), likeCount: nil, replyCount: nil, images: [])
    }

    func send(_ message: OutgoingMessage, to conversation: ConversationKey, clientID: String) async throws -> ChatMessage {
        richSendCalls.append((message, conversation))
        return ChatMessage(id: "srv-rich-\(richSendCalls.count)", conversation: conversation, text: message.text,
                           createdAt: Date(), isMine: true, attachments: message.photos.map { _ in MediaImage(url: URL(string: "https://x.test/p.jpg")!) })
    }

    func send(_ text: String, to conversation: ConversationKey, clientID: String) async throws -> ChatMessage {
        sendCalls.append((text, conversation))
        if let sendBehaviour { return try sendBehaviour(text, conversation, clientID) }
        return ChatMessage(id: "srv-\(sendCalls.count)", conversation: conversation, text: text, createdAt: Date(), isMine: true)
    }

    func markRead(_ conversation: ConversationKey, upTo message: ChatMessage?) async {}
}
