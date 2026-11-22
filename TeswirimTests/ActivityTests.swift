import Foundation
import XCTest
#if SWIFT_PACKAGE
@testable import TeswirimCore
#else
@testable import Teswirim
#endif

final class ActivityTests: XCTestCase {
    private func note(_ id: String, _ type: String = "LIKE", read: Bool = false, site: Site = .teswirler) -> SiteNotification {
        SiteNotification(site: site, id: id, type: type, actor: "Aman", text: "Salam", createdAt: Date(), isRead: read,
                         webURL: URL(string: "https://teswirler.com/pikirler/\(id)"))
    }

    func testFirstCheckOnlyRecordsBaseline() {
        var state = ActivityState()
        let alerts = ActivityPlanner.plan(ActivitySummary(site: .teswirler, unreadNotifications: 3, unreadChats: 2,
                                                          recent: [note("1"), note("2")]), state: &state)
        XCTAssertTrue(alerts.isEmpty, "nothing old is announced right after enabling")
        XCTAssertTrue(state.initialized.contains(.teswirler))
    }

    func testNewUnreadNotificationsAreAnnouncedOnce() {
        var state = ActivityState()
        _ = ActivityPlanner.plan(ActivitySummary(site: .teswirler, unreadNotifications: 1, unreadChats: 0,
                                                 recent: [note("1")]), state: &state)
        let next = ActivitySummary(site: .teswirler, unreadNotifications: 3, unreadChats: 0,
                                   recent: [note("3", "ANSWER"), note("2", "FOLLOW", read: true), note("1")])
        let alerts = ActivityPlanner.plan(next, state: &state)
        XCTAssertEqual(alerts.map(\.id), ["teswirler.n.3"], "read and already seen ones are skipped")
        XCTAssertEqual(alerts.first?.target, .web(URL(string: "https://teswirler.com/pikirler/3")!))
        XCTAssertTrue(ActivityPlanner.plan(next, state: &state).isEmpty, "the same list is not announced again")
    }

    func testManyNewOnesAreFolded() {
        var state = ActivityState()
        _ = ActivityPlanner.plan(ActivitySummary(site: .teswirler, unreadNotifications: 0, unreadChats: 0), state: &state)
        let recent = (1...6).map { note("n\($0)") }
        let alerts = ActivityPlanner.plan(ActivitySummary(site: .teswirler, unreadNotifications: 6, unreadChats: 0,
                                                          recent: recent), state: &state)
        XCTAssertEqual(alerts.count, ActivityPlanner.maxSeparate + 1)
    }

    func testCountOnlySiteAndChatsAnnounceGrowth() {
        var state = ActivityState()
        _ = ActivityPlanner.plan(ActivitySummary(site: .makalam, unreadNotifications: 2, unreadChats: 1), state: &state)
        XCTAssertTrue(ActivityPlanner.plan(ActivitySummary(site: .makalam, unreadNotifications: 1, unreadChats: 1),
                                           state: &state).isEmpty, "a falling counter is silent")
        let alerts = ActivityPlanner.plan(ActivitySummary(site: .makalam, unreadNotifications: 4, unreadChats: 2), state: &state)
        XCTAssertEqual(alerts.map(\.target), [.site(.makalam), .chats(.makalam)])
        XCTAssertTrue(alerts.allSatisfy { $0.site == .makalam && $0.title.hasPrefix("Makalam") })
    }

    func testSitesAreTrackedSeparately() {
        var state = ActivityState()
        _ = ActivityPlanner.plan(ActivitySummary(site: .teswirler, unreadNotifications: 0, unreadChats: 0), state: &state)
        // Same id on the other site, first check there: baseline only.
        XCTAssertTrue(ActivityPlanner.plan(ActivitySummary(site: .makalam, unreadNotifications: 5, unreadChats: 5,
                                                           recent: [note("1", site: .makalam)]), state: &state).isEmpty)
        let alerts = ActivityPlanner.plan(ActivitySummary(site: .teswirler, unreadNotifications: 1, unreadChats: 0,
                                                          recent: [note("1")]), state: &state)
        XCTAssertEqual(alerts.map(\.id), ["teswirler.n.1"])
    }

    func testStateStoreRoundTrip() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("act-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ActivityStateStore(directory: dir)
        var state = ActivityState()
        _ = ActivityPlanner.plan(ActivitySummary(site: .teswirler, unreadNotifications: 1, unreadChats: 2,
                                                 recent: [note("1")]), state: &state)
        store.save(state)
        XCTAssertEqual(store.load(), state)
        store.clear(.teswirler)
        XCTAssertFalse(store.load().initialized.contains(.teswirler))
    }

    /// Field names follow the Teswirler bot (`actors`, `actorCount`, `message`, `preview`, `blog.slug`, `teswirId`).
    func testTeswirlerNotificationMapping() throws {
        let json = try JSONValue(data: Data(#"""
        {"id": 9, "type": "ANSWER", "actors": [{"id": 1, "username": "aman", "name": "Aman"}, {"id": 2, "username": "begli"}],
         "actorCount": 2, "preview": "Gowy pikir", "teswirId": 77, "createdAt": "2026-11-22T06:00:00.000Z", "isRead": false}
        """#.utf8))
        let n = try XCTUnwrap(TeswirlerClient.notification(json))
        XCTAssertEqual(n.id, "9")
        XCTAssertEqual(n.actor, "Aman")
        XCTAssertEqual(n.actorCount, 2)
        XCTAssertEqual(n.text, "Gowy pikir")
        XCTAssertFalse(n.isRead)
        XCTAssertEqual(n.webURL?.absoluteString, "https://teswirler.com/pikirler/77")

        let message = try JSONValue(data: Data(#"{"id": "m", "type": "NEW_MESSAGE", "conversationId": 5, "readAt": "2026-11-22T06:00:00Z"}"#.utf8))
        let m = try XCTUnwrap(TeswirlerClient.notification(message))
        XCTAssertTrue(m.isMessage)
        XCTAssertTrue(m.isRead)
        XCTAssertEqual(m.webURL?.absoluteString, "https://teswirler.com/sahsy-hat/5")
    }

    /// Root loader keys as read by the web client (`unreadCount`, `chatUnread`).
    func testMakalamRootCounters() throws {
        let root = try JSONValue(data: Data(#"{"user": {"username": "ata"}, "unreadCount": 4, "chatUnread": 2}"#.utf8))
        let summary = MakalamClient.activity(fromRoot: root)
        XCTAssertEqual(summary.unreadNotifications, 4)
        XCTAssertEqual(summary.unreadChats, 2)
        XCTAssertTrue(summary.recent.isEmpty)
    }
}

/// The notifications page: both sites' items, categories and targets.
final class NotificationListTests: XCTestCase {
    /// Fields of the site's inbox (`routes/notifications`): `actors`, `actor_count`, `target{kind, path, …}`,
    /// `latest_at`, `read_at`; follows lead to the actor, announcements to their `url`.
    func testMakalamInboxPage() throws {
        let page = try JSONValue(data: Data(#"""
        {"results": [
          {"id": 11, "type": "new_like", "actors": [{"username": "ata", "name": "Ata", "avatar": "/cdn/a.webp"}, {"username": "mer"}],
           "actor_count": 3, "target": {"kind": "post", "path": "/@me/post/42", "content": "Salam dünýä", "status": "published"},
           "latest_at": "2026-11-22T10:00:00+05:00", "read_at": null},
          {"id": 12, "type": "new_follower", "actors": [{"username": "begli", "name": "Begli"}], "actor_count": 1,
           "target": null, "latest_at": "2026-11-22T09:00:00+05:00", "read_at": "2026-11-22T09:30:00+05:00"},
          {"id": 3, "type": "announcement", "actors": [], "target": {"kind": "broadcast", "title": "Täzelik", "url": "https://makalam.com/news/"},
           "latest_at": "2026-11-21T09:00:00+05:00", "read_at": null}
        ], "next": "c2"}
        """#.utf8))
        let result = MakalamClient.notificationPage(page)
        XCTAssertEqual(result.nextCursor, "c2")
        XCTAssertEqual(result.items.map(\.id), ["n11", "n12", "b3"], "announcements and notifications cannot collide")
        let like = result.items[0]
        XCTAssertEqual(like.category, .like)
        XCTAssertEqual(like.actor, "Ata")
        XCTAssertEqual(like.actorCount, 3)
        XCTAssertEqual(like.actorAvatarURL?.absoluteString, "https://makalam.com/cdn/a.webp")
        XCTAssertEqual(like.webURL?.absoluteString, "https://makalam.com/@me/post/42")
        XCTAssertEqual(like.text, "Salam dünýä")
        XCTAssertFalse(like.isRead)
        XCTAssertEqual(result.items[1].category, .follow)
        XCTAssertEqual(result.items[1].webURL?.absoluteString, "https://makalam.com/@begli/")
        XCTAssertTrue(result.items[1].isRead)
        XCTAssertEqual(result.items[2].category, .announcement)
        XCTAssertEqual(result.items[2].text, "Täzelik")
    }

    func testTeswirlerItemsCarryActorAndConversation() throws {
        let json = try JSONValue(data: Data(#"""
        {"id": "m", "type": "NEW_MESSAGE", "conversationId": 5, "actor": {"id": 1, "username": "aman", "name": "Aman", "avatar": "https://x.test/a.jpg"},
         "createdAt": "2026-11-22T06:00:00Z", "isRead": false}
        """#.utf8))
        let n = try XCTUnwrap(TeswirlerClient.notification(json))
        XCTAssertEqual(n.actorUsername, "aman")
        XCTAssertEqual(n.actorAvatarURL?.absoluteString, "https://x.test/a.jpg")
        XCTAssertEqual(n.conversationID, "5")
        XCTAssertEqual(n.category, .message)
    }

    func testCategoriesAcrossSites() {
        XCTAssertEqual(NotificationCategory("LIKE"), NotificationCategory("new_like"))
        XCTAssertEqual(NotificationCategory("ANSWER"), .reply)
        XCTAssertEqual(NotificationCategory("new_reply"), .reply)
        XCTAssertEqual(NotificationCategory("FOLLOW"), .follow)
        XCTAssertEqual(NotificationCategory("follow_request"), .follow)
        XCTAssertEqual(NotificationCategory("new_repost"), .repost)
        XCTAssertEqual(NotificationCategory("DONATION_RECEIVED"), .payment)
        XCTAssertEqual(NotificationCategory("something_new"), .other)
    }
}
