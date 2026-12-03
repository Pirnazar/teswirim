import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Client for the JSON REST API at api.teswirler.com (NestJS; envelope `{"data": ...}`).
///
/// Confirmed operations (see README for evidence):
///  - public: `GET /pikirler?sort=latest&cursor=`, `GET /blogs?sort=latest&cursor=`, `GET /pikirler/{id}`,
///    `GET /pikirler/{id}/comments`, `GET /blogs/{slug}`, `GET /blogs/{id}/comments` — live requests;
///  - auth & chats: `POST /auth/login`, `POST /auth/refresh`, `GET /auth/me`, `GET /conversations`,
///    `POST /conversations/{id}/messages` — used by the working Teswirler Telegram bot;
///  - `POST /pikirler`, `POST /uploads?folder=teswirs`, `GET /conversations/{id}/messages` — taken from the
///    site's own web client.
public actor TeswirlerClient: SiteClient {
    public nonisolated let site: Site = .teswirler
    public nonisolated let capabilities: SiteCapabilities = {
        var caps = SiteCapabilities(
            login: .available,
            googleLogin: .unavailable("caps.teswirler.google"),
            publish: .available,
            photos: .available,
            chats: .available,
            textLimit: nil,
            maxImages: 4,
            maxImageBytes: 5 * 1024 * 1024,
            lostResponseCheck: "caps.teswirler.lostcheck")
        // Comment form of the site: one optional image, `parentCommentId` for answers to a comment.
        caps.replies = .available
        caps.replyImages = 1
        // Chat composer of the site: one photo (≤ 5 MB) or video (≤ 20 MB) per message, `parentMessageId`.
        caps.chatPhotos = true
        caps.chatVideos = true
        caps.chatReplies = true
        caps.chatMaxPhotos = 1
        caps.chatMaxVideoBytes = 20 * 1024 * 1024
        // Chat actions of the site: delete own message, the six quick reactions (MESSAGE_REACTIONS).
        // There is no "typing…" on Teswirler.
        caps.chatDelete = true
        caps.chatReactions = ["👍", "❤️", "😂", "😮", "😢", "🙏"]
        // Post and profile actions of the site's web client (likes, saves, poll vote, delete, follow, search).
        // Teswirler has no reposts, and pikirler cannot be edited (only blogs have updateBlog).
        caps.likes = true
        caps.bookmarks = true
        caps.pollVoting = true
        caps.deletePosts = true
        caps.follow = true
        caps.search = true
        caps.chatPeopleSearch = true
        return caps
    }()

    static let api = URL(string: "https://api.teswirler.com")!
    static let web = URL(string: "https://teswirler.com")!
    static let pageSize = 20
    /// The API answers 50 posts as fast as 20 (measured), so the merged feed asks for more per round trip.
    static let feedPageSize = 40

    private let http: SiteHTTP
    /// The one refresh in progress: every request that finds the token expired waits for it (see `refresh`).
    private var refreshTask: Task<Void, Error>?
    private let vault: SessionVault
    private var session: StoredSession

    public init(vault: SessionVault, http: SiteHTTP = SiteHTTP()) {
        self.vault = vault
        self.http = http
        let stored = vault.load() ?? StoredSession()
        self.session = stored
        if let cookies = stored.cookies { http.importCookies(cookies) }
    }

    // MARK: - Public reading

    public func pikirPage(cursor: String?) async throws -> SourcePage {
        let data = try await getPublic(path: "/pikirler", query: Self.feedQuery(cursor))
        let raw = data["items"]?.array ?? []
        let items = raw.compactMap(Self.pikir)
        let next = data["nextCursor"]?.text
        return SourcePage(items: items, nextCursor: next, hasMore: data["hasMore"]?.bool ?? (next != nil),
                          oldestDate: raw.compactMap { $0["createdAt"]?.date }.min())
    }

    public func articlePage(cursor: String?) async throws -> SourcePage {
        let data = try await getPublic(path: "/blogs", query: Self.feedQuery(cursor))
        let raw = data["items"]?.array ?? []
        let items = raw.compactMap(Self.blog)
        let next = data["nextCursor"]?.text
        return SourcePage(items: items, nextCursor: next, hasMore: data["hasMore"]?.bool ?? (next != nil),
                          oldestDate: raw.compactMap { $0["publishedAt"]?.date }.min())
    }

    /// Post and its first replies are requested at the same time (two independent calls).
    public func thread(for item: FeedItem) async throws -> PostThread {
        async let detail = getPublic(path: "/pikirler/\(item.detailRef.urlPathEscaped)", query: [])
        async let replies = comments(path: "/pikirler/\(item.detailRef.urlPathEscaped)/comments", cursor: nil)
        let post = Self.pikir(try await detail) ?? item
        return PostThread(post: post, replies: try await replies)
    }

    public func moreReplies(for item: FeedItem, cursor: String) async throws -> CommentPage {
        try await comments(path: "/pikirler/\(item.detailRef.urlPathEscaped)/comments", cursor: cursor)
    }

    /// The article (by slug) and its first comments (by id, already known from the feed) load in parallel.
    public func article(for item: FeedItem) async throws -> ArticleDetail {
        async let body = getPublic(path: "/blogs/\(item.detailRef.urlPathEscaped)", query: [])
        async let firstComments = try? comments(path: "/blogs/\(item.key.id.urlPathEscaped)/comments", cursor: nil)
        let data = try await body
        let fresh = Self.blog(data) ?? item
        let id = data["id"]?.text ?? item.key.id
        let embedded = id == item.key.id ? await firstComments : nil
        return ArticleDetail(item: fresh, html: data["body"]?.string ?? "", embeddedComments: embedded, commentsRef: id)
    }

    public func articleComments(_ detail: ArticleDetail, cursor: String?) async throws -> CommentPage {
        if cursor == nil, let embedded = detail.embeddedComments { return embedded }
        return try await comments(path: "/blogs/\(detail.commentsRef.urlPathEscaped)/comments", cursor: cursor)
    }

    private func comments(path: String, cursor: String?) async throws -> CommentPage {
        let skip = Int(cursor ?? "0") ?? 0
        let take = 20
        let data = try await getData(path: path, query: [.init(name: "skip", value: String(skip)), .init(name: "take", value: String(take))], auth: false)
        let rows = data.listItems
        let comments = rows.compactMap { Self.comment($0) }
        let more = data["hasMore"]?.bool ?? (rows.count >= take)
        return CommentPage(comments: comments, nextCursor: more ? String(skip + rows.count) : nil)
    }

    static func feedQuery(_ cursor: String?) -> [URLQueryItem] {
        var q = [URLQueryItem(name: "take", value: String(feedPageSize)), URLQueryItem(name: "sort", value: "latest")]
        if let cursor { q.append(URLQueryItem(name: "cursor", value: cursor)) }
        return q
    }

    // MARK: - Mapping (internal for tests)

    static func author(_ j: JSONValue?) -> Author {
        Author(id: j?["id"]?.text, username: j?["username"]?.text ?? "?", name: j?["name"]?.text ?? "",
               avatarURL: j?["avatar"]?.url)
    }

    /// `images: [{url, type: IMAGE|VIDEO}]`; videos are mp4 files on the same storage.
    static func images(_ j: JSONValue?) -> [MediaImage] {
        (j?.array ?? []).compactMap { entry in
            if let s = entry.url { return MediaImage(url: s, kind: mediaKind(nil, url: s)) }
            guard let url = entry["url"]?.url else { return nil }
            return MediaImage(url: url, width: entry["width"]?.int, height: entry["height"]?.int, alt: entry["alt"]?.text,
                              kind: mediaKind(entry["type"]?.text, url: url))
        }
    }

    static func mediaKind(_ type: String?, url: URL) -> MediaKind {
        if let type { return type.uppercased() == "VIDEO" ? .video : .image }
        return ["mp4", "mov", "m4v", "webm"].contains(url.pathExtension.lowercased()) ? .video : .image
    }

    /// `poll: {id, totalVotes, myVoteOptionId, options: [{id, text, votesCount}]}`.
    static func poll(_ j: JSONValue?) -> Poll? {
        guard let j, let options = j["options"]?.array, !options.isEmpty else { return nil }
        let mapped = options.compactMap { o -> Poll.Option? in
            guard let id = o["id"]?.text else { return nil }
            return Poll.Option(id: id, text: o["text"]?.text ?? "", votes: o.first("votesCount", "votes")?.int)
        }
        let poll = Poll(options: mapped, totalVotes: j["totalVotes"]?.int, endsAt: j.first("endsAt", "expiresAt")?.date,
                        isEnded: j["isEnded"]?.bool ?? false, myChoice: j["myVoteOptionId"]?.text)
        return poll.withPercentages()
    }

    static func pikir(_ j: JSONValue) -> FeedItem? {
        guard let id = j["id"]?.text, let date = j["createdAt"]?.date else { return nil }
        var item = FeedItem(
            key: ItemKey(site: .teswirler, id: id), kind: .pikir, author: author(j["author"]), publishedAt: date,
            text: j["content"]?.string ?? "", images: images(j["images"]),
            likeCount: j["likesCount"]?.int, replyCount: j.first("commentsCount", "repliesCount")?.int,
            webURL: web.appendingPathComponent("pikirler").appendingPathComponent(id), detailRef: id)
        item.poll = poll(j["poll"])
        item.likedByMe = j["isLikedByMe"]?.bool
        item.savedByMe = j["isSavedByMe"]?.bool
        return item
    }

    static func blog(_ j: JSONValue) -> FeedItem? {
        guard let id = j["id"]?.text, let slug = j["slug"]?.text,
              let date = j.first("publishedAt", "createdAt")?.date else { return nil }
        var item = FeedItem(
            key: ItemKey(site: .teswirler, id: id), kind: .article, author: author(j["author"]), publishedAt: date,
            text: j["excerpt"]?.string ?? "", title: j["title"]?.text, coverURL: j["coverImage"]?.url,
            likeCount: j["likesCount"]?.int, replyCount: j["commentsCount"]?.int, readMinutes: j["readingTimeMinutes"]?.int,
            webURL: web.appendingPathComponent(slug), detailRef: slug)
        item.likedByMe = j["isLikedByMe"]?.bool
        item.savedByMe = j["isSavedByMe"]?.bool
        return item
    }

    static func comment(_ j: JSONValue) -> Comment? {
        guard let id = j["id"]?.text else { return nil }
        var images = Self.images(j["images"])
        if let url = j["image"]?.url ?? j["image"]?["url"]?.url { images.append(MediaImage(url: url, kind: mediaKind(nil, url: url))) }
        return Comment(key: ItemKey(site: .teswirler, id: id), author: author(j["author"]), text: j["content"]?.string ?? "",
                       createdAt: j["createdAt"]?.date, likeCount: j["likesCount"]?.int, replyCount: j["repliesCount"]?.int,
                       images: images)
    }

    // MARK: - Post and profile actions (the site's web API module)

    private func collection(_ item: FeedItem) -> String { item.kind == .article ? "blogs" : "pikirler" }

    private func toggle(_ path: String, on: Bool) async throws -> JSONValue {
        guard session.account != nil else { throw APIError.signInRequired }
        let url = URL(string: Self.api.absoluteString + path)!
        if on { return try await sendAuthorized(.json("POST", url, body: .object([:]))) }
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        return try await sendAuthorized(request)
    }

    /// `POST|DELETE /pikirler/{id}/like` (or `/blogs/{id}/like`).
    public func setLike(_ item: FeedItem, on: Bool) async throws -> PostState? {
        let data = try await toggle("/\(collection(item))/\(item.key.id.urlPathEscaped)/like", on: on)
        return PostState(liked: data.first("isLiked", "liked", "isLikedByMe")?.bool ?? on,
                         likeCount: data.first("likesCount", "likeCount", "count")?.int)
    }

    /// `POST|DELETE /pikirler/{id}/save` (or `/blogs/{id}/save`).
    public func setSaved(_ item: FeedItem, on: Bool) async throws -> PostState? {
        let data = try await toggle("/\(collection(item))/\(item.key.id.urlPathEscaped)/save", on: on)
        return PostState(saved: data.first("isSaved", "saved", "isSavedByMe")?.bool ?? on)
    }

    /// `POST /pikirler/{id}/poll/vote {optionId}`.
    public func vote(_ item: FeedItem, option: String) async throws -> Poll? {
        guard session.account != nil else { throw APIError.signInRequired }
        let url = Self.api.appendingPathComponent("pikirler").appendingPathComponent(item.key.id)
            .appendingPathComponent("poll").appendingPathComponent("vote")
        let data = try await sendAuthorized(.json("POST", url, body: .object(["optionId": .string(option)])))
        return Self.poll(data["poll"] ?? data)
    }

    /// `DELETE /pikirler/{id}` (or `/blogs/{id}`).
    public func deletePost(_ item: FeedItem) async throws {
        _ = try await toggle("/\(collection(item))/\(item.key.id.urlPathEscaped)", on: false)
    }

    /// `POST|DELETE /users/{username}/follow` (the site's followUser is called with the username).
    public func setFollow(_ profile: Profile, on: Bool) async throws -> FollowState {
        _ = try await toggle("/users/\(profile.username.urlPathEscaped)/follow", on: on)
        return on ? .following : .none
    }

    /// `/search/users|pikirler|blogs?q&skip&take` → `{items, hasMore}`.
    public func search(_ query: String, scope: SearchScope, cursor: String?) async throws -> SearchPage {
        let skip = Int(cursor ?? "0") ?? 0
        let path = scope == .people ? "/search/users" : (scope == .posts ? "/search/pikirler" : "/search/blogs")
        let data = try await getPublic(path: path, query: [.init(name: "q", value: query), .init(name: "skip", value: String(skip)),
                                                          .init(name: "take", value: String(Self.pageSize))])
        let rows = data.listItems
        let next = (data["hasMore"]?.bool ?? (rows.count >= Self.pageSize)) ? String(skip + rows.count) : nil
        switch scope {
        case .people: return SearchPage(people: rows.map { Self.author($0) }, nextCursor: next)
        case .posts: return SearchPage(items: rows.compactMap(Self.pikir), nextCursor: next)
        case .articles: return SearchPage(items: rows.compactMap(Self.blog), nextCursor: next)
        }
    }

    /// `GET /pikirler?hashtag={tag}&sort=latest&cursor` (the hashtag page of the site).
    public func tagPage(_ tag: String, cursor: String?) async throws -> SourcePage {
        var query = Self.feedQuery(cursor)
        query.append(.init(name: "hashtag", value: Hashtag.slug(tag)))
        let data = try await getPublic(path: "/pikirler", query: query)
        let items = (data["items"]?.array ?? data.listItems).compactMap(Self.pikir)
        let next = data["nextCursor"]?.text
        return SourcePage(items: items, nextCursor: next, hasMore: next != nil, oldestDate: items.map(\.publishedAt).min())
    }

    public func chatPeople(_ query: String) async throws -> [Author] {
        try await search(query, scope: .people, cursor: nil).people
    }

    /// Public data, with my token when signed in (so `isLikedByMe` / `isSavedByMe` are mine); falls back to an
    /// anonymous request when the session cannot be used.
    private func getPublic(path: String, query: [URLQueryItem]) async throws -> JSONValue {
        if session.accessToken != nil, let data = try? await getData(path: path, query: query, auth: true) { return data }
        return try await getData(path: path, query: query, auth: false)
    }

    // MARK: - Profiles

    /// `GET /users/{username}` (public). Only public fields are mapped: the response also carries e-mail and
    /// birthday, which the app never reads or shows.
    /// Profile and its first posts page load in parallel.
    public func profile(username: String) async throws -> Profile {
        async let user = getData(path: "/users/\(username.urlPathEscaped)", query: [], auth: session.accessToken != nil)
        async let posts = try? profileItems(username: username, tab: .posts, cursor: nil)
        guard var profile = Self.profile(try await user) else { throw APIError.decoding("users") }
        profile.firstPage = await posts
        return profile
    }

    static func profile(_ j: JSONValue) -> Profile? {
        guard let username = j["username"]?.text else { return nil }
        return Profile(
            site: .teswirler, userID: j["id"]?.text, username: username, name: j["name"]?.text ?? "",
            avatarURL: j["avatar"]?.url, coverURL: j["coverImage"]?.url, bio: j.first("bio", "about")?.text,
            subtitle: j["address"]?.text, followers: j["followersCount"]?.int, following: j["followingCount"]?.int,
            posts: j.first("teswirsCount", "postsCount")?.int, articles: j["blogsCount"]?.int, badge: j["badge"]?["name"]?.text,
            tabs: [.posts, .articles], webURL: URL(string: web.absoluteString + "/@" + username.urlPathEscaped) ?? web)
            .with(follow: j["isFollowedByMe"]?.bool.map { $0 ? .following : FollowState.none })
    }

    /// `GET /pikirler/user/{u}` and `/blogs/user/{u}`: `{items, hasMore}`, paged with `skip` (checked live).
    public func profileItems(username: String, tab: ProfileTab, cursor: String?) async throws -> SourcePage {
        let skip = Int(cursor ?? "0") ?? 0
        let path = tab == .articles ? "/blogs/user/" : "/pikirler/user/"
        let data = try await getData(path: path + username.urlPathEscaped,
                                     query: [.init(name: "take", value: String(Self.pageSize)), .init(name: "skip", value: String(skip))],
                                     auth: session.accessToken != nil)
        let rows = data.listItems
        let items = rows.compactMap(tab == .articles ? Self.blog : Self.pikir)
        let more = data["hasMore"]?.bool ?? (rows.count >= Self.pageSize)
        return SourcePage(items: items, nextCursor: more ? String(skip + rows.count) : nil, hasMore: more,
                          oldestDate: items.map(\.publishedAt).min())
    }

    /// `POST /conversations/with/{userId}`, the call behind "Hat ýaz" on the site (found in its web client).
    public func startConversation(with profile: Profile) async throws -> Conversation {
        guard let userID = profile.userID else { throw APIError.decoding("user id") }
        let url = Self.api.appendingPathComponent("conversations").appendingPathComponent("with").appendingPathComponent(userID)
        let data = try await sendAuthorized(.json("POST", url, body: .object([:])))
        guard var conversation = Self.conversation(data, me: session.account?.userID) else { throw APIError.decoding("conversation") }
        if conversation.peer == nil {
            conversation.peer = Author(id: userID, username: profile.username, name: profile.name, avatarURL: profile.avatarURL)
            conversation.title = profile.displayName
        }
        return conversation
    }

    // MARK: - Session

    public func restoredAccount() async -> Account? { session.account }

    public func signIn(identifier: String, password: String) async throws -> Account {
        http.clearCookies()
        session = StoredSession()
        try await authenticate("/auth/login", body: .object(["identifier": .string(identifier), "password": .string(password)]))
        let me = try await getData(path: "/auth/me", query: [], auth: true)
        guard let id = me["id"]?.text else { throw APIError.decoding("auth/me") }
        let account = Account(site: .teswirler, userID: id, username: me["username"]?.text ?? identifier,
                              name: me["name"]?.text ?? "", avatarURL: me["avatar"]?.url)
        session.account = account
        persist()
        return account
    }

    public func signOut() async {
        if session.accessToken != nil {
            var r = URLRequest.json("POST", Self.api.appendingPathComponent("auth/logout"), body: .object([:]))
            r.setValue("cookie", forHTTPHeaderField: "X-Auth-Transport")
            r.setValue(Self.web.absoluteString, forHTTPHeaderField: "Origin")
            _ = try? await http.send(r)
        }
        http.clearCookies()
        session = StoredSession()
        vault.clear()
    }

    private func authenticate(_ path: String, body: JSONValue) async throws {
        var r = URLRequest.json("POST", Self.api.appendingPathComponent(String(path.dropFirst())), body: body)
        // Same transport as the site and the bot: refresh token in an httpOnly cookie, access token in JSON.
        r.setValue("cookie", forHTTPHeaderField: "X-Auth-Transport")
        r.setValue(Self.web.absoluteString, forHTTPHeaderField: "Origin")
        let result = try await http.send(r)
        guard (200..<300).contains(result.status) else {
            // Teswirler rejects invalid sessions with a JSON 401. A gateway block can also return 401 or 403.
            if path == "/auth/refresh", result.status == 401,
               (try? JSONValue(data: result.data))?["statusCode"]?.int == 401 {
                http.clearCookies()
                session = StoredSession()
                vault.clear()
                throw APIError.signInRequired
            }
            throw APIError.http(status: result.status, message: Self.serverMessage(result.data))
        }
        let json = try JSONValue(data: result.data)
        guard let token = json["data"]?["token"]?["accessToken"]?.text else { throw APIError.decoding("token") }
        session.accessToken = token
        if let refresh = json["data"]?["token"]?["refreshToken"]?.text { session.refreshToken = refresh }
        persist()
    }

    /// Refresh tokens are single-use on the server: when several requests found the access token expired at
    /// once, each used to call `/auth/refresh`; the first one rotated the token, the others came with the old one,
    /// got 401 and wiped the session ("signed out by itself"). Now there is only ever one refresh in flight and
    /// everyone waits for it.
    private func refresh() async throws {
        if let running = refreshTask { return try await running.value }
        let body: JSONValue = session.refreshToken.map { .object(["refreshToken": .string($0)]) } ?? .object([:])
        let task = Task { try await self.authenticate("/auth/refresh", body: body) }
        refreshTask = task
        defer { refreshTask = nil }
        try await task.value
    }

    /// Access tokens are JWTs; refreshing a minute before `exp` avoids a burst of 401s in the first place.
    static let refreshMargin: TimeInterval = 60

    private func persist() {
        session.cookies = http.exportCookies()
        vault.save(session)
    }

    // MARK: - Writing

    public func publish(_ draft: PikirDraft) async throws -> PublishOutcome {
        guard session.account != nil else { throw APIError.signInRequired }
        var urls: [JSONValue] = []
        for (index, photo) in draft.photos.enumerated() {
            urls.append(.string(try await upload(photo, name: "photo-\(index + 1).jpg")))
        }
        let body: JSONValue = .object([
            "content": .string(draft.text),
            "images": .array(urls),
            "poll": .null,
            "mentionedUserIds": .array([]),
        ])
        let data = try await sendAuthorized(.json("POST", Self.api.appendingPathComponent("pikirler"), body: body))
        if let item = Self.pikir(data) { return .published(item) }
        return .publishedWithoutItem
    }

    private func upload(_ jpeg: Data, name: String) async throws -> String {
        try await upload(.jpeg(jpeg), name: name, folder: "teswirs")
    }

    /// `POST /uploads?folder={teswirs|chat}` (multipart `file`) → `{url}`, as the site's `uploadFile`.
    private func upload(_ file: OutgoingFile, name: String, folder: String) async throws -> String {
        var form = MultipartForm()
        form.file("file", filename: name, mime: file.mimeType, data: file.data)
        let (type, body) = form.finish()
        var components = URLComponents(url: Self.api.appendingPathComponent("uploads"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "folder", value: folder)]
        var r = URLRequest(url: components.url!)
        r.httpMethod = "POST"
        r.setValue(type, forHTTPHeaderField: "Content-Type")
        r.httpBody = body
        let data = try await sendAuthorized(r)
        guard let url = data["url"]?.text ?? data.text else { throw APIError.decoding("upload") }
        return url
    }

    // MARK: - Replies

    /// `GET /pikirler/{post}/comments/{comment}/replies` (or `/blogs/…`) → `{items, hasMore}`, paged with `skip`.
    /// Replies carry their own `repliesCount`, so the tree can go deeper (checked live).
    public func commentReplies(of comment: Comment, on post: FeedItem, cursor: String?) async throws -> CommentPage {
        let collection = post.kind == .article ? "blogs" : "pikirler"
        return try await comments(path: "/\(collection)/\(post.key.id.urlPathEscaped)/comments/\(comment.key.id.urlPathEscaped)/replies",
                                  cursor: cursor)
    }

    /// `POST /pikirler/{id}/comments` or `/blogs/{id}/comments` with the fields of the site's comment form:
    /// `content`, `image` (URL from `/uploads?folder=teswirs`), `parentCommentId`, `mentionedUserIds`.
    /// Not idempotent on the server: never retried automatically.
    public func reply(_ draft: ReplyDraft) async throws -> Comment? {
        guard session.account != nil else { throw APIError.signInRequired }
        guard draft.target.site == .teswirler else { throw APIError.notSupported("error.wrongsite") }
        var body: [String: JSONValue] = ["content": .string(draft.text), "mentionedUserIds": .array([])]
        if let photo = draft.photos.first { body["image"] = .string(try await upload(photo, name: "reply.jpg")) }
        if let parent = draft.target.comment { body["parentCommentId"] = .string(parent.key.id) }
        let post = draft.target.post
        let collection = post.kind == .article ? "blogs" : "pikirler"
        let url = Self.api.appendingPathComponent(collection).appendingPathComponent(post.key.id).appendingPathComponent("comments")
        let data = try await sendAuthorized(.json("POST", url, body: .object(body)))
        return Self.comment(data)
    }

    public func findPublished(_ draft: PikirDraft, since: Date) async throws -> FeedItem? {
        guard let username = session.account?.username else { return nil }
        let data = try await getData(path: "/pikirler/user/\(username.urlPathEscaped)",
                                     query: [.init(name: "take", value: "10")], auth: true)
        let wanted = normalizedPostText(draft.text)
        return data.listItems.compactMap(Self.pikir).first {
            $0.publishedAt >= since.addingTimeInterval(-120) && normalizedPostText($0.text) == wanted
        }
    }

    // MARK: - Chats

    public func conversations(cursor: String?) async throws -> ConversationPage {
        let skip = Int(cursor ?? "0") ?? 0
        let take = 30
        let data = try await getData(path: "/conversations",
                                     query: [.init(name: "skip", value: String(skip)), .init(name: "take", value: String(take))], auth: true)
        let rows = data.listItems
        let me = session.account?.userID
        let list = rows.compactMap { Self.conversation($0, me: me) }
        let more = data["hasMore"]?.bool ?? (rows.count >= take)
        return ConversationPage(conversations: list, nextCursor: more ? String(skip + rows.count) : nil)
    }

    static func conversation(_ j: JSONValue, me: String?) -> Conversation? {
        guard let id = j["id"]?.text else { return nil }
        let people = (j["participants"]?.array ?? []).map { p -> JSONValue in p["user"] ?? p }
            .filter { $0["id"]?.text != me }
        let peer = people.first.map { author($0) }
        let isGroup = j["isGroup"]?.bool ?? (people.count > 1)
        let title = isGroup ? (j["name"]?.text ?? people.map { author($0).displayName }.joined(separator: ", "))
                            : (peer?.displayName ?? j["name"]?.text ?? "?")
        let last = j["lastMessage"]
        let lastText: String? = (last?["isDeleted"]?.bool == true) ? L10n.t("chat.deleted")
            : (last?["content"]?.text ?? last?["attachmentType"]?.text.map {
                L10n.t($0.uppercased() == "VIDEO" ? "chat.attachment.video" : "chat.attachment.photo")
            })
        return Conversation(
            key: ConversationKey(site: .teswirler, id: id), title: title, peer: isGroup ? nil : peer,
            lastMessageText: lastText,
            lastMessageAt: j.first("lastMessageAt", "updatedAt")?.date ?? last?["createdAt"]?.date,
            lastMessageIsMine: last?["senderId"]?.text.map { $0 == me },
            unreadCount: j["unreadCount"]?.int,
            hasUnread: j["isUnread"]?.bool ?? j["unreadCount"]?.int.map { $0 > 0 })
    }

    public func messages(in conversation: ConversationKey, olderThan cursor: String?) async throws -> MessagePage {
        let take = 30
        var items = [URLQueryItem(name: "take", value: String(take))]
        var skip = 0
        if let cursor {
            if cursor.hasPrefix("skip:") { skip = Int(cursor.dropFirst(5)) ?? 0 } else { items.append(.init(name: "cursor", value: cursor)) }
        }
        items.append(.init(name: "skip", value: String(skip)))
        let query = items
        let path = "/conversations/\(conversation.id.urlPathEscaped)"
        // The conversation itself carries when the other side last read it (`participants[].lastReadAt`);
        // fetched at the same time as the messages.
        async let page = getData(path: path + "/messages", query: query, auth: true)
        async let detail = cursor == nil ? try? getData(path: path, query: [], auth: true) : nil
        let data = try await page
        let rows = data.listItems
        let me = session.account?.userID
        let peerReadAt = await detail.flatMap { Self.peerLastReadAt($0, me: me) }
        let messages = rows.compactMap { Self.message($0, in: conversation, me: me) }
            .map { m -> ChatMessage in
                var m = m
                if m.isMine, let read = peerReadAt, let sent = m.createdAt, sent <= read { m.isReadByPeer = true }
                return m
            }
            .sorted { ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast) }
        let older: String?
        if let next = data["nextCursor"]?.text { older = next }
        else if data["hasMore"]?.bool ?? (rows.count >= take) { older = "skip:\(skip + rows.count)" }
        else { older = nil }
        return MessagePage(messages: messages, olderCursor: older)
    }

    /// Latest `lastReadAt` of the other participants (the site's chat moves read ticks up to it).
    static func peerLastReadAt(_ conversation: JSONValue, me: String?) -> Date? {
        let participants = conversation["participants"]?.array ?? []
        let others = participants.filter { p in
            let id = p["userId"]?.text ?? p["user"]?["id"]?.text ?? p["id"]?.text
            return id != me
        }
        let dates = others.compactMap { $0.first("lastReadAt", "readAt")?.date }
        return dates.max() ?? conversation.first("otherLastReadAt", "peerLastReadAt")?.date
    }

    /// Fields as the site's own `normalizeMessage`: `content`, `attachmentUrl` + `attachmentType` (IMAGE|VIDEO),
    /// `deletedAt`, `sender`, `reactions`, `parentMessage`.
    static func message(_ j: JSONValue, in conversation: ConversationKey, me: String?) -> ChatMessage? {
        guard let id = j["id"]?.text else { return nil }
        let sender = j["senderId"]?.text ?? j["sender"]?["id"]?.text
        let deleted = j["isDeleted"]?.bool == true || (j["deletedAt"].map { !$0.isNull } ?? false)
        var attachments: [MediaImage] = []
        if !deleted, let url = j["attachmentUrl"]?.url {
            attachments.append(MediaImage(url: url, kind: mediaKind(j["attachmentType"]?.text, url: url)))
        }
        let text = deleted ? L10n.t("chat.deleted") : (j["content"]?.string ?? "")
        let parent = j["parentMessage"].flatMap { p -> ReplyPreview? in
            guard p.object != nil else { return nil }
            let body = p["content"]?.string ?? (p["attachmentType"]?.text.map { $0.uppercased() == "VIDEO" ? "🎬" : "📷" } ?? "")
            return ReplyPreview(senderName: p["sender"].map { author($0).displayName }, text: body)
        }
        return ChatMessage(id: id, conversation: conversation, text: text, createdAt: j["createdAt"]?.date,
                           isMine: sender != nil && sender == me, senderName: j["sender"].map { author($0).displayName },
                           attachments: attachments, replyTo: parent,
                           reactions: Reaction.grouped(j["reactions"]?.array ?? [], me: me),
                           isDeleted: deleted, senderUsername: j["sender"]?["username"]?.text)
            .readByPeer(j["isRead"]?.bool == true || (j["readAt"].map { !$0.isNull } ?? false))
    }

    /// Not idempotent on the server: never retried automatically after an uncertain outcome.
    public func send(_ text: String, to conversation: ConversationKey, clientID: String) async throws -> ChatMessage {
        guard conversation.site == .teswirler else { throw APIError.notSupported("error.wrongsite") }
        let url = Self.api.appendingPathComponent("conversations").appendingPathComponent(conversation.id).appendingPathComponent("messages")
        let data = try await sendAuthorized(.json("POST", url, body: .object(["content": .string(text)])))
        guard var message = Self.message(data, in: conversation, me: session.account?.userID) else { throw APIError.decoding("message") }
        message.isMine = true
        message.clientID = clientID
        message.delivery = .sent
        if message.createdAt == nil { message.createdAt = Date() }
        return message
    }

    /// Photo or video and/or a quoted message, as the site's chat sends them: the file goes to
    /// `/uploads?folder=chat`, then `POST /conversations/{id}/messages {content, parentMessageId, attachmentUrl}`.
    /// One file per message (the site's limit).
    public func send(_ outgoing: OutgoingMessage, to conversation: ConversationKey, clientID: String) async throws -> ChatMessage {
        guard conversation.site == .teswirler else { throw APIError.notSupported("error.wrongsite") }
        guard outgoing.files.count <= 1 else { throw APIError.http(status: 400, message: L10n.t("chat.oneFile")) }
        var attachment: String?
        if let file = outgoing.files.first {
            attachment = try await upload(file, name: "chat.\(file.fileExtension)", folder: "chat")
        }
        let body = Self.chatMessageBody(text: outgoing.text, parentMessageID: outgoing.replyTo?.id, attachmentURL: attachment)
        let url = Self.api.appendingPathComponent("conversations").appendingPathComponent(conversation.id).appendingPathComponent("messages")
        let data = try await sendAuthorized(.json("POST", url, body: body))
        guard var message = Self.message(data, in: conversation, me: session.account?.userID) else { throw APIError.decoding("message") }
        message.isMine = true
        message.clientID = clientID
        message.delivery = .sent
        if message.createdAt == nil { message.createdAt = Date() }
        return message
    }

    /// Keys left out when empty, like the site (`content || undefined`).
    static func chatMessageBody(text: String, parentMessageID: String?, attachmentURL: String?) -> JSONValue {
        var body: [String: JSONValue] = [:]
        if !text.isEmpty { body["content"] = .string(text) }
        if let parentMessageID { body["parentMessageId"] = .string(parentMessageID) }
        if let attachmentURL { body["attachmentUrl"] = .string(attachmentURL) }
        return .object(body)
    }

    /// `DELETE /conversations/{id}/messages/{messageId}` (the site's `deleteMessage`).
    public func deleteMessage(_ message: ChatMessage) async throws {
        guard message.conversation.site == .teswirler else { throw APIError.notSupported("error.wrongsite") }
        let url = Self.api.appendingPathComponent("conversations").appendingPathComponent(message.conversation.id)
            .appendingPathComponent("messages").appendingPathComponent(message.id)
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        _ = try await sendAuthorized(request)
    }

    /// `PUT /conversations/{id}/messages/{messageId}/reaction {emoji}` (the site's `reactToMessage`; the same
    /// emoji again takes it back). The new reactions come with the next history refresh.
    public func react(to message: ChatMessage, emoji: String, on: Bool) async throws -> [Reaction]? {
        guard message.conversation.site == .teswirler else { throw APIError.notSupported("error.wrongsite") }
        let url = Self.api.appendingPathComponent("conversations").appendingPathComponent(message.conversation.id)
            .appendingPathComponent("messages").appendingPathComponent(message.id).appendingPathComponent("reaction")
        let data = try await sendAuthorized(.json("PUT", url, body: .object(["emoji": .string(emoji)])))
        let raw = data["reactions"]?.array ?? data.array
        return raw.map { Reaction.grouped($0, me: session.account?.userID) }
    }

    public func markRead(_ conversation: ConversationKey, upTo message: ChatMessage?) async {
        let url = Self.api.appendingPathComponent("conversations").appendingPathComponent(conversation.id).appendingPathComponent("read")
        _ = try? await sendAuthorized(.json("PATCH", url, body: .object([:])))
    }

    // MARK: - Notifications

    /// `GET /notifications?skip&take` (used by the working Telegram bot) plus `/notifications/unread-count`
    /// and the unread state of the first conversations page.
    public func activity() async throws -> ActivitySummary {
        guard session.account != nil else { throw APIError.signInRequired }
        // Three independent calls, made at the same time.
        async let list = getData(path: "/notifications",
                                 query: [.init(name: "skip", value: "0"), .init(name: "take", value: "20")], auth: true)
        async let counter = try? getData(path: "/notifications/unread-count", query: [], auth: true)
        async let conversationPage = try? conversations(cursor: nil)
        let data = try await list
        let recent = data.listItems.compactMap(Self.notification)
        var unread: Int? = recent.filter { !$0.isRead }.count
        if let count = await counter {
            unread = count.int ?? count.first("count", "unreadCount", "unread", "total")?.int ?? unread
        }
        let chats = await conversationPage
        let unreadChats = chats.map { page in
            page.conversations.filter { ($0.unreadCount ?? 0) > 0 || $0.hasUnread == true }.count
        }
        return ActivitySummary(site: .teswirler, unreadNotifications: unread, unreadChats: unreadChats, recent: recent)
    }

    static func notification(_ j: JSONValue) -> SiteNotification? {
        guard let id = j["id"]?.text else { return nil }
        let actors = j["actors"]?.array ?? (j["actor"].map { [$0] } ?? [])
        let read = j["isRead"]?.bool ?? j["read"]?.bool ?? j["readAt"].map { !$0.isNull } ?? false
        let first = actors.first.map { author($0) }
        return SiteNotification(
            site: .teswirler, id: id, type: j["type"]?.text ?? "OTHER",
            actor: first?.displayName,
            actorCount: max(1, j["actorCount"]?.int ?? actors.count),
            text: j.first("message", "preview")?.text ?? j["blog"]?["title"]?.text,
            createdAt: j["createdAt"]?.date, isRead: read, webURL: notificationURL(j),
            actorUsername: first?.username, actorAvatarURL: first?.avatarURL,
            conversationID: j["conversationId"]?.text)
    }

    /// `GET /notifications?skip&take` (the list the bot reads), paged with `skip`.
    public func notificationPage(cursor: String?) async throws -> NotificationPage {
        guard session.account != nil else { throw APIError.signInRequired }
        let skip = Int(cursor ?? "0") ?? 0
        let take = 30
        let data = try await getData(path: "/notifications",
                                     query: [.init(name: "skip", value: String(skip)), .init(name: "take", value: String(take))], auth: true)
        let rows = data.listItems
        let more = data["hasMore"]?.bool ?? (rows.count >= take)
        return NotificationPage(items: rows.compactMap(Self.notification), nextCursor: more ? String(skip + rows.count) : nil)
    }

    /// `POST /notifications/{id}/read` and `POST /notifications/read-all` (the site's web client).
    public func markNotificationRead(_ notification: SiteNotification) async {
        let url = Self.api.appendingPathComponent("notifications").appendingPathComponent(notification.id).appendingPathComponent("read")
        _ = try? await sendAuthorized(.json("PATCH", url, body: .object([:])))
    }

    public func markAllNotificationsRead(upTo latest: SiteNotification?) async {
        let url = Self.api.appendingPathComponent("notifications").appendingPathComponent("read-all")
        _ = try? await sendAuthorized(.json("PATCH", url, body: .object([:])))
    }

    /// Same targets as the bot's `notification_url`.
    static func notificationURL(_ n: JSONValue) -> URL? {
        let type = n["type"]?.text?.uppercased() ?? ""
        var path = "/bildirisler"
        if type == "MESSAGE" || type == "NEW_MESSAGE" {
            path = "/sahsy-hat" + (n["conversationId"]?.text.map { "/" + $0.urlPathEscaped } ?? "")
        } else if type.hasPrefix("DONATION") || type.hasPrefix("WITHDRAWAL") {
            path = "/tolegler"
        } else if type == "FOLLOW" {
            let actors = n["actors"]?.array ?? (n["actor"].map { [$0] } ?? [])
            if actors.count == 1, let username = actors[0]["username"]?.text { path = "/@" + username.urlPathEscaped }
        } else if let slug = n["blog"]?["slug"]?.text {
            path = "/" + slug.urlPathEscaped
        } else if let teswir = n["teswirId"]?.text {
            path = "/pikirler/" + teswir.urlPathEscaped
        }
        return URL(string: web.absoluteString + path)
    }

    // MARK: - Transport

    private func getData(path: String, query: [URLQueryItem], auth: Bool) async throws -> JSONValue {
        guard var components = URLComponents(string: Self.api.absoluteString + path) else { throw APIError.decoding("url") }
        if !query.isEmpty { components.queryItems = query }
        let request = URLRequest.get(components.url!)
        return auth ? try await sendAuthorized(request) : try unwrap(await http.send(request))
    }

    /// Adds the bearer token; on an explicit 401 refreshes once and retries. A 401 means the server
    /// rejected the request without acting on it, so the retry cannot duplicate a write.
    private func sendAuthorized(_ request: URLRequest) async throws -> JSONValue {
        guard session.accessToken != nil || session.refreshToken != nil || session.account != nil else { throw APIError.signInRequired }
        let expiry = session.accessToken.flatMap(JWT.expiry)
        var proactiveRefreshError: Error?
        if refreshTask != nil || session.accessToken == nil || expiry.map({ $0.timeIntervalSinceNow < Self.refreshMargin }) == true {
            do {
                try await refresh()
            } catch APIError.signInRequired {
                throw APIError.signInRequired
            } catch {
                // Keep using a still-valid access token while Teswirler's refresh endpoint is unavailable.
                guard let expiry, expiry.timeIntervalSinceNow > 0 else { throw error }
                proactiveRefreshError = error
            }
        }
        for attempt in 0..<2 {
            guard let used = session.accessToken else { throw APIError.signInRequired }
            var r = request
            r.setValue("Bearer \(used)", forHTTPHeaderField: "Authorization")
            let result = try await http.send(r)
            if result.status == 401 && attempt == 0 {
                guard let current = session.accessToken else { throw APIError.signInRequired }
                if current == used {
                    // A timeout may have consumed the one-use refresh token. Avoid resending it on this request.
                    if let proactiveRefreshError { throw proactiveRefreshError }
                    try await refresh()
                }
                continue
            }
            return try unwrap(result)
        }
        throw APIError.signInRequired
    }

    private func unwrap(_ result: HTTPResult) throws -> JSONValue {
        guard (200..<300).contains(result.status) else {
            throw APIError.http(status: result.status, message: Self.serverMessage(result.data))
        }
        if result.data.isEmpty { return .null }
        let json: JSONValue
        do { json = try JSONValue(data: result.data) } catch { throw APIError.decoding("json") }
        return json["data"] ?? json
    }

    static func serverMessage(_ data: Data) -> String? {
        guard let json = try? JSONValue(data: data) else { return nil }
        if let list = json["message"]?.array { return list.compactMap(\.text).joined(separator: "\n") }
        return json["message"]?.text
    }
}

extension String {
    var urlPathEscaped: String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        return addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }
}
