import Foundation
import XCTest
#if SWIFT_PACKAGE
@testable import TeswirimCore
#else
@testable import Teswirim
#endif

/// Likes, reposts, bookmarks, search, tags, voice and realtime: mapping of both sites' answers.
final class SocialTests: XCTestCase {
    func testMakalamPostStateFields() throws {
        let post = try JSONValue(data: Data(#"""
        {"id": 5, "path": "/@a/post/5", "published_date": "2026-11-22T00:00:00+05:00", "author": {"username": "a"},
         "content": "x", "images": [], "parent": null, "like_count": 7, "repost_count": 2,
         "is_liked": true, "is_reposted": false, "can_edit": true, "can_delete": true}
        """#.utf8))
        let item = try XCTUnwrap(MakalamClient.item(post))
        XCTAssertEqual(item.state, PostState(liked: true, likeCount: 7, reposted: false, repostCount: 2, saved: nil))
        XCTAssertEqual(item.canEdit, true)
        XCTAssertEqual(item.canDelete, true)
    }

    func testTeswirlerPostStateFields() throws {
        let json = try JSONValue(data: Data(#"""
        {"id": "p", "content": "x", "createdAt": "2026-11-22T00:00:00Z", "author": {"username": "a"},
         "likesCount": 3, "repliesCount": 4, "isLikedByMe": true, "isSavedByMe": true}
        """#.utf8))
        let item = try XCTUnwrap(TeswirlerClient.pikir(json))
        XCTAssertEqual(item.likedByMe, true)
        XCTAssertEqual(item.savedByMe, true)
        XCTAssertEqual(item.replyCount, 4, "search results name it repliesCount")
    }

    func testPostStateMergeKeepsKnownFields() {
        let feed = PostState(liked: false, likeCount: 3, reposted: false, repostCount: 1, saved: nil)
        let answer = PostState(liked: true, likeCount: 4)
        XCTAssertEqual(answer.merged(over: feed), PostState(liked: true, likeCount: 4, reposted: false, repostCount: 1, saved: nil))
    }

    func testMakalamSearchPages() throws {
        let posts = try JSONValue(data: Data(#"""
        {"results": [{"id": 1, "path": "/@a/post/1", "published_date": "2026-11-22T00:00:00+05:00", "author": {"username": "a"},
                      "content": "salam", "images": [], "parent": null}], "next": "c2"}
        """#.utf8))
        let p = MakalamClient.searchPage(posts, scope: .posts)
        XCTAssertEqual(p.items.map(\.key.id), ["1"])
        XCTAssertEqual(p.nextCursor, "c2")

        let articles = try JSONValue(data: Data(#"""
        {"results": [{"id": 9, "title": "Makala", "path": "/makala-9/", "author": {"username": "b", "name": "B"},
                      "excerpt": "Gysga", "banner": "/cdn/b.webp", "read_time": 4, "like_count": 2}], "next": null}
        """#.utf8))
        let a = MakalamClient.searchPage(articles, scope: .articles)
        let article = try XCTUnwrap(a.items.first)
        XCTAssertEqual(article.kind, .article)
        XCTAssertEqual(article.title, "Makala")
        XCTAssertEqual(article.detailRef, "/makala-9/")
        XCTAssertEqual(article.coverURL?.absoluteString, "https://makalam.com/cdn/b.webp")
        XCTAssertEqual(article.readMinutes, 4)
        XCTAssertNil(a.nextCursor)

        let people = try JSONValue(data: Data(#"{"results": [{"username": "salamoff", "name": "Shatlyk", "avatar": null}], "next": null}"#.utf8))
        XCTAssertEqual(MakalamClient.searchPage(people, scope: .people).people.map(\.username), ["salamoff"])
    }

    func testTagLinks() {
        XCTAssertEqual(SiteLink.parse(URL(string: "https://makalam.com/tags/futbol/")!), .tag("futbol"))
        XCTAssertEqual(SiteLink.parse(URL(string: "https://teswirler.com/hashtag/G%C3%BCn%C3%BC%C5%88")!), .tag("Günüň"))
        XCTAssertEqual(Hashtag.slug("#Futbol."), "futbol")
    }

    func testVoiceAttachment() throws {
        let json = try JSONValue(data: Data(#"""
        {"seq": 3, "kind": "voice", "text": "", "created": "2026-11-22T10:00:00+05:00", "mine": false,
         "attachments": [{"kind": "voice", "url": "/cdn/v.m4a", "duration_ms": 4200}]}
        """#.utf8))
        let m = try XCTUnwrap(MakalamClient.message(json, in: ConversationKey(site: .makalam, id: "1")))
        XCTAssertEqual(m.attachments.first?.kind, .audio)
        XCTAssertEqual(m.attachments.first?.durationMs, 4200)
    }

    func testPersonalChannelPublications() {
        XCTAssertEqual(Centrifugo.userChannel("42"), "chat:user#42")
        let subscribe = Centrifugo.subscribe(id: 4, channel: "chat:user#42")
        XCTAssertFalse(subscribe.contains("token"), "personal channels need no token")
        XCTAssertEqual(Centrifugo.events(in: #"{"push":{"channel":"chat:user#42","pub":{"data":{"type":"message"}}}}"#),
                       [.publication(channel: "chat:user#42")])
    }

    func testCapabilities() {
        let clients = ClientFactory.make(store: MemorySecretStore())
        let t = clients[.teswirler]!.capabilities, m = clients[.makalam]!.capabilities
        XCTAssertTrue(t.likes && t.reposts && t.quotePosts && t.bookmarks && t.pollVoting && t.editPosts && t.deletePosts && t.follow && t.search)
        XCTAssertTrue(t.commentLikes && t.deleteComments && t.deleteConversations && t.topics && t.userSafety && t.savedLists && t.followersLists && t.onlineUsers && t.pushTokens)
        XCTAssertTrue(m.likes && m.reposts && m.pollVoting && m.editPosts && m.deletePosts && m.follow && m.search)
        XCTAssertFalse(m.bookmarks, "The existing web transport has no bookmark support")
        XCTAssertTrue(m.chatRequests && m.chatPeopleSearch)
        let experimental = ClientFactory.make(store: MemorySecretStore(), makalamRESTEnabled: true)
        XCTAssertTrue(clients[.makalam] is MakalamClient)
        XCTAssertTrue(experimental[.makalam] is MakalamRESTClient)
        XCTAssertTrue(experimental[.makalam]?.capabilities.bookmarks == true)
        XCTAssertTrue(experimental[.makalam]?.capabilities.savedLists == true)
    }

    func testMakalamTransportsKeepTheirSessionsSeparate() {
        let store = MemorySecretStore()
        let web = SessionVault(store: store, site: .makalam)
        let rest = SessionVault(store: store, site: .makalam, sessionVariant: "rest")
        let account = Account(site: .makalam, userID: "42", username: "test", name: "Test")
        web.save(StoredSession(cookies: Data([1]), account: account))
        rest.save(StoredSession(accessToken: "example-token", account: account))

        rest.clear()
        XCTAssertNil(rest.load())
        XCTAssertEqual(web.load()?.account, account)
    }
}
