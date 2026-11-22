import Foundation

/// What a reply answers: a post (Teswirler pikir or blog, Makalam post or article) and optionally one of
/// its replies. Always scoped to the post's own site.
public struct ReplyTarget: Hashable, Sendable {
    public var post: FeedItem
    /// Reply to a reply (Teswirler `parentCommentId`; on Makalam the reply itself becomes the parent post).
    public var comment: Comment?
    /// Makalam article discussion: the id of the post that carries the article's thread.
    public var threadPostID: String?

    public init(post: FeedItem, comment: Comment? = nil, threadPostID: String? = nil) {
        self.post = post; self.comment = comment; self.threadPostID = threadPostID
    }

    public var site: Site { post.key.site }
}

/// A reply being written. `idempotencyKey` stays the same across retries (Makalam de-duplicates by it).
public struct ReplyDraft: Sendable {
    public var target: ReplyTarget
    public var text: String
    /// JPEG data, already re-encoded under the site's size limit.
    public var photos: [Data]
    public var idempotencyKey: UUID

    public init(target: ReplyTarget, text: String = "", photos: [Data] = [], idempotencyKey: UUID = UUID()) {
        self.target = target; self.text = text; self.photos = photos; self.idempotencyKey = idempotencyKey
    }

    public var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && photos.isEmpty }
}

/// A photo or video to upload.
public struct OutgoingFile: Sendable, Equatable {
    public var data: Data
    public var kind: MediaKind
    public var mimeType: String
    public var fileExtension: String

    public init(data: Data, kind: MediaKind, mimeType: String, fileExtension: String) {
        self.data = data; self.kind = kind; self.mimeType = mimeType; self.fileExtension = fileExtension
    }

    public static func jpeg(_ data: Data) -> OutgoingFile {
        OutgoingFile(data: data, kind: .image, mimeType: "image/jpeg", fileExtension: "jpg")
    }
}

/// A chat message to send: text, photos or videos, and the message it answers.
public struct OutgoingMessage: Sendable {
    public var text: String
    public var files: [OutgoingFile]
    public var replyTo: ChatMessage?

    public init(text: String, photos: [Data] = [], files: [OutgoingFile] = [], replyTo: ChatMessage? = nil) {
        self.text = text; self.files = photos.map(OutgoingFile.jpeg) + files; self.replyTo = replyTo
    }

    /// JPEG photos only.
    public var photos: [Data] { files.filter { $0.kind == .image }.map(\.data) }
    public var videos: [OutgoingFile] { files.filter { $0.kind == .video } }
    public var isPlainText: Bool { files.isEmpty && replyTo == nil }
}

public enum ReplyResult: Sendable {
    /// The server answered with the stored reply (nil when it answered without one).
    case sent(Comment?)
    case failed(APIError)
    /// No answer arrived; reload the replies to see whether it was stored. Safe to retry with the same key on Makalam.
    case uncertain(retrySafe: Bool)
}

/// Sends a reply only to the site of the post it answers, checking the site's limits first.
public struct ReplyCoordinator: Sendable {
    public init() {}

    public func send(_ draft: ReplyDraft, using clients: [Site: SiteClient]) async -> ReplyResult {
        let site = draft.target.site
        guard let client = clients[site], client.site == site else { return .failed(.notSupported("error.wrongsite")) }
        if draft.isEmpty { return .failed(.http(status: 400, message: L10n.t("reply.empty"))) }
        if let limit = client.capabilities.textLimit, draft.text.count > limit {
            return .failed(.http(status: 400, message: L10n.f("compose.tooLong", limit)))
        }
        if draft.photos.count > client.capabilities.replyImages {
            return .failed(.http(status: 400, message: L10n.f("reply.tooManyPhotos", client.capabilities.replyImages)))
        }
        do {
            return .sent(try await client.reply(draft))
        } catch let error as APIError where error == .uncertain {
            return .uncertain(retrySafe: site == .makalam)
        } catch {
            return .failed(APIError.from(error))
        }
    }
}
