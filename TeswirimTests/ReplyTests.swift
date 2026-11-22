import Foundation
import XCTest
#if SWIFT_PACKAGE
@testable import TeswirimCore
#else
@testable import Teswirim
#endif

@MainActor
final class ReplyTests: XCTestCase {
    let base = Date(timeIntervalSince1970: 1_800_000_000)

    /// Same payload as the site's composer `Ut(parent, posts)`: numeric `parent`, trimmed `content`,
    /// `images: [{image: id, alt}]`, `link_card_off`, plus the idempotency `key`.
    func testMakalamCreateBodyMatchesSiteComposer() throws {
        let key = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!
        let body = MakalamClient.createBody(text: "  Salam  ", imageIDs: [.number(427)], parent: "10627", key: key)
        let expected = try JSONValue(data: Data(#"""
        {"intent": "create", "key": "6f9619ff-8b86-d011-b42d-00c04fc964ff", "parent": 10627,
         "posts": [{"content": "Salam", "images": [{"image": 427, "alt": ""}], "link_card_off": false}]}
        """#.utf8))
        XCTAssertEqual(body, expected)
        XCTAssertEqual(MakalamClient.createBody(text: "x", imageIDs: [], parent: nil, key: key)["parent"], .null,
                       "a new post has no parent")
    }

    /// Chat send body of the site's chat client: kind `images` with `attachment_ids`, `reply_to_seq`.
    func testMakalamChatMessageBody() {
        let photos = MakalamClient.chatMessageBody(text: "Ine", clientID: "c1", attachmentIDs: [.number(5), .number(6)], replyToSeq: 41)
        XCTAssertEqual(photos["kind"], .string("images"))
        XCTAssertEqual(photos["attachment_ids"], .array([.number(5), .number(6)]))
        XCTAssertEqual(photos["reply_to_seq"], .number(41))
        XCTAssertEqual(photos["client_id"], .string("c1"))
        let text = MakalamClient.chatMessageBody(text: "Salam", clientID: "c2", attachmentIDs: [], replyToSeq: nil)
        XCTAssertEqual(text["kind"], .string("text"))
        XCTAssertEqual(text["reply_to_seq"], .null)
    }

    func testReplyGoesOnlyToThePostsSite() async {
        let makalam = FakeClient(site: .makalam, items: [], pageSize: 5)
        let teswirler = FakeClient(site: .teswirler, items: [], pageSize: 5)
        let post = item(.makalam, "42", minutesAgo: 1, base: base)
        let comment = Comment(key: ItemKey(site: .makalam, id: "43"), author: Author(username: "ata", name: ""), text: "x", createdAt: nil)
        let draft = ReplyDraft(target: ReplyTarget(post: post, comment: comment), text: "Dogry")
        let result = await ReplyCoordinator().send(draft, using: [.makalam: makalam, .teswirler: teswirler])
        guard case .sent(let reply) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(reply?.key.site, .makalam)
        XCTAssertEqual(makalam.replyCalls.count, 1)
        XCTAssertEqual(makalam.replyCalls.first?.target.comment?.key.id, "43", "answer to a reply keeps its parent")
        XCTAssertTrue(teswirler.replyCalls.isEmpty)
    }

    func testReplyLimitsAreCheckedBeforeSending() async {
        let client = FakeClient(site: .makalam, items: [], pageSize: 5)
        let post = item(.makalam, "1", minutesAgo: 1, base: base)
        let tooLong = ReplyDraft(target: ReplyTarget(post: post), text: String(repeating: "a", count: 501))
        if case .sent = await ReplyCoordinator().send(tooLong, using: [.makalam: client]) { XCTFail("limit ignored") }
        let tooManyPhotos = ReplyDraft(target: ReplyTarget(post: post), text: "x", photos: [Data([1]), Data([2])])
        if case .sent = await ReplyCoordinator().send(tooManyPhotos, using: [.makalam: client]) { XCTFail("photo limit ignored") }
        let empty = ReplyDraft(target: ReplyTarget(post: post), text: "   ")
        if case .sent = await ReplyCoordinator().send(empty, using: [.makalam: client]) { XCTFail("empty reply sent") }
        XCTAssertTrue(client.replyCalls.isEmpty, "nothing reaches the site")
    }

    func testChatPhotosAndQuotesUseTheRichSendPath() async {
        let client = FakeClient(site: .makalam, items: [], pageSize: 5)
        let key = ConversationKey(site: .makalam, id: "7")
        let quoted = ChatMessage(id: "m1", conversation: key, text: "Salam", createdAt: nil, isMine: false, seq: 11)
        let sent = await ChatSendCoordinator().send(OutgoingMessage(text: "", photos: [Data([1])], replyTo: quoted),
                                                    to: key, clientID: "c1", using: [.makalam: client])
        XCTAssertEqual(sent.delivery, .sent)
        XCTAssertEqual(sent.attachments.count, 1)
        XCTAssertEqual(client.richSendCalls.first?.0.replyTo?.seq, 11)
        XCTAssertTrue(client.sendCalls.isEmpty, "photos never go through the text-only call")

        _ = await ChatSendCoordinator().send("Salam", to: key, clientID: "c2", using: [.makalam: client])
        XCTAssertEqual(client.sendCalls.count, 1, "plain text keeps the text call")
    }
}

/// Teswirler chat media: the site's chat sends `{content?, parentMessageId?, attachmentUrl?}`.
final class TeswirlerChatMediaTests: XCTestCase {
    func testChatBodyLeavesOutEmptyKeys() {
        XCTAssertEqual(TeswirlerClient.chatMessageBody(text: "", parentMessageID: nil, attachmentURL: "https://x.test/a.mp4"),
                       .object(["attachmentUrl": .string("https://x.test/a.mp4")]))
        XCTAssertEqual(TeswirlerClient.chatMessageBody(text: "Salam", parentMessageID: "m1", attachmentURL: nil),
                       .object(["content": .string("Salam"), "parentMessageId": .string("m1")]))
    }

    func testOutgoingFiles() {
        let video = OutgoingFile(data: Data([0]), kind: .video, mimeType: "video/mp4", fileExtension: "mp4")
        let message = OutgoingMessage(text: "", photos: [Data([1])], files: [video])
        XCTAssertEqual(message.files.count, 2)
        XCTAssertEqual(message.photos, [Data([1])])
        XCTAssertEqual(message.videos, [video])
        XCTAssertFalse(message.isPlainText)
        XCTAssertTrue(OutgoingMessage(text: "x").isPlainText)
    }

    /// The site's limits: one file per message, videos up to 20 MB.
    func testTeswirlerChatCapabilities() {
        let caps = ClientFactory.make(store: MemorySecretStore())[.teswirler]!.capabilities
        XCTAssertTrue(caps.chatPhotos)
        XCTAssertTrue(caps.chatVideos)
        XCTAssertTrue(caps.chatReplies)
        XCTAssertEqual(caps.chatMaxPhotos, 1)
        XCTAssertEqual(caps.chatMaxVideoBytes, 20 * 1024 * 1024)
        XCTAssertFalse(ClientFactory.make(store: MemorySecretStore())[.makalam]!.capabilities.chatVideos)
    }
}
