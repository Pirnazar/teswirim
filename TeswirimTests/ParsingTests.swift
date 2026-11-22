import Foundation
import XCTest
#if SWIFT_PACKAGE
@testable import TeswirimCore
#else
@testable import Teswirim
#endif

/// Fixtures are real anonymous responses captured on 2026-11-22 (see README → "Проверки").
final class ParsingTests: XCTestCase {
    func testDatesFromBothSites() {
        XCTAssertNotNil(SiteDate.parse("2026-11-21T20:58:22.538Z"))
        let makalam = SiteDate.parse("2026-11-22T00:30:48.532441+05:00")
        XCTAssertNotNil(makalam)
        XCTAssertEqual(makalam!.timeIntervalSince1970, SiteDate.parse("2026-11-21T19:30:48.532Z")!.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertNotNil(SiteDate.parse("2026-11-22T00:30:48+05:00"))
    }

    func testTeswirlerPikirPage() throws {
        let json = try JSONValue(data: fixture("teswirler-pikirler.json"))
        let items = (json["data"]?["items"]?.array ?? []).compactMap(TeswirlerClient.pikir)
        XCTAssertEqual(items.count, 5)
        XCTAssertTrue(items.allSatisfy { $0.kind == .pikir && $0.key.site == .teswirler })
        XCTAssertEqual(items, items.sorted(by: FeedMerger.newestFirst), "sort=latest is chronological")
        XCTAssertTrue(items[0].webURL.absoluteString.hasPrefix("https://teswirler.com/pikirler/"))
        XCTAssertNotNil(json["data"]?["nextCursor"]?.text)
    }

    func testTeswirlerBlogs() throws {
        let list = try JSONValue(data: fixture("teswirler-blogs.json"))
        let items = (list["data"]?["items"]?.array ?? []).compactMap(TeswirlerClient.blog)
        XCTAssertFalse(items.isEmpty)
        XCTAssertTrue(items.allSatisfy { $0.kind == .article && $0.title != nil })
        let detail = try JSONValue(data: fixture("teswirler-blog.json"))
        XCTAssertTrue((detail["data"]?["body"]?.string ?? "").contains("<p>"))
        let comments = try JSONValue(data: fixture("teswirler-comments.json"))
        XCTAssertEqual(comments["data"]!.listItems.compactMap(TeswirlerClient.comment).count, 2)
    }

    func testTurboStreamHomeFeed() throws {
        let root = try TurboStream.decode(fixture("makalam-home.data"))
        let feed = try XCTUnwrap(TurboStream.routeData(root, route: "routes/home")?["home"]?["feed"])
        XCTAssertEqual(feed["source"]?.string, "for_you")
        XCTAssertEqual(feed["items"]?.array?.count, 20)
        XCTAssertEqual(TurboStream.routeData(root, route: "root")?["postRules"]?["post_max_length"]?.int, 500)

        let pikirs = MakalamClient.page(from: feed, kind: .pikir)
        let articles = MakalamClient.page(from: feed, kind: .article)
        XCTAssertEqual(pikirs.items.count + articles.items.count, 20)
        XCTAssertNotNil(pikirs.nextCursor)
        XCTAssertNotNil(pikirs.oldestDate)
        XCTAssertTrue(pikirs.items.allSatisfy { $0.key.site == .makalam && $0.webURL.host == "makalam.com" })
    }

    func testMakalamFeedPageJSON() throws {
        let json = try JSONValue(data: fixture("makalam-feed-page.json"))
        let page = MakalamClient.page(from: json, kind: .pikir)
        XCTAssertFalse(page.items.isEmpty)
        XCTAssertTrue(page.hasMore)
    }

    func testMakalamThreadAndArticle() throws {
        let thread = try TurboStream.decode(fixture("makalam-thread.data"))
        let data = try XCTUnwrap(TurboStream.routeData(thread, route: "routes/posts/thread"))
        XCTAssertNotNil(data["thread"]?["post"].flatMap { MakalamClient.item($0) })
        XCTAssertFalse(MakalamClient.replies(data["thread"]?["replies"], fallbackNext: nil).comments.isEmpty)

        let article = try TurboStream.decode(fixture("makalam-article.data"))
        let a = try XCTUnwrap(TurboStream.routeData(article, route: "routes/profile-or-article")?["article"])
        XCTAssertEqual(a["title"]?.string, "Sözleriň gysga ýazylyşy")
        XCTAssertFalse(HTMLBlocks.parse(a["content"]?.string ?? "").isEmpty)
    }

    func testTurboStreamRedirect() {
        let payload = #"[["SingleFetchRedirect",1],{"_2":3,"_4":5},"redirect","/login/?next=%2Fdiscover","status",302]"#
        XCTAssertThrowsError(try TurboStream.decode(Data(payload.utf8))) { error in
            XCTAssertEqual(error as? TurboStream.DecodeError, .redirect("/login/?next=%2Fdiscover"))
        }
    }

    /// `GET /login/_.data` captured live (CSRF token value replaced).
    func testMakalamLoginLoader() throws {
        let root = try TurboStream.decode(fixture("makalam-login.data"))
        XCTAssertEqual(TurboStream.routeData(root, route: "routes/login")?["csrfToken"]?.string, "FIXTURE_CSRF_TOKEN")
        XCTAssertEqual(TurboStream.routeData(root, route: "routes/login")?["google"]?.bool, true)
        XCTAssertEqual(TurboStream.routeData(root, route: "root")?["user"]?.isNull, true) // anonymous
    }

    func testMakalamLoginFormFields() {
        let body = String(decoding: MakalamClient.loginForm(token: "t0k", username: "ata", password: "p&ss word"), as: UTF8.self)
        XCTAssertEqual(body, "csrfmiddlewaretoken=t0k&website=&username=ata&password=p%26ss+word")
    }

    func testMakalamLoginActionResults() {
        // Action data shape from the `routes/login` module: {errors, wrongLogin, username, stamp, limit}.
        let wrong = #"[{"_1":2,"_3":4,"_5":6},"errors",{"_7":8},"wrongLogin",true,"username","ata","__all__",[9],"Nädogry"]"#
        XCTAssertEqual(MakalamClient.loginFailure(status: 200, body: Data(wrong.utf8)),
                       .http(status: 401, message: L10n.t("login.failed")))

        let field = #"[{"_1":2,"_3":4},"errors",{"_5":6},"wrongLogin",false,"username",[7],"Bu meýdan hökmany"]"#
        XCTAssertEqual(MakalamClient.loginFailure(status: 200, body: Data(field.utf8)),
                       .http(status: 400, message: "Bu meýdan hökmany"))

        let redirect = #"[["SingleFetchRedirect",1],{"_2":3,"_4":5},"redirect","/","status",302]"#
        XCTAssertNil(MakalamClient.loginFailure(status: 202, body: Data(redirect.utf8)))
        XCTAssertEqual(MakalamClient.loginFailure(status: 403, body: Data()), .http(status: 403, message: nil))
    }

    func testMakalamDataPaths() {
        XCTAssertEqual(MakalamClient.dataPath(for: "/"), "/_.data")
        XCTAssertEqual(MakalamClient.dataPath(for: "/@ata/post/1"), "/@ata/post/1.data")
        XCTAssertEqual(MakalamClient.dataPath(for: "/slug-12/"), "/slug-12/_.data")
    }

    func testConversationMappingKeepsSitesApart() throws {
        let t = TeswirlerClient.conversation(try JSONValue(data: Data(#"""
        {"id":"42","isGroup":false,"participants":[{"id":"me","username":"me"},{"id":"u2","username":"aman","name":"Aman"}],
         "lastMessage":{"content":"Salam","createdAt":"2026-11-21T10:00:00.000Z","senderId":"u2"},"isUnread":true}
        """#.utf8)), me: "me")
        let m = MakalamClient.conversation(try JSONValue(data: Data(#"""
        {"id":42,"peer":{"username":"aman","name":"Aman"},"last_message":{"text":"Salam","created":"2026-11-21T15:00:00+05:00","mine":false},
         "unread_count":2,"has_unread":true,"kind":"active"}
        """#.utf8)))
        XCTAssertEqual(t?.title, "Aman")
        XCTAssertEqual(m?.title, "Aman")
        XCTAssertNotEqual(t?.key, m?.key, "same peer nick and id on two sites are two conversations")
        XCTAssertEqual(t?.hasUnread, true)
        XCTAssertEqual(m?.unreadCount, 2)
        XCTAssertEqual(t?.lastMessageIsMine, false)
    }

    func testHTMLBlocks() {
        let html = """
        <h2>Başlyk &amp; giriş</h2><p>Bir <strong>gal</strong> we <a href="/x">salgy</a>.<br>Täze setir</p>
        <figure class="image"><img src="https://e.com/a.webp" alt="surat"><figcaption>Düşündiriş</figcaption></figure>
        <ol><li>Bir</li><li>Iki</li></ol><blockquote><p>Sitata</p></blockquote><script>alert(1)</script><hr>
        """
        let blocks = HTMLBlocks.parse(html, baseURL: URL(string: "https://makalam.com"))
        guard blocks.count == 7 else { return XCTFail("\(blocks)") }
        XCTAssertEqual(blocks[0], .heading(level: 2, runs: [InlineRun(text: "Başlyk & giriş")]))
        if case .paragraph(let runs) = blocks[1] {
            XCTAssertTrue(runs.contains { $0.bold && $0.text == "gal" })
            XCTAssertEqual(runs.first { $0.link != nil }?.link?.absoluteString, "https://makalam.com/x")
            XCTAssertTrue(HTMLBlocks.plainText(runs).contains("\nTäze setir"))
        } else { XCTFail() }
        XCTAssertEqual(blocks[2], .image(url: URL(string: "https://e.com/a.webp")!, caption: "Düşündiriş"))
        XCTAssertEqual(blocks[3], .listItem(marker: "1.", depth: 0, runs: [InlineRun(text: "Bir")]))
        XCTAssertEqual(blocks[4], .listItem(marker: "2.", depth: 0, runs: [InlineRun(text: "Iki")]))
        XCTAssertEqual(blocks[5], .quote([InlineRun(text: "Sitata")]))
        XCTAssertEqual(blocks[6], .rule)
    }
}
