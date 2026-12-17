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

/// Local mock URLProtocol for verifying MakalamRESTClient REST API contracts without real network calls.
final class MakalamMockServer: URLProtocol {
    struct RecordedRequest: Sendable {
        let method: String
        let urlString: String
        let path: String
        let query: String?
        let headers: [String: String]
        let bodyData: Data

        func header(_ name: String) -> String? {
            let target = name.lowercased()
            return headers.first { $0.key.lowercased() == target }?.value
        }

        var jsonBody: JSONValue? {
            bodyData.isEmpty ? nil : (try? JSONValue(data: bodyData))
        }
    }

    private static let lock = NSLock()
    private static var handler: (@Sendable (URLRequest, Data) -> (Int, Data))?
    private(set) static var requests: [RecordedRequest] = []

    static func setHandler(_ block: @escaping @Sendable (URLRequest, Data) -> (Int, Data)) {
        lock.lock(); defer { lock.unlock() }
        requests = []
        handler = block
    }

    static func recorded() -> [RecordedRequest] {
        lock.lock(); defer { lock.unlock() }
        return requests
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    private func readBody() -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }

    override func startLoading() {
        let body = readBody()
        let recorded = RecordedRequest(
            method: request.httpMethod ?? "GET",
            urlString: request.url?.absoluteString ?? "",
            path: request.url?.path ?? "",
            query: request.url?.query,
            headers: request.allHTTPHeaderFields ?? [:],
            bodyData: body)
        Self.lock.lock()
        Self.requests.append(recorded)
        let h = Self.handler
        Self.lock.unlock()

        let (status, data) = h?(request, body) ?? (500, Data())
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": (200..<300).contains(status) ? "application/json" : "text/html; charset=utf-8"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class MakalamRESTClientTests: XCTestCase {
    private func makeVault(signedIn: Bool = false, token: String = "dev-bearer-token") -> SessionVault {
        let store = MemorySecretStore()
        let vault = SessionVault(store: store, site: .makalam)
        if signedIn {
            let session = StoredSession(
                accessToken: token,
                account: Account(site: .makalam, userID: "42", username: "testuser", name: "Test"))
            vault.save(session)
        }
        return vault
    }

    private func samplePostJSON(id: Int = 101, text: String = "Salam") -> String {
        """
        {"id": \(id), "path": "/@ata/post/\(id)", "published_date": "2026-12-17T10:00:00Z",
         "author": {"id": 7, "username": "ata", "name": "Ata"}, "content": "\(text)",
         "images": [], "parent": null, "like_count": 3, "reply_count": 1, "repost_count": 0,
         "is_liked": false, "is_reposted": false, "is_saved": true}
        """
    }

    func testFetchClientInfoDecodesPublicRulesWithHonestHeaders() async throws {
        let payload = #"""
        {
          "rules": {
            "post_max_length": 500,
            "post_max_length_premium": 2000,
            "bio_max_length": 160,
            "images_per_post": 6,
            "post_image_max_size_mb": 10,
            "image_alt_max_length": 1000,
            "avatar_max_size_mb": 5,
            "post_edit_window_minutes": 15
          },
          "anonymous": true,
          "apple_sign_in": true,
          "google_sign_in": true,
          "store_purchases": false
        }
        """#.data(using: .utf8)!
        MakalamMockServer.setHandler { _, _ in (200, payload) }

        let client = MakalamRESTClient(vault: makeVault(), http: SiteHTTP(protocolClasses: [MakalamMockServer.self]))
        let info = try await client.fetchClientInfo()

        XCTAssertEqual(info.postMaxLength, 500)
        XCTAssertEqual(info.postMaxLengthPremium, 2000)
        XCTAssertEqual(info.imagesPerPost, 6)
        XCTAssertEqual(info.maxImageSizeMB, 10)
        XCTAssertTrue(info.appleSignInEnabled && info.googleSignInEnabled)

        let req = try XCTUnwrap(MakalamMockServer.recorded().first)
        XCTAssertEqual(req.method, "GET")
        XCTAssertEqual(req.urlString, "https://makalam.com/api/info/client/")
        XCTAssertEqual(req.header("User-Agent"), "Teswirim/1.0 (iOS)")
        XCTAssertNotNil(req.header("X-Device-Id"))
        XCTAssertNil(req.header("Authorization"))
    }

    func testClientRegistrationAddsExplicitThirdPartyHeadersWithoutForgingUserAgent() async throws {
        MakalamMockServer.setHandler { _, _ in (200, Data(#"{"rules":{"post_max_length":500,"images_per_post":6,"post_image_max_size_mb":10}}"#.utf8)) }

        let reg = MakalamClientRegistration(clientID: "teswirim-ios-dev", apiKey: "registered-key-placeholder")
        let client = MakalamRESTClient(vault: makeVault(), http: SiteHTTP(protocolClasses: [MakalamMockServer.self]), registration: reg)
        _ = try await client.fetchClientInfo()

        let req = try XCTUnwrap(MakalamMockServer.recorded().first)
        XCTAssertEqual(req.header("User-Agent"), "Teswirim/1.0 (iOS)")
        XCTAssertEqual(req.header("X-Client-ID"), "teswirim-ios-dev")
        XCTAssertEqual(req.header("X-API-Key"), "registered-key-placeholder")
    }

    func testEmptyHTTP403SurfacesExplicitHTTPError() async {
        MakalamMockServer.setHandler { _, _ in (403, Data()) }
        let client = MakalamRESTClient(vault: makeVault(), http: SiteHTTP(protocolClasses: [MakalamMockServer.self]))

        do {
            _ = try await client.pikirPage(cursor: nil)
            XCTFail("Expected HTTP 403 error")
        } catch let error as APIError {
            XCTAssertEqual(error, .http(status: 403, message: nil))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testBearerAuthLoginRestoreAndLogoutFlow() async throws {
        MakalamMockServer.setHandler { req, _ in
            let p = req.url?.path ?? ""
            if p.hasSuffix("/login") || p.hasSuffix("/login/") {
                return (200, Data(#"{"token":"tok-123"}"#.utf8))
            }
            if p.hasSuffix("/session") || p.hasSuffix("/session/") {
                return (200, Data(#"{"authenticated":true,"user":{"id":42,"username":"ata","name":"Ata"}}"#.utf8))
            }
            if p.hasSuffix("/logout") || p.hasSuffix("/logout/") {
                return (204, Data())
            }
            return (404, Data())
        }

        let vault = makeVault()
        let client = MakalamRESTClient(vault: vault, http: SiteHTTP(protocolClasses: [MakalamMockServer.self]))
        let account = try await client.signIn(identifier: "ata", password: "secret")
        XCTAssertEqual(account.username, "ata")
        XCTAssertEqual(vault.load()?.accessToken, "tok-123")

        let reqs = MakalamMockServer.recorded()
        XCTAssertEqual(reqs.count, 2)
        XCTAssertEqual(reqs[0].urlString, "https://makalam.com/api/authentication/login/")
        XCTAssertEqual(reqs[0].header("X-Auth-Mode"), "token")
        XCTAssertEqual(reqs[0].header("X-Device-Name"), "Teswirim iOS")
        XCTAssertEqual(reqs[0].jsonBody?["username"], .string("ata"))
        XCTAssertEqual(reqs[0].jsonBody?["remember_me"], .bool(true))

        XCTAssertEqual(reqs[1].urlString, "https://makalam.com/api/authentication/session/")
        XCTAssertEqual(reqs[1].header("Authorization"), "Bearer tok-123")

        await client.signOut()
        XCTAssertNil(vault.load())
        let logoutReq = try XCTUnwrap(MakalamMockServer.recorded().last)
        XCTAssertEqual(logoutReq.method, "POST")
        XCTAssertEqual(logoutReq.urlString, "https://makalam.com/api/authentication/logout/")
        XCTAssertEqual(logoutReq.header("Authorization"), "Bearer tok-123")
    }

    func testFeedsArticlesAndDRFCursorExtraction() async throws {
        let postJSON = samplePostJSON(id: 55, text: "Täze pikir")
        MakalamMockServer.setHandler { req, _ in
            let url = req.url?.absoluteString ?? ""
            if url.contains("/api/feed/for-you/") {
                return (200, Data(#"{"results":[\#(postJSON)],"next":"https://makalam.com/api/feed/for-you/?cursor=cNext2"}"#.utf8))
            }
            if url.contains("/api/feed/following/") {
                return (200, Data(#"{"results":[\#(postJSON)],"next_cursor":"fNext"}"#.utf8))
            }
            if url.contains("/api/articles/posts/") {
                return (200, Data(#"{"results":[{"id":9,"title":"Makala","path":"/makala-88/","author":{"username":"b"},"excerpt":"Gysga","banner":"/cdn/b.webp","read_time":4}],"next":null}"#.utf8))
            }
            if url.contains("/api/articles/88/") {
                return (200, Data(#"{"id":88,"title":"Makala Doly","content":"<p>Text</p>","post":{"id":900}}"#.utf8))
            }
            return (404, Data())
        }

        let client = MakalamRESTClient(vault: makeVault(signedIn: true), http: SiteHTTP(protocolClasses: [MakalamMockServer.self]))
        let forYou = try await client.pikirPage(cursor: nil)
        XCTAssertEqual(forYou.items.map(\.key.id), ["55"])
        XCTAssertEqual(forYou.items.first?.savedByMe, true)
        XCTAssertEqual(forYou.nextCursor, "cNext2")

        let following = try await client.followingPage(cursor: nil)
        XCTAssertEqual(following.nextCursor, "fNext")

        let articles = try await client.articlePage(cursor: nil)
        let firstArticle = try XCTUnwrap(articles.items.first)
        XCTAssertEqual(firstArticle.kind, .article)

        let detail = try await client.article(for: firstArticle)
        XCTAssertEqual(detail.item.title, "Makala Doly")
        XCTAssertEqual(detail.html, "<p>Text</p>")
        XCTAssertEqual(detail.commentsRef, "900")
    }

    func testPublishImagesAndSocialActionsUseRESTEndpoints() async throws {
        let postJSON = samplePostJSON(id: 200, text: "Salam API")
        MakalamMockServer.setHandler { req, _ in
            let url = req.url?.absoluteString ?? ""
            if url.contains("/api/images/") { return (201, Data(#"{"id":77}"#.utf8)) }
            if url.contains("/api/posts/") && req.httpMethod == "POST" && !url.contains("/200/") {
                return (201, Data(#"{"posts":[\#(postJSON)]}"#.utf8))
            }
            if url.contains("/api/posts/200/like/") { return (200, Data(#"{"is_liked":true,"like_count":4}"#.utf8)) }
            if url.contains("/api/posts/200/repost/") { return (200, Data(#"{"is_reposted":true,"repost_count":1}"#.utf8)) }
            if url.contains("/api/posts/200/save/") { return (200, Data(#"{"saved":true}"#.utf8)) }
            if url.contains("/api/posts/200/poll/vote/") {
                return (200, Data(#"{"poll":{"options":[{"id":"1","text":"Hawa","votes":2}],"total_votes":2,"choice":"1"}}"#.utf8))
            }
            if url.contains("/api/posts/200/") && req.httpMethod == "PATCH" {
                return (200, Data(self.samplePostJSON(id: 200, text: "Edited").utf8))
            }
            if url.contains("/api/posts/200/") && req.httpMethod == "DELETE" { return (204, Data()) }
            if url.contains("/api/profiles/ata/follow/") { return (200, Data(#"{"follow_state":"following"}"#.utf8)) }
            return (404, Data())
        }

        let client = MakalamRESTClient(vault: makeVault(signedIn: true), http: SiteHTTP(protocolClasses: [MakalamMockServer.self]))
        let draft = PikirDraft(site: .makalam, text: "Salam API", photos: [Data([0xFF, 0xD8])])
        let outcome = try await client.publish(draft)
        guard case .published(let published) = outcome else { return XCTFail("Expected published item") }
        XCTAssertEqual(published.key.id, "200")

        let like = try await client.setLike(published, on: true)
        XCTAssertEqual(like?.liked, true)
        XCTAssertEqual(like?.likeCount, 4)

        let repost = try await client.setRepost(published, on: true)
        XCTAssertEqual(repost?.reposted, true)

        let saved = try await client.setSaved(published, on: true)
        XCTAssertEqual(saved?.saved, true)

        let poll = try await client.vote(published, option: "1")
        XCTAssertEqual(poll?.myChoice, "1")

        let edited = try await client.editPost(published, text: "Edited")
        XCTAssertEqual(edited?.text, "Edited")

        try await client.deletePost(published)

        let profile = Profile(site: .makalam, userID: "7", username: "ata", name: "Ata",
                              avatarURL: nil, bio: nil, subtitle: nil, followers: nil, following: nil,
                              posts: nil, articles: nil, isPrivate: false, canViewContent: true,
                              conversationID: nil, canMessage: true, tabs: [.posts],
                              webURL: URL(string: "https://makalam.com/@ata/")!)
        let followState = try await client.setFollow(profile, on: true)
        XCTAssertEqual(followState, .following)

        let recorded = MakalamMockServer.recorded()
        let createReq = try XCTUnwrap(recorded.first { $0.urlString == "https://makalam.com/api/posts/" })
        XCTAssertEqual(createReq.header("Idempotency-Key"), draft.idempotencyKey.uuidString.lowercased())
        XCTAssertEqual(createReq.header("Authorization"), "Bearer dev-bearer-token")
        XCTAssertEqual(createReq.jsonBody?["posts"]?[0]?["images"]?[0]?["image"], .number(77))
    }

    func testChatsRealtimeAndNotificationsUseRESTEndpoints() async throws {
        let jwtPayload = Data(#"{"sub":99}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let fakeJWT = "eyJhbGciOiJIUzI1NiJ9.\(jwtPayload).sig"

        MakalamMockServer.setHandler { req, _ in
            let url = req.url?.absoluteString ?? ""
            if url.contains("/api/chat/media/") { return (201, Data(#"{"id":555}"#.utf8)) }
            if url.contains("/api/chat/conversations/10/messages/") && req.httpMethod == "POST" {
                return (201, Data(#"{"seq":5,"kind":"images","text":"hi","mine":true}"#.utf8))
            }
            if url.contains("/api/chat/conversations/10/messages/5/reactions/") {
                return (200, Data(#"{"reactions":[{"emoji":"👍","count":1,"mine":true}]}"#.utf8))
            }
            if url.contains("/api/chat/conversations/10/messages/5/unsend/") { return (204, Data()) }
            if url.contains("/api/chat/conversations/10/read/") { return (204, Data()) }
            if url.contains("/api/realtime/token/") { return (200, Data(#"{"token":"\#(fakeJWT)"}"#.utf8)) }
            if url.contains("/api/chat/conversations/10/typing-token/") {
                return (200, Data(#"{"channel":"typing:10","token":"chan-tok"}"#.utf8))
            }
            if url.contains("/api/notifications/inbox/unread/") { return (200, Data(#"{"unread":4}"#.utf8)) }
            if url.contains("/api/chat/unread/") { return (200, Data(#"{"unread":2}"#.utf8)) }
            if url.contains("/api/notifications/inbox/123/read/") { return (204, Data()) }
            if url.contains("/api/notifications/inbox/read-all/") { return (204, Data()) }
            if url.contains("/api/notifications/inbox/") {
                return (200, Data(#"{"results":[{"id":123,"type":"like","actors":[{"username":"ata","name":"Ata"}],"actor_count":1,"target":{"kind":"post","path":"/@ata/post/1","content":"hi"},"read_at":null}],"next":null}"#.utf8))
            }
            return (404, Data())
        }

        let client = MakalamRESTClient(vault: makeVault(signedIn: true), http: SiteHTTP(protocolClasses: [MakalamMockServer.self]))
        let conv = ConversationKey(site: .makalam, id: "10")
        let sent = try await client.send(OutgoingMessage(text: "hi", photos: [Data([0xFF, 0xD8])]), to: conv, clientID: "cid-1")
        XCTAssertEqual(sent.seq, 5)

        _ = try await client.react(to: sent, emoji: "👍", on: true)
        await client.markRead(conv, upTo: sent)
        try await client.unsendMessage(sent)

        let typing = try await client.typingCredentials(for: conv)
        XCTAssertEqual(typing.myUserID, "99")
        XCTAssertEqual(typing.channel, "typing:10")

        let summary = try await client.activity()
        XCTAssertEqual(summary.unreadNotifications, 4)
        XCTAssertEqual(summary.unreadChats, 2)
        XCTAssertEqual(summary.recent.first?.id, "n123")

        if let firstNote = summary.recent.first {
            await client.markNotificationRead(firstNote)
            await client.markAllNotificationsRead(upTo: firstNote)
        }

        let recorded = MakalamMockServer.recorded()
        XCTAssertTrue(recorded.allSatisfy { $0.header("Authorization") == "Bearer dev-bearer-token" })
        XCTAssertTrue(recorded.allSatisfy { $0.header("User-Agent") == "Teswirim/1.0 (iOS)" })
        XCTAssertTrue(recorded.contains { $0.urlString == "https://makalam.com/api/chat/media/" })
        XCTAssertTrue(recorded.contains { $0.urlString == "https://makalam.com/api/realtime/token/" })
        XCTAssertTrue(recorded.contains { $0.urlString == "https://makalam.com/api/notifications/inbox/123/read/" })
        XCTAssertTrue(recorded.contains { $0.urlString == "https://makalam.com/api/notifications/inbox/read-all/" })
    }
}
