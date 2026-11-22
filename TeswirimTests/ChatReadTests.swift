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

/// Makalam "typing…" over Centrifugo: commands the server accepts and the frames it sends.
final class CentrifugoTests: XCTestCase {
    func testCommandsAreExactJSONWithIntegerIDs() throws {
        let connect = Centrifugo.connect(id: 1, token: "a.b/c")
        XCTAssertTrue(connect.hasPrefix(#"{"id":1,"#), "ids stay integers")
        let parsed = try JSONValue(data: Data(connect.utf8))
        XCTAssertEqual(parsed["connect"]?["token"], .string("a.b/c"))
        let subscribe = try JSONValue(data: Data(Centrifugo.subscribe(id: 2, channel: "typing:7", token: "t\"q").utf8))
        XCTAssertEqual(subscribe["subscribe"]?["channel"], .string("typing:7"))
        XCTAssertEqual(subscribe["subscribe"]?["token"], .string("t\"q"), "tokens are escaped")
        let publish = try JSONValue(data: Data(Centrifugo.publishTyping(id: 3, channel: "typing:7").utf8))
        XCTAssertEqual(publish["publish"]?["data"]?["t"]?.int, 1)
    }

    func testFrames() {
        let frame = """
        {}
        {"id":1,"connect":{"client":"x","ping":25,"pong":true}}
        {"push":{"channel":"typing:7","pub":{"data":{"t":1},"info":{"user":"42","client":"c"}}}}
        {"id":2,"error":{"code":103,"message":"permission denied"}}
        """
        XCTAssertEqual(Centrifugo.events(in: frame), [
            .ping,
            .reply(id: 1, error: nil),
            .typing(channel: "typing:7", user: "42"),
            .reply(id: 2, error: "permission denied"),
        ])
        XCTAssertEqual(Centrifugo.events(in: #"{"push":{"channel":"typing:7","pub":{"data":{"t":0}}}}"#), [.other])
    }

    /// Quick reactions and actions each site offers in the app.
    func testChatActionCapabilities() {
        let clients = ClientFactory.make(store: MemorySecretStore())
        XCTAssertEqual(clients[.teswirler]!.capabilities.chatReactions, ["👍", "❤️", "😂", "😮", "😢", "🙏"])
        XCTAssertTrue(clients[.teswirler]!.capabilities.chatDelete)
        XCTAssertFalse(clients[.teswirler]!.capabilities.chatTyping, "Teswirler has no typing indicator")
        XCTAssertTrue(clients[.makalam]!.capabilities.chatTyping)
        XCTAssertTrue(clients[.makalam]!.capabilities.chatDelete)
    }
}
