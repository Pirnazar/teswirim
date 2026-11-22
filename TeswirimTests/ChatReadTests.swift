import Foundation
import XCTest
#if SWIFT_PACKAGE
@testable import TeswirimCore
#else
@testable import Teswirim
#endif

/// Message times and read ticks.
final class ChatReadTests: XCTestCase {
    private let utc = SiteDate.parse("2026-11-22T12:06:38.455Z")!

    /// A time without a zone is UTC (as the Teswirler bot reads it), not the phone's local time; that mix-up
    /// shifted messages by the phone's offset or dropped their time altogether.
    func testTimesWithoutZoneSpaceOrEpoch() {
        XCTAssertEqual(SiteDate.parse("2026-11-22T12:06:38.455")?.timeIntervalSince1970, utc.timeIntervalSince1970)
        XCTAssertEqual(SiteDate.parse("2026-11-22 12:06:38.455")?.timeIntervalSince1970, utc.timeIntervalSince1970)
        XCTAssertEqual(SiteDate.parse("2026-11-22T17:06:38.455+05:00")?.timeIntervalSince1970, utc.timeIntervalSince1970)
        XCTAssertEqual(SiteDate.parse("2026-11-22T17:06:38.455123+05:00")!.timeIntervalSince1970, utc.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(SiteDate.parse("2026-11-22T07:06:38.455-05:00")?.timeIntervalSince1970, utc.timeIntervalSince1970)
        XCTAssertEqual(SiteDate.parse(String(utc.timeIntervalSince1970 * 1000))!.timeIntervalSince1970,
                       utc.timeIntervalSince1970, accuracy: 0.001, "milliseconds")
        XCTAssertEqual(JSONValue.number(1_763_813_198).date?.timeIntervalSince1970, 1_763_813_198, "seconds")
        XCTAssertNil(SiteDate.parse("yesterday"))
    }

    func testTeswirlerReadTicks() throws {
        let key = ConversationKey(site: .teswirler, id: "c")
        let read = try JSONValue(data: Data(#"{"id": "1", "content": "a", "createdAt": "2026-11-22T12:00:00Z", "senderId": "me", "isRead": true}"#.utf8))
        XCTAssertTrue(TeswirlerClient.message(read, in: key, me: "me")!.isReadByPeer)
        let theirs = try JSONValue(data: Data(#"{"id": "2", "content": "b", "createdAt": "2026-11-22T12:00:00Z", "senderId": "u2", "isRead": true}"#.utf8))
        XCTAssertFalse(TeswirlerClient.message(theirs, in: key, me: "me")!.isReadByPeer, "only my messages get ticks")

        let conversation = try JSONValue(data: Data(#"""
        {"id": "c", "participants": [{"userId": "me", "lastReadAt": "2026-11-22T13:00:00Z"},
                                      {"user": {"id": "u2"}, "lastReadAt": "2026-11-22T12:30:00Z"}]}
        """#.utf8))
        XCTAssertEqual(TeswirlerClient.peerLastReadAt(conversation, me: "me"), SiteDate.parse("2026-11-22T12:30:00Z"),
                       "the other side's time, not mine")
    }

    /// Makalam: my messages with `seq <= peer_read_seq` are read.
    func testReadByPeerOnlyForMine() {
        let key = ConversationKey(site: .makalam, id: "1")
        let mine = ChatMessage(id: "a", conversation: key, text: "x", createdAt: nil, isMine: true, seq: 4)
        let theirs = ChatMessage(id: "b", conversation: key, text: "y", createdAt: nil, isMine: false, seq: 5)
        XCTAssertTrue(mine.readByPeer(true).isReadByPeer)
        XCTAssertFalse(mine.readByPeer(false).isReadByPeer)
        XCTAssertFalse(theirs.readByPeer(true).isReadByPeer)
        XCTAssertTrue(mine.readByPeer(true).readByPeer(false).isReadByPeer, "read stays read")
    }
}
