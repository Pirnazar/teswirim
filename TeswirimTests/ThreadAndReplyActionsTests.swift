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

/// Mock HTTP protocol dedicated to thread-ancestor, redirect, and reply-action regression tests.
final class ThreadReplyMockProtocol: URLProtocol {
    struct RecordedRequest: Sendable {
        let method: String
        let path: String
        let query: String?
        let body: Data
        let authorization: String?
    }

    private static let lock = NSLock()
    private static var handler: ((RecordedRequest) -> (Int, String, String))?
    private(set) static var requests: [RecordedRequest] = []

    static func install(_ block: @escaping (RecordedRequest) -> (Int, String, String)) {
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

        let (status, contentType, payload) = block?(rec) ?? (200, "application/json", "{}")
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": contentType])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class ThreadAndReplyActionsTests: XCTestCase {
    private func validJWT() -> String {
        let exp = Int(Date().timeIntervalSince1970) + 3600
        let payload = Data(#"{"sub":"u1","exp":\#(exp)}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
        return "h.\(payload).s"
    }

    private func signedInMakalamClient() -> MakalamClient {
        let vault = SessionVault(store: MemorySecretStore(), site: .makalam)
        vault.save(StoredSession(
            account: Account(site: .makalam, userID: "42", username: "atajan", name: "Atajan")
        ))
        return MakalamClient(vault: vault, http: SiteHTTP(protocolClasses: [ThreadReplyMockProtocol.self]))
    }

    private func signedInMakalamRESTClient() -> MakalamRESTClient {
        let vault = SessionVault(store: MemorySecretStore(), site: .makalam, sessionVariant: "rest")
        vault.save(StoredSession(
            accessToken: "dev-token-1",
            account: Account(site: .makalam, userID: "42", username: "atajan", name: "Atajan")
        ))
        return MakalamRESTClient(vault: vault, http: SiteHTTP(protocolClasses: [ThreadReplyMockProtocol.self]))
    }

    private func signedInTeswirlerClient() -> TeswirlerClient {
        let vault = SessionVault(store: MemorySecretStore(), site: .teswirler)
        vault.save(StoredSession(
            accessToken: validJWT(),
            refreshToken: "ref-1",
            account: Account(site: .teswirler, userID: "u1", username: "atajan", name: "Atajan")
        ))
        return TeswirlerClient(vault: vault, http: SiteHTTP(protocolClasses: [ThreadReplyMockProtocol.self]))
    }

    /// Minimal turbo-stream builder for unit tests: converts plain JSON objects/arrays into React Router's flat table.
    private func encodeTurboStream(_ value: Any) throws -> String {
        var table: [Any] = []
        func append(_ node: Any) -> Int {
            switch node {
            case is NSNull:
                return -5
            case let dict as [String: Any]:
                let slot = table.count
                table.append([String: Any]())
                var encoded: [String: Int] = [:]
                for (k, v) in dict.sorted(by: { $0.key < $1.key }) {
                    let ki = append(k)
                    let vi = append(v)
                    encoded["_\(ki)"] = vi
                }
                table[slot] = encoded
                return slot
            case let arr as [Any]:
                let slot = table.count
                table.append([Int]())
                let indices = arr.map { append($0) }
                table[slot] = indices
                return slot
            default:
                let slot = table.count
                table.append(node)
                return slot
            }
        }
        _ = append(value)
        let data = try JSONSerialization.data(withJSONObject: table)
        return String(decoding: data, as: UTF8.self)
    }

    func testMakalamClientsExposeCommentLikesAndDeleteCapabilities() {
        let webClient = signedInMakalamClient()
        XCTAssertTrue(webClient.capabilities.commentLikes)
        XCTAssertTrue(webClient.capabilities.deleteComments)

        let restClient = signedInMakalamRESTClient()
        XCTAssertTrue(restClient.capabilities.commentLikes)
        XCTAssertTrue(restClient.capabilities.deleteComments)
    }

    func testMakalamCommentMappingIncludesLikeRepostAndPostIdentity() throws {
        let json = try JSONValue(data: Data(#"""
        {
          "id": 50055,
          "path": "/@botfather/post/50055",
          "content": "Dogry aýdýarsyň",
          "published_date": "2026-12-22T10:15:00Z",
          "author": {"id": 9, "username": "botfather", "name": "Bot Father"},
          "like_count": 7,
          "is_liked": true,
          "repost_count": 2,
          "is_reposted": true,
          "reply_count": 3,
          "can_edit": true,
          "can_delete": true,
          "reply_to": {"id": 50054, "username": "mawyy"},
          "images": []
        }
        """#.utf8))

        let comment = try XCTUnwrap(MakalamClient.comment(json))
        XCTAssertEqual(comment.key, ItemKey(site: .makalam, id: "50055"))
        XCTAssertEqual(comment.likedByMe, true)
        XCTAssertEqual(comment.likeCount, 7)
        XCTAssertEqual(comment.repostedByMe, true)
        XCTAssertEqual(comment.repostCount, 2)
        XCTAssertEqual(comment.canEdit, true)
        XCTAssertEqual(comment.canDelete, true)
        XCTAssertEqual(comment.detailRef, "/@botfather/post/50055")
        XCTAssertEqual(comment.webURL?.absoluteString, "https://makalam.com/@botfather/post/50055")

        let asPost = try XCTUnwrap(comment.asFeedItem)
        XCTAssertEqual(asPost.key, comment.key)
        XCTAssertTrue(asPost.isReply)
        XCTAssertEqual(asPost.likedByMe, true)
        XCTAssertEqual(asPost.repostedByMe, true)
        XCTAssertEqual(asPost.detailRef, "/@botfather/post/50055")
    }

    func testMakalamClientCommentLikeAndDeleteUsePostAction() async throws {
        let client = signedInMakalamClient()
        ThreadReplyMockProtocol.install { req in
            if req.path == "/posts/action" {
                let json = try? JSONValue(data: req.body)
                if json?["intent"]?.text == "like" {
                    return (200, "application/json", #"{"is_liked":true,"like_count":8}"#)
                }
                if json?["intent"]?.text == "delete" {
                    return (200, "application/json", #"{"ok":true}"#)
                }
            }
            return (404, "application/json", "{}")
        }

        let parent = FeedItem(
            key: ItemKey(site: .makalam, id: "50054"), kind: .pikir,
            author: Author(username: "mawyy", name: "Mawyy"), publishedAt: Date(),
            text: "Parent", webURL: URL(string: "https://makalam.com/@mawyy/post/50054")!,
            detailRef: "/@mawyy/post/50054"
        )
        let reply = Comment(
            key: ItemKey(site: .makalam, id: "50055"),
            author: Author(username: "atajan", name: "Atajan"),
            text: "Reply", createdAt: Date(), likeCount: 7, likedByMe: false
        )

        let likeResult = try await client.setCommentLike(reply, on: parent, on: true)
        XCTAssertTrue(likeResult.liked)
        XCTAssertEqual(likeResult.likeCount, 8)

        try await client.deleteComment(reply, on: parent)

        XCTAssertEqual(ThreadReplyMockProtocol.requests.count, 2)
        let likePayload = try JSONValue(data: ThreadReplyMockProtocol.requests[0].body)
        XCTAssertEqual(likePayload["intent"]?.text, "like")
        XCTAssertEqual(likePayload["id"]?.int, 50055)
        XCTAssertEqual(likePayload["value"]?.bool, true)

        let deletePayload = try JSONValue(data: ThreadReplyMockProtocol.requests[1].body)
        XCTAssertEqual(deletePayload["intent"]?.text, "delete")
        XCTAssertEqual(deletePayload["id"]?.int, 50055)
    }

    func testMakalamThreadParsesAncestorsPlaceholderContinuationAndFollowsRedirect() async throws {
        let client = signedInMakalamClient()
        let threadPayload = try encodeTurboStream([
            "routes/posts/thread": [
                "data": [
                    "kind": "thread",
                    "thread": [
                        "ancestors_truncated": true,
                        "ancestors": [
                            [
                                "placeholder": true,
                                "id": 47000,
                            ],
                            [
                                "placeholder": false,
                                "id": 47796,
                                "path": "/@garlawach/post/47796",
                                "content": "Parent post text",
                                "published_date": "2026-12-20T12:00:00Z",
                                "author": ["id": 1, "username": "garlawach", "name": "Asteroid"],
                                "like_count": 5,
                                "reply_count": 2,
                                "images": [],
                            ],
                        ],
                        "post": [
                            "id": 47831,
                            "path": "/@merwli/post/47831",
                            "content": "Reposted reply text",
                            "published_date": "2026-12-20T12:10:00Z",
                            "parent": 47796,
                            "author": ["id": 2, "username": "merwli", "name": "Merwli"],
                            "like_count": 3,
                            "reply_count": 1,
                            "images": [],
                        ],
                        "continuation": [
                            [
                                "id": 47832,
                                "path": "/@merwli/post/47832",
                                "content": "Follow-up part 2",
                                "published_date": "2026-12-20T12:11:00Z",
                                "parent": 47831,
                                "author": ["id": 2, "username": "merwli", "name": "Merwli"],
                                "like_count": 1,
                                "reply_count": 0,
                                "images": [],
                            ],
                        ],
                        "replies": [
                            "results": [
                                [
                                    "id": 47840,
                                    "path": "/@atajan/post/47840",
                                    "content": "Nice reply",
                                    "published_date": "2026-12-20T12:20:00Z",
                                    "author": ["id": 42, "username": "atajan", "name": "Atajan"],
                                    "like_count": 2,
                                    "is_liked": true,
                                    "reply_count": 0,
                                    "images": [],
                                ],
                            ],
                        ],
                    ],
                ],
            ],
        ])

        // SingleFetchRedirect from old username path to canonical path
        let redirectPayload = #"[["SingleFetchRedirect",1],{"_2":3},"redirect","/@merwli/post/47831"]"#

        ThreadReplyMockProtocol.install { req in
            if req.path == "/@oldname/post/47831.data" {
                return (202, "text/x-script", redirectPayload)
            }
            if req.path == "/@merwli/post/47831.data" {
                return (200, "text/x-script", threadPayload)
            }
            return (404, "text/plain", "not found")
        }

        let repostedReply = FeedItem(
            key: ItemKey(site: .makalam, id: "47831"), kind: .pikir,
            author: Author(username: "oldname", name: "Merwli"), publishedAt: Date(),
            text: "Reposted reply text",
            webURL: URL(string: "https://makalam.com/@oldname/post/47831")!,
            detailRef: "/@oldname/post/47831", isReply: true
        )

        let thread = try await client.thread(for: repostedReply)
        XCTAssertEqual(ThreadReplyMockProtocol.requests.map(\.path), [
            "/@oldname/post/47831.data",
            "/@merwli/post/47831.data",
        ])
        XCTAssertTrue(thread.ancestorsTruncated)
        XCTAssertEqual(thread.ancestors.count, 2)
        if case .unavailable(let missingID) = thread.ancestors[0] {
            XCTAssertEqual(missingID, "47000")
        } else {
            XCTFail("Expected placeholder ancestor at index 0")
        }
        XCTAssertEqual(thread.ancestors[1].item?.key.id, "47796")
        XCTAssertEqual(thread.ancestors[1].item?.text, "Parent post text")
        XCTAssertEqual(thread.post.key.id, "47831")
        XCTAssertEqual(thread.continuation.map(\.key.id), ["47832"])
        XCTAssertEqual(thread.replies.comments.first?.likedByMe, true)
    }

    func testMakalamRESTThreadParsesAncestorsAndCommentActions() async throws {
        let client = signedInMakalamRESTClient()
        ThreadReplyMockProtocol.install { req in
            let normalized = req.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if req.method == "GET" && normalized == "api/posts/47831/thread" {
                return (200, "application/json", #"""
                {
                  "ancestors_truncated": false,
                  "ancestors": [
                    {
                      "id": 47796,
                      "path": "/@garlawach/post/47796",
                      "content": "Parent post",
                      "published_date": "2026-12-20T12:00:00Z",
                      "author": {"id": 1, "username": "garlawach", "name": "Asteroid"},
                      "images": []
                    }
                  ],
                  "post": {
                    "id": 47831,
                    "path": "/@merwli/post/47831",
                    "content": "Reply post",
                    "published_date": "2026-12-20T12:10:00Z",
                    "parent": 47796,
                    "author": {"id": 2, "username": "merwli", "name": "Merwli"},
                    "images": []
                  },
                  "replies": {"results": []}
                }
                """#)
            }
            if req.method == "POST" && normalized == "api/posts/50055/like" {
                return (200, "application/json", #"{"is_liked":true,"like_count":4}"#)
            }
            if req.method == "DELETE" && normalized == "api/posts/50055" {
                return (204, "application/json", "")
            }
            return (404, "application/json", "{}")
        }

        let item = FeedItem(
            key: ItemKey(site: .makalam, id: "47831"), kind: .pikir,
            author: Author(username: "merwli", name: "Merwli"), publishedAt: Date(),
            text: "Reply post", webURL: URL(string: "https://makalam.com/@merwli/post/47831")!,
            detailRef: "/@merwli/post/47831", isReply: true
        )
        let thread = try await client.thread(for: item)
        XCTAssertEqual(thread.ancestors.count, 1)
        XCTAssertEqual(thread.ancestors.first?.item?.key.id, "47796")

        let reply = Comment(key: ItemKey(site: .makalam, id: "50055"),
                            author: Author(username: "atajan", name: "Atajan"),
                            text: "Hi", createdAt: Date())
        let liked = try await client.setCommentLike(reply, on: item, on: true)
        XCTAssertTrue(liked.liked)
        XCTAssertEqual(liked.likeCount, 4)
        try await client.deleteComment(reply, on: item)
    }

    func testTeswirlerCommentsSendAuthorizationWhenSignedIn() async throws {
        let client = signedInTeswirlerClient()
        ThreadReplyMockProtocol.install { req in
            if req.path == "/pikirler/p-1" {
                return (200, "application/json", #"""
                {"data":{"id":"p-1","content":"Hello","createdAt":"2026-12-22T12:00:00.000Z","author":{"id":"a1","username":"u","name":"U"},"images":[]}}
                """#)
            }
            if req.path == "/pikirler/p-1/comments" || req.path == "/pikirler/p-1/comments/c-1/replies" {
                let authed = req.authorization?.hasPrefix("Bearer ") == true
                return (200, "application/json", #"""
                {"data":{"items":[{"id":"c-1","content":"Reply","createdAt":"2026-12-22T12:05:00.000Z","author":{"id":"a2","username":"b","name":"B"},"likesCount":3,"isLikedByMe":\#(authed ? "true" : "false"),"repliesCount":1}],"hasMore":false}}
                """#)
            }
            return (404, "application/json", "{}")
        }

        let item = FeedItem(
            key: ItemKey(site: .teswirler, id: "p-1"), kind: .pikir,
            author: Author(username: "u", name: "U"), publishedAt: Date(),
            text: "Hello", webURL: URL(string: "https://teswirler.com/pikirler/p-1")!,
            detailRef: "p-1"
        )
        let thread = try await client.thread(for: item)
        XCTAssertEqual(thread.replies.comments.first?.likedByMe, true)
        XCTAssertEqual(thread.replies.comments.first?.likeCount, 3)

        let firstComment = try XCTUnwrap(thread.replies.comments.first)
        let nested = try await client.commentReplies(of: firstComment, on: item, cursor: nil)
        XCTAssertEqual(nested.comments.first?.likedByMe, true)

        let commentReqs = ThreadReplyMockProtocol.requests.filter { $0.path.contains("/comments") }
        XCTAssertEqual(commentReqs.count, 2)
        XCTAssertTrue(commentReqs.allSatisfy { $0.authorization?.hasPrefix("Bearer ") == true })
    }
}
