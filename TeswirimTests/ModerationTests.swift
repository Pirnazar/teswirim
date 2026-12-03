import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
#if SWIFT_PACKAGE
@testable import TeswirimCore
#else
@testable import Teswirim
#endif

/// Programmable mock server for Teswirler moderation endpoints, role refresh, 401/403 and timeouts.
final class ModerationMockServer: URLProtocol {
    struct RecordedRequest: Sendable {
        let method: String
        let path: String
        let query: String
        let authHeader: String?
        let bodyData: Data
        var bodyJSON: JSONValue? { try? JSONValue(data: bodyData) }
    }

    enum Reply: Sendable {
        case json(Int, String)
        case error(Error)
    }

    private static let lock = NSLock()
    private static var handler: (@Sendable (RecordedRequest) -> Reply)?
    private(set) static var requests: [RecordedRequest] = []

    static func reset(handler: @escaping @Sendable (RecordedRequest) -> Reply) {
        lock.lock()
        defer { lock.unlock() }
        self.requests = []
        self.handler = handler
    }

    static func recorded() -> [RecordedRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    private func readBody() -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }

    override func startLoading() {
        let components = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        let recorded = RecordedRequest(
            method: request.httpMethod ?? "GET",
            path: components?.path ?? "",
            query: components?.percentEncodedQuery ?? "",
            authHeader: request.value(forHTTPHeaderField: "Authorization"),
            bodyData: readBody()
        )
        Self.lock.lock()
        Self.requests.append(recorded)
        let currentHandler = Self.handler
        Self.lock.unlock()

        let reply = currentHandler?(recorded) ?? .json(200, #"{"data":{}}"#)
        switch reply {
        case .error(let error):
            client?.urlProtocol(self, didFailWithError: error)
        case .json(let status, let text):
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(text.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

final class ModerationTests: XCTestCase {
    private func makeClient(role: AccountRole? = .moderator, access: String = "tok-1", refresh: String = "ref-1") -> (TeswirlerClient, SessionVault, Account) {
        let account = Account(site: .teswirler, userID: "mod-1", username: "moduser", name: "Moderator", role: role)
        let vault = SessionVault(store: MemorySecretStore(), site: .teswirler)
        vault.save(StoredSession(accessToken: access, refreshToken: refresh, account: account))
        let http = SiteHTTP(protocolClasses: [ModerationMockServer.self])
        return (TeswirlerClient(vault: vault, http: http), vault, account)
    }

    private func makePikir(site: Site = .teswirler, id: String = "pikir-1", author: String = "alice") -> FeedItem {
        var item = FeedItem(
            key: ItemKey(site: site, id: id),
            kind: .pikir,
            author: Author(id: "u-alice", username: author, name: "Alice"),
            publishedAt: Date(timeIntervalSince1970: 1_700_000_000),
            text: "Test pikir",
            webURL: site.webBase.appendingPathComponent("pikirler").appendingPathComponent(id),
            detailRef: id
        )
        item.isHiddenByModeration = false
        return item
    }

    private func makeArticle(site: Site = .teswirler, id: String = "blog-uuid-1", slug: String = "test-blog",
                             recommended: Bool? = false) -> FeedItem {
        var item = FeedItem(
            key: ItemKey(site: site, id: id),
            kind: .article,
            author: Author(id: "u-alice", username: "alice", name: "Alice"),
            publishedAt: Date(timeIntervalSince1970: 1_700_000_000),
            text: "Excerpt",
            title: "Title",
            webURL: site.webBase.appendingPathComponent(slug),
            detailRef: slug
        )
        item.isRecommended = recommended
        item.isHiddenByModeration = false
        return item
    }

    private func makeComment(site: Site = .teswirler, id: String = "c-1") -> Comment {
        Comment(
            key: ItemKey(site: site, id: id),
            author: Author(id: "u-bob", username: "bob", name: "Bob"),
            text: "Comment body",
            createdAt: Date(timeIntervalSince1970: 1_700_000_100)
        )
    }

    // MARK: - Role & Site Access

    func testAccessByRoleAndSite() {
        let teswirlerUser = Account(site: .teswirler, userID: "u1", username: "user", name: "User", role: .user)
        let teswirlerMod = Account(site: .teswirler, userID: "m1", username: "mod", name: "Mod", role: .moderator)
        let teswirlerAdmin = Account(site: .teswirler, userID: "a1", username: "admin", name: "Admin", role: .admin)
        let teswirlerUnknown = Account(site: .teswirler, userID: "x1", username: "other", name: "Other", role: .other("VIP"))
        let makalamMod = Account(site: .makalam, userID: "mk1", username: "mk", name: "MK", role: .moderator)

        // Site & role gating
        XCTAssertFalse(ModerationPolicy.canModerate(account: nil, targetSite: .teswirler))
        XCTAssertFalse(ModerationPolicy.canModerate(account: teswirlerUser, targetSite: .teswirler))
        XCTAssertFalse(ModerationPolicy.canModerate(account: teswirlerUnknown, targetSite: .teswirler))
        XCTAssertTrue(ModerationPolicy.canModerate(account: teswirlerMod, targetSite: .teswirler))
        XCTAssertTrue(ModerationPolicy.canModerate(account: teswirlerAdmin, targetSite: .teswirler))

        // Makalam content and Makalam accounts are always excluded
        XCTAssertFalse(ModerationPolicy.canModerate(account: teswirlerMod, targetSite: .makalam))
        XCTAssertFalse(ModerationPolicy.canModerate(account: teswirlerAdmin, targetSite: .makalam))
        XCTAssertFalse(ModerationPolicy.canModerate(account: makalamMod, targetSite: .teswirler))
        XCTAssertFalse(ModerationPolicy.canModerate(account: makalamMod, targetSite: .makalam))

        // Content & link stub checks
        let tPikir = makePikir(site: .teswirler)
        let mPikir = makePikir(site: .makalam)
        let stub = FeedItem(
            key: ItemKey(site: .teswirler, id: "slug-only"),
            kind: .article,
            author: Author(username: "", name: ""),
            publishedAt: Date(timeIntervalSince1970: 0),
            text: "",
            webURL: URL(string: "https://teswirler.com/slug-only")!,
            detailRef: "slug-only"
        )
        XCTAssertTrue(ModerationPolicy.canModerateContent(account: teswirlerMod, item: tPikir))
        XCTAssertFalse(ModerationPolicy.canModerateContent(account: teswirlerMod, item: mPikir))
        XCTAssertFalse(ModerationPolicy.canModerateContent(account: teswirlerUser, item: tPikir))
        XCTAssertFalse(ModerationPolicy.canModerateContent(account: teswirlerMod, item: stub), "unresolved link stub has no reliable ID")

        // Comment checks
        let tComment = makeComment(site: .teswirler)
        let mComment = makeComment(site: .makalam)
        XCTAssertTrue(ModerationPolicy.canModerateComment(account: teswirlerMod, comment: tComment, on: tPikir))
        XCTAssertFalse(ModerationPolicy.canModerateComment(account: teswirlerMod, comment: mComment, on: mPikir))
        XCTAssertFalse(ModerationPolicy.canModerateComment(account: teswirlerMod, comment: tComment, on: mPikir))

        // User block role restrictions: only regular USER accounts, never self/MODERATOR/ADMIN/unknown
        let regularUser = ModerationUserStatus(userID: "u2", username: "regular", name: "Regular", role: .user, blocked: false)
        let otherMod = ModerationUserStatus(userID: "m2", username: "mod2", name: "Mod2", role: .moderator, blocked: false)
        let adminUser = ModerationUserStatus(userID: "a2", username: "admin2", name: "Admin2", role: .admin, blocked: false)
        let unknownRoleUser = ModerationUserStatus(userID: "u3", username: "mystery", name: "Mystery", role: nil, blocked: false)
        let selfUser = ModerationUserStatus(userID: "m1", username: "mod", name: "Mod", role: .user, blocked: false)

        XCTAssertTrue(ModerationPolicy.canModerateUser(account: teswirlerMod, target: regularUser))
        XCTAssertTrue(ModerationPolicy.canModerateUser(account: teswirlerAdmin, target: regularUser))
        XCTAssertFalse(ModerationPolicy.canModerateUser(account: teswirlerMod, target: otherMod))
        XCTAssertFalse(ModerationPolicy.canModerateUser(account: teswirlerMod, target: adminUser))
        XCTAssertFalse(ModerationPolicy.canModerateUser(account: teswirlerMod, target: unknownRoleUser))
        XCTAssertFalse(ModerationPolicy.canModerateUser(account: teswirlerMod, target: selfUser))
        XCTAssertFalse(ModerationPolicy.canModerateUser(account: teswirlerUser, target: regularUser))
    }

    // MARK: - Legacy Session Decoding & Role Refresh

    func testLegacySessionDecodingAndRoleRefresh() async throws {
        // Legacy StoredSession JSON saved before `Account.role` existed
        let legacyJSON = #"""
        {"accessToken":"legacy-tok","refreshToken":"legacy-ref","account":{"site":"teswirler","userID":"u-42","username":"oldmod","name":"Old Mod"}}
        """#
        let store = MemorySecretStore()
        store.write(Data(legacyJSON.utf8), account: "teswirler.session")
        let vault = SessionVault(store: store, site: .teswirler)

        let decoded = try XCTUnwrap(vault.load(), "legacy session without role must decode")
        XCTAssertEqual(decoded.account?.userID, "u-42")
        XCTAssertEqual(decoded.account?.username, "oldmod")
        XCTAssertNil(decoded.account?.role)
        XCTAssertEqual(decoded.account?.canModerateTeswirler, false)

        ModerationMockServer.reset { req in
            if req.path == "/auth/me" {
                return .json(200, #"{"data":{"id":"u-42","username":"oldmod","name":"Old Mod","role":"MODERATOR"}}"#)
            }
            return .json(404, #"{}"#)
        }

        let client = TeswirlerClient(vault: vault, http: SiteHTTP(protocolClasses: [ModerationMockServer.self]))
        let restored = await client.restoredAccount()
        XCTAssertNil(restored?.role)

        let refreshed = try await client.refreshAccount()
        XCTAssertEqual(refreshed?.role, .moderator)
        XCTAssertEqual(refreshed?.canModerateTeswirler, true)
        XCTAssertEqual(vault.load()?.account?.role, .moderator, "updated role is persisted")
    }

    // MARK: - Payload Encoding & Integer Serialization

    func testModerationPayloadAndIntegerSerialization() throws {
        // Without a rule, `ruleNo` and `strike` must be omitted even when `strike` is true
        let withoutRule = ModerationActionPayload(reason: "  internal note  ", ruleNo: nil, strike: true)
            .jsonBody(includeRule: true)
        XCTAssertEqual(withoutRule["reason"]?.text, "internal note")
        XCTAssertNil(withoutRule["ruleNo"])
        XCTAssertNil(withoutRule["strike"])

        // With a rule, both `ruleNo` and `strike` are included and `ruleNo` serializes as integer
        let withRule = ModerationActionPayload(reason: "Spam", ruleNo: 4, strike: true)
            .jsonBody(includeRule: true)
        let serializedRule = String(decoding: withRule.serialized(), as: UTF8.self)
            .replacingOccurrences(of: " ", with: "")
        XCTAssertTrue(serializedRule.contains("\"ruleNo\":4"), "ruleNo must serialize as integer: \(serializedRule)")
        XCTAssertFalse(serializedRule.contains("4.0"))
        XCTAssertEqual(withRule["strike"]?.bool, true)

        // Restore/unblock omits ruleNo & strike even if provided
        let restoreOnly = ModerationActionPayload(reason: "Restored", ruleNo: 2, strike: true)
            .jsonBody(includeRule: false)
        XCTAssertEqual(restoreOnly["reason"]?.text, "Restored")
        XCTAssertNil(restoreOnly["ruleNo"])
        XCTAssertNil(restoreOnly["strike"])

        // Recommend / unrecommend payloads
        let recommend = ModerationPolicy.recommendBody(recommended: true)
        let recText = String(decoding: recommend.serialized(), as: UTF8.self)
            .replacingOccurrences(of: " ", with: "")
        XCTAssertEqual(recommend["recommended"]?.bool, true)
        XCTAssertEqual(recommend["priority"]?.int, 0)
        XCTAssertTrue(recText.contains("\"priority\":0"), "priority must serialize as integer: \(recText)")
        XCTAssertFalse(recText.contains("0.0"))

        let unrecommend = ModerationPolicy.recommendBody(recommended: false)
        XCTAssertEqual(unrecommend["recommended"]?.bool, false)
        XCTAssertNil(unrecommend["priority"])
    }

    // MARK: - Comment Deletion Routes

    func testCommentDeletionUsesDistinctRoutesForPikirAndBlog() async throws {
        ModerationMockServer.reset { _ in .json(200, #"{"data":{"ok":true}}"#) }
        let (client, _, _) = makeClient()
        let pikir = makePikir(id: "p-1")
        let article = makeArticle(id: "b-1")
        let pikirComment = makeComment(id: "pc-77")
        let blogComment = makeComment(id: "bc-88")

        try await client.deleteModerationComment(
            pikirComment, on: pikir,
            payload: ModerationActionPayload(reason: "Abuse", ruleNo: 2, strike: true)
        )
        try await client.deleteModerationComment(
            blogComment, on: article,
            payload: ModerationActionPayload(reason: "Off-topic", ruleNo: nil, strike: true)
        )

        let reqs = ModerationMockServer.recorded()
        XCTAssertEqual(reqs.count, 2)

        XCTAssertEqual(reqs[0].method, "DELETE")
        XCTAssertEqual(reqs[0].path, "/admin/pikir-comments/pc-77")
        XCTAssertEqual(reqs[0].bodyJSON?["reason"]?.text, "Abuse")
        XCTAssertEqual(reqs[0].bodyJSON?["ruleNo"]?.int, 2)
        XCTAssertEqual(reqs[0].bodyJSON?["strike"]?.bool, true)

        XCTAssertEqual(reqs[1].method, "DELETE")
        XCTAssertEqual(reqs[1].path, "/admin/blog-comments/bc-88")
        XCTAssertEqual(reqs[1].bodyJSON?["reason"]?.text, "Off-topic")
        XCTAssertNil(reqs[1].bodyJSON?["ruleNo"])
        XCTAssertNil(reqs[1].bodyJSON?["strike"])

        // Makalam comment must be rejected before hitting the network
        let makalamComment = makeComment(site: .makalam, id: "mc-1")
        let makalamPost = makePikir(site: .makalam, id: "mp-1")
        do {
            try await client.deleteModerationComment(makalamComment, on: makalamPost, payload: ModerationActionPayload())
            XCTFail("expected error for Makalam comment")
        } catch let error as APIError {
            XCTAssertEqual(error, .notSupported("error.wrongsite"))
        }
        XCTAssertEqual(ModerationMockServer.recorded().count, 2)
    }

    // MARK: - Content & User Moderation Endpoints

    func testContentModerationEndpointsSeparateFromOwnDelete() async throws {
        ModerationMockServer.reset { _ in .json(200, #"{"data":{"ok":true}}"#) }
        let (client, _, _) = makeClient()
        let pikir = makePikir(id: "p-10")
        let article = makeArticle(id: "b-20")

        // Own delete uses non-admin route
        try await client.deletePost(pikir)
        // Moderation routes use /admin/...
        try await client.moderateContent(pikir, action: .hide, payload: ModerationActionPayload(reason: "Spam", ruleNo: 1, strike: false))
        try await client.moderateContent(pikir, action: .restore, payload: ModerationActionPayload(reason: "Appeal"))
        try await client.moderateContent(pikir, action: .delete, payload: ModerationActionPayload(reason: "Severe", ruleNo: 5, strike: true))
        try await client.moderateContent(article, action: .hide, payload: ModerationActionPayload())
        try await client.moderateContent(article, action: .restore, payload: ModerationActionPayload())
        try await client.moderateContent(article, action: .delete, payload: ModerationActionPayload())
        try await client.setArticleRecommended(article, recommended: true)
        try await client.setArticleRecommended(article, recommended: false)

        let reqs = ModerationMockServer.recorded()
        XCTAssertEqual(reqs.map { "\($0.method) \($0.path)" }, [
            "DELETE /pikirler/p-10",
            "PATCH /admin/pikirler/p-10/block",
            "PATCH /admin/pikirler/p-10/unblock",
            "DELETE /admin/pikirler/p-10",
            "PATCH /admin/blogs/b-20/block",
            "PATCH /admin/blogs/b-20/unblock",
            "DELETE /admin/blogs/b-20",
            "PATCH /admin/blogs/b-20/recommend",
            "PATCH /admin/blogs/b-20/recommend",
        ])
        XCTAssertEqual(reqs[1].bodyJSON?["ruleNo"]?.int, 1)
        XCTAssertEqual(reqs[1].bodyJSON?["strike"]?.bool, false)
        XCTAssertEqual(reqs[2].bodyJSON?["reason"]?.text, "Appeal")
        XCTAssertNil(reqs[2].bodyJSON?["ruleNo"])
        XCTAssertEqual(reqs[7].bodyJSON?["recommended"]?.bool, true)
        XCTAssertEqual(reqs[7].bodyJSON?["priority"]?.int, 0)
        XCTAssertEqual(reqs[8].bodyJSON?["recommended"]?.bool, false)
        XCTAssertNil(reqs[8].bodyJSON?["priority"])
    }

    func testRulesUsersPendingCountAndBlogStateParsing() async throws {
        ModerationMockServer.reset { req in
            switch req.path {
            case "/moderation/rules":
                return .json(200, #"{"data":[{"no":3,"title":"Spam"},{"no":1,"title":"Respect"}]}"#)
            case "/admin/reports/pending-count":
                return .json(200, #"{"data":{"count":7}}"#)
            case "/admin/users":
                return .json(200, #"{"data":{"items":[{"id":"u-99","username":"other","name":"Other","role":"USER","blocked":false},{"id":"u-100","username":"alice","name":"Alice","role":"USER","blocked":true}],"hasMore":false}}"#)
            case "/admin/users/u-100/block", "/admin/users/u-100/unblock":
                return .json(200, #"{"data":{"ok":true}}"#)
            default:
                return .json(404, #"{}"#)
            }
        }
        let (client, _, _) = makeClient()

        let rules = try await client.moderationRules()
        XCTAssertEqual(rules, [ModerationRule(no: 1, title: "Respect"), ModerationRule(no: 3, title: "Spam")])

        let pending = try await client.pendingReportsCount()
        XCTAssertEqual(pending, 7)

        let user = try await client.moderationUserStatus(username: "alice", userID: "u-100")
        XCTAssertEqual(user, ModerationUserStatus(userID: "u-100", username: "alice", name: "Alice", role: .user, blocked: true))

        let differentID = try await client.moderationUserStatus(username: "alice", userID: "old-alice-id")
        XCTAssertNil(differentID, "A matching username must not override a known ID")

        try await client.setUserBlocked("u-100", blocked: false, reason: "Verified")
        let unblockReq = try XCTUnwrap(ModerationMockServer.recorded().last)
        XCTAssertEqual(unblockReq.method, "PATCH")
        XCTAssertEqual(unblockReq.path, "/admin/users/u-100/unblock")
        XCTAssertEqual(unblockReq.bodyJSON?["reason"]?.text, "Verified")

        // Real blog fixture parses confirmed `isRecommended` and `isHiddenByModeration`
        let list = try JSONValue(data: fixture("teswirler-blogs.json"))
        let blogs = (list["data"]?["items"]?.array ?? []).compactMap(TeswirlerClient.blog)
        XCTAssertEqual(blogs.first?.isRecommended, true)
        XCTAssertEqual(blogs.first?.isHiddenByModeration, false)

        // Blog payload without `isRecommended` leaves it nil (unknown)
        let minimalBlog = try JSONValue(data: Data(#"""
        {"id":"b-min","slug":"min","title":"Min","publishedAt":"2026-11-22T00:00:00Z","author":{"username":"a"}}
        """#.utf8))
        let parsedMinimal = try XCTUnwrap(TeswirlerClient.blog(minimalBlog))
        XCTAssertNil(parsedMinimal.isRecommended)
    }

    // MARK: - Error Handling: 403 Role Refresh, 401 Recovery, Timeout Reconciliation

    func testServer403RefreshesRoleAndReportsFailure() async {
        ModerationMockServer.reset { req in
            if req.path == "/admin/pikirler/pikir-1/block" {
                return .json(403, #"{"message":"Forbidden resource"}"#)
            }
            if req.path == "/auth/me" {
                return .json(200, #"{"data":{"id":"mod-1","username":"moduser","name":"Moderator","role":"USER"}}"#)
            }
            return .json(404, #"{}"#)
        }
        let (client, vault, account) = makeClient(role: .moderator)
        let outcome = await ModerationCoordinator().moderateContent(
            makePikir(), action: .hide, payload: ModerationActionPayload(),
            account: account, client: client
        )
        guard case .failed(let error, let refreshed) = outcome else {
            return XCTFail("expected 403 failure, got \(outcome)")
        }
        XCTAssertEqual(error, .http(status: 403, message: "Forbidden resource"))
        XCTAssertEqual(refreshed?.role, .user, "403 must refresh role from /auth/me")
        XCTAssertEqual(vault.load()?.account?.role, .user, "downgraded role is persisted")
    }

    func testServer401RefreshesSessionAndRetriesAdminAction() async {
        ModerationMockServer.reset { req in
            if req.path == "/auth/refresh" {
                return .json(200, #"{"data":{"token":{"accessToken":"tok-2","refreshToken":"ref-2"}}}"#)
            }
            if req.path == "/admin/pikirler/pikir-1/block" {
                if req.authHeader == "Bearer tok-2" {
                    return .json(200, #"{"data":{"ok":true}}"#)
                }
                return .json(401, #"{"message":"Unauthorized"}"#)
            }
            return .json(404, #"{}"#)
        }
        let (client, vault, account) = makeClient(role: .moderator, access: "tok-1", refresh: "ref-1")
        let outcome = await ModerationCoordinator().moderateContent(
            makePikir(), action: .hide, payload: ModerationActionPayload(),
            account: account, client: client
        )
        guard case .confirmed(let status) = outcome else {
            return XCTFail("expected confirmed after 401 refresh, got \(outcome)")
        }
        XCTAssertEqual(status.isHidden, true)
        XCTAssertEqual(vault.load()?.accessToken, "tok-2")
    }

    func testIncompleteModerationLookupsDoNotConfirmDeletion() async throws {
        ModerationMockServer.reset { req in
            switch req.path {
            case "/admin/pikirler":
                return .json(200, #"{"data":{"unexpected":[],"hasMore":false}}"#)
            case "/admin/comments":
                return .json(200, #"{"data":{"items":[]}}"#)
            default:
                return .json(404, #"{}"#)
            }
        }
        let (client, _, _) = makeClient()

        let content = try await client.verifyContentModerationStatus(makePikir())
        let comment = try await client.verifyCommentExists(makeComment(), on: makeArticle())
        XCTAssertNil(content)
        XCTAssertNil(comment)
    }

    func testTimeoutReconcilesContentAndCommentWithoutBlindRetry() async {
        // Case 1: Hide timed out, but server actually hid the Pikir -> verified via GET /admin/pikirler
        ModerationMockServer.reset { req in
            if req.method == "PATCH" && req.path == "/admin/pikirler/pikir-1/block" {
                return .error(URLError(.timedOut))
            }
            if req.method == "GET" && req.path == "/admin/pikirler" {
                if req.query.contains("blocked=true") {
                    return .json(200, #"{"data":{"items":[{"id":"pikir-1"}],"hasMore":false}}"#)
                }
                return .json(200, #"{"data":{"items":[],"hasMore":false}}"#)
            }
            return .json(404, #"{}"#)
        }
        let (client, _, account) = makeClient()
        let coordinator = ModerationCoordinator()
        let appliedOutcome = await coordinator.moderateContent(
            makePikir(), action: .hide, payload: ModerationActionPayload(),
            account: account, client: client
        )
        XCTAssertEqual(appliedOutcome, .confirmed(ContentModerationStatus(exists: true, isHidden: true, isRecommended: nil)))
        let patchCount = ModerationMockServer.recorded().filter { $0.method == "PATCH" }.count
        XCTAssertEqual(patchCount, 1, "timeout must verify state rather than blindly retrying PATCH")

        // Case 2: Hide timed out and server did NOT hide it -> timedOutUnchanged
        ModerationMockServer.reset { req in
            if req.method == "PATCH" && req.path == "/admin/pikirler/pikir-1/block" {
                return .error(URLError(.timedOut))
            }
            if req.method == "GET" && req.path == "/admin/pikirler" {
                if req.query.contains("blocked=false") {
                    return .json(200, #"{"data":{"items":[{"id":"pikir-1"}],"hasMore":false}}"#)
                }
                return .json(200, #"{"data":{"items":[],"hasMore":false}}"#)
            }
            return .json(404, #"{}"#)
        }
        let unchangedOutcome = await coordinator.moderateContent(
            makePikir(), action: .hide, payload: ModerationActionPayload(),
            account: account, client: client
        )
        XCTAssertEqual(unchangedOutcome, .timedOutUnchanged(ContentModerationStatus(exists: true, isHidden: false, isRecommended: nil)))

        // Case 3: Comment delete timed out, comment is gone from GET /admin/comments?kind=blog -> confirmed
        ModerationMockServer.reset { req in
            if req.method == "DELETE" && req.path == "/admin/blog-comments/c-1" {
                return .error(URLError(.timedOut))
            }
            if req.method == "GET" && req.path == "/admin/comments" {
                XCTAssertTrue(req.query.contains("kind=blog"))
                return .json(200, #"{"data":{"items":[],"hasMore":false}}"#)
            }
            return .json(404, #"{}"#)
        }
        let commentOutcome = await coordinator.deleteComment(
            makeComment(), on: makeArticle(), payload: ModerationActionPayload(),
            account: account, client: client
        )
        XCTAssertEqual(commentOutcome, .confirmed(true))

        // Case 4: User block timed out, GET /admin/users confirms blocked == true
        let targetUser = ModerationUserStatus(userID: "u-5", username: "target", name: "Target", role: .user, blocked: false)
        ModerationMockServer.reset { req in
            if req.method == "PATCH" && req.path == "/admin/users/u-5/block" {
                return .error(URLError(.timedOut))
            }
            if req.method == "GET" && req.path == "/admin/users" {
                return .json(200, #"{"data":{"items":[{"id":"u-5","username":"target","name":"Target","role":"USER","blocked":true}],"hasMore":false}}"#)
            }
            return .json(404, #"{}"#)
        }
        let userOutcome = await coordinator.setUserBlocked(targetUser, blocked: true, reason: "Spam", account: account, client: client)
        XCTAssertEqual(userOutcome, .confirmed(ModerationUserStatus(userID: "u-5", username: "target", name: "Target", role: .user, blocked: true)))
    }
}
