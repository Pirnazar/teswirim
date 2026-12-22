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

/// Mock HTTP server verifying all Teswirler mobile API features discovered in `teswirler.apk`.
final class TeswirlerMockProtocol: URLProtocol {
    struct RecordedRequest: Sendable {
        let method: String
        let path: String
        let query: String?
        let body: Data
        let authorization: String?
    }

    private static let lock = NSLock()
    private static var handler: ((RecordedRequest) -> (Int, String))?
    private(set) static var requests: [RecordedRequest] = []

    static func install(_ block: @escaping (RecordedRequest) -> (Int, String)) {
        lock.lock(); defer { lock.unlock() }
        requests = []
        handler = block
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    private func readBody() -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buf, maxLength: buf.count)
            if n <= 0 { break }
            out.append(buf, count: n)
        }
        return out
    }

    override func startLoading() {
        let rec = RecordedRequest(
            method: request.httpMethod ?? "GET",
            path: request.url?.path ?? "",
            query: request.url?.query,
            body: readBody(),
            authorization: request.value(forHTTPHeaderField: "Authorization")
        )
        Self.lock.lock()
        Self.requests.append(rec)
        let block = Self.handler
        Self.lock.unlock()

        let (status, json) = block?(rec) ?? (200, #"{"data":{}}"#)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class TeswirlerNewFeaturesTests: XCTestCase {
    private func validJWT() -> String {
        let exp = Int(Date().timeIntervalSince1970) + 3600
        let payload = Data(#"{"sub":"u1","exp":\#(exp)}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
        return "h.\(payload).s"
    }

    private func makeSignedInClient() -> TeswirlerClient {
        let vault = SessionVault(store: MemorySecretStore(), site: .teswirler)
        vault.save(StoredSession(
            accessToken: validJWT(),
            refreshToken: "ref-1",
            account: Account(site: .teswirler, userID: "u1", username: "atajan", name: "Atajan")
        ))
        return TeswirlerClient(vault: vault, http: SiteHTTP(protocolClasses: [TeswirlerMockProtocol.self]))
    }

    func testPikirMappingSupportsQuoteRepostEditedAndVerified() throws {
        let json = try JSONValue(data: Data(#"""
        {
          "id": "p-1",
          "content": "Täze wersiýa!",
          "createdAt": "2026-12-22T12:50:26.507Z",
          "editedAt": "2026-12-22T13:01:00.000Z",
          "author": {"id": "a1", "name": "Teswirler", "username": "admin", "isVerified": true},
          "images": [],
          "likesCount": 5,
          "commentsCount": 2,
          "quotesCount": 3,
          "isLikedByMe": true,
          "isSavedByMe": false,
          "isRepostedByMe": true,
          "isQuote": true,
          "quoted": {
            "id": "p-0",
            "content": "Original pikir",
            "createdAt": "2026-12-22T12:00:00.000Z",
            "author": {"id": "a2", "name": "Gürgençli", "username": "Gurgenchli", "isVerified": false},
            "images": []
          }
        }
        """#.utf8))

        let item = try XCTUnwrap(TeswirlerClient.pikir(json))
        XCTAssertEqual(item.author.isVerified, true)
        XCTAssertEqual(item.repostedByMe, true)
        XCTAssertEqual(item.repostCount, 3)
        XCTAssertNotNil(item.editedAt)
        XCTAssertEqual(item.quote?.key, ItemKey(site: .teswirler, id: "p-0"))
        XCTAssertEqual(item.quote?.author.username, "Gurgenchli")
        XCTAssertEqual(item.quote?.text, "Original pikir")
    }

    func testCommentMappingSupportsIsLikedByMeAndEditedAt() throws {
        let json = try JSONValue(data: Data(#"""
        {
          "id": "c-1",
          "content": "Gowy pikir",
          "createdAt": "2026-12-22T13:10:00.000Z",
          "editedAt": "2026-12-22T13:12:00.000Z",
          "author": {"id": "a1", "name": "Bayram", "username": "bayram", "isVerified": true},
          "likesCount": 4,
          "repliesCount": 1,
          "isLikedByMe": true
        }
        """#.utf8))

        let c = try XCTUnwrap(TeswirlerClient.comment(json))
        XCTAssertEqual(c.likedByMe, true)
        XCTAssertEqual(c.likeCount, 4)
        XCTAssertEqual(c.author.isVerified, true)
        XCTAssertNotNil(c.editedAt)
    }

    func testRepostEditAndQuotePostEndpoints() async throws {
        let client = makeSignedInClient()
        let item = FeedItem(
            key: ItemKey(site: .teswirler, id: "p-42"),
            kind: .pikir,
            author: Author(username: "atajan", name: "Atajan"),
            publishedAt: Date(),
            text: "Old text",
            webURL: URL(string: "https://teswirler.com/pikirler/p-42")!,
            detailRef: "p-42"
        )

        TeswirlerMockProtocol.install { req in
            switch (req.method, req.path) {
            case ("POST", "/pikirler/p-42/repost"):
                return (200, #"{"data":{"isRepostedByMe":true,"quotesCount":4}}"#)
            case ("DELETE", "/pikirler/p-42/repost"):
                return (200, #"{"data":{"isRepostedByMe":false,"quotesCount":3}}"#)
            case ("PATCH", "/pikirler/p-42"):
                return (200, #"{"data":{"id":"p-42","content":"Updated text","createdAt":"2026-12-22T12:00:00.000Z","editedAt":"2026-12-22T12:05:00.000Z","author":{"username":"atajan","name":"Atajan"}}}"#)
            case ("POST", "/pikirler"):
                return (201, #"{"data":{"id":"p-99","content":"My quote","createdAt":"2026-12-22T12:10:00.000Z","author":{"username":"atajan","name":"Atajan"},"isQuote":true,"quoted":{"id":"p-42","content":"Old text","createdAt":"2026-12-22T12:00:00.000Z","author":{"username":"atajan","name":"Atajan"}}}}"#)
            default:
                return (404, #"{"message":"Not Found"}"#)
            }
        }

        let r1 = try await client.setRepost(item, on: true)
        XCTAssertEqual(r1?.reposted, true)
        XCTAssertEqual(r1?.repostCount, 4)

        let r2 = try await client.setRepost(item, on: false)
        XCTAssertEqual(r2?.reposted, false)

        let edited = try await client.editPost(item, text: "Updated text")
        XCTAssertEqual(edited?.text, "Updated text")
        XCTAssertNotNil(edited?.editedAt)

        let outcome = try await client.quotePost(item, text: "My quote", photos: [])
        if case .published(let quoted) = outcome {
            XCTAssertEqual(quoted.key.id, "p-99")
            XCTAssertEqual(quoted.quote?.key.id, "p-42")
        } else {
            XCTFail("Expected .published")
        }

        let quoteReq = try XCTUnwrap(TeswirlerMockProtocol.requests.last)
        let quoteBody = try JSONValue(data: quoteReq.body)
        XCTAssertEqual(quoteBody["quotedId"]?.text, "p-42")
        XCTAssertEqual(quoteBody["content"]?.text, "My quote")
    }

    func testCommentLikesAndDeletesUseSeparateBlogAndPikirRoutes() async throws {
        let client = makeSignedInClient()
        let pikir = FeedItem(key: ItemKey(site: .teswirler, id: "p1"), kind: .pikir,
                             author: Author(username: "a", name: "A"), publishedAt: Date(),
                             text: "x", webURL: URL(string: "https://teswirler.com/pikirler/p1")!, detailRef: "p1")
        let blog = FeedItem(key: ItemKey(site: .teswirler, id: "b1"), kind: .article,
                            author: Author(username: "a", name: "A"), publishedAt: Date(),
                            text: "x", webURL: URL(string: "https://teswirler.com/slug")!, detailRef: "slug")
        let comment = Comment(key: ItemKey(site: .teswirler, id: "c9"),
                              author: Author(username: "atajan", name: "Atajan"), text: "hi", createdAt: Date())

        TeswirlerMockProtocol.install { _ in (200, #"{"data":{"isLiked":true,"likesCount":7}}"#) }

        let pLike = try await client.setCommentLike(comment, on: pikir, on: true)
        XCTAssertEqual(pLike, CommentLikeState(liked: true, likeCount: 7))
        try await client.deleteComment(comment, on: pikir)

        _ = try await client.setCommentLike(comment, on: blog, on: false)
        try await client.deleteComment(comment, on: blog)

        let calls = TeswirlerMockProtocol.requests.map { "\($0.method) \($0.path)" }
        XCTAssertEqual(calls, [
            "POST /pikirler/p1/comments/c9/like",
            "DELETE /pikirler/p1/comments/c9",
            "DELETE /blogs/comments/c9/like",
            "DELETE /blogs/comments/c9",
        ])
    }

    func testActivityUsesUnreadCountEndpointAndConversationDelete() async throws {
        let client = makeSignedInClient()
        TeswirlerMockProtocol.install { req in
            switch (req.method, req.path) {
            case ("GET", "/notifications"):
                return (200, #"{"data":{"items":[],"hasMore":false}}"#)
            case ("GET", "/notifications/unread-count"):
                return (200, #"{"data":{"count":2}}"#)
            case ("GET", "/conversations/unread-count"):
                return (200, #"{"data":{"unreadCount":5}}"#)
            case ("DELETE", "/conversations/conv-7"):
                return (200, #"{"data":{"deleted":true}}"#)
            default:
                return (404, #"{}"#)
            }
        }

        let summary = try await client.activity()
        XCTAssertEqual(summary.unreadNotifications, 2)
        XCTAssertEqual(summary.unreadChats, 5)

        try await client.deleteConversation(ConversationKey(site: .teswirler, id: "conv-7"))
        XCTAssertTrue(TeswirlerMockProtocol.requests.contains { $0.method == "DELETE" && $0.path == "/conversations/conv-7" })
    }

    func testTopicsOnlineSavedSafetyReportsGoogleAndPushToken() async throws {
        let client = makeSignedInClient()
        TeswirlerMockProtocol.install { req in
            switch (req.method, req.path) {
            case ("GET", "/topics"):
                return (200, #"{"data":[{"id":"t1","name":"Astronomiýa","slug":"astronomiya","blogsCount":5,"followersCount":10,"isFollowedByMe":false}]}"#)
            case ("POST", "/topics/astronomiya/follow"):
                return (200, #"{"data":{"isFollowedByMe":true}}"#)
            case ("GET", "/users/online"):
                return (200, #"{"data":{"items":[{"id":"u2","name":"Akmyrat","username":"akmuradov","isVerified":false}],"hasMore":false}}"#)
            case ("GET", "/me/saved/pikirler"):
                return (200, #"{"data":{"items":[{"id":"s1","content":"Saved","createdAt":"2026-12-22T12:00:00.000Z","author":{"username":"a","name":"A"}}],"hasMore":false}}"#)
            case ("GET", "/me/relations"):
                return (200, #"{"data":{"blocked":[{"username":"Spammer"}],"muted":[{"username":"Noisy"}]}}"#)
            case ("POST", "/users/spammer/block"), ("POST", "/users/noisy/mute"),
                 ("POST", "/reports"), ("POST", "/notifications/push-token"), ("DELETE", "/notifications/push-token"):
                return (200, #"{"data":{"ok":true}}"#)
            case ("POST", "/auth/google/token"):
                return (200, #"{"data":{"token":{"accessToken":"\#(self.validJWT())","refreshToken":"ref-g"}}}"#)
            case ("GET", "/auth/me"):
                return (200, #"{"data":{"id":"g1","username":"googleuser","name":"Google User"}}"#)
            default:
                return (404, #"{"message":"Not Found"}"#)
            }
        }

        let topics = try await client.topics()
        XCTAssertEqual(topics.first?.slug, "astronomiya")
        let followed = try await client.setTopicFollow(slug: "astronomiya", on: true)
        XCTAssertTrue(followed)

        let online = try await client.onlineUsers()
        XCTAssertEqual(online.map(\.username), ["akmuradov"])

        let saved = try await client.savedItems(kind: .pikir, cursor: nil)
        XCTAssertEqual(saved.items.map(\.key.id), ["s1"])

        let relations = try await client.userRelations()
        XCTAssertTrue(relations.blockedUsernames.contains("spammer"))
        XCTAssertTrue(relations.mutedUsernames.contains("noisy"))

        try await client.setPersonalBlock("spammer", on: true)
        try await client.setUserMuted("noisy", on: true)
        try await client.report(targetType: .teswir, targetID: "p1", reason: ReportReason.spam.rawValue, details: "spam link")
        try await client.registerPushToken("apns-token-123", platform: "ios")
        try await client.unregisterPushToken("apns-token-123")

        let reportReq = try XCTUnwrap(TeswirlerMockProtocol.requests.first { $0.path == "/reports" })
        let reportBody = try JSONValue(data: reportReq.body)
        XCTAssertEqual(reportBody["targetType"]?.text, "TESWIR")
        XCTAssertEqual(reportBody["targetId"]?.text, "p1")
        XCTAssertEqual(reportBody["reason"]?.text, "SPAM")
        XCTAssertEqual(reportBody["details"]?.text, "spam link")

        let googleAccount = try await client.signInWithGoogle(idToken: "fake-google-id-token")
        XCTAssertEqual(googleAccount.username, "googleuser")
    }
}
