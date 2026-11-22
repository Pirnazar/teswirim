import Foundation
import TeswirimCore

// Live, anonymous checks of the real sites with the app's own clients.
// Never signs in and never writes. Run:  Tools\swift-win.cmd run --build-system native LiveCheck
// (macOS/Linux: swift run LiveCheck)

@MainActor
func main() async {
    var failures = 0
    func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        print((ok ? "PASS " : "FAIL ") + name + (detail.isEmpty ? "" : " — " + detail))
        if !ok { failures += 1 }
    }
    func fmt(_ d: Date?) -> String { d.map { ISO8601DateFormatter().string(from: $0) } ?? "-" }

    let clients = ClientFactory.make(store: MemorySecretStore())
    let teswirler = clients[.teswirler]!
    let makalam = clients[.makalam]!

    // 1. First pages, per site, per stream
    for (site, client) in [(Site.teswirler, teswirler), (Site.makalam, makalam)] {
        do {
            let p = try await client.pikirPage(cursor: nil)
            check("\(site) pikir page 1", !p.items.isEmpty || p.oldestDate != nil,
                  "\(p.items.count) pikir, next=\(p.nextCursor != nil), oldest=\(fmt(p.oldestDate))")
            check("\(site) pikir kinds", p.items.allSatisfy { $0.kind == .pikir && $0.key.site == site })
            if let cursor = p.nextCursor {
                let p2 = try await client.pikirPage(cursor: cursor)
                let overlap = Set(p.items.map(\.key)).intersection(p2.items.map(\.key))
                check("\(site) pikir page 2", !p2.items.isEmpty || p2.oldestDate != nil, "\(p2.items.count) items, overlap with page 1: \(overlap.count)")
            }
            let a = try await client.articlePage(cursor: nil)
            check("\(site) article page 1", a.oldestDate != nil, "\(a.items.count) articles on first page")
            if let first = p.items.first {
                let thread = try await client.thread(for: first)
                check("\(site) post detail + replies", thread.post.key == first.key, "\(thread.replies.comments.count) replies loaded")
            }
            var articleSample = a.items.first
            var cursor = a.nextCursor
            var pages = 1
            while articleSample == nil, let c = cursor, pages < 6 {
                let next = try await client.articlePage(cursor: c)
                articleSample = next.items.first
                cursor = next.nextCursor
                pages += 1
            }
            if let article = articleSample {
                let detail = try await client.article(for: article)
                let blocks = HTMLBlocks.parse(detail.html, baseURL: site.webBase)
                let comments = try await client.articleComments(detail, cursor: nil)
                check("\(site) article reader", !blocks.isEmpty, "\"\(detail.item.title ?? "")\" → \(blocks.count) blocks, \(comments.comments.count) comments")
            } else {
                check("\(site) article sample", site == .makalam, "no article in \(pages) pages of the ranked feed")
            }
        } catch {
            check("\(site) reading", false, "\(error)")
        }
    }

    // 2. Mixed pagination over live data
    let feed = FeedController(kind: .pikir, clients: clients)
    await feed.start()
    print("INFO merged start: visible=\(feed.visible.count) failed=\(feed.failedSites)")
    for _ in 0..<4 { await feed.loadMore() }
    let visible = feed.visible
    check("merged feed sorted newest first", visible == visible.sorted(by: FeedMerger.newestFirst))
    check("merged feed has both sources", Set(visible.map(\.key.site)).count == 2,
          "makalam=\(visible.filter { $0.key.site == .makalam }.count) teswirler=\(visible.filter { $0.key.site == .teswirler }.count)")
    check("merged feed unique by site+id", Set(visible.map(\.key)).count == visible.count)
    for site in Site.allCases {
        let s = feed.merger.state(site)
        print("INFO \(site): pages=\(s.pagesLoaded) oldest=\(fmt(s.oldestSeen)) hasMore=\(s.hasMore)")
    }

    print("INFO merged after 4 loads: visible=\(visible.count) held=\(feed.heldCount)")

    // 2b. Speed as the app sees it: one client set for both tabs (Makalam pages are shared between them)
    let timing = ClientFactory.make(store: MemorySecretStore())
    var started = Date()
    let pikirler = FeedController(kind: .pikir, clients: timing)
    await pikirler.start()
    let pikirlerTime = Date().timeIntervalSince(started)
    started = Date()
    let makalalar = FeedController(kind: .article, clients: timing)
    await makalalar.start()
    let makalalarTime = Date().timeIntervalSince(started)
    print(String(format: "INFO first rows: Pikirler %.2fs (%d rows), Makalalar %.2fs (%d rows, Makalam page reused)",
                 pikirlerTime, pikirlerTime.isNaN ? 0 : pikirler.visible.count, makalalarTime, makalalar.visible.count))
    check("Makalalar shows rows right after first pages", !makalalar.visible.isEmpty)
    started = Date()
    await makalalar.loadMore()
    print(String(format: "INFO Makalalar next load %.2fs → %d rows", Date().timeIntervalSince(started), makalalar.visible.count))

    // 3. Writes without a session must be refused locally, never sent
    do {
        _ = try await teswirler.publish(PikirDraft(site: .teswirler, text: "test"))
        check("teswirler publish without session refused", false)
    } catch { check("teswirler publish without session refused", (error as? APIError) == .signInRequired) }
    do {
        _ = try await makalam.publish(PikirDraft(site: .makalam, text: "test"))
        check("makalam unverified publish disabled", false)
    } catch { check("makalam unverified publish disabled", (error as? APIError) == .notSupported("caps.makalam.unverified")) }
    do {
        _ = try await teswirler.conversations(cursor: nil)
        check("teswirler chats need session", false)
    } catch { check("teswirler chats need session", (error as? APIError) == .signInRequired) }

    for (site, client) in [(Site.teswirler, teswirler), (Site.makalam, makalam)] {
        do {
            _ = try await client.activity()
            check("\(site) notifications need session", false)
        } catch { check("\(site) notifications need session", (error as? APIError) == .signInRequired) }
    }

    print(failures == 0 ? "ALL LIVE CHECKS PASSED" : "\(failures) LIVE CHECK(S) FAILED")
    exit(failures == 0 ? 0 : 1)
}

await main()
