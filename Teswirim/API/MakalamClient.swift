import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Client for makalam.com.
///
/// Makalam has no public REST API. Its web app is a React Router (SSR) application backed by Django;
/// page data comes from route loaders that answer `*.data` URLs with a turbo-stream payload, plus a few
/// JSON resource routes (`/feed/page/`, `/posts/action`, `/chat-api/*`).
///
/// Reading uses only public, anonymous loaders that were verified with live requests:
///  - `GET /_.data` (home `for_you` feed, first page) and `GET /feed/page/?source=for_you&cursor=` (next pages);
///  - `GET {post.path}.data` (post + replies), `GET {article.path}_.data` (article HTML + discussion).
///
/// Sign-in posts the web sign-in form to the `routes/login` action (fields and response shape checked
/// against the live page and its route module) and keeps the Django cookie session in Keychain.
///
/// Chats use the site's own chat API (`/chat-api/*`, the endpoints and fields of its `api-*.js` module),
/// with the numeric chat user id from `POST /chat-api/realtime/token` in `X-Chat-User`.
///
/// Posts and replies use the same calls as the site's composer: photos first go to `POST /posts/upload`
/// (multipart `upload` → 201 `{id}`, 503 = busy, retried), then `POST /posts/action` with
/// `{intent: "create", key, parent, posts: [{content, images: [{image: id, alt}], link_card_off}]}`
/// (`parent` is the answered post; `key` de-duplicates retries, 409 = still in progress). The payload is the
/// one built by the composer's `Ut(parent, posts, quote)` in the site's app shell.
public actor MakalamClient: SiteClient {
    public nonisolated let site: Site = .makalam
    public nonisolated let capabilities: SiteCapabilities

    static let base = URL(string: "https://makalam.com")!

    private let http: SiteHTTP
    private let vault: SessionVault
    private var session: StoredSession

    public init(vault: SessionVault, http: SiteHTTP = SiteHTTP()) {
        self.vault = vault
        self.http = http
        var caps = SiteCapabilities(
            login: .available,
            googleLogin: .unavailable("caps.makalam.google"),
            publish: .available,
            photos: .available,
            chats: .available,
            textLimit: 500,          // root loader `postRules.post_max_length`
            maxImages: 6,            // `postRules.images_per_post`
            maxImageBytes: 10 * 1024 * 1024, // `postRules.post_image_max_size_mb`
            lostResponseCheck: "caps.makalam.lostcheck")
        caps.replies = .available
        caps.replyImages = 6         // replies are posts with the same rules
        caps.chatPhotos = true       // `/chat-api/conversations/{id}/media`, message kind `images`
        caps.chatReplies = true      // `reply_to_seq`
        caps.chatMaxPhotos = 6
        caps.chatDelete = true          // DELETE …/messages/{seq}
        caps.chatReactions = ["👍", "❤️", "😂", "😮", "😢", "🙏"] // POST …/messages/{seq}/reactions {emoji, on}
        caps.chatTyping = true          // Centrifugo channel typing:{id}
        // /posts/action intents of the site: like, repost, vote, edit, delete; /accounts/follow/; search and tags.
        // Makalam replies are regular posts, so commentLikes and deleteComments work through `/posts/action`.
        // Makalam has no bookmarks.
        caps.likes = true
        caps.reposts = true
        caps.pollVoting = true
        caps.editPosts = true
        caps.deletePosts = true
        caps.commentLikes = true
        caps.deleteComments = true
        caps.follow = true
        caps.search = true
        caps.chatRequests = true        // folder=requests, POST …/accept | …/decline
        caps.chatPeopleSearch = true    // GET /chat-api/people?q
        self.capabilities = caps
        let stored = vault.load() ?? StoredSession()
        self.session = stored
        if let cookies = stored.cookies { http.importCookies(cookies) }
    }

    // MARK: - Public reading

    public func pikirPage(cursor: String?) async throws -> SourcePage {
        try await feedPage(cursor: cursor, kind: .pikir)
    }

    public func articlePage(cursor: String?) async throws -> SourcePage {
        try await feedPage(cursor: cursor, kind: .article)
    }

    /// The only anonymous listing is the ranked `for_you` feed; articles are posts with an attached
    /// `article` object and are split into the article stream here.
    private func feedPage(cursor: String?, kind: ContentKind) async throws -> SourcePage {
        Self.page(from: try await rawFeed(cursor: cursor), kind: kind)
    }

    /// Pikirler and Makalalar both page the same `for_you` stream, so a raw page is fetched once and
    /// shared for a short while (concurrent callers wait for the same request).
    private var feedCache: [String: (fetchedAt: Date, task: Task<JSONValue, Error>)] = [:]
    /// Later pages are immutable for a cursor; the first page is kept briefly so pull to refresh stays fresh.
    static func feedCacheLifetime(firstPage: Bool) -> TimeInterval { firstPage ? 15 : 120 }

    private func rawFeed(cursor: String?) async throws -> JSONValue {
        let key = cursor ?? ""
        let now = Date()
        feedCache = feedCache.filter {
            now.timeIntervalSince($0.value.fetchedAt) < Self.feedCacheLifetime(firstPage: $0.key.isEmpty)
        }
        if let cached = feedCache[key] {
            do { return try await cached.task.value } catch { feedCache[key] = nil; throw error }
        }
        let task = Task { try await self.fetchFeed(cursor: cursor) }
        feedCache[key] = (now, task)
        do { return try await task.value } catch { feedCache[key] = nil; throw error }
    }

    private func fetchFeed(cursor: String?) async throws -> JSONValue {
        let feed: JSONValue
        if let cursor {
            var components = URLComponents(string: Self.base.absoluteString + "/feed/page/")!
            components.queryItems = [URLQueryItem(name: "source", value: "for_you"), URLQueryItem(name: "cursor", value: cursor)]
            let result = try await http.send(.get(components.url!))
            feed = try Self.json(result)
            if feed["error"]?.bool == true { throw APIError.http(status: result.status, message: nil) }
        } else {
            let root = try await loader("/")
            guard let home = TurboStream.routeData(root, route: "routes/home")?["home"]?["feed"] else {
                throw APIError.decoding("routes/home")
            }
            feed = home
        }
        return feed
    }

    static func page(from feed: JSONValue, kind: ContentKind?) -> SourcePage {
        let entries = (feed["items"]?.array ?? []).filter { $0["post"]?["placeholder"]?.bool != true && $0["post"] != nil }
        let posts = entries.compactMap { $0["post"] }
        let items = entries.compactMap(Self.item(entry:)).filter { kind == nil || $0.kind == kind }
        let next = feed["next"]?.text
        return SourcePage(items: items, nextCursor: next, hasMore: next != nil,
                          oldestDate: posts.compactMap { $0["published_date"]?.date }.min())
    }

    public func thread(for item: FeedItem) async throws -> PostThread {
        let root = try await loader(item.detailRef, route: "routes/posts/thread")
        guard let data = TurboStream.routeData(root, route: "routes/posts/thread"),
              let thread = data["thread"] else { throw APIError.decoding("routes/posts/thread") }
        let post = thread["post"].flatMap { Self.item($0) } ?? item
        let ancestors = Self.ancestors(thread["ancestors"])
        let ancestorsTruncated = thread["ancestors_truncated"]?.bool ?? false
        let continuation = (thread["continuation"]?.array ?? []).compactMap { Self.item($0) }
        return PostThread(post: post, replies: Self.replies(thread["replies"], fallbackNext: data["next"]),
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

    public func moreReplies(for item: FeedItem, cursor: String) async throws -> CommentPage {
        try await replyPage(postID: item.key.id, cursor: cursor)
    }

    /// Replies are posts: the answers to any reply come from `/posts/list?source=replies&id={reply}` (checked live).
    public func commentReplies(of comment: Comment, on post: FeedItem, cursor: String?) async throws -> CommentPage {
        try await replyPage(postID: comment.key.id, cursor: cursor)
    }

    private func replyPage(postID: String, cursor: String?) async throws -> CommentPage {
        var components = URLComponents(string: Self.base.absoluteString + "/posts/list")!
        components.queryItems = [.init(name: "source", value: "replies"), .init(name: "id", value: postID),
                                 .init(name: "sort", value: "top")] + (cursor.map { [.init(name: "cursor", value: $0)] } ?? [])
        let json = try Self.json(try await http.send(.get(components.url!)))
        let page = json["page"] ?? json
        let rows = (page.first("results", "items")?.array ?? []).map { $0["item"] ?? $0 }
        return CommentPage(comments: rows.compactMap(Self.comment), nextCursor: page["next"]?.text)
    }

    public func article(for item: FeedItem) async throws -> ArticleDetail {
        let root = try await loader(item.detailRef, route: "routes/profile-or-article")
        guard let data = TurboStream.routeData(root, route: "routes/profile-or-article"),
              let article = data["article"] else { throw APIError.decoding("article") }
        var fresh = item
        if let title = article["title"]?.text { fresh.title = title }
        if let banner = article["banner"]?.url { fresh.coverURL = banner }
        if let minutes = article["read_time"]?.int { fresh.readMinutes = minutes }
        if let url = article["url"]?.url { fresh.webURL = url }
        let thread = data["thread"]?["thread"]
        let postID = article["post"]?["id"]?.text ?? thread?["post"]?["id"]?.text ?? item.key.id
        return ArticleDetail(item: fresh, html: article["content"]?.string ?? "",
                             embeddedComments: thread.map { Self.replies($0["replies"], fallbackNext: data["thread"]?["next"]) },
                             commentsRef: postID)
    }

    public func articleComments(_ detail: ArticleDetail, cursor: String?) async throws -> CommentPage {
        if cursor == nil, let embedded = detail.embeddedComments { return embedded }
        guard let cursor else { return CommentPage(comments: [], nextCursor: nil) }
        return try await replyPage(postID: detail.commentsRef, cursor: cursor)
    }

    static func replies(_ j: JSONValue?, fallbackNext: JSONValue?) -> CommentPage {
        let rows = j?.first("results", "items")?.array ?? []
        return CommentPage(comments: rows.map { $0["item"] ?? $0 }.compactMap(comment),
                           nextCursor: j?["next"]?.text ?? fallbackNext?.text)
    }

    // MARK: - Mapping (internal for tests)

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

    /// `images: [{url, width, height, alt, small: {url, width}}]`; `small` is used for feed tiles.
    static func images(_ j: JSONValue?) -> [MediaImage] {
        (j?.array ?? []).compactMap { e in
            guard let url = absolute(e["url"]?.text) else { return nil }
            return MediaImage(url: url, width: e["width"]?.int, height: e["height"]?.int, alt: e["alt"]?.text,
                              kind: .image, thumbURL: absolute(e["small"]?["url"]?.text))
        }
    }

    /// Feed entry `{post, context, reason, reposted_by, reposted_date}` (profile "reposts" tab, following feed).
    static func item(entry: JSONValue) -> FeedItem? {
        guard let post = entry["post"], var item = item(post) else { return nil }
        if let by = entry["reposted_by"], by.object != nil {
            item.repostedBy = author(by)
            item.repostedAt = entry["reposted_date"]?.date
        }
        return item
    }

    static func quote(_ q: JSONValue?) -> QuotedPost? {
        guard let q, q.object != nil, q["placeholder"]?.bool != true, let id = q["id"]?.text,
              let path = q["path"]?.text, let url = absolute(path) else { return nil }
        let article = q["article"].flatMap { $0.object != nil ? $0 : nil }
        return QuotedPost(key: ItemKey(site: .makalam, id: id), author: author(q["author"]),
                          text: article?["excerpt"]?.string ?? q["content"]?.string ?? "", title: article?["title"]?.text,
                          images: images(q["images"]), publishedAt: q["published_date"]?.date,
                          webURL: article.flatMap { absolute($0["path"]?.text) } ?? url,
                          detailRef: article?["path"]?.text ?? path, isArticle: article != nil)
    }

    /// Fields read by the site's poll component: `options[{id, text, percent, is_winner}]`, `total_votes`,
    /// `ends_at`, `is_ended`, `results_visible`, `choice`.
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
        return LinkPreview(url: url, domain: l["domain"]?.text ?? url.host, title: l["title"]?.text, imageURL: absolute(l["image"]?.text))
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
        guard let id = post["id"]?.text, let date = post["published_date"]?.date,
              let path = post["path"]?.text, let url = absolute(path) else { return nil }
        let article = post["article"]
        if let article, article.object != nil, let articlePath = article["path"]?.text, let articleURL = absolute(articlePath) {
            return FeedItem(
                key: ItemKey(site: .makalam, id: id), kind: .article, author: author(post["author"]), publishedAt: date,
                text: article["excerpt"]?.string ?? "", title: article["title"]?.text, coverURL: absolute(article["cover"]?.text),
                likeCount: post["like_count"]?.int, replyCount: post["reply_count"]?.int, readMinutes: article["read_minutes"]?.int,
                webURL: articleURL, detailRef: articlePath)
        }
        var item = FeedItem(
            key: ItemKey(site: .makalam, id: id), kind: .pikir, author: author(post["author"]), publishedAt: date,
            text: post["content"]?.string ?? "", images: images(post["images"]),
            likeCount: post["like_count"]?.int, replyCount: post["reply_count"]?.int,
            webURL: url, detailRef: path, isReply: !(post["parent"]?.isNull ?? true))
        item.quote = quote(post["quote"])
        item.poll = poll(post["poll"])
        item.likedByMe = post["is_liked"]?.bool
        item.repostedByMe = post["is_reposted"]?.bool
        item.repostCount = post["repost_count"]?.int
        item.canEdit = post["can_edit"]?.bool
        item.canDelete = post["can_delete"]?.bool
        if post["link_card_off"]?.bool != true { item.link = link(post["link_preview"]) }
        item.match = match(post["match"])
        return item
    }

    static func comment(_ post: JSONValue) -> Comment? {
        guard let id = post["id"]?.text else { return nil }
        let authorObj = author(post["author"])
        let path = post["path"]?.text ?? "/@\(authorObj.username)/post/\(id)"
        return Comment(key: ItemKey(site: .makalam, id: id), author: authorObj, text: post["content"]?.string ?? "",
                       createdAt: post["published_date"]?.date, likeCount: post["like_count"]?.int,
                       likedByMe: post["is_liked"]?.bool, repostCount: post["repost_count"]?.int,
                       repostedByMe: post["is_reposted"]?.bool, replyCount: post["reply_count"]?.int,
                       images: images(post["images"]), replyToUsername: post["reply_to"]?["username"]?.text,
                       canEdit: post["can_edit"]?.bool, canDelete: post["can_delete"]?.bool,
                       detailRef: path, webURL: absolute(path))
    }

    // MARK: - Session (Django cookie session via the `routes/login` form)

    /// Set once the stored cookie session has been checked against the server in this launch.
    private var sessionChecked = false

    /// Returns the stored account after asking the root loader whether the cookie session is still alive.
    /// An expired session is dropped; a network failure keeps the stored account (offline start).
    public func restoredAccount() async -> Account? {
        guard session.account != nil else { return nil }
        if !sessionChecked {
            do {
                if let account = try await currentAccount() {
                    session.account = account
                    persist()
                } else {
                    http.clearCookies()
                    session = StoredSession()
                    vault.clear()
                }
                sessionChecked = true
            } catch {
                // Keep the stored account; the next launch checks again.
            }
        }
        return session.account
    }

    /// Mirrors the web sign-in form (`/login/`, React Router route `routes/login`, checked live):
    /// `csrfmiddlewaretoken`, the empty `website` honeypot from `bot-fields`, `username`, `password`.
    /// The action answers `{errors, wrongLogin, username, stamp, limit}` on failure and a redirect on success;
    /// success is confirmed by the root loader returning `user`.
    public func signIn(identifier: String, password: String) async throws -> Account {
        http.clearCookies()
        session = StoredSession()
        sessionChecked = false
        chatUserID = nil
        // 1. Login route loader: sets the `csrftoken` cookie and returns the form token.
        let page = try await loader("/login/")
        guard let token = TurboStream.routeData(page, route: "routes/login")?["csrfToken"]?.text
                ?? http.cookieValue("csrftoken", for: Self.base) else { throw APIError.decoding("csrftoken") }
        // 2. Submit the same fields the web form posts, to the same route action.
        var r = URLRequest(url: URL(string: Self.base.absoluteString + Self.dataPath(for: "/login/"))!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.setValue("text/x-script", forHTTPHeaderField: "Accept")
        addCSRF(&r, token: http.cookieValue("csrftoken", for: Self.base), referer: "/login/")
        r.httpBody = Self.loginForm(token: token, username: identifier, password: password)
        let result = try await http.send(r)
        if let failure = Self.loginFailure(status: result.status, body: result.data) { throw failure }
        // 3. The root loader reports the signed-in user.
        guard let account = try await currentAccount() else {
            throw APIError.http(status: 401, message: L10n.t("login.failed"))
        }
        session.account = account
        sessionChecked = true
        persist()
        return account
    }

    static func loginForm(token: String, username: String, password: String) -> Data {
        let fields: [(String, String)] = [("csrfmiddlewaretoken", token), ("website", ""),
                                          ("username", username), ("password", password)]
        return fields.map { "\($0.0.formEncoded)=\($0.1.formEncoded)" }.joined(separator: "&").data(using: .utf8)!
    }

    /// Error from the login action response, or nil when it did not report one (redirect / unknown shape).
    static func loginFailure(status: Int, body: Data) -> APIError? {
        if status == 403 { return .http(status: 403, message: nil) }      // CSRF / origin rejected
        if status == 429 { return .http(status: 429, message: nil) }
        guard (200..<300).contains(status) || status == 202 else { return .http(status: status, message: nil) }
        guard let root = try? TurboStream.decode(body),
              let result = root.findObject(containing: ["wrongLogin", "errors"]) else { return nil }
        if result["wrongLogin"]?.bool == true { return .http(status: 401, message: L10n.t("login.failed")) }
        if let errors = result["errors"]?.object {
            let first = errors.values.lazy.compactMap { $0.array?.first?.text ?? $0.text }.first
            return .http(status: 400, message: first ?? L10n.t("login.failed"))
        }
        return nil
    }

    private func currentAccount() async throws -> Account? {
        let root = try await loader("/")
        guard let user = TurboStream.routeData(root, route: "root")?["user"], user.object != nil,
              let username = user["username"]?.text else { return nil }
        return Account(site: .makalam, userID: user["id"]?.text ?? username, username: username,
                       name: user["name"]?.text ?? "", avatarURL: user["avatar"]?.url)
    }

    public func signOut() async {
        if let csrf = http.cookieValue("csrftoken", for: Self.base) {
            var r = URLRequest(url: Self.base.appendingPathComponent("logout/"))
            r.httpMethod = "POST"
            r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            addCSRF(&r, token: csrf, referer: "/")
            r.httpBody = "csrfmiddlewaretoken=\(csrf.formEncoded)".data(using: .utf8)
            _ = try? await http.send(r)
        }
        http.clearCookies()
        session = StoredSession()
        chatUserID = nil
        vault.clear()
    }

    private func persist() {
        session.cookies = http.exportCookies()
        vault.save(session)
    }

    private func addCSRF(_ r: inout URLRequest, token: String?, referer: String) {
        r.setValue(Self.base.absoluteString, forHTTPHeaderField: "Origin")
        r.setValue(Self.base.absoluteString + referer, forHTTPHeaderField: "Referer")
        if let token { r.setValue(token, forHTTPHeaderField: "X-CSRFToken") }
    }

    // MARK: - Writing (unverified)

    public func publish(_ draft: PikirDraft) async throws -> PublishOutcome {
        guard session.account != nil else { throw APIError.signInRequired }
        let json = try await createPost(text: draft.text, photos: draft.photos, parent: nil, key: draft.idempotencyKey)
        if let post = json["posts"]?[0], let item = Self.item(post) { return .published(item) }
        return .publishedWithoutItem
    }

    /// Reply to a post or to a reply (on Makalam a reply is a post whose `parent` is the answered post;
    /// an article's discussion hangs on the article's post).
    public func reply(_ draft: ReplyDraft) async throws -> Comment? {
        guard session.account != nil else { throw APIError.signInRequired }
        guard draft.target.site == .makalam else { throw APIError.notSupported("error.wrongsite") }
        let parent = draft.target.comment?.key.id ?? draft.target.threadPostID ?? draft.target.post.key.id
        let json = try await createPost(text: draft.text, photos: draft.photos, parent: parent, key: draft.idempotencyKey)
        return json["posts"]?[0].flatMap { Self.comment($0) }
    }

    static func createBody(text: String, imageIDs: [JSONValue], parent: String?, key: UUID) -> JSONValue {
        .object([
            "intent": .string("create"),
            // Same key on every retry: the server de-duplicates creation by it (409 while in progress).
            "key": .string(key.uuidString.lowercased()),
            "parent": parent.map { id in Int(id).map { .number(Double($0)) } ?? .string(id) } ?? .null,
            "posts": .array([.object([
                "content": .string(text.trimmingCharacters(in: .whitespacesAndNewlines)),
                "images": .array(imageIDs.map { .object(["image": $0, "alt": .string("")]) }),
                "link_card_off": .bool(false),
            ])]),
        ])
    }

    private func createPost(text: String, photos: [Data], parent: String?, key: UUID) async throws -> JSONValue {
        var imageIDs: [JSONValue] = []
        for (index, photo) in photos.enumerated() {
            imageIDs.append(try await uploadPhoto(photo, name: "photo-\(index + 1).jpg"))
        }
        let body = Self.createBody(text: text, imageIDs: imageIDs, parent: parent, key: key)
        for attempt in 1...3 {
            var r = URLRequest.json("POST", Self.base.appendingPathComponent("posts/action"), body: body)
            addCSRF(&r, token: http.cookieValue("csrftoken", for: Self.base), referer: "/")
            let result = try await http.send(r)
            switch result.status {
            case 201, 200:
                return (try? JSONValue(data: result.data)) ?? .null
            case 409 where attempt < 3:
                try await Task.sleep(nanoseconds: 2_000_000_000)
            // Same rule as the site: 401, or 403 without an error code, means the session is gone.
            case 401:
                throw APIError.signInRequired
            case 403 where Self.chatErrorCode(result.data) == nil:
                throw APIError.signInRequired
            default:
                throw APIError.http(status: result.status, message: Self.detail(result.data))
            }
        }
        throw APIError.uncertain
    }

    private func uploadPhoto(_ jpeg: Data, name: String) async throws -> JSONValue {
        for attempt in 1...5 {
            var form = MultipartForm()
            form.file("upload", filename: name, mime: "image/jpeg", data: jpeg)
            let (type, body) = form.finish()
            var r = URLRequest(url: Self.base.appendingPathComponent("posts/upload"))
            r.httpMethod = "POST"
            r.setValue(type, forHTTPHeaderField: "Content-Type")
            r.setValue("application/json", forHTTPHeaderField: "Accept")
            addCSRF(&r, token: http.cookieValue("csrftoken", for: Self.base), referer: "/")
            r.httpBody = body
            let result = try await http.send(r)
            if result.status == 201, let id = (try? JSONValue(data: result.data))?["id"] { return id }
            if result.status != 503 || attempt == 5 {
                throw APIError.http(status: result.status, message: Self.detail(result.data))
            }
            try await Task.sleep(nanoseconds: 1_500_000_000)
        }
        throw APIError.uncertain
    }

    public func findPublished(_ draft: PikirDraft, since: Date) async throws -> FeedItem? {
        guard let username = session.account?.username else { return nil }
        let root = try await loader("/@\(username.urlPathEscaped)/", route: "routes/profile-or-article")
        let posts = TurboStream.routeData(root, route: "routes/profile-or-article")?["posts"]?["items"]?.array ?? []
        let wanted = normalizedPostText(draft.text)
        return posts.compactMap { $0["post"] }.compactMap { Self.item($0) }.first {
            $0.publishedAt >= since.addingTimeInterval(-120) && normalizedPostText($0.text) == wanted
        }
    }

    // MARK: - Chats (`/chat-api`, the site's own chat API module `api-*.js`)

    /// Numeric chat user id the server binds writes to (`X-Chat-User`). The web client takes it from the
    /// `sub` claim of `POST /chat-api/realtime/token`; a wrong value is answered with 409 `user_mismatch`.
    private var chatUserID: Int?
    private var chatUserTask: Task<Int, Error>?

    /// One token request at a time, however many sends and uploads ask for the id.
    private func chatUser() async throws -> Int {
        if let chatUserID { return chatUserID }
        if let running = chatUserTask { return try await running.value }
        let task = Task { () throws -> Int in
            let json = try await self.chatRequest("POST", "/realtime/token", bindUser: false)
            guard let token = json["token"]?.text, let id = Self.jwtSubject(token) else { throw APIError.decoding("chat token") }
            return id
        }
        chatUserTask = task
        defer { chatUserTask = nil }
        let id = try await task.value
        chatUserID = id
        return id
    }

    /// `sub` of a JWT as a positive integer (same check as the web client).
    static func jwtSubject(_ token: String) -> Int? {
        guard let sub = JWT.claims(token)?["sub"]?.int, sub > 0 else { return nil }
        return sub
    }

    private func chatRequest(_ method: String, _ path: String, body: JSONValue? = nil, query: [URLQueryItem] = [],
                             bindUser: Bool? = nil) async throws -> JSONValue {
        guard session.account != nil else { throw APIError.signInRequired }
        var components = URLComponents(string: Self.base.absoluteString + "/chat-api" + path)!
        if !query.isEmpty { components.queryItems = query }
        var r = URLRequest.json(method, components.url!, body: body)
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        // Like the web client: every non-GET call carries the chat user id, except the token call itself.
        if bindUser ?? (method != "GET") {
            r.setValue(String(try await chatUser()), forHTTPHeaderField: "X-Chat-User")
        }
        if method != "GET" { addCSRF(&r, token: http.cookieValue("csrftoken", for: Self.base), referer: "/chat/") }
        let result = try await http.send(r)
        if result.status == 401 || result.status == 403 { throw APIError.signInRequired }
        if result.status == 409, Self.chatErrorCode(result.data) == "user_mismatch" {
            chatUserID = nil // account changed on the site: ask for a fresh token next time
            throw APIError.http(status: 409, message: L10n.t("chat.userMismatch"))
        }
        if result.status == 204 { return .null }
        return try Self.json(result)
    }

    static func chatErrorCode(_ data: Data) -> String? { (try? JSONValue(data: data))?["code"]?.text }

    /// `GET /conversations?folder=primary|requests&cursor` → `{results, next}`. The first page also includes the
    /// first page of message requests, marked as such.
    public func conversations(cursor: String?) async throws -> ConversationPage {
        var items = [URLQueryItem(name: "folder", value: "primary")]
        if let cursor { items.append(.init(name: "cursor", value: cursor)) }
        let query = items
        // Both folders at once; the chat token for the first send is fetched meanwhile.
        async let primary = chatRequest("GET", "/conversations", query: query)
        async let requests = cursor == nil
            ? try? chatRequest("GET", "/conversations", query: [.init(name: "folder", value: "requests")]) : nil
        if chatUserID == nil { Task { _ = try? await self.chatUser() } }
        let json = try await primary
        var list = json.listItems.compactMap { Self.conversation($0) }
        if let requests = await requests {
            list += requests.listItems.compactMap { Self.conversation($0, isRequest: true) }
        }
        return ConversationPage(conversations: list, nextCursor: json["next"]?.text)
    }

    static func conversation(_ j: JSONValue, isRequest: Bool = false) -> Conversation? {
        guard let id = j["id"]?.text else { return nil }
        let peer = j["peer"].flatMap { $0.object != nil ? author($0) : nil }
        let last = j["last_message"]
        let lastText: String? = last.flatMap { m in
            if let text = m["text"]?.string, !text.isEmpty { return text }
            switch m["kind"]?.text {
            case "image": return L10n.t("chat.attachment.photo")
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

    /// `GET /conversations/{id}/messages?limit&before_seq` → `{results, has_more_before}`.
    public func messages(in conversation: ConversationKey, olderThan cursor: String?) async throws -> MessagePage {
        var items = [URLQueryItem(name: "limit", value: "50")]
        if let cursor { items.append(.init(name: "before_seq", value: cursor)) }
        let query = items
        let path = "/conversations/\(conversation.id.urlPathEscaped)"
        // `getConversation` carries `peer_read_seq`: my messages up to it are read (the site's "read" tick).
        async let page = chatRequest("GET", path + "/messages", query: query)
        async let detail = cursor == nil ? try? chatRequest("GET", path) : nil
        let json = try await page
        let peerRead = await detail.flatMap { ($0["conversation"] ?? $0)["peer_read_seq"]?.int }
        let messages = json.listItems.compactMap { Self.message($0, in: conversation) }
            .map { message in message.readByPeer(peerRead.map { (message.seq ?? .max) <= $0 } ?? false) }
            .sorted { ($0.seq ?? 0) < ($1.seq ?? 0) }
        let older = (json["has_more_before"]?.bool == true) ? messages.first?.seq.map(String.init) : nil
        return MessagePage(messages: messages, olderCursor: older)
    }

    /// Message fields read by the web client: `seq`, `client_id`, `kind`, `text`, `created`, `mine`, `user`,
    /// `attachments[{kind, url, thumb_url, width, height}]`, `reply_to`, `reactions`.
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
        var message = ChatMessage(id: id, conversation: conversation, text: deleted ? L10n.t("chat.deleted") : text,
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

    /// `client_id` makes the send idempotent on the server, so a retry after an uncertain outcome is safe.
    public func send(_ text: String, to conversation: ConversationKey, clientID: String) async throws -> ChatMessage {
        guard conversation.site == .makalam else { throw APIError.notSupported("error.wrongsite") }
        let body: JSONValue = .object([
            "client_id": .string(clientID), "kind": .string("text"), "text": .string(text),
            "reply_to_seq": .null, "attachment_ids": .array([]), "post_id": .null,
        ])
        let json = try await chatRequest("POST", "/conversations/\(conversation.id.urlPathEscaped)/messages", body: body)
        guard var message = Self.message(json, in: conversation) else { throw APIError.decoding("message") }
        message.isMine = true
        message.clientID = message.clientID ?? clientID
        message.delivery = .sent
        return message
    }

    /// Photos: each file goes to `POST /conversations/{id}/media` (multipart `file`, `kind=image`) and the message
    /// is sent with kind `images` and their `attachment_ids`; a quoted message is `reply_to_seq`.
    public func send(_ outgoing: OutgoingMessage, to conversation: ConversationKey, clientID: String) async throws -> ChatMessage {
        guard conversation.site == .makalam else { throw APIError.notSupported("error.wrongsite") }
        guard outgoing.videos.isEmpty else { throw APIError.notSupported("chat.videos.unsupported") }
        var ids: [JSONValue] = []
        for (index, photo) in outgoing.photos.enumerated() {
            ids.append(try await uploadChatPhoto(photo, name: "photo-\(index + 1).jpg", to: conversation))
        }
        let body = Self.chatMessageBody(text: outgoing.text, clientID: clientID, attachmentIDs: ids, replyToSeq: outgoing.replyTo?.seq)
        let json = try await chatRequest("POST", "/conversations/\(conversation.id.urlPathEscaped)/messages", body: body)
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

    private func uploadChatPhoto(_ jpeg: Data, name: String, to conversation: ConversationKey) async throws -> JSONValue {
        guard session.account != nil else { throw APIError.signInRequired }
        var form = MultipartForm()
        form.file("file", filename: name, mime: "image/jpeg", data: jpeg)
        form.field("kind", "image")
        let (type, body) = form.finish()
        var r = URLRequest(url: URL(string: Self.base.absoluteString + "/chat-api/conversations/\(conversation.id.urlPathEscaped)/media")!)
        r.httpMethod = "POST"
        r.setValue(type, forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue(String(try await chatUser()), forHTTPHeaderField: "X-Chat-User")
        r.httpBody = body
        let result = try await http.send(r)
        if result.status == 401 || result.status == 403 { throw APIError.signInRequired }
        if result.status == 409, Self.chatErrorCode(result.data) == "user_mismatch" {
            chatUserID = nil
            throw APIError.http(status: 409, message: L10n.t("chat.userMismatch"))
        }
        let json = try Self.json(result)
        guard let id = json["id"] else { throw APIError.decoding("chat media") }
        return id
    }

    /// `DELETE /chat-api/conversations/{id}/messages/{seq}` (the site deletes by sequence number).
    public func deleteMessage(_ message: ChatMessage) async throws {
        guard message.conversation.site == .makalam, let seq = message.seq else { throw APIError.notSupported("chat.action.unsupported") }
        _ = try await chatRequest("DELETE", "/conversations/\(message.conversation.id.urlPathEscaped)/messages/\(seq)")
    }

    /// `POST /chat-api/conversations/{id}/messages/{seq}/reactions {emoji, on}` → `{reactions}`.
    public func react(to message: ChatMessage, emoji: String, on: Bool) async throws -> [Reaction]? {
        guard message.conversation.site == .makalam, let seq = message.seq else { throw APIError.notSupported("chat.action.unsupported") }
        let json = try await chatRequest("POST", "/conversations/\(message.conversation.id.urlPathEscaped)/messages/\(seq)/reactions",
                                         body: .object(["emoji": .string(emoji), "on": .bool(on)]))
        return json["reactions"]?.array.map { Reaction.grouped($0, me: nil) }
    }

    /// Connection token (`POST /chat-api/realtime/token`) and channel token (`POST …/typing-token` →
    /// `{channel, token}`), as the site's chat gets them before subscribing to `typing:{id}`.
    public func typingCredentials(for conversation: ConversationKey) async throws -> TypingCredentials {
        guard session.account != nil else { throw APIError.signInRequired }
        async let connection = chatRequest("POST", "/realtime/token", bindUser: false)
        async let typing = chatRequest("POST", "/conversations/\(conversation.id.urlPathEscaped)/typing-token")
        let token = try await connection
        let channel = try await typing
        guard let connectionToken = token["token"]?.text, let user = Self.jwtSubject(connectionToken),
              let channelName = channel["channel"]?.text, let channelToken = channel["token"]?.text else {
            throw APIError.decoding("typing token")
        }
        return TypingCredentials(connectionToken: connectionToken, channel: channelName, channelToken: channelToken,
                                 myUserID: String(user))
    }

    public func markRead(_ conversation: ConversationKey, upTo message: ChatMessage?) async {
        guard let seq = message?.seq else { return }
        _ = try? await chatRequest("POST", "/conversations/\(conversation.id.urlPathEscaped)/read", body: .object(["seq": .number(Double(seq))]))
    }

    // MARK: - Post and profile actions

    /// `POST /posts/action {intent, …}` like the site's `h(intent, payload)`; the answer is `{…}` of the post.
    private func postAction(_ intent: String, _ fields: [String: JSONValue]) async throws -> JSONValue {
        guard session.account != nil else { throw APIError.signInRequired }
        var body = fields
        body["intent"] = .string(intent)
        var r = URLRequest.json("POST", Self.base.appendingPathComponent("posts/action"), body: .object(body))
        addCSRF(&r, token: http.cookieValue("csrftoken", for: Self.base), referer: "/")
        let result = try await http.send(r)
        switch result.status {
        case 200, 201, 204: return (try? JSONValue(data: result.data)) ?? .null
        case 401: throw APIError.signInRequired
        case 403 where Self.chatErrorCode(result.data) == nil: throw APIError.signInRequired
        default: throw APIError.http(status: result.status, message: Self.detail(result.data))
        }
    }

    private static func rawPostID(_ id: String) -> JSONValue {
        Int(id).map { .number(Double($0)) } ?? .string(id)
    }

    private static func postID(_ item: FeedItem) -> JSONValue {
        rawPostID(item.key.id)
    }

    /// `intent: like {id, value}` → `{is_liked, like_count}`.
    public func setLike(_ item: FeedItem, on: Bool) async throws -> PostState? {
        let body = try await postAction("like", ["id": Self.postID(item), "value": .bool(on)])
        return PostState(liked: body["is_liked"]?.bool ?? on, likeCount: body["like_count"]?.int)
    }

    /// Replies on Makalam are posts; like/unlike uses the same `POST /posts/action` `like` intent.
    public func setCommentLike(_ comment: Comment, on post: FeedItem, on: Bool) async throws -> CommentLikeState {
        let body = try await postAction("like", ["id": Self.rawPostID(comment.key.id), "value": .bool(on)])
        return CommentLikeState(liked: body["is_liked"]?.bool ?? on, likeCount: body["like_count"]?.int)
    }

    /// Replies on Makalam are posts; deleting uses the same `POST /posts/action` `delete` intent.
    public func deleteComment(_ comment: Comment, on post: FeedItem) async throws {
        _ = try await postAction("delete", ["id": Self.rawPostID(comment.key.id)])
    }

    /// `intent: repost {id, value}` → `{is_reposted, repost_count}`.
    public func setRepost(_ item: FeedItem, on: Bool) async throws -> PostState? {
        let body = try await postAction("repost", ["id": Self.postID(item), "value": .bool(on)])
        return PostState(reposted: body["is_reposted"]?.bool ?? on, repostCount: body["repost_count"]?.int)
    }

    /// `intent: vote {id, option}` → the poll.
    public func vote(_ item: FeedItem, option: String) async throws -> Poll? {
        let body = try await postAction("vote", ["id": Self.postID(item), "option": Int(option).map { .number(Double($0)) } ?? .string(option)])
        return Self.poll(body["poll"] ?? body)
    }

    /// `intent: delete {id}`.
    public func deletePost(_ item: FeedItem) async throws {
        _ = try await postAction("delete", ["id": Self.postID(item)])
    }

    /// `intent: edit {id, content, image_alts, link_card_off}` (the composer's `zt`); photos stay as they are.
    public func editPost(_ item: FeedItem, text: String) async throws -> FeedItem? {
        let body = try await postAction("edit", [
            "id": Self.postID(item), "content": .string(text.trimmingCharacters(in: .whitespacesAndNewlines)),
            "image_alts": .array(item.images.map { .string($0.alt ?? "") }), "link_card_off": .bool(item.link == nil),
        ])
        guard var updated = Self.item(body["post"] ?? body) else { return nil }
        updated.repostedBy = item.repostedBy
        return updated
    }

    /// `POST /accounts/follow/` (form: `username`, `follow`, `was`) → `{ok, …}`; private accounts become "requested".
    public func setFollow(_ profile: Profile, on: Bool) async throws -> FollowState {
        guard session.account != nil else { throw APIError.signInRequired }
        var form = MultipartForm()
        form.field("username", profile.username)
        form.field("follow", on ? "true" : "false")
        form.field("was", (profile.followState ?? .none).rawValue)
        let (type, body) = form.finish()
        var r = URLRequest(url: Self.base.appendingPathComponent("accounts/follow/"))
        r.httpMethod = "POST"
        r.setValue(type, forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        addCSRF(&r, token: http.cookieValue("csrftoken", for: Self.base), referer: "/@\(profile.username)/")
        r.httpBody = body
        let result = try await http.send(r)
        if result.status == 401 { throw APIError.signInRequired }
        let json = (try? JSONValue(data: result.data)) ?? .null
        guard (200..<300).contains(result.status), json["ok"]?.bool != false else {
            throw APIError.http(status: result.status, message: Self.detail(result.data))
        }
        if let state = (json["state"] ?? json["follow_state"])?.text, let known = FollowState(rawValue: state) { return known }
        return on ? (profile.isPrivate ? .requested : .following) : .none
    }

    // MARK: - Search and tags

    /// First page from the `/search/` loader (`results.page`), next pages from
    /// `/social/page?source=search&tab&q&cursor` (checked live: page 2 has no overlap).
    public func search(_ query: String, scope: SearchScope, cursor: String?) async throws -> SearchPage {
        let page: JSONValue
        if let cursor {
            page = try await socialPage(["source": "search", "tab": scope.rawValue, "q": query, "cursor": cursor])
        } else {
            let q = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "tab", value: scope.rawValue)]
            var c = URLComponents(); c.queryItems = q
            let root = try await loader("/search/", query: c.percentEncodedQuery, route: "routes/search")
            guard let results = TurboStream.routeData(root, route: "routes/search")?["results"] else {
                throw APIError.decoding("search")
            }
            page = results["page"] ?? results
        }
        return Self.searchPage(page, scope: scope)
    }

    static func searchPage(_ page: JSONValue, scope: SearchScope) -> SearchPage {
        let rows = page.first("results", "items")?.array ?? []
        let next = page["next"]?.text
        switch scope {
        case .people: return SearchPage(people: rows.map { author($0) }, nextCursor: next)
        case .posts: return SearchPage(items: rows.compactMap { item($0["post"] ?? $0) }, nextCursor: next)
        case .articles: return SearchPage(items: rows.compactMap(articleItem), nextCursor: next)
        }
    }

    /// Article row of search and tag lists: `{id, title, path, author, excerpt, banner, read_time, like_count}`.
    static func articleItem(_ a: JSONValue) -> FeedItem? {
        if a["post"] != nil || a["content"] != nil { return item(a["post"] ?? a) }
        guard let id = a["id"]?.text, let path = a["path"]?.text, let url = absolute(path) else { return nil }
        return FeedItem(key: ItemKey(site: .makalam, id: id), kind: .article, author: author(a["author"]),
                        publishedAt: a.first("published_date", "published", "created")?.date ?? Date(timeIntervalSince1970: 1),
                        text: a["excerpt"]?.string ?? "", title: a["title"]?.text,
                        coverURL: absolute(a.first("banner", "cover")?.text), likeCount: a["like_count"]?.int,
                        readMinutes: a.first("read_time", "read_minutes")?.int, webURL: url, detailRef: path)
    }

    /// `/tags/{slug}/` loader (`screen.list {kind, results, next}`), next pages `/social/page?source=tag&tag&tab&cursor`.
    public func tagPage(_ tag: String, cursor: String?) async throws -> SourcePage {
        // The site links `/tags/{text after #}/` as written; it is not lower-cased here.
        let slug = String(tag.drop { $0 == "#" }).trimmingCharacters(in: CharacterSet(charactersIn: ".,!?:;"))
        let list: JSONValue
        if let cursor {
            list = try await socialPage(["source": "tag", "tag": slug, "tab": "latest", "cursor": cursor])
        } else {
            let root: JSONValue
            do {
                root = try await loader("/tags/\(slug.urlPathEscaped)/", query: "tab=latest", route: "routes/tag")
            } catch APIError.http(status: 404, _) {
                // No such tag on Makalam (it may exist only on Teswirler): an empty list, not an error.
                return SourcePage(items: [], nextCursor: nil, hasMore: false)
            }
            guard let screen = TurboStream.routeData(root, route: "routes/tag")?["screen"] else { throw APIError.decoding("tag") }
            list = screen["list"] ?? screen
        }
        let rows = list.first("results", "items")?.array ?? []
        let items = rows.compactMap { row -> FeedItem? in
            if row["post"] != nil { return Self.item(entry: row) }
            return row["title"] != nil && row["content"] == nil ? Self.articleItem(row) : Self.item(row)
        }
        let next = list["next"]?.text
        return SourcePage(items: items, nextCursor: next, hasMore: next != nil, oldestDate: items.map(\.publishedAt).min())
    }

    private func socialPage(_ params: [String: String]) async throws -> JSONValue {
        var c = URLComponents(string: Self.base.absoluteString + "/social/page")!
        c.queryItems = params.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        let json = try Self.json(try await http.send(.get(c.url!)))
        return json["page"] ?? json
    }

    // MARK: - Chat requests and people

    /// `POST /chat-api/conversations/{id}/accept` or `/decline` (requests folder).
    public func answerRequest(_ conversation: ConversationKey, accept: Bool) async throws {
        _ = try await chatRequest("POST", "/conversations/\(conversation.id.urlPathEscaped)/\(accept ? "accept" : "decline")")
    }

    /// `GET /chat-api/people?q` → `{results}` (the chat's "new message" search).
    public func chatPeople(_ query: String) async throws -> [Author] {
        let json = try await chatRequest("GET", "/people", query: [.init(name: "q", value: query)])
        return json.listItems.map { Self.author($0) }
    }

    // MARK: - Profiles

    /// `GET /@{username}/_.data` (route `routes/profile-or-article`): `profile`, `privacy` and the first page
    /// of the tab. Other tabs: `?tab=replies|reposts`; next pages: `/feed/page/?source={tab}&username&cursor`.
    public func profile(username: String) async throws -> Profile {
        let root = try await loader("/@\(username.urlPathEscaped)/", route: "routes/profile-or-article")
        guard let data = TurboStream.routeData(root, route: "routes/profile-or-article"),
              let profile = Self.profile(data) else { throw APIError.decoding("profile") }
        return profile
    }

    static func profile(_ data: JSONValue) -> Profile? {
        guard let p = data["profile"], let username = p["username"]?.text else { return nil }
        let privacy = data["privacy"]
        let first = p["first_name"]?.text ?? ""
        let last = p["last_name"]?.text ?? ""
        let name = p["name"]?.text ?? [first, last].filter { !$0.isEmpty }.joined(separator: " ")
        let canView = privacy?["can_view_content"]?.bool ?? p["can_view_content"]?.bool ?? true
        return Profile(
            site: .makalam, userID: p["id"]?.text, username: username, name: name, avatarURL: absolute(p["avatar"]?.text),
            bio: p["biography"]?.text, subtitle: p["profession"]?.text,
            followers: p["followers_count"]?.int, following: p["following_count"]?.int,
            posts: p["ideas_count"]?.int, articles: p["articles_count"]?.int,
            isPrivate: p["is_private"]?.bool ?? false, canViewContent: canView,
            conversationID: (privacy?["message_conversation_id"] ?? p["message_conversation_id"])?.text,
            canMessage: privacy?["can_message"]?.bool ?? p["can_message"]?.bool ?? false,
            tabs: [.posts, .replies, .reposts], webURL: absolute("/@\(username)/") ?? base,
            firstPage: canView ? data["posts"].map { page(from: $0, kind: nil) } : nil)
            .with(follow: FollowState(rawValue: (privacy?["follow_state"] ?? p["follow_state"])?.text ?? "")
                  ?? p["is_following"]?.bool.map { $0 ? .following : FollowState.none })
    }

    public func profileItems(username: String, tab: ProfileTab, cursor: String?) async throws -> SourcePage {
        let source = tab == .posts || tab == .articles ? "posts" : tab.rawValue
        if let cursor {
            var components = URLComponents(string: Self.base.absoluteString + "/feed/page/")!
            components.queryItems = [.init(name: "source", value: source), .init(name: "cursor", value: cursor),
                                     .init(name: "username", value: username)]
            let result = try await http.send(.get(components.url!))
            let feed = try Self.json(result)
            if feed["error"]?.bool == true { throw APIError.http(status: result.status, message: nil) }
            return Self.page(from: feed, kind: tab == .articles ? .article : nil)
        }
        let root = try await loader("/@\(username.urlPathEscaped)/", query: tab == .posts ? nil : "tab=\(source)",
                                    route: "routes/profile-or-article")
        guard let data = TurboStream.routeData(root, route: "routes/profile-or-article"), let posts = data["posts"] else {
            throw APIError.decoding("profile posts")
        }
        return Self.page(from: posts, kind: tab == .articles ? .article : nil)
    }

    /// Existing conversation (`message_conversation_id`) or `POST /chat-api/conversations {username}`.
    public func startConversation(with profile: Profile) async throws -> Conversation {
        let peer = Author(id: profile.userID, username: profile.username, name: profile.name, avatarURL: profile.avatarURL)
        if let id = profile.conversationID {
            return Conversation(key: ConversationKey(site: .makalam, id: id), title: profile.displayName, peer: peer,
                                lastMessageText: nil, lastMessageAt: nil)
        }
        let json = try await chatRequest("POST", "/conversations", body: .object(["username": .string(profile.username)]))
        guard var conversation = Self.conversation(json["conversation"] ?? json) else { throw APIError.decoding("conversation") }
        if conversation.peer == nil { conversation.peer = peer; conversation.title = profile.displayName }
        return conversation
    }

    // MARK: - Notifications

    /// The root loader of a signed-in page carries `unreadCount` (notifications) and `chatUnread`, the same
    /// numbers the web header shows. Makalam's own push is Web Push for browsers only (`/notifications/push/`).
    /// Counters from the root loader and, in parallel, the newest notifications, so alerts can say what happened.
    public func activity() async throws -> ActivitySummary {
        guard session.account != nil else { throw APIError.signInRequired }
        async let rootData = loader("/")
        async let firstPage = try? notificationPage(cursor: nil)
        guard let data = TurboStream.routeData(try await rootData, route: "root"), data["user"]?.object != nil else {
            throw APIError.signInRequired
        }
        var summary = Self.activity(fromRoot: data)
        summary.recent = await firstPage?.items ?? []
        return summary
    }

    // MARK: - Notification list (`routes/notifications`)

    /// First page from the `/notifications/` loader (`inbox: {filter, page: {results, next}}`), next pages from
    /// `/notifications/page/?filter=all&cursor` — the calls of the site's notifications page.
    public func notificationPage(cursor: String?) async throws -> NotificationPage {
        guard session.account != nil else { throw APIError.signInRequired }
        let page: JSONValue
        if let cursor {
            var components = URLComponents(string: Self.base.absoluteString + "/notifications/page/")!
            components.queryItems = [.init(name: "filter", value: "all"), .init(name: "cursor", value: cursor)]
            let json = try Self.json(try await http.send(.get(components.url!)))
            page = json["page"] ?? json["inbox"]?["page"] ?? json
        } else {
            let root = try await loader("/notifications/", route: "routes/notifications")
            guard let inbox = TurboStream.routeData(root, route: "routes/notifications")?["inbox"] else {
                throw APIError.decoding("notifications")
            }
            page = inbox["page"] ?? inbox
        }
        return Self.notificationPage(page)
    }

    static func notificationPage(_ page: JSONValue) -> NotificationPage {
        let rows = page.first("results", "items")?.array ?? []
        return NotificationPage(items: rows.compactMap(notification), nextCursor: page["next"]?.text)
    }

    /// Fields read by the site's inbox: `id`, `type`, `actors[{username, name, avatar}]`, `actor_count`,
    /// `target{kind, path, title, content, url}`, `latest_at`, `read_at`.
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

    /// `POST /notifications/act/` (form fields), as the site's inbox: `intent=read, id, kind` / `intent=read-all, until`.
    public func markNotificationRead(_ notification: SiteNotification) async {
        let kind = notification.id.hasPrefix("b") ? "broadcast" : "notification"
        await notificationAct(["intent": "read", "id": String(notification.id.dropFirst()), "kind": kind])
    }

    public func markAllNotificationsRead(upTo latest: SiteNotification?) async {
        guard let date = latest?.createdAt else { return }
        await notificationAct(["intent": "read-all", "until": ISO8601DateFormatter().string(from: date)])
    }

    private func notificationAct(_ fields: [String: String]) async {
        guard session.account != nil else { return }
        var form = MultipartForm()
        for (name, value) in fields.sorted(by: { $0.key < $1.key }) { form.field(name, value) }
        let (type, body) = form.finish()
        var r = URLRequest(url: Self.base.appendingPathComponent("notifications/act/"))
        r.httpMethod = "POST"
        r.setValue(type, forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.httpBody = body
        _ = try? await http.send(r)
    }

    static func activity(fromRoot data: JSONValue) -> ActivitySummary {
        let chats = data["chatUnread"]
        return ActivitySummary(site: .makalam, unreadNotifications: data["unreadCount"]?.int,
                               unreadChats: chats?.int ?? chats?.first("count", "unread", "total", "conversations")?.int)
    }

    // MARK: - Transport

    /// `path` is a canonical site path (`/`, `/@user/post/1`, `/slug-12/`).
    /// `route` asks the server for that route's loader only (`_routes`, the single-fetch parameter the site's
    /// client uses on revalidation): the root loader (user, counters, rules, trends) is skipped.
    /// Follows same-site `SingleFetchRedirect` responses (e.g. canonical username or `/post/{id}` redirects)
    /// up to `redirectsRemaining` hops.
    func loader(_ path: String, query: String? = nil, route: String? = nil, redirectsRemaining: Int = 3) async throws -> JSONValue {
        let dataPath = Self.dataPath(for: path)
        guard var components = URLComponents(url: Self.base, resolvingAgainstBaseURL: false) else {
            throw APIError.decoding("url")
        }
        let decodedPath = dataPath.removingPercentEncoding ?? dataPath
        components.path = decodedPath.hasPrefix("/") ? decodedPath : "/" + decodedPath
        var params = query.map { [$0] } ?? []
        if let route { params.append("_routes=" + (route.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? route)) }
        if !params.isEmpty { components.percentEncodedQuery = params.joined(separator: "&") }
        guard let url = components.url else { throw APIError.decoding("url") }
        let result = try await http.send(.get(url, accept: "text/x-script"))
        guard (200..<300).contains(result.status) || result.status == 202 else {
            throw APIError.http(status: result.status, message: nil)
        }
        do {
            return try TurboStream.decode(result.data)
        } catch TurboStream.DecodeError.redirect(let target) {
            if target.hasPrefix("/login") { throw APIError.signInRequired }
            guard redirectsRemaining > 0, let next = Self.sameSiteRedirectTarget(target) else {
                throw APIError.http(status: 404, message: nil)
            }
            if next.path.hasPrefix("/login") { throw APIError.signInRequired }
            if Self.dataPath(for: next.path) == dataPath && next.query == query {
                throw APIError.http(status: 404, message: nil)
            }
            return try await loader(next.path, query: next.query, route: route, redirectsRemaining: redirectsRemaining - 1)
        } catch {
            throw APIError.decoding("turbo-stream")
        }
    }

    static func sameSiteRedirectTarget(_ target: String) -> (path: String, query: String?)? {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("/") {
            let noFragment = trimmed.split(separator: "#", maxSplits: 1).first.map(String.init) ?? trimmed
            let parts = noFragment.split(separator: "?", maxSplits: 1).map(String.init)
            let path = parts[0].isEmpty ? "/" : parts[0]
            let query = parts.count == 2 && !parts[1].isEmpty ? parts[1] : nil
            return (path, query)
        }
        guard let url = URL(string: trimmed),
              let host = url.host?.lowercased(),
              host == "makalam.com" || host.hasSuffix(".makalam.com") else {
            return nil
        }
        let path = url.path.isEmpty ? "/" : url.path
        return (path, url.query)
    }

    /// React Router single-fetch URL: `/` → `/_.data`, `/a/` → `/a/_.data`, `/a` → `/a.data`.
    static func dataPath(for path: String) -> String {
        let noQuery = path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? path
        let clean = noQuery.split(separator: "#", maxSplits: 1).first.map(String.init) ?? noQuery
        if clean.isEmpty || clean == "/" { return "/_.data" }
        return clean.hasSuffix("/") ? clean + "_.data" : clean + ".data"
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
