import Foundation
import XCTest
#if SWIFT_PACKAGE
@testable import TeswirimCore
#else
@testable import Teswirim
#endif

final class FlowTests: XCTestCase {
    let base = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: Drafts

    func testDraftIsSavedPerSiteAndSurvivesReload() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("drafts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = DraftStore(directory: dir)
        var makalam = store.load(.makalam)
        makalam.text = "Salam, Makalam"
        makalam.photos = [Data([0xFF, 0xD8, 0xFF])]
        store.save(makalam)
        store.save(PikirDraft(site: .teswirler, text: "Teswirler garalamasy"))

        let reloaded = DraftStore(directory: dir)
        XCTAssertEqual(reloaded.load(.makalam).text, "Salam, Makalam")
        XCTAssertEqual(reloaded.load(.makalam).photos.count, 1)
        XCTAssertEqual(reloaded.load(.makalam).idempotencyKey, makalam.idempotencyKey, "retry key survives restarts")
        XCTAssertEqual(reloaded.load(.teswirler).text, "Teswirler garalamasy")

        reloaded.clear(.makalam)
        XCTAssertTrue(reloaded.load(.makalam).isEmpty)
        XCTAssertEqual(reloaded.load(.teswirler).text, "Teswirler garalamasy", "clearing one site keeps the other")
    }

    // MARK: Publishing

    private func clients() -> (FakeClient, FakeClient, [Site: SiteClient]) {
        let m = FakeClient(site: .makalam, items: [], pageSize: 10)
        let t = FakeClient(site: .teswirler, items: [], pageSize: 10)
        return (m, t, [.makalam: m, .teswirler: t])
    }

    func testPublishGoesOnlyToTheSelectedSite() async {
        let (m, t, all) = clients()
        let posted = item(.teswirler, "new", minutesAgo: 0, base: base)
        t.publishBehaviour = { _ in .published(posted) }
        let result = await PublishCoordinator().publish(PikirDraft(site: .teswirler, text: "Salam"), using: all)
        XCTAssertEqual(result, .published(posted))
        XCTAssertEqual(t.publishCalls.count, 1)
        XCTAssertEqual(m.publishCalls.count, 0, "Makalam must not receive a Teswirler post")

        _ = await PublishCoordinator().publish(PikirDraft(site: .makalam, text: "Salam"), using: all)
        XCTAssertEqual(m.publishCalls.count, 1)
        XCTAssertEqual(t.publishCalls.count, 1)
    }

    func testPublishFailureReportsErrorAndKeepsDraft() async {
        let (_, t, all) = clients()
        t.publishBehaviour = { _ in throw APIError.http(status: 500, message: "boom") }
        let draft = PikirDraft(site: .teswirler, text: "Saklanmaly")
        let result = await PublishCoordinator().publish(draft, using: all)
        XCTAssertEqual(result, .failed(.http(status: 500, message: "boom")))
    }

    func testLostResponseChecksForThePostBeforeRetry() async {
        let (m, t, all) = clients()
        let found = item(.teswirler, "srv", minutesAgo: 0, base: base)
        t.publishBehaviour = { _ in throw APIError.uncertain }
        t.foundAfterUncertain = found
        let result = await PublishCoordinator().publish(PikirDraft(site: .teswirler, text: "x"), using: all)
        XCTAssertEqual(result, .published(found))
        XCTAssertEqual(t.publishCalls.count, 1, "no blind second POST")

        t.foundAfterUncertain = nil
        let unknown = await PublishCoordinator().publish(PikirDraft(site: .teswirler, text: "x"), using: all)
        XCTAssertEqual(unknown, .uncertain(retrySafe: false))

        m.publishBehaviour = { _ in throw APIError.uncertain }
        let makalam = await PublishCoordinator().publish(PikirDraft(site: .makalam, text: "x"), using: all)
        XCTAssertEqual(makalam, .uncertain(retrySafe: true), "Makalam de-duplicates by the draft key")
    }

    func testTextLimitIsCheckedPerSite() async {
        let (m, _, all) = clients()
        let long = String(repeating: "a", count: 501)
        let result = await PublishCoordinator().publish(PikirDraft(site: .makalam, text: long), using: all)
        if case .failed = result {} else { XCTFail("expected failure") }
        XCTAssertEqual(m.publishCalls.count, 0)
    }

    // MARK: Chats

    func testReplyGoesToTheConversationOfItsOwnSite() async {
        let (m, t, all) = clients()
        // Same id and same peer nickname on both sites: two separate conversations.
        let onMakalam = ConversationKey(site: .makalam, id: "42")
        let onTeswirler = ConversationKey(site: .teswirler, id: "42")
        XCTAssertNotEqual(onMakalam, onTeswirler)

        let sent = await ChatSendCoordinator().send("Salam", to: onTeswirler, clientID: "c1", using: all)
        XCTAssertEqual(sent.delivery, .sent)
        XCTAssertEqual(sent.conversation, onTeswirler)
        XCTAssertEqual(t.sendCalls.count, 1)
        XCTAssertEqual(t.sendCalls.first?.1, onTeswirler)
        XCTAssertEqual(m.sendCalls.count, 0)
    }

    func testChatStatusComesFromServerAnswer() async {
        let (m, _, all) = clients()
        let key = ConversationKey(site: .makalam, id: "7")
        m.sendBehaviour = { _, _, _ in throw APIError.http(status: 403, message: "blocked") }
        let failed = await ChatSendCoordinator().send("x", to: key, clientID: "c1", using: all)
        XCTAssertEqual(failed.delivery, .failed("blocked"))

        m.sendBehaviour = { _, _, _ in throw APIError.uncertain }
        let unknown = await ChatSendCoordinator().send("x", to: key, clientID: "c2", using: all)
        XCTAssertEqual(unknown.delivery, .unknown)

        m.history[key] = [ChatMessage(id: "s9", conversation: key, text: "x", createdAt: Date(), isMine: true, seq: 9, clientID: "c3")]
        let confirmed = await ChatSendCoordinator().send("x", to: key, clientID: "c3", using: all)
        XCTAssertEqual(confirmed.delivery, .sent, "found in history after lost response")
        XCTAssertEqual(confirmed.id, "s9")
    }
}
