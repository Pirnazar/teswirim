import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Server-published client limits and feature flags from `GET /api/info/client/`.
public struct MakalamClientInfo: Equatable, Sendable {
    public var postMaxLength: Int
    public var postMaxLengthPremium: Int?
    public var bioMaxLength: Int?
    public var imagesPerPost: Int
    public var maxImageSizeMB: Int
    public var imageAltMaxLength: Int?
    public var avatarMaxSizeMB: Int?
    public var postEditWindowMinutes: Int?
    public var anonymousAllowed: Bool
    public var appleSignInEnabled: Bool
    public var googleSignInEnabled: Bool
    public var storePurchasesEnabled: Bool

    public init(postMaxLength: Int = 500, postMaxLengthPremium: Int? = nil, bioMaxLength: Int? = nil,
                imagesPerPost: Int = 6, maxImageSizeMB: Int = 10, imageAltMaxLength: Int? = nil,
                avatarMaxSizeMB: Int? = nil, postEditWindowMinutes: Int? = nil,
                anonymousAllowed: Bool = true, appleSignInEnabled: Bool = false,
                googleSignInEnabled: Bool = false, storePurchasesEnabled: Bool = false) {
        self.postMaxLength = postMaxLength
        self.postMaxLengthPremium = postMaxLengthPremium
        self.bioMaxLength = bioMaxLength
        self.imagesPerPost = imagesPerPost
        self.maxImageSizeMB = maxImageSizeMB
        self.imageAltMaxLength = imageAltMaxLength
        self.avatarMaxSizeMB = avatarMaxSizeMB
        self.postEditWindowMinutes = postEditWindowMinutes
        self.anonymousAllowed = anonymousAllowed
        self.appleSignInEnabled = appleSignInEnabled
        self.googleSignInEnabled = googleSignInEnabled
        self.storePurchasesEnabled = storePurchasesEnabled
    }
}

/// Optional credentials issued by the Makalam team for an officially registered third-party client.
/// Never used to forge official Makalam app identity headers.
public struct MakalamClientRegistration: Equatable, Sendable {
    public var clientID: String
    public var apiKey: String?

    public init(clientID: String, apiKey: String? = nil) {
        self.clientID = clientID
        self.apiKey = apiKey
    }

    func apply(to request: inout URLRequest) {
        request.setValue(clientID, forHTTPHeaderField: "X-Client-ID")
        if let apiKey, !apiKey.isEmpty {
            request.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        }
    }
}

/// Client for makalam.com using the Makalam JSON REST API (`/api/*`).
///
/// Uses honest `Teswirim` client identification (`User-Agent: Teswirim/1.0 (iOS)`, persisted `X-Device-Id`,
/// and optional `MakalamClientRegistration`) together with Bearer device-token authentication
/// (`X-Auth-Mode: token` on login, `Authorization: Bearer <token>` on authenticated requests).
///
/// Note: Functional `/api/*` endpoints require server-side allowlisting/registration of the `Teswirim`
/// client by the Makalam team (unregistered clients receive `HTTP 403` except on `/api/info/` and
/// `/api/info/client/`).
public actor MakalamRESTClient: SiteClient {
    public nonisolated let site: Site = .makalam
    public nonisolated let capabilities: SiteCapabilities
    public nonisolated let registration: MakalamClientRegistration?

    static let base = URL(string: "https://makalam.com")!
    public static let defaultDeviceName = "Teswirim iOS"
    private static let deviceIDKey = "makalam.device-id"

    private let http: SiteHTTP
    private let vault: SessionVault
    private var session: StoredSession
    private let deviceID: String
    private let deviceName: String

    public init(vault: SessionVault, http: SiteHTTP = SiteHTTP(),
                registration: MakalamClientRegistration? = nil,
                deviceName: String = MakalamRESTClient.defaultDeviceName) {
        self.vault = vault
        self.http = http
        self.registration = registration
        self.deviceName = deviceName
        self.deviceID = Self.loadOrCreateDeviceID(in: vault.store)

        var caps = SiteCapabilities(
            login: .available,
            googleLogin: .unavailable("caps.makalam.google"),
            publish: .available,
            photos: .available,
            chats: .available,
            textLimit: 500,                  // `/api/info/client/` -> `rules.post_max_length`
            maxImages: 6,                    // `rules.images_per_post`
            maxImageBytes: 10 * 1024 * 1024, // `rules.post_image_max_size_mb`
            lostResponseCheck: "caps.makalam.lostcheck")
        caps.replies = .available
        caps.replyImages = 6
        caps.chatPhotos = true               // `POST /api/chat/media/`
        caps.chatReplies = true              // `reply_to_seq`
        caps.chatMaxPhotos = 6
        caps.chatDelete = true               // `DELETE /api/chat/conversations/{id}/messages/{seq}/`
        caps.chatReactions = ["👍", "❤️", "😂", "😮", "😢", "🙏"]
        caps.chatTyping = true               // Centrifugo `typing:{id}` via `/api/realtime/token/` + `.../typing-token/`
        caps.likes = true                    // `POST /api/posts/{id}/like/`
        caps.reposts = true                  // `POST /api/posts/{id}/repost/`
        caps.bookmarks = true                // `POST /api/posts/{id}/save/`, `GET /api/posts/saved/`
        caps.pollVoting = true               // `POST /api/posts/{id}/poll/vote/`
        caps.editPosts = true                // `PATCH /api/posts/{id}/`
        caps.deletePosts = true              // `DELETE /api/posts/{id}/`
        caps.commentLikes = true             // `POST /api/posts/{id}/like/`
        caps.deleteComments = true           // `DELETE /api/posts/{id}/`
        caps.follow = true                   // `POST /api/profiles/{username}/follow/`
        caps.search = true                   // `GET /api/search/{posts|articles|people}/`
        caps.chatRequests = true             // `folder=requests`, `POST .../accept/` | `.../decline/`
        caps.chatPeopleSearch = true         // `GET /api/chat/people/?q=`
        caps.savedLists = true               // `GET /api/posts/saved/`
        self.capabilities = caps

        let stored = vault.load() ?? StoredSession()
        self.session = stored
        if let cookies = stored.cookies { http.importCookies(cookies) }
    }

    private static func loadOrCreateDeviceID(in store: SecretStore) -> String {
        if let data = store.read(deviceIDKey),
           let existing = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !existing.isEmpty {
            return existing
        }
        let fresh = UUID().uuidString.lowercased()
        if let data = fresh.data(using: .utf8) {
            store.write(data, account: deviceIDKey)
        }
        return fresh
    }

    // MARK: - Client Info

    /// Reads the publicly accessible `GET /api/info/client/` endpoint for server-published client limits.
    public func fetchClientInfo() async throws -> MakalamClientInfo {
        let json = try await apiRequest("GET", "/api/info/client/", authenticated: false)
        return Self.clientInfo(from: json)
    }

    static func clientInfo(from json: JSONValue) -> MakalamClientInfo {
        let rules = json["rules"]
        return MakalamClientInfo(
            postMaxLength: rules?["post_max_length"]?.int ?? 500,
            postMaxLengthPremium: rules?["post_max_length_premium"]?.int,
            bioMaxLength: rules?["bio_max_length"]?.int,
            imagesPerPost: rules?["images_per_post"]?.int ?? 6,
            maxImageSizeMB: rules?["post_image_max_size_mb"]?.int ?? 10,
            imageAltMaxLength: rules?["image_alt_max_length"]?.int,
            avatarMaxSizeMB: rules?["avatar_max_size_mb"]?.int,
            postEditWindowMinutes: rules?["post_edit_window_minutes"]?.int,
            anonymousAllowed: json["anonymous"]?.bool ?? true,
            appleSignInEnabled: json["apple_sign_in"]?.bool ?? false,
            googleSignInEnabled: json["google_sign_in"]?.bool ?? false,
            storePurchasesEnabled: json["store_purchases"]?.bool ?? false)
    }

    // MARK: - Feeds & Public Reading

    /// Ranked `for-you` feed via `GET /api/feed/for-you/?cursor=...`.
    public func pikirPage(cursor: String?) async throws -> SourcePage {
        Self.page(from: try await rawFeed(cursor: cursor), kind: .pikir)
    }

    /// Chronological following feed via `GET /api/feed/following/?cursor=...` (requires session).
    public func followingPage(cursor: String?) async throws -> SourcePage {
        guard hasBearerSession else { throw APIError.signInRequired }
        var query: [URLQueryItem] = []
        if let cursor { query.append(.init(name: "cursor", value: cursor)) }
        let json = try await apiRequest("GET", "/api/feed/following/", query: query, authenticated: true)
        return Self.page(from: json, kind: nil)
    }

    /// Dedicated articles feed via `GET /api/articles/posts/?cursor=...`.
    public func articlePage(cursor: String?) async throws -> SourcePage {
        var query: [URLQueryItem] = []
        if let cursor { query.append(.init(name: "cursor", value: cursor)) }
        let json = try await apiRequest("GET", "/api/articles/posts/", query: query, authenticated: hasBearerSession)
        return Self.articleFeedPage(from: json)
    }

    private var feedCache: [String: (fetchedAt: Date, task: Task<JSONValue, Error>)] = [:]
    static func feedCacheLifetime(firstPage: Bool) -> TimeInterval { firstPage ? 15 : 120 }

    private func rawFeed(cursor: String?) async throws -> JSONValue {
        let key = (cursor ?? "") + "|" + (session.accessToken ?? "")
        let now = Date()
        feedCache = feedCache.filter {
            now.timeIntervalSince($0.value.fetchedAt) < Self.feedCacheLifetime(firstPage: $0.key.hasPrefix("|"))
        }
        if let cached = feedCache[key] {
            do { return try await cached.task.value } catch { feedCache[key] = nil; throw error }
        }
        let task = Task { try await self.fetchForYouFeed(cursor: cursor) }
        feedCache[key] = (now, task)
        do { return try await task.value } catch { feedCache[key] = nil; throw error }
    }

    private func fetchForYouFeed(cursor: String?) async throws -> JSONValue {
        var query: [URLQueryItem] = []
        if let cursor { query.append(.init(name: "cursor", value: cursor)) }
        let feed = try await apiRequest("GET", "/api/feed/for-you/", query: query, authenticated: hasBearerSession)
        if feed["error"]?.bool == true { throw APIError.http(status: 500, message: nil) }
        return feed
    }

    static func page(from feed: JSONValue, kind: ContentKind?) -> SourcePage {
        let rawRows = feed.first("results", "items")?.array ?? []
        let entries = rawRows.filter { row in
            let post = row["post"] ?? row
            return post["placeholder"]?.bool != true && post.object != nil
        }
        let posts = entries.map { $0["post"] ?? $0 }
        let items = entries.compactMap { row -> FeedItem? in
            if row["post"] != nil { return Self.item(entry: row) }
            return Self.item(row)
        }.filter { kind == nil || $0.kind == kind }
        let next = Self.extractCursor(from: feed)
        return SourcePage(items: items, nextCursor: next, hasMore: next != nil,
                          oldestDate: posts.compactMap { $0.first("published_date", "created_at", "published")?.date }.min())
    }

    static func articleFeedPage(from feed: JSONValue) -> SourcePage {
        let rawRows = feed.first("results", "items")?.array ?? []
        let items = rawRows.compactMap { row -> FeedItem? in
            if row["post"] != nil { return Self.item(entry: row) }
            if row["article"]?.object != nil { return Self.item(row) }
            return Self.articleItem(row) ?? Self.item(row)
        }
        let next = Self.extractCursor(from: feed)
        return SourcePage(items: items, nextCursor: next, hasMore: next != nil,
                          oldestDate: items.map(\.publishedAt).min())
    }

    /// `GET /api/posts/{id}/thread/?sort=top`
    public func thread(for item: FeedItem) async throws -> PostThread {
        let id = Self.postIDString(from: item)
        let data = try await apiRequest("GET", "/api/posts/\(id.urlPathEscaped)/thread/",
                                        query: [.init(name: "sort", value: "top")],
                                        authenticated: hasBearerSession)
        let threadObj = data["thread"] ?? data
        let post = (threadObj["post"] ?? data["post"]).flatMap { Self.item($0) } ?? item
        let repliesNode = threadObj["replies"] ?? data["replies"]
        let ancestors = Self.ancestors(threadObj["ancestors"] ?? data["ancestors"])
        let ancestorsTruncated = (threadObj["ancestors_truncated"] ?? data["ancestors_truncated"])?.bool ?? false
        let continuation = ((threadObj["continuation"] ?? data["continuation"])?.array ?? []).compactMap { Self.item($0) }
        return PostThread(post: post, replies: Self.replies(repliesNode, fallbackNext: threadObj["next"] ?? data["next"]),
                          ancestors: ancestors, ancestorsTruncated: ancestorsTruncated, continuation: continuation)
    }

    static func ancestors(_ j: JSONValue?) -> [ThreadAncestor] {
        (j?.array ?? []).enumerated().compactMap { index, row in
            if row["placeholder"]?.bool == true {
                return .unavailable(id: row["id"]?.text ?? "placeholder-\(index)")
            }
            if let item = Self.item(row) {
                return .post(item)
            }
            return nil
        }
    }

    /// `GET /api/posts/{id}/replies/?sort=top&cursor=...`
    public func moreReplies(for item: FeedItem, cursor: String) async throws -> CommentPage {
        try await replyPage(postID: Self.postIDString(from: item), cursor: cursor)
    }

    public func commentReplies(of comment: Comment, on post: FeedItem, cursor: String?) async throws -> CommentPage {
        try await replyPage(postID: comment.key.id, cursor: cursor)
    }

    private func replyPage(postID: String, cursor: String?) async throws -> CommentPage {
        var query = [URLQueryItem(name: "sort", value: "top")]
        if let cursor { query.append(.init(name: "cursor", value: cursor)) }
        let json = try await apiRequest("GET", "/api/posts/\(postID.urlPathEscaped)/replies/",
                                        query: query, authenticated: hasBearerSession)
        let page = json["page"] ?? json
        let rows = (page.first("results", "items")?.array ?? []).map { $0["item"] ?? $0 }
        return CommentPage(comments: rows.compactMap(Self.comment), nextCursor: Self.extractCursor(from: page))
    }

    /// `GET /api/articles/{id}/`
    public func article(for item: FeedItem) async throws -> ArticleDetail {
        let articleID = Self.articleIDString(from: item)
        let data = try await apiRequest("GET", "/api/articles/\(articleID.urlPathEscaped)/",
                                        authenticated: hasBearerSession)
        let articleObj = data["article"] ?? data
        guard articleObj.object != nil else { throw APIError.decoding("article") }
        var fresh = item
        if let title = articleObj["title"]?.text { fresh.title = title }
        if let banner = articleObj.first("banner", "cover")?.text.flatMap(Self.absolute) { fresh.coverURL = banner }
        if let minutes = articleObj.first("read_time", "read_minutes")?.int { fresh.readMinutes = minutes }
        if let url = articleObj["url"]?.url ?? articleObj["path"]?.text.flatMap(Self.absolute) { fresh.webURL = url }

        let thread = data["thread"]?["thread"] ?? data["thread"]
        let postID = articleObj["post"]?["id"]?.text
            ?? articleObj["post_id"]?.text
            ?? thread?["post"]?["id"]?.text
            ?? item.key.id
        let embedded = thread.map { Self.replies($0["replies"], fallbackNext: data["thread"]?["next"]) }
        return ArticleDetail(item: fresh, html: articleObj["content"]?.string ?? articleObj["body_html"]?.string ?? "",
                             embeddedComments: embedded, commentsRef: postID)
    }

    public func articleComments(_ detail: ArticleDetail, cursor: String?) async throws -> CommentPage {
        if cursor == nil, let embedded = detail.embeddedComments { return embedded }
        return try await replyPage(postID: detail.commentsRef, cursor: cursor)
    }

    static func replies(_ j: JSONValue?, fallbackNext: JSONValue?) -> CommentPage {
        if let directArray = j?.array {
            return CommentPage(comments: directArray.map { $0["item"] ?? $0 }.compactMap(comment),
                               nextCursor: fallbackNext?.text.flatMap(Self.normalizeCursor))
        }
        let rows = j?.first("results", "items")?.array ?? []
        let next = j.flatMap(Self.extractCursor) ?? fallbackNext?.text.flatMap(Self.normalizeCursor)
        return CommentPage(comments: rows.map { $0["item"] ?? $0 }.compactMap(comment), nextCursor: next)
    }

    // MARK: - Mapping (internal for tests)

    static func extractCursor(from page: JSONValue) -> String? {
        if let explicit = page["next_cursor"]?.text { return normalizeCursor(explicit) }
        if let next = page["next"]?.text { return normalizeCursor(next) }
        return nil
    }

    static func normalizeCursor(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") || trimmed.contains("cursor="),
           let components = URLComponents(string: trimmed),
           let cursor = components.queryItems?.first(where: { $0.name == "cursor" })?.value,
           !cursor.isEmpty {
            return cursor
        }
        return trimmed
    }

    static func postIDString(from item: FeedItem) -> String {
        if !item.key.id.isEmpty, item.key.id.allSatisfy(\.isNumber) { return item.key.id }
        let ref = item.detailRef.split(separator: "?", maxSplits: 1).first.map(String.init) ?? item.detailRef
        if let range = ref.range(of: #"/post/(\d+)"#, options: .regularExpression) {
            let match = String(ref[range])
            if let id = match.split(separator: "/").last { return String(id) }
        }
        return item.key.id
    }

    static func articleIDString(from item: FeedItem) -> String {
        let ref = item.detailRef.split(separator: "?", maxSplits: 1).first.map(String.init) ?? item.detailRef
        let trimmed = ref.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !trimmed.isEmpty, trimmed.allSatisfy(\.isNumber) { return trimmed }
        if let dash = trimmed.lastIndex(of: "-") {
            let suffix = trimmed[trimmed.index(after: dash)...]
            if !suffix.isEmpty, suffix.allSatisfy(\.isNumber) { return String(suffix) }
        }
        return item.key.id
    }

    static func absolute(_ path: String?) -> URL? {
        guard let path = path?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else { return nil }
        if path.hasPrefix("http://") || path.hasPrefix("https://") {
            if let direct = URL(string: path) { return direct }
            if let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) {
                return URL(string: encoded)
            }
            return nil
        }
        let normalized = path.hasPrefix("/") ? path : "/" + path
        if let direct = URL(string: base.absoluteString + normalized) { return direct }
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        let parts = normalized.split(separator: "?", maxSplits: 1).map(String.init)
        components?.path = parts[0].removingPercentEncoding ?? parts[0]
        if parts.count == 2 { components?.query = parts[1] }
        return components?.url
    }

    static func author(_ j: JSONValue?) -> Author {
        let first = j?["first_name"]?.text ?? ""
        let last = j?["last_name"]?.text ?? ""
        let composed = [first, last].filter { !$0.isEmpty }.joined(separator: " ")
        return Author(id: j?["id"]?.text, username: j?["username"]?.text ?? "?",
                      name: j?["name"]?.text ?? composed, avatarURL: absolute(j?["avatar"]?.text))
    }

    static func images(_ j: JSONValue?) -> [MediaImage] {
        (j?.array ?? []).compactMap { e in
            guard let url = absolute(e["url"]?.text) else { return nil }
            return MediaImage(url: url, width: e["width"]?.int, height: e["height"]?.int, alt: e["alt"]?.text,
                              kind: .image, thumbURL: absolute(e["small"]?["url"]?.text ?? e["thumb_url"]?.text))
        }
    }

    static func item(entry: JSONValue) -> FeedItem? {
        guard let post = entry["post"], var item = item(post) else { return nil }
        if let by = entry["reposted_by"], by.object != nil {
            item.repostedBy = author(by)
            item.repostedAt = entry["reposted_date"]?.date
        }
        return item
    }

    static func quote(_ q: JSONValue?) -> QuotedPost? {
        guard let q, q.object != nil, q["placeholder"]?.bool != true, let id = q["id"]?.text else { return nil }
        let authorObj = author(q["author"])
        let path = q["path"]?.text ?? "/@\(authorObj.username)/post/\(id)"
        guard let url = absolute(path) else { return nil }
        let article = q["article"].flatMap { $0.object != nil ? $0 : nil }
        return QuotedPost(key: ItemKey(site: .makalam, id: id), author: authorObj,
                          text: article?["excerpt"]?.string ?? q["content"]?.string ?? "", title: article?["title"]?.text,
                          images: images(q["images"]), publishedAt: q.first("published_date", "created_at")?.date,
                          webURL: article.flatMap { absolute($0["path"]?.text) } ?? url,
                          detailRef: article?["path"]?.text ?? path, isArticle: article != nil)
    }

    static func poll(_ p: JSONValue?) -> Poll? {
        guard let p, let options = p["options"]?.array, !options.isEmpty else { return nil }
        let mapped = options.compactMap { o -> Poll.Option? in
            guard let id = o["id"]?.text else { return nil }
            return Poll.Option(id: id, text: o["text"]?.text ?? "", votes: o.first("votes", "votes_count")?.int,
                               percent: o["percent"].flatMap { $0.isNull ? nil : $0.string.flatMap(Double.init) },
                               isWinner: o["is_winner"]?.bool ?? false)
        }
        return Poll(options: mapped, totalVotes: p["total_votes"]?.int, endsAt: p["ends_at"]?.date,
                    isEnded: p["is_ended"]?.bool ?? false, resultsVisible: p["results_visible"]?.bool ?? true,
                    myChoice: p["choice"]?.text).withPercentages()
    }

    static func link(_ l: JSONValue?) -> LinkPreview? {
        guard let l, let url = l["url"]?.url else { return nil }
        return LinkPreview(url: url, domain: l["domain"]?.text ?? url.host, title: l["title"]?.text,
                           imageURL: absolute(l["image"]?.text))
    }

    static func match(_ m: JSONValue?) -> MatchCard? {
        guard let m, let home = m["home"]?["name"]?.text, let away = m["away"]?["name"]?.text else { return nil }
        let live = m["is_live"]?.bool ?? false
        let label = live ? m["minute_label"]?.text : (m["status"]?.text == "finished" || m["status"]?.text == "ft"
                                                        ? nil : m["local_time_at"]?.text)
        return MatchCard(competition: m["competition"]?["name"]?.text, home: home, away: away,
                         homeLogo: absolute(m["home"]?["logo"]?.text), awayLogo: absolute(m["away"]?["logo"]?.text),
                         statusLabel: label, isLive: live, homeScore: m["home_score"]?.int, awayScore: m["away_score"]?.int)
    }

    static func item(_ post: JSONValue) -> FeedItem? {
        guard let id = post["id"]?.text,
              let date = post.first("published_date", "created_at", "published")?.date else { return nil }
        let authorObj = author(post["author"])
        let path = post["path"]?.text ?? "/@\(authorObj.username)/post/\(id)"
        guard let url = absolute(path) else { return nil }
        let article = post["article"]
        if let article, article.object != nil {
            let articlePath = article["path"]?.text ?? article["id"]?.text.map { "/article-\($0)/" } ?? path
            if let articleURL = absolute(articlePath) {
                var item = FeedItem(
                    key: ItemKey(site: .makalam, id: id), kind: .article, author: authorObj, publishedAt: date,
                    text: article["excerpt"]?.string ?? "", title: article["title"]?.text,
                    coverURL: absolute(article.first("cover", "banner")?.text),
                    likeCount: post["like_count"]?.int, replyCount: post["reply_count"]?.int,
                    readMinutes: article.first("read_minutes", "read_time")?.int,
                    webURL: articleURL, detailRef: articlePath)
                item.likedByMe = post["is_liked"]?.bool
                item.repostedByMe = post["is_reposted"]?.bool
                item.repostCount = post["repost_count"]?.int
                item.savedByMe = post.first("is_saved", "saved")?.bool
                item.canEdit = post["can_edit"]?.bool
                item.canDelete = post["can_delete"]?.bool
                return item
            }
        }
        var item = FeedItem(
            key: ItemKey(site: .makalam, id: id), kind: .pikir, author: authorObj, publishedAt: date,
            text: post["content"]?.string ?? "", images: images(post["images"]),
            likeCount: post["like_count"]?.int, replyCount: post["reply_count"]?.int,
            webURL: url, detailRef: path, isReply: !(post["parent"]?.isNull ?? true))
        item.quote = quote(post["quote"])
        item.poll = poll(post["poll"])
        item.likedByMe = post["is_liked"]?.bool
        item.repostedByMe = post["is_reposted"]?.bool
        item.repostCount = post["repost_count"]?.int
        item.savedByMe = post.first("is_saved", "saved")?.bool
        item.canEdit = post["can_edit"]?.bool
        item.canDelete = post["can_delete"]?.bool
        if post["link_card_off"]?.bool != true { item.link = link(post["link_preview"] ?? post["link_card"]) }
        item.match = match(post["match"])
        return item
    }

    static func comment(_ post: JSONValue) -> Comment? {
        guard let id = post["id"]?.text else { return nil }
        let authorObj = author(post["author"])
        let path = post["path"]?.text ?? "/@\(authorObj.username)/post/\(id)"
        return Comment(key: ItemKey(site: .makalam, id: id), author: authorObj,
                       text: post["content"]?.string ?? "",
                       createdAt: post.first("published_date", "created_at")?.date,
                       likeCount: post["like_count"]?.int,
                       likedByMe: post["is_liked"]?.bool,
                       repostCount: post["repost_count"]?.int,
                       repostedByMe: post["is_reposted"]?.bool,
                       replyCount: post["reply_count"]?.int, images: images(post["images"]),
                       replyToUsername: post["reply_to"]?["username"]?.text,
                       canEdit: post["can_edit"]?.bool, canDelete: post["can_delete"]?.bool,
                       detailRef: path, webURL: absolute(path))
    }

    // MARK: - Session (Bearer token via `/api/authentication/*`)

    private var sessionChecked = false

    private var hasBearerSession: Bool {
        session.account != nil && !(session.accessToken ?? "").isEmpty
    }

    /// Returns the stored account after verifying the Bearer token via `GET /api/authentication/session/`.
    /// Drops the stored session on 401 or unauthenticated response; preserves it on offline/network errors.
    public func restoredAccount() async -> Account? {
        guard session.account != nil else { return nil }
        guard !(session.accessToken ?? "").isEmpty else {
            // Legacy cookie-only session cannot authenticate against Bearer `/api/*` routes.
            clearLocalSession()
            return nil
        }
        if !sessionChecked {
            do {
                if let account = try await currentAccount() {
                    session.account = account
                    persist()
                } else {
                    clearLocalSession()
                }
                sessionChecked = true
            } catch APIError.signInRequired {
                clearLocalSession()
                sessionChecked = true
            } catch {
                // Keep stored account on transient network / 5xx errors; next launch retries.
            }
        }
        return session.account
    }

    public func refreshAccount() async throws -> Account? {
        guard hasBearerSession else { return nil }
        do {
            if let account = try await currentAccount() {
                session.account = account
                sessionChecked = true
                persist()
                return account
            }
            clearLocalSession()
            sessionChecked = true
            return nil
        } catch APIError.signInRequired {
            clearLocalSession()
            sessionChecked = true
            return nil
        }
    }

    /// `POST /api/authentication/login/` with `X-Auth-Mode: token` and `X-Device-Name`,
    /// body `{ username, password, remember_me: true }` -> `{ token, user? }`.
    public func signIn(identifier: String, password: String) async throws -> Account {
        clearLocalSession()
        let body: JSONValue = .object([
            "username": .string(identifier),
            "password": .string(password),
            "remember_me": .bool(true),
        ])
        let json = try await apiRequest(
            "POST", "/api/authentication/login/",
            body: body,
            authenticated: false,
            extraHeaders: [
                "X-Auth-Mode": "token",
                "X-Device-Name": deviceName,
            ])
        guard let token = json["token"]?.text, !token.isEmpty else {
            throw APIError.decoding("token")
        }
        session.accessToken = token
        let account: Account
        if let parsed = Self.account(from: json) {
            account = parsed
        } else if let fetched = try await currentAccount() {
            account = fetched
        } else {
            clearLocalSession()
            throw APIError.http(status: 401, message: L10n.t("login.failed"))
        }
        session.account = account
        sessionChecked = true
        persist()
        return account
    }

    private func currentAccount() async throws -> Account? {
        let json = try await apiRequest("GET", "/api/authentication/session/", authenticated: true)
        if json["authenticated"]?.bool == false { return nil }
        return Self.account(from: json)
    }

    static func account(from json: JSONValue) -> Account? {
        let user = json["user"]?.object != nil ? json["user"]!
            : (json["account"]?.object != nil ? json["account"]!
               : (json["me"]?.object != nil ? json["me"]! : json))
        guard let username = user["username"]?.text else { return nil }
        let first = user["first_name"]?.text ?? ""
        let last = user["last_name"]?.text ?? ""
        let composed = [first, last].filter { !$0.isEmpty }.joined(separator: " ")
        return Account(
            site: .makalam,
            userID: user["id"]?.text ?? username,
            username: username,
            name: user["name"]?.text ?? composed,
            avatarURL: absolute(user["avatar"]?.text))
    }

    /// `POST /api/authentication/logout/`
    public func signOut() async {
        if hasBearerSession {
            _ = try? await apiRequest("POST", "/api/authentication/logout/", authenticated: true)
        }
        clearLocalSession()
    }

    private func clearLocalSession() {
        http.clearCookies()
        session = StoredSession()
        sessionChecked = false
        feedCache.removeAll()
        vault.clear()
    }

    private func persist() {
        vault.save(session)
    }

    // MARK: - Publishing & Replies (`/api/posts/`, `/api/images/`)

    public func publish(_ draft: PikirDraft) async throws -> PublishOutcome {
        guard hasBearerSession else { throw APIError.signInRequired }
        let json = try await createPost(text: draft.text, photos: draft.photos, parent: nil, key: draft.idempotencyKey)
        if let post = json["posts"]?[0] ?? (json["post"] ?? (json["id"] != nil ? json : nil)),
           let item = Self.item(post) {
            return .published(item)
        }
        return .publishedWithoutItem
    }

    public func reply(_ draft: ReplyDraft) async throws -> Comment? {
        guard hasBearerSession else { throw APIError.signInRequired }
        guard draft.target.site == .makalam else { throw APIError.notSupported("error.wrongsite") }
        let parent = draft.target.comment?.key.id ?? draft.target.threadPostID ?? Self.postIDString(from: draft.target.post)
        let json = try await createPost(text: draft.text, photos: draft.photos, parent: parent, key: draft.idempotencyKey)
        let post = json["posts"]?[0] ?? (json["post"] ?? (json["id"] != nil ? json : nil))
        return post.flatMap { Self.comment($0) }
    }

    /// Payload for `POST /api/posts/` (idempotency key travels in `Idempotency-Key` header).
    static func apiCreateBody(text: String, imageIDs: [JSONValue], parent: String?) -> JSONValue {
        .object([
            "parent": parent.map { id in Int(id).map { .number(Double($0)) } ?? .string(id) } ?? .null,
            "posts": .array([.object([
                "content": .string(text.trimmingCharacters(in: .whitespacesAndNewlines)),
                "images": .array(imageIDs.map { .object(["image": $0, "alt": .string("")]) }),
                "link_card_off": .bool(false),
                "link_preview_off": .bool(false),
            ])]),
        ])
    }

    private func createPost(text: String, photos: [Data], parent: String?, key: UUID) async throws -> JSONValue {
        var imageIDs: [JSONValue] = []
        for (index, photo) in photos.enumerated() {
            imageIDs.append(try await uploadPhoto(photo, name: "photo-\(index + 1).jpg"))
        }
        let body = Self.apiCreateBody(text: text, imageIDs: imageIDs, parent: parent)
        let idempotency = key.uuidString.lowercased()
        for attempt in 1...3 {
            let result = try await sendAPIRequest(
                "POST", "/api/posts/", body: body, authenticated: true,
                extraHeaders: ["Idempotency-Key": idempotency])
            switch result.status {
            case 200, 201:
                return (try? JSONValue(data: result.data)) ?? .null
            case 409 where attempt < 3:
                try await Task.sleep(nanoseconds: 2_000_000_000)
            case 401:
                throw APIError.signInRequired
            default:
                throw APIError.http(status: result.status, message: Self.detail(result.data))
            }
        }
        throw APIError.uncertain
    }

    /// `POST /api/images/` (multipart field `upload` -> `{ id }`, retries on 503).
    private func uploadPhoto(_ jpeg: Data, name: String) async throws -> JSONValue {
        guard hasBearerSession else { throw APIError.signInRequired }
        for attempt in 1...5 {
            var form = MultipartForm()
            form.file("upload", filename: name, mime: "image/jpeg", data: jpeg)
            let (type, body) = form.finish()
            var r = try makeAPIRequest("POST", "/api/images/", authenticated: true)
            r.setValue(type, forHTTPHeaderField: "Content-Type")
            r.httpBody = body
            let result = try await http.send(r)
            if (200..<300).contains(result.status), let id = (try? JSONValue(data: result.data))?["id"] {
                return id
            }
            if result.status == 401 { throw APIError.signInRequired }
            if result.status != 503 || attempt == 5 {
                throw APIError.http(status: result.status, message: Self.detail(result.data))
            }
            let delaySeconds = Double(result.headers["retry-after"] ?? "") ?? 1.5
            try await Task.sleep(nanoseconds: UInt64(max(0.5, min(delaySeconds, 10)) * 1_000_000_000))
        }
        throw APIError.uncertain
    }

    public func findPublished(_ draft: PikirDraft, since: Date) async throws -> FeedItem? {
        guard let username = session.account?.username else { return nil }
        let page = try await profileItems(username: username, tab: .posts, cursor: nil)
        let wanted = normalizedPostText(draft.text)
        return page.items.first {
            $0.publishedAt >= since.addingTimeInterval(-120) && normalizedPostText($0.text) == wanted
        }
    }

    // MARK: - Chats & Realtime (`/api/chat/*`, `/api/realtime/token/`)

    /// `GET /api/chat/conversations/?folder=primary|requests&cursor=...`
    public func conversations(cursor: String?) async throws -> ConversationPage {
        guard hasBearerSession else { throw APIError.signInRequired }
        var primaryQuery = [URLQueryItem(name: "folder", value: "primary")]
        if let cursor { primaryQuery.append(.init(name: "cursor", value: cursor)) }
        let query = primaryQuery
        async let primary = apiRequest("GET", "/api/chat/conversations/", query: query, authenticated: true)
        async let requests = cursor == nil
            ? try? apiRequest("GET", "/api/chat/conversations/",
                              query: [.init(name: "folder", value: "requests")], authenticated: true)
            : nil
        let json = try await primary
        var list = json.listItems.compactMap { Self.conversation($0) }
        if let requests = await requests {
            list += requests.listItems.compactMap { Self.conversation($0, isRequest: true) }
        }
        return ConversationPage(conversations: list, nextCursor: Self.extractCursor(from: json))
    }

    static func conversation(_ j: JSONValue, isRequest: Bool = false) -> Conversation? {
        guard let id = j["id"]?.text else { return nil }
        let peer = j["peer"].flatMap { $0.object != nil ? author($0) : nil }
        let last = j["last_message"]
        let lastText: String? = last.flatMap { m in
            if let text = m["text"]?.string, !text.isEmpty { return text }
            switch m["kind"]?.text {
            case "image", "images": return L10n.t("chat.attachment.photo")
            case "video": return L10n.t("chat.attachment.video")
            case "voice", "audio": return L10n.t("chat.attachment.voice")
            case "post": return L10n.t("chat.attachment.post")
            case .some(let kind) where kind != "text": return "[\(kind)]"
            default: return nil
            }
        }
        let unread = j["unread_count"]?.int ?? j["unread"]?.int
        return Conversation(
            key: ConversationKey(site: .makalam, id: id), title: peer?.displayName ?? j["title"]?.text ?? "?", peer: peer,
            lastMessageText: lastText,
            lastMessageAt: last?["created"]?.date ?? j["updated"]?.date,
            lastMessageIsMine: last?["mine"]?.bool,
            unreadCount: unread, hasUnread: j["has_unread"]?.bool ?? unread.map { $0 > 0 },
            isRequest: isRequest || j["folder"]?.text == "requests")
    }

    /// `GET /api/chat/conversations/{id}/messages/?before=...` + `GET /api/chat/conversations/{id}/` (first page)
    public func messages(in conversation: ConversationKey, olderThan cursor: String?) async throws -> MessagePage {
        guard hasBearerSession else { throw APIError.signInRequired }
        var items = [URLQueryItem(name: "limit", value: "50")]
        if let cursor { items.append(.init(name: "before", value: cursor)) }
        let query = items
        let basePath = "/api/chat/conversations/\(conversation.id.urlPathEscaped)"
        async let page = apiRequest("GET", basePath + "/messages/", query: query, authenticated: true)
        async let detail = cursor == nil ? try? apiRequest("GET", basePath + "/", authenticated: true) : nil
        let json = try await page
        let peerRead = await detail.flatMap { ($0["conversation"] ?? $0)["peer_read_seq"]?.int }
        let messages = json.listItems.compactMap { Self.message($0, in: conversation) }
            .map { message in message.readByPeer(peerRead.map { (message.seq ?? .max) <= $0 } ?? false) }
            .sorted { ($0.seq ?? 0) < ($1.seq ?? 0) }
        let hasMoreBefore = json["has_more_before"]?.bool ?? (Self.extractCursor(from: json) != nil)
        let older = hasMoreBefore ? (messages.first?.seq.map(String.init) ?? Self.extractCursor(from: json)) : nil
        return MessagePage(messages: messages, olderCursor: older)
    }

    static func message(_ j: JSONValue, in conversation: ConversationKey) -> ChatMessage? {
        let seq = j["seq"]?.int
        guard let id = j["id"]?.text ?? seq.map({ "seq:\($0)" }) else { return nil }
        let kind = j["kind"]?.text ?? "text"
        let deleted = j["deleted"]?.bool == true || kind == "deleted" || (j["deleted_at"].map { !$0.isNull } ?? false)
        let attachments: [MediaImage] = deleted ? [] : (j["attachments"]?.array ?? []).compactMap { a in
            guard let url = absolute(a["url"]?.text) else { return nil }
            let k = a["kind"]?.text ?? kind
            var media = MediaImage(url: url, width: a["width"]?.int, height: a["height"]?.int,
                                   kind: k == "video" ? .video : (k == "voice" || k == "audio" ? .audio : .image),
                                   thumbURL: absolute(a["thumb_url"]?.text))
            media.durationMs = a["duration_ms"]?.int ?? j["voice_duration_ms"]?.int
            return media
        }
        var text = j["text"]?.string ?? ""
        if text.isEmpty && attachments.isEmpty && !deleted && kind != "text" { text = "[\(kind)]" }
        let reply = j["reply_to"].flatMap { r -> ReplyPreview? in
            guard r.object != nil else { return nil }
            let body = r["text"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? (r["kind"]?.text == "video" ? "🎬" : "📷")
            return ReplyPreview(senderName: (r["user"] ?? r["author"]).map { author($0).displayName }, text: body)
        }
        let user = j["user"] ?? j["author"]
        var message = ChatMessage(
            id: id, conversation: conversation, text: deleted ? L10n.t("chat.deleted") : text,
            createdAt: j["created"]?.date, isMine: j["mine"]?.bool ?? false,
            senderName: user.map { author($0).displayName }, seq: seq, clientID: j["client_id"]?.text,
            attachments: attachments, replyTo: reply,
            reactions: Reaction.grouped(j["reactions"]?.array ?? [], me: nil),
            isDeleted: deleted, senderUsername: user?["username"]?.text)
        if !deleted {
            message.linkCards = (j["link_cards"]?.array ?? []).compactMap { link($0) }
            message.sharedPost = quote(j["post"])
            if message.sharedPost != nil && message.text == "[post]" { message.text = "" }
        }
        return message
    }

    /// `POST /api/chat/conversations/{id}/messages/`
    public func send(_ text: String, to conversation: ConversationKey, clientID: String) async throws -> ChatMessage {
        guard conversation.site == .makalam else { throw APIError.notSupported("error.wrongsite") }
        let body = Self.chatMessageBody(text: text, clientID: clientID, attachmentIDs: [], replyToSeq: nil)
        let json = try await apiRequest("POST", "/api/chat/conversations/\(conversation.id.urlPathEscaped)/messages/",
                                        body: body, authenticated: true)
        guard var message = Self.message(json, in: conversation) else { throw APIError.decoding("message") }
        message.isMine = true
        message.clientID = message.clientID ?? clientID
        message.delivery = .sent
        return message
    }

    /// Uploads each photo to `POST /api/chat/media/`, then sends message to `POST /api/chat/conversations/{id}/messages/`.
    public func send(_ outgoing: OutgoingMessage, to conversation: ConversationKey, clientID: String) async throws -> ChatMessage {
        guard conversation.site == .makalam else { throw APIError.notSupported("error.wrongsite") }
        guard outgoing.videos.isEmpty else { throw APIError.notSupported("chat.videos.unsupported") }
        var ids: [JSONValue] = []
        for (index, photo) in outgoing.photos.enumerated() {
            ids.append(try await uploadChatPhoto(photo, name: "photo-\(index + 1).jpg", to: conversation))
        }
        let body = Self.chatMessageBody(text: outgoing.text, clientID: clientID, attachmentIDs: ids, replyToSeq: outgoing.replyTo?.seq)
        let json = try await apiRequest("POST", "/api/chat/conversations/\(conversation.id.urlPathEscaped)/messages/",
                                        body: body, authenticated: true)
        guard var message = Self.message(json, in: conversation) else { throw APIError.decoding("message") }
        message.isMine = true
        message.clientID = message.clientID ?? clientID
        message.delivery = .sent
        return message
    }

    static func chatMessageBody(text: String, clientID: String, attachmentIDs: [JSONValue], replyToSeq: Int?) -> JSONValue {
        .object([
            "client_id": .string(clientID),
            "kind": .string(attachmentIDs.isEmpty ? "text" : "images"),
            "text": .string(text),
            "reply_to_seq": replyToSeq.map { .number(Double($0)) } ?? .null,
            "attachment_ids": .array(attachmentIDs),
            "post_id": .null,
        ])
    }

    /// `POST /api/chat/media/` (multipart `file`, `kind=image`, `conversation_id`).
    private func uploadChatPhoto(_ jpeg: Data, name: String, to conversation: ConversationKey) async throws -> JSONValue {
        guard hasBearerSession else { throw APIError.signInRequired }
        var form = MultipartForm()
        form.file("file", filename: name, mime: "image/jpeg", data: jpeg)
        form.field("kind", "image")
        form.field("conversation_id", conversation.id)
        let (type, body) = form.finish()
        var r = try makeAPIRequest("POST", "/api/chat/media/", authenticated: true)
        r.setValue(type, forHTTPHeaderField: "Content-Type")
        r.httpBody = body
        let result = try await http.send(r)
        if result.status == 401 { throw APIError.signInRequired }
        let json = try Self.json(result)
        guard let id = json["id"] ?? json["attachment_id"] else { throw APIError.decoding("chat media") }
        return id
    }

    /// `DELETE /api/chat/conversations/{id}/messages/{seq}/`
    public func deleteMessage(_ message: ChatMessage) async throws {
        guard message.conversation.site == .makalam, let seq = message.seq else {
            throw APIError.notSupported("chat.action.unsupported")
        }
        _ = try await apiRequest("DELETE", "/api/chat/conversations/\(message.conversation.id.urlPathEscaped)/messages/\(seq)/",
                                 authenticated: true)
    }

    /// `POST /api/chat/conversations/{id}/messages/{seq}/unsend/`
    public func unsendMessage(_ message: ChatMessage) async throws {
        guard message.conversation.site == .makalam, let seq = message.seq else {
            throw APIError.notSupported("chat.action.unsupported")
        }
        _ = try await apiRequest("POST", "/api/chat/conversations/\(message.conversation.id.urlPathEscaped)/messages/\(seq)/unsend/",
                                 authenticated: true)
    }

    /// `PATCH /api/chat/conversations/{id}/messages/{seq}/` `{ text }`
    public func editMessage(_ message: ChatMessage, text: String) async throws -> ChatMessage? {
        guard message.conversation.site == .makalam, let seq = message.seq else {
            throw APIError.notSupported("chat.action.unsupported")
        }
        let json = try await apiRequest("PATCH", "/api/chat/conversations/\(message.conversation.id.urlPathEscaped)/messages/\(seq)/",
                                        body: .object(["text": .string(text)]), authenticated: true)
        return Self.message(json, in: message.conversation)
    }

    /// `POST /api/chat/conversations/{id}/messages/{seq}/reactions/` `{ emoji, on }`
    public func react(to message: ChatMessage, emoji: String, on: Bool) async throws -> [Reaction]? {
        guard message.conversation.site == .makalam, let seq = message.seq else {
            throw APIError.notSupported("chat.action.unsupported")
        }
        let json = try await apiRequest("POST", "/api/chat/conversations/\(message.conversation.id.urlPathEscaped)/messages/\(seq)/reactions/",
                                        body: .object(["emoji": .string(emoji), "on": .bool(on)]),
                                        authenticated: true)
        return json["reactions"]?.array.map { Reaction.grouped($0, me: nil) }
    }

    /// `POST /api/realtime/token/` + `POST /api/chat/conversations/{id}/typing-token/`
    public func typingCredentials(for conversation: ConversationKey) async throws -> TypingCredentials {
        guard hasBearerSession else { throw APIError.signInRequired }
        async let connection = apiRequest("POST", "/api/realtime/token/",
                                          body: .object(["server_subs": .bool(true)]), authenticated: true)
        async let typing = apiRequest("POST", "/api/chat/conversations/\(conversation.id.urlPathEscaped)/typing-token/",
                                      authenticated: true)
        let token = try await connection
        let channel = try await typing
        guard let connectionToken = token["token"]?.text, let user = Self.jwtSubject(connectionToken),
              let channelName = channel["channel"]?.text, let channelToken = channel["token"]?.text else {
            throw APIError.decoding("typing token")
        }
        return TypingCredentials(connectionToken: connectionToken, channel: channelName, channelToken: channelToken,
                                 myUserID: String(user))
    }

    static func jwtSubject(_ token: String) -> Int? {
        guard let sub = JWT.claims(token)?["sub"]?.int, sub > 0 else { return nil }
        return sub
    }

    /// `POST /api/chat/conversations/{id}/read/` `{ seq }`
    public func markRead(_ conversation: ConversationKey, upTo message: ChatMessage?) async {
        guard hasBearerSession, let seq = message?.seq else { return }
        _ = try? await apiRequest("POST", "/api/chat/conversations/\(conversation.id.urlPathEscaped)/read/",
                                  body: .object(["seq": .number(Double(seq))]), authenticated: true)
    }

    /// `POST /api/chat/conversations/{id}/accept/` or `/decline/`
    public func answerRequest(_ conversation: ConversationKey, accept: Bool) async throws {
        _ = try await apiRequest("POST", "/api/chat/conversations/\(conversation.id.urlPathEscaped)/\(accept ? "accept" : "decline")/",
                                 authenticated: true)
    }

    /// `GET /api/chat/people/?q=...`
    public func chatPeople(_ query: String) async throws -> [Author] {
        let json = try await apiRequest("GET", "/api/chat/people/",
                                        query: [.init(name: "q", value: query)], authenticated: true)
        return json.listItems.map { Self.author($0) }
    }

    /// Existing conversation (`message_conversation_id`) or `POST /api/chat/conversations/` `{ username }`.
    public func startConversation(with profile: Profile) async throws -> Conversation {
        let peer = Author(id: profile.userID, username: profile.username, name: profile.name, avatarURL: profile.avatarURL)
        if let id = profile.conversationID {
            return Conversation(key: ConversationKey(site: .makalam, id: id), title: profile.displayName, peer: peer,
                                lastMessageText: nil, lastMessageAt: nil)
        }
        let json = try await apiRequest("POST", "/api/chat/conversations/",
                                        body: .object(["username": .string(profile.username)]), authenticated: true)
        guard var conversation = Self.conversation(json["conversation"] ?? json) else {
            throw APIError.decoding("conversation")
        }
        if conversation.peer == nil { conversation.peer = peer; conversation.title = profile.displayName }
        return conversation
    }

    // MARK: - Social Actions (`/api/posts/{id}/*`, `/api/profiles/{username}/follow/`)

    /// `POST /api/posts/{id}/like/` `{ is_liked }` -> `{ is_liked, like_count }`.
    public func setLike(_ item: FeedItem, on: Bool) async throws -> PostState? {
        let id = Self.postIDString(from: item)
        let body = try await apiRequest("POST", "/api/posts/\(id.urlPathEscaped)/like/",
                                        body: .object(["is_liked": .bool(on)]), authenticated: true)
        return PostState(liked: body["is_liked"]?.bool ?? on, likeCount: body["like_count"]?.int)
    }

    /// `POST /api/posts/{commentId}/like/` `{ is_liked }` -> `{ is_liked, like_count }`.
    public func setCommentLike(_ comment: Comment, on post: FeedItem, on: Bool) async throws -> CommentLikeState {
        let body = try await apiRequest("POST", "/api/posts/\(comment.key.id.urlPathEscaped)/like/",
                                        body: .object(["is_liked": .bool(on)]), authenticated: true)
        return CommentLikeState(liked: body["is_liked"]?.bool ?? on, likeCount: body["like_count"]?.int)
    }

    /// `DELETE /api/posts/{commentId}/`
    public func deleteComment(_ comment: Comment, on post: FeedItem) async throws {
        _ = try await apiRequest("DELETE", "/api/posts/\(comment.key.id.urlPathEscaped)/", authenticated: true)
    }

    /// `POST /api/posts/{id}/repost/` `{ is_reposted }` -> `{ is_reposted, repost_count }`.
    public func setRepost(_ item: FeedItem, on: Bool) async throws -> PostState? {
        let id = Self.postIDString(from: item)
        let body = try await apiRequest("POST", "/api/posts/\(id.urlPathEscaped)/repost/",
                                        body: .object(["is_reposted": .bool(on)]), authenticated: true)
        return PostState(reposted: body["is_reposted"]?.bool ?? on, repostCount: body["repost_count"]?.int)
    }

    /// `POST /api/posts/{id}/save/` `{ saved }` -> `{ saved }`.
    public func setSaved(_ item: FeedItem, on: Bool) async throws -> PostState? {
        let id = Self.postIDString(from: item)
        let body = try await apiRequest("POST", "/api/posts/\(id.urlPathEscaped)/save/",
                                        body: .object(["saved": .bool(on)]), authenticated: true)
        return PostState(saved: body["saved"]?.bool ?? on)
    }

    /// `GET /api/posts/saved/?cursor=...`
    public func savedPosts(cursor: String?) async throws -> SourcePage {
        guard hasBearerSession else { throw APIError.signInRequired }
        var query: [URLQueryItem] = []
        if let cursor { query.append(.init(name: "cursor", value: cursor)) }
        let json = try await apiRequest("GET", "/api/posts/saved/", query: query, authenticated: true)
        return Self.page(from: json, kind: nil)
    }

    public func savedItems(kind: ContentKind, cursor: String?) async throws -> SourcePage {
        let page = try await savedPosts(cursor: cursor)
        return SourcePage(items: page.items.filter { $0.kind == kind },
                          nextCursor: page.nextCursor, hasMore: page.hasMore, oldestDate: page.oldestDate)
    }

    /// `POST /api/posts/{id}/poll/vote/` `{ option }` -> `{ poll }`.
    public func vote(_ item: FeedItem, option: String) async throws -> Poll? {
        let id = Self.postIDString(from: item)
        let optValue: JSONValue = Int(option).map { .number(Double($0)) } ?? .string(option)
        let body = try await apiRequest("POST", "/api/posts/\(id.urlPathEscaped)/poll/vote/",
                                        body: .object(["option": optValue]), authenticated: true)
        return Self.poll(body["poll"] ?? body)
    }

    /// `DELETE /api/posts/{id}/`
    public func deletePost(_ item: FeedItem) async throws {
        let id = Self.postIDString(from: item)
        _ = try await apiRequest("DELETE", "/api/posts/\(id.urlPathEscaped)/", authenticated: true)
    }

    /// `PATCH /api/posts/{id}/` `{ content, image_alts, link_card_off, link_preview_off }`
    public func editPost(_ item: FeedItem, text: String) async throws -> FeedItem? {
        let id = Self.postIDString(from: item)
        let payload: JSONValue = .object([
            "content": .string(text.trimmingCharacters(in: .whitespacesAndNewlines)),
            "image_alts": .array(item.images.map { .string($0.alt ?? "") }),
            "link_card_off": .bool(item.link == nil),
            "link_preview_off": .bool(item.link == nil),
        ])
        let body = try await apiRequest("PATCH", "/api/posts/\(id.urlPathEscaped)/",
                                        body: payload, authenticated: true)
        guard var updated = Self.item(body["post"] ?? body) else { return nil }
        updated.repostedBy = item.repostedBy
        return updated
    }

    /// `POST /api/profiles/{username}/follow/` `{ follow_state }`
    public func setFollow(_ profile: Profile, on: Bool) async throws -> FollowState {
        let targetState = on ? "following" : "none"
        let json = try await apiRequest("POST", "/api/profiles/\(profile.username.urlPathEscaped)/follow/",
                                        body: .object(["follow_state": .string(targetState)]),
                                        authenticated: true)
        if let state = (json["follow_state"] ?? json["state"])?.text, let known = FollowState(rawValue: state) {
            return known
        }
        return on ? (profile.isPrivate ? .requested : .following) : .none
    }

    // MARK: - Search & Tags (`/api/search/*`, `/api/social/tags/*`)

    /// `GET /api/search/{posts|articles|people}/?q=...&cursor=...`
    public func search(_ query: String, scope: SearchScope, cursor: String?) async throws -> SearchPage {
        let path: String
        switch scope {
        case .posts: path = "/api/search/posts/"
        case .articles: path = "/api/search/articles/"
        case .people: path = "/api/search/people/"
        }
        var params = [URLQueryItem(name: "q", value: query)]
        if let cursor { params.append(.init(name: "cursor", value: cursor)) }
        let json = try await apiRequest("GET", path, query: params, authenticated: hasBearerSession)
        return Self.searchPage(json["page"] ?? json, scope: scope)
    }

    static func searchPage(_ page: JSONValue, scope: SearchScope) -> SearchPage {
        let rows = page.first("results", "items")?.array ?? []
        let next = Self.extractCursor(from: page)
        switch scope {
        case .people: return SearchPage(people: rows.map { author($0) }, nextCursor: next)
        case .posts: return SearchPage(items: rows.compactMap { item($0["post"] ?? $0) }, nextCursor: next)
        case .articles: return SearchPage(items: rows.compactMap(articleItem), nextCursor: next)
        }
    }

    static func articleItem(_ a: JSONValue) -> FeedItem? {
        if a["post"] != nil || a["content"] != nil { return item(a["post"] ?? a) }
        guard let id = a["id"]?.text, let path = a["path"]?.text, let url = absolute(path) else { return nil }
        return FeedItem(key: ItemKey(site: .makalam, id: id), kind: .article, author: author(a["author"]),
                        publishedAt: a.first("published_date", "published", "created", "created_at")?.date ?? Date(timeIntervalSince1970: 1),
                        text: a["excerpt"]?.string ?? "", title: a["title"]?.text,
                        coverURL: absolute(a.first("banner", "cover")?.text), likeCount: a["like_count"]?.int,
                        readMinutes: a.first("read_time", "read_minutes")?.int, webURL: url, detailRef: path)
    }

    /// `GET /api/social/tags/{tag}/posts/?sort=latest&cursor=...`
    public func tagPage(_ tag: String, cursor: String?) async throws -> SourcePage {
        let slug = String(tag.drop { $0 == "#" }).trimmingCharacters(in: CharacterSet(charactersIn: ".,!?:;"))
        var params = [URLQueryItem(name: "sort", value: "latest")]
        if let cursor { params.append(.init(name: "cursor", value: cursor)) }
        let list: JSONValue
        do {
            let json = try await apiRequest("GET", "/api/social/tags/\(slug.urlPathEscaped)/posts/",
                                            query: params, authenticated: hasBearerSession)
            list = json["page"] ?? json
        } catch APIError.http(status: 404, _) {
            return SourcePage(items: [], nextCursor: nil, hasMore: false)
        }
        let rows = list.first("results", "items")?.array ?? []
        let items = rows.compactMap { row -> FeedItem? in
            if row["post"] != nil { return Self.item(entry: row) }
            return row["title"] != nil && row["content"] == nil ? Self.articleItem(row) : Self.item(row)
        }
        let next = Self.extractCursor(from: list)
        return SourcePage(items: items, nextCursor: next, hasMore: next != nil, oldestDate: items.map(\.publishedAt).min())
    }

    // MARK: - Profiles (`/api/profiles/*`)

    /// `GET /api/profiles/{username}/` + first page of `GET /api/profiles/{username}/posts/`.
    public func profile(username: String) async throws -> Profile {
        let data = try await apiRequest("GET", "/api/profiles/\(username.urlPathEscaped)/",
                                        authenticated: hasBearerSession)
        guard var profile = Self.profile(data) else { throw APIError.decoding("profile") }
        if profile.canViewContent && profile.firstPage == nil {
            profile.firstPage = try? await profileItems(username: profile.username, tab: .posts, cursor: nil)
        }
        return profile
    }

    static func profile(_ data: JSONValue) -> Profile? {
        let p = data["profile"]?.object != nil ? data["profile"]! : data
        guard let username = p["username"]?.text else { return nil }
        let privacy = data["privacy"] ?? p["privacy"]
        let first = p["first_name"]?.text ?? ""
        let last = p["last_name"]?.text ?? ""
        let name = p["name"]?.text ?? [first, last].filter { !$0.isEmpty }.joined(separator: " ")
        let canView = privacy?["can_view_content"]?.bool ?? p["can_view_content"]?.bool ?? true
        return Profile(
            site: .makalam, userID: p["id"]?.text, username: username, name: name, avatarURL: absolute(p["avatar"]?.text),
            bio: p["biography"]?.text ?? p["bio"]?.text, subtitle: p["profession"]?.text,
            followers: p["followers_count"]?.int, following: p["following_count"]?.int,
            posts: p["ideas_count"]?.int ?? p["posts_count"]?.int, articles: p["articles_count"]?.int,
            isPrivate: p["is_private"]?.bool ?? false, canViewContent: canView,
            conversationID: (privacy?["message_conversation_id"] ?? p["message_conversation_id"])?.text,
            canMessage: privacy?["can_message"]?.bool ?? p["can_message"]?.bool ?? false,
            tabs: [.posts, .replies, .reposts], webURL: absolute("/@\(username)/") ?? base,
            firstPage: canView ? data["posts"].map { page(from: $0, kind: nil) } : nil)
            .with(follow: FollowState(rawValue: (privacy?["follow_state"] ?? p["follow_state"])?.text ?? "")
                  ?? p["is_following"]?.bool.map { $0 ? .following : FollowState.none })
    }

    /// `GET /api/profiles/{username}/{posts|replies|reposts}/?cursor=...`
    /// or `GET /api/articles/posts/?author={username}&cursor=...` for articles.
    public func profileItems(username: String, tab: ProfileTab, cursor: String?) async throws -> SourcePage {
        var query: [URLQueryItem] = []
        if let cursor { query.append(.init(name: "cursor", value: cursor)) }
        if tab == .articles {
            query.append(.init(name: "author", value: username))
            let json = try await apiRequest("GET", "/api/articles/posts/", query: query, authenticated: hasBearerSession)
            return Self.articleFeedPage(from: json)
        }
        let segment: String
        switch tab {
        case .posts: segment = "posts"
        case .replies: segment = "replies"
        case .reposts: segment = "reposts"
        case .articles: segment = "posts"
        }
        let json = try await apiRequest("GET", "/api/profiles/\(username.urlPathEscaped)/\(segment)/",
                                        query: query, authenticated: hasBearerSession)
        return Self.page(from: json, kind: nil)
    }

    // MARK: - Notifications (`/api/notifications/*`)

    /// Fetches notification unread count, chat unread count, and latest notifications in parallel.
    public func activity() async throws -> ActivitySummary {
        guard hasBearerSession else { throw APIError.signInRequired }
        async let notifUnread = apiRequest("GET", "/api/notifications/inbox/unread/", authenticated: true)
        async let chatUnread = try? apiRequest("GET", "/api/chat/unread/", authenticated: true)
        async let firstPage = try? notificationPage(cursor: nil)
        let n = try await notifUnread
        let c = await chatUnread
        let recent = await firstPage?.items ?? []
        return ActivitySummary(
            site: .makalam,
            unreadNotifications: n.first("unread", "unread_count", "count", "total")?.int,
            unreadChats: c?.first("unread", "unread_count", "count", "total", "conversations")?.int,
            recent: recent)
    }

    /// `GET /api/notifications/inbox/?filter=all&cursor=...`
    public func notificationPage(cursor: String?) async throws -> NotificationPage {
        guard hasBearerSession else { throw APIError.signInRequired }
        var query = [URLQueryItem(name: "filter", value: "all")]
        if let cursor { query.append(.init(name: "cursor", value: cursor)) }
        let json = try await apiRequest("GET", "/api/notifications/inbox/", query: query, authenticated: true)
        return Self.notificationPage(json["page"] ?? json)
    }

    static func notificationPage(_ page: JSONValue) -> NotificationPage {
        let rows = page.first("results", "items")?.array ?? []
        return NotificationPage(items: rows.compactMap(notification), nextCursor: Self.extractCursor(from: page))
    }

    static func notification(_ n: JSONValue) -> SiteNotification? {
        guard let rawID = n["id"]?.text, let type = n["type"]?.text else { return nil }
        let actors = (n["actors"]?.array ?? []).map { author($0) }
        let target = n["target"]
        let kind = target?["kind"]?.text
        let category = NotificationCategory(type)
        let url: URL?
        if kind == "broadcast" {
            url = target?["url"]?.url ?? absolute(target?["url"]?.text)
        } else if category == .follow, let actor = actors.first {
            url = absolute("/@\(actor.username)/")
        } else {
            url = absolute(target?["path"]?.text)
        }
        let text = kind == "article" || kind == "broadcast" ? target?["title"]?.text
            : (target?["content"]?.string ?? target?["text"]?.string ?? target?["title"]?.text)
        return SiteNotification(
            site: .makalam, id: (type == "announcement" ? "b" : "n") + rawID, type: type,
            actor: actors.first?.displayName, actorCount: max(1, n["actor_count"]?.int ?? actors.count),
            text: text, createdAt: n.first("latest_at", "created")?.date,
            isRead: n["read_at"].map { !$0.isNull } ?? false, webURL: url,
            actorUsername: actors.first?.username, actorAvatarURL: actors.first?.avatarURL)
    }

    /// `POST /api/notifications/broadcasts/{id}/read/` or `POST /api/notifications/inbox/{id}/read/`
    public func markNotificationRead(_ notification: SiteNotification) async {
        guard hasBearerSession else { return }
        let rawID = String(notification.id.dropFirst())
        let path = notification.id.hasPrefix("b")
            ? "/api/notifications/broadcasts/\(rawID.urlPathEscaped)/read/"
            : "/api/notifications/inbox/\(rawID.urlPathEscaped)/read/"
        _ = try? await apiRequest("POST", path, authenticated: true)
    }

    /// `POST /api/notifications/inbox/read-all/`
    public func markAllNotificationsRead(upTo latest: SiteNotification?) async {
        guard hasBearerSession else { return }
        let body: JSONValue? = latest?.createdAt.map {
            .object(["until": .string(ISO8601DateFormatter().string(from: $0))])
        }
        _ = try? await apiRequest("POST", "/api/notifications/inbox/read-all/", body: body, authenticated: true)
    }

    // MARK: - Transport

    private func makeAPIRequest(_ method: String, _ path: String, query: [URLQueryItem] = [],
                                body: JSONValue? = nil, authenticated: Bool,
                                extraHeaders: [String: String] = [:]) throws -> URLRequest {
        let normalizedPath = path.hasPrefix("/") ? path : "/" + path
        guard var components = URLComponents(string: Self.base.absoluteString + normalizedPath) else {
            throw APIError.decoding("url")
        }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw APIError.decoding("url") }
        var r = URLRequest.json(method, url, body: body)
        r.setValue(deviceID, forHTTPHeaderField: "X-Device-Id")
        registration?.apply(to: &r)
        if authenticated {
            guard let token = session.accessToken, !token.isEmpty else { throw APIError.signInRequired }
            r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        for (name, value) in extraHeaders {
            r.setValue(value, forHTTPHeaderField: name)
        }
        return r
    }

    private func sendAPIRequest(_ method: String, _ path: String, query: [URLQueryItem] = [],
                                body: JSONValue? = nil, authenticated: Bool,
                                extraHeaders: [String: String] = [:]) async throws -> HTTPResult {
        let r = try makeAPIRequest(method, path, query: query, body: body,
                                   authenticated: authenticated, extraHeaders: extraHeaders)
        return try await http.send(r)
    }

    private func apiRequest(_ method: String, _ path: String, query: [URLQueryItem] = [],
                            body: JSONValue? = nil, authenticated: Bool,
                            extraHeaders: [String: String] = [:]) async throws -> JSONValue {
        let result = try await sendAPIRequest(method, path, query: query, body: body,
                                              authenticated: authenticated, extraHeaders: extraHeaders)
        if result.status == 401 { throw APIError.signInRequired }
        if result.status == 204 || (result.status >= 200 && result.status < 300 && result.data.isEmpty) {
            return .null
        }
        return try Self.json(result)
    }

    static func json(_ result: HTTPResult) throws -> JSONValue {
        guard (200..<300).contains(result.status) else {
            throw APIError.http(status: result.status, message: detail(result.data))
        }
        do { return try JSONValue(data: result.data) } catch { throw APIError.decoding("json") }
    }

    static func detail(_ data: Data) -> String? {
        guard let json = try? JSONValue(data: data) else { return nil }
        return json["detail"]?.text ?? json["message"]?.text ?? json["error"]?.text
    }
}
