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
