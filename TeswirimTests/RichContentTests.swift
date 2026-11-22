import Foundation
import XCTest
#if SWIFT_PACKAGE
@testable import TeswirimCore
#else
@testable import Teswirim
#endif

/// Profiles, reposts, quotes, polls, video and chat extras, parsed from real responses captured on 2026-11-22.
final class RichContentTests: XCTestCase {
    // MARK: Teswirler

    func testTeswirlerVideoAndPoll() throws {
        let json = try JSONValue(data: fixture("teswirler-media.json"))
        let items = (json["data"]?.listItems ?? []).compactMap(TeswirlerClient.pikir)
        XCTAssertEqual(items.count, 2)
        let video = try XCTUnwrap(items.first { $0.images.contains(where: \.isVideo) })
        XCTAssertTrue(video.images.first { $0.isVideo }!.url.absoluteString.hasSuffix(".mp4"), "videos are kept, not dropped")
        let poll = try XCTUnwrap(items.compactMap(\.poll).first)
        XCTAssertGreaterThanOrEqual(poll.options.count, 2)
        XCTAssertNotNil(poll.totalVotes)
        let sum = poll.options.compactMap(\.percent).reduce(0, +)
        XCTAssertEqual(sum, 100, accuracy: 0.5, "percentages derived from vote counts")
    }

    func testTeswirlerProfileUsesPublicFieldsOnly() throws {
        let json = try JSONValue(data: fixture("teswirler-user.json"))
        let profile = try XCTUnwrap(TeswirlerClient.profile(json["data"]!))
        XCTAssertEqual(profile.site, .teswirler)
        XCTAssertEqual(profile.username, "billygenius98")
        XCTAssertNotNil(profile.userID)
        XCTAssertNotNil(profile.followers)
        XCTAssertNotNil(profile.posts)
        XCTAssertEqual(profile.tabs, [.posts, .articles])
        XCTAssertEqual(profile.webURL.absoluteString, "https://teswirler.com/@billygenius98")
        let mirror = Mirror(reflecting: profile).children.compactMap { $0.value as? String }
        XCTAssertFalse(mirror.contains { $0.contains("@example.invalid") }, "e-mail is never mapped")
    }

    func testTeswirlerMessageExtras() throws {
        let key = ConversationKey(site: .teswirler, id: "c1")
        let json = try JSONValue(data: Data(#"""
        {"id": "m2", "content": "Ine", "createdAt": "2026-11-22T06:00:00.000Z", "deletedAt": null,
         "attachmentUrl": "https://pub.example/teswirs/a.mp4", "attachmentType": "VIDEO",
         "sender": {"id": "u2", "username": "aman", "name": "Aman"},
         "parentMessage": {"id": "m1", "content": "Salam", "sender": {"id": "me", "username": "me", "name": "Men"}},
         "reactions": [{"emoji": "👍", "userId": "me"}, {"emoji": "👍", "userId": "u3"}, {"emoji": "😂", "userId": "u3"}]}
        """#.utf8))
        let m = try XCTUnwrap(TeswirlerClient.message(json, in: key, me: "me"))
        XCTAssertFalse(m.isMine)
        XCTAssertEqual(m.senderUsername, "aman")
        XCTAssertEqual(m.attachments.first?.kind, .video)
        XCTAssertEqual(m.replyTo, ReplyPreview(senderName: "Men", text: "Salam"))
        XCTAssertEqual(m.reactions, [Reaction(emoji: "👍", count: 2, mine: true), Reaction(emoji: "😂", count: 1, mine: false)])

        let deleted = try JSONValue(data: Data(#"{"id": "m3", "content": "x", "deletedAt": "2026-11-22T06:00:00Z", "attachmentUrl": "https://pub.example/a.jpg"}"#.utf8))
        let d = try XCTUnwrap(TeswirlerClient.message(deleted, in: key, me: "me"))
        XCTAssertTrue(d.isDeleted)
        XCTAssertTrue(d.attachments.isEmpty, "a deleted message shows no attachment")
    }

    // MARK: Makalam

    func testMakalamQuoteMatchAndThumbnails() throws {
        let json = try JSONValue(data: fixture("makalam-rich.json"))
        let page = MakalamClient.page(from: json, kind: nil)
        XCTAssertEqual(page.items.count, 3)
        let quote = try XCTUnwrap(page.items.compactMap(\.quote).first)
        XCTAssertEqual(quote.key.site, .makalam)
        XCTAssertFalse(quote.author.username.isEmpty)
        XCTAssertTrue(quote.webURL.absoluteString.hasPrefix("https://makalam.com/@"))
        let match = try XCTUnwrap(page.items.compactMap(\.match).first)
        XCTAssertFalse(match.home.isEmpty)
        XCTAssertFalse(match.away.isEmpty)
        let image = try XCTUnwrap(page.items.flatMap(\.images).first)
        XCTAssertNotNil(image.thumbURL, "the small rendition is used for feed tiles")
        XCTAssertNotNil(image.aspectRatio)
    }

    func testMakalamProfile() throws {
        let root = try TurboStream.decode(fixture("makalam-profile.data"))
        let data = try XCTUnwrap(TurboStream.routeData(root, route: "routes/profile-or-article"))
        let profile = try XCTUnwrap(MakalamClient.profile(data))
        XCTAssertEqual(profile.username, "festus")
        XCTAssertFalse(profile.name.isEmpty)
        XCTAssertNotNil(profile.followers)
        XCTAssertEqual(profile.tabs, [.posts, .replies, .reposts])
        let first = try XCTUnwrap(profile.firstPage)
        XCTAssertFalse(first.items.isEmpty)
        XCTAssertNotNil(first.nextCursor)
        XCTAssertTrue(first.items.allSatisfy { $0.key.site == .makalam })
    }

    /// `?tab=reposts`: entries carry `reposted_by` and `reposted_date`; the post keeps its own author and date.
    func testMakalamRepostsTab() throws {
        let root = try TurboStream.decode(fixture("makalam-profile-reposts.data"))
        let data = try XCTUnwrap(TurboStream.routeData(root, route: "routes/profile-or-article"))
        let page = MakalamClient.page(from: try XCTUnwrap(data["posts"]), kind: nil)
        XCTAssertFalse(page.items.isEmpty)
        for item in page.items {
            XCTAssertEqual(item.repostedBy?.username, "festus")
            XCTAssertNotEqual(item.author.username, "festus", "the original author is shown")
            XCTAssertNotNil(item.repostedAt)
        }
    }

    func testMakalamPollAndLinkMapping() throws {
        let post = try JSONValue(data: Data(#"""
        {"id": 1, "path": "/@a/post/1", "published_date": "2026-11-22T00:00:00+05:00", "author": {"username": "a"},
         "content": "Haýsy?", "images": [], "parent": null, "link_card_off": false,
         "link_preview": {"url": "https://example.com/x", "domain": "example.com", "title": "X", "image": "/cdn/x.webp"},
         "poll": {"options": [{"id": 1, "text": "A", "percent": 75, "is_winner": true}, {"id": 2, "text": "B", "percent": 25}],
                  "total_votes": 4, "ends_at": "2026-11-23T00:00:00+05:00", "is_ended": false, "results_visible": true, "choice": 1}}
        """#.utf8))
        let item = try XCTUnwrap(MakalamClient.item(post))
        XCTAssertEqual(item.poll?.options.map(\.percent), [75, 25])
        XCTAssertEqual(item.poll?.myChoice, "1")
        XCTAssertEqual(item.poll?.options.first?.isWinner, true)
        XCTAssertEqual(item.link?.domain, "example.com")
        XCTAssertEqual(item.link?.imageURL?.absoluteString, "https://makalam.com/cdn/x.webp")
    }

    /// Chat user id for `X-Chat-User` comes from the `sub` claim of the realtime token, as in the web client.
    func testMakalamChatUserFromToken() {
        let payload = Data(#"{"sub":"4242","exp":1}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        XCTAssertEqual(MakalamClient.jwtSubject("eyJhbGciOiJIUzI1NiJ9.\(payload).sig"), 4242)
        XCTAssertNil(MakalamClient.jwtSubject("not-a-token"))
        let zero = Data(#"{"sub":0}"#.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        XCTAssertNil(MakalamClient.jwtSubject("a.\(zero).b"), "only positive ids, like the site")
    }

    /// Field names from the site's chat client: `peer`, `last_message{kind,text,created,mine}`, `unread_count`;
    /// messages `seq`, `kind`, `text`, `created`, `mine`, `user`, `attachments`, `reply_to`, `reactions`.
    func testMakalamChatMapping() throws {
        let conv = try JSONValue(data: Data(#"""
        {"id": 7, "folder": "primary", "peer": {"username": "ata", "name": "Ata", "avatar": "/cdn/a.webp"},
         "last_message": {"kind": "image", "text": "", "created": "2026-11-22T10:00:00+05:00", "mine": false},
         "unread_count": 2, "updated": "2026-11-22T10:00:00+05:00"}
        """#.utf8))
        let c = try XCTUnwrap(MakalamClient.conversation(conv))
        XCTAssertEqual(c.key, ConversationKey(site: .makalam, id: "7"))
        XCTAssertEqual(c.peer?.username, "ata")
        XCTAssertEqual(c.lastMessageText, L10n.t("chat.attachment.photo"))
        XCTAssertEqual(c.unreadCount, 2)
        XCTAssertFalse(c.isRequest)
        XCTAssertTrue(MakalamClient.conversation(conv, isRequest: true)!.isRequest)

        let msg = try JSONValue(data: Data(#"""
        {"seq": 12, "client_id": "abc", "kind": "image", "text": "Ine", "created": "2026-11-22T10:00:00+05:00", "mine": true,
         "user": {"username": "me", "name": "Men"},
         "attachments": [{"kind": "image", "url": "/cdn/x.webp", "thumb_url": "/cdn/x-s.webp", "width": 800, "height": 600}],
         "reply_to": {"seq": 11, "text": "Salam", "user": {"username": "ata", "name": "Ata"}},
         "reactions": [{"emoji": "❤️", "count": 3, "mine": true}]}
        """#.utf8))
        let m = try XCTUnwrap(MakalamClient.message(msg, in: ConversationKey(site: .makalam, id: "7")))
        XCTAssertEqual(m.seq, 12)
        XCTAssertTrue(m.isMine)
        XCTAssertEqual(m.clientID, "abc")
        XCTAssertEqual(m.attachments.first?.url.absoluteString, "https://makalam.com/cdn/x.webp")
        XCTAssertEqual(m.attachments.first?.thumbURL?.absoluteString, "https://makalam.com/cdn/x-s.webp")
        XCTAssertEqual(m.replyTo, ReplyPreview(senderName: "Ata", text: "Salam"))
        XCTAssertEqual(m.reactions, [Reaction(emoji: "❤️", count: 3, mine: true)])
    }

    func testSnapshotsWithoutNewFieldsStillDecode() throws {
        // A FeedItem saved before media kinds/reposts existed.
        let old = #"{"key":{"site":"teswirler","id":"1"},"kind":"pikir","author":{"username":"a","name":""},"publishedAt":0,"text":"x","images":[{"url":"https://e.x/a.jpg"}],"webURL":"https://e.x","detailRef":"1","isReply":false}"#
        let item = try JSONDecoder().decode(FeedItem.self, from: Data(old.utf8))
        XCTAssertFalse(item.images[0].isVideo)
        XCTAssertNil(item.repostedBy)
    }
}

/// Links to the two sites open natively; everything else goes to the browser.
final class SiteLinkTests: XCTestCase {
    private func parse(_ s: String) -> SiteLink? { SiteLink.parse(URL(string: s)!) }

    func testProfiles() {
        XCTAssertEqual(parse("https://makalam.com/@festus/"), .profile(.makalam, "festus"))
        XCTAssertEqual(parse("https://teswirler.com/@billygenius98"), .profile(.teswirler, "billygenius98"))
    }

    func testPostsAndArticles() throws {
        guard case .post(let mk) = parse("https://makalam.com/@festus/post/10627") else { return XCTFail() }
        XCTAssertEqual(mk.key, ItemKey(site: .makalam, id: "10627"))
        XCTAssertEqual(mk.detailRef, "/@festus/post/10627")
        XCTAssertEqual(mk.author.username, "festus")
        XCTAssertTrue(mk.isLinkStub)

        guard case .article(let art) = parse("https://makalam.com/dsa-da-o-1-o-log-n-1754/") else { return XCTFail() }
        XCTAssertEqual(art.detailRef, "/dsa-da-o-1-o-log-n-1754/")

        guard case .post(let tw) = parse("https://teswirler.com/pikirler/a1fcd5d0-4741") else { return XCTFail() }
        XCTAssertEqual(tw.detailRef, "a1fcd5d0-4741")
        guard case .article(let blog) = parse("https://teswirler.com/atasy-aridir") else { return XCTFail() }
        XCTAssertEqual(blog.detailRef, "atasy-aridir")
    }

    func testOtherPagesStayInTheBrowser() {
        XCTAssertNil(parse("https://teswirler.com/bildirisler"))
        XCTAssertNil(parse("https://teswirler.com/sahsy-hat/5"))
        XCTAssertNil(parse("https://makalam.com/notifications/"))
        XCTAssertNil(parse("https://makalam.com/"))
        XCTAssertNil(parse("https://example.com/@festus"))
        XCTAssertNil(parse("mailto:a@b.c"))
    }

    /// Makalam chat messages carry `link_cards` and a shared `post`.
    func testMakalamChatCardsAndSharedPost() throws {
        let json = try JSONValue(data: Data(#"""
        {"seq": 3, "kind": "post", "text": "", "created": "2026-11-22T10:00:00+05:00", "mine": false,
         "link_cards": [{"url": "https://example.com/a", "domain": "example.com", "title": "A", "image": "/cdn/a.webp"}],
         "post": {"id": 10627, "path": "/@festus/post/10627", "author": {"username": "festus", "name": "Saif"},
                  "content": "Salam", "images": [], "published_date": "2026-11-21T22:22:35+05:00"}}
        """#.utf8))
        let m = try XCTUnwrap(MakalamClient.message(json, in: ConversationKey(site: .makalam, id: "1")))
        XCTAssertEqual(m.linkCards.first?.domain, "example.com")
        XCTAssertEqual(m.linkCards.first?.imageURL?.absoluteString, "https://makalam.com/cdn/a.webp")
        XCTAssertEqual(m.sharedPost?.author.username, "festus")
        XCTAssertEqual(m.text, "", "no placeholder text under a shared post")
    }
}
