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

    let restEnabled = CommandLine.arguments.contains("--makalam-rest")
    let clients = ClientFactory.make(store: MemorySecretStore(), makalamRESTEnabled: restEnabled)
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

    // 2c. Profiles, reposts and media (public)
    for (site, client) in [(Site.teswirler, teswirler), (Site.makalam, makalam)] {
        guard let author = feed.visible.first(where: { $0.key.site == site })?.author.username else {
            check("\(site) profile sample", false, "no author in feed"); continue
        }
        do {
            let profile = try await client.profile(username: author)
            check("\(site) profile", profile.username.lowercased() == author.lowercased(),
                  "@\(profile.username): followers=\(profile.followers ?? -1) posts=\(profile.posts ?? -1) tabs=\(profile.tabs.map(\.rawValue))")
            for tab in profile.tabs where profile.canViewContent {
                let p1 = try await client.profileItems(username: author, tab: tab, cursor: nil)
                var detail = "\(p1.items.count) items, next=\(p1.nextCursor != nil)"
                var ok = p1.items.allSatisfy { $0.key.site == site }
                if let next = p1.nextCursor {
                    let p2 = try await client.profileItems(username: author, tab: tab, cursor: next)
                    let overlap = Set(p1.items.map(\.key)).intersection(p2.items.map(\.key)).count
                    detail += ", page 2: \(p2.items.count), overlap \(overlap)"
                    ok = ok && overlap == 0
                }
                if tab == .reposts { ok = ok && p1.items.allSatisfy { $0.repostedBy?.username.lowercased() == author.lowercased() } }
                check("\(site) profile tab \(tab.rawValue)", ok, detail)
            }
        } catch {
            check("\(site) profile", false, "\(error)")
        }
    }
    do {
        let reposts = try await makalam.profileItems(username: "festus", tab: .reposts, cursor: nil)
        check("makalam reposts carry reposted_by", !reposts.items.isEmpty && reposts.items.allSatisfy { $0.repostedBy != nil },
              "\(reposts.items.count) reposts, e.g. by @\(reposts.items.first?.repostedBy?.username ?? "-") of @\(reposts.items.first?.author.username ?? "-")")
    } catch { check("makalam reposts carry reposted_by", false, "\(error)") }
    let media = feed.visible.flatMap(\.images)
    print("INFO media in merged feed: \(media.filter { !$0.isVideo }.count) photos, \(media.filter(\.isVideo).count) videos; "
          + "polls \(feed.visible.filter { $0.poll != nil }.count), quotes \(feed.visible.filter { $0.quote != nil }.count), "
          + "links \(feed.visible.filter { $0.link != nil }.count), matches \(feed.visible.filter { $0.match != nil }.count)")
    do {
        let profile = try await teswirler.profile(username: feed.visible.first { $0.key.site == .teswirler }?.author.username ?? "x")
        _ = try await teswirler.startConversation(with: profile)
        check("teswirler new chat needs session", false)
    } catch { check("teswirler new chat needs session", (error as? APIError) == .signInRequired) }

    // 2c'. Answers to replies (second level and deeper)
    for (site, client) in [(Site.teswirler, teswirler), (Site.makalam, makalam)] {
        var checked = false
        for post in feed.visible.filter({ $0.key.site == site && ($0.replyCount ?? 0) >= 2 }).prefix(12) where !checked {
            guard let thread = try? await client.thread(for: post),
                  let parent = thread.replies.comments.first(where: { ($0.replyCount ?? 0) > 0 }) else { continue }
            checked = true
            do {
                let page = try await client.commentReplies(of: parent, on: post, cursor: nil)
                check("\(site) answers to a reply", !page.comments.isEmpty && page.comments.allSatisfy { $0.key.site == site },
                      "\(page.comments.count) of \(parent.replyCount ?? 0), deeper: \(page.comments.filter { ($0.replyCount ?? 0) > 0 }.count)")
            } catch { check("\(site) answers to a reply", false, "\(error)") }
        }
        if !checked { print("INFO \(site): no reply with answers among the first posts") }
    }

    // 2e. Search (three scopes, two pages) and tag pages, both sites
    for (site, client) in [(Site.teswirler, teswirler), (Site.makalam, makalam)] {
        for scope in SearchScope.allCases {
            do {
                let p1 = try await client.search("salam", scope: scope, cursor: nil)
                var detail = "\(p1.people.count) people, \(p1.items.count) items, next=\(p1.nextCursor != nil)"
                var ok = p1.items.allSatisfy { $0.key.site == site } && !(p1.people.isEmpty && p1.items.isEmpty)
                if let next = p1.nextCursor {
                    let p2 = try await client.search("salam", scope: scope, cursor: next)
                    let overlap = scope == .people
                        ? Set(p1.people.map(\.username)).intersection(p2.people.map(\.username)).count
                        : Set(p1.items.map(\.key)).intersection(p2.items.map(\.key)).count
                    detail += ", page 2 overlap \(overlap)"
                    ok = ok && overlap == 0
                }
                check("\(site) search \(scope.rawValue)", ok, detail)
            } catch { check("\(site) search \(scope.rawValue)", false, "\(error)") }
        }
        let tag = feed.visible.lazy.compactMap { item in
            item.text.split(separator: " ").first { $0.hasPrefix("#") && $0.count > 2 }.map(String.init)
        }.first ?? "#futbol"
        do {
            let page = try await client.tagPage(tag, cursor: nil)
            check("\(site) tag page", page.items.allSatisfy { $0.key.site == site }, "\(tag): \(page.items.count) items")
        } catch { check("\(site) tag page", false, "\(tag): \(error)") }
    }
    if let item = feed.visible.first(where: { $0.key.site == .makalam }) {
        do { _ = try await makalam.setLike(item, on: true); check("makalam like needs session", false) }
        catch { check("makalam like needs session", (error as? APIError) == .signInRequired) }
    }

    // 2d. Time to open a post, an article and a profile (what the reader waits for after a tap)
    func timed<T>(_ label: String, _ work: () async throws -> T) async -> T? {
        let start = Date()
        do {
            let value = try await work()
            print(String(format: "INFO open %@: %.2fs", label, Date().timeIntervalSince(start)))
            return value
        } catch {
            check("open \(label)", false, "\(error)")
            return nil
        }
    }
    let speed = ClientFactory.make(store: MemorySecretStore())
    if let post = feed.visible.first(where: { $0.key.site == .teswirler && ($0.replyCount ?? 0) > 0 }) {
        _ = await timed("Teswirler post + replies (parallel)") { try await speed[.teswirler]!.thread(for: post) }
    }
    if let post = feed.visible.first(where: { $0.key.site == .makalam }) {
        _ = await timed("Makalam post + replies (_routes)") { try await speed[.makalam]!.thread(for: post) }
    }
    if let blog = try? await speed[.teswirler]!.articlePage(cursor: nil).items.first {
        let detail = await timed("Teswirler article + comments (parallel)") { try await speed[.teswirler]!.article(for: blog) }
        check("Teswirler article carries its first comments", detail?.embeddedComments != nil)
    }
    if let author = feed.visible.first(where: { $0.key.site == .teswirler })?.author.username {
        let profile = await timed("Teswirler profile + posts (parallel)") { try await speed[.teswirler]!.profile(username: author) }
        check("Teswirler profile carries its first posts", profile?.firstPage != nil)
    }
    _ = await timed("Makalam profile (_routes)") { try await speed[.makalam]!.profile(username: "festus") }

    // 3. Writes without a session must be refused locally, never sent
    do {
        _ = try await teswirler.publish(PikirDraft(site: .teswirler, text: "test"))
        check("teswirler publish without session refused", false)
    } catch { check("teswirler publish without session refused", (error as? APIError) == .signInRequired) }
    do {
        _ = try await makalam.publish(PikirDraft(site: .makalam, text: "test"))
        check("makalam publish without session refused", false)
    } catch { check("makalam publish without session refused", (error as? APIError) == .signInRequired) }
    do {
        _ = try await teswirler.conversations(cursor: nil)
        check("teswirler chats need session", false)
    } catch { check("teswirler chats need session", (error as? APIError) == .signInRequired) }
    do {
        _ = try await makalam.conversations(cursor: nil)
        check("makalam chats need session", false)
    } catch { check("makalam chats need session", (error as? APIError) == .signInRequired) }

    for (site, client) in [(Site.teswirler, teswirler), (Site.makalam, makalam)] {
        do {
            _ = try await client.notificationPage(cursor: nil)
            check("\(site) notification page needs session", false)
        } catch { check("\(site) notification page needs session", (error as? APIError) == .signInRequired) }
        do {
            _ = try await client.activity()
            check("\(site) notifications need session", false)
        } catch { check("\(site) notifications need session", (error as? APIError) == .signInRequired) }
    }

    print(failures == 0 ? "ALL LIVE CHECKS PASSED" : "\(failures) LIVE CHECK(S) FAILED")
    exit(failures == 0 ? 0 : 1)
}

await main()
