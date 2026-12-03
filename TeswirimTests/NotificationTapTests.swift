import Foundation
import XCTest
#if SWIFT_PACKAGE
@testable import TeswirimCore
#else
@testable import Teswirim
#endif

final class NotificationTapTests: XCTestCase {
    // MARK: - Early & Repeated Taps (Cold Start / Foreground)

    func testEarlyTapBufferedAndDeliveredOnceOnReady() {
        let queue = NotificationTapQueue()
        var delivered: [NotificationDestination] = []

        // Cold-start tap arrives before SwiftUI navigation is ready.
        let immediate = queue.enqueue(.init(id: "teswirler.n.1|1000", destination: .notifications(.teswirler)))
        XCTAssertNil(immediate, "early tap must wait until navigation signals ready")
        XCTAssertTrue(delivered.isEmpty)

        // Navigation explicitly marks ready -> buffered tap drains once.
        let drained = queue.markReady { delivered.append($0) }
        XCTAssertEqual(drained, .notifications(.teswirler))
        XCTAssertEqual(delivered, [.notifications(.teswirler)])

        // Re-running markReady (e.g. RootView.onAppear firing again) must not re-deliver.
        XCTAssertNil(queue.markReady { delivered.append($0) })
        XCTAssertEqual(delivered.count, 1)
    }

    func testDuplicateAndRepeatedTapsAreDeduplicated() {
        let queue = NotificationTapQueue()
        var delivered: [NotificationDestination] = []
        let target = NotificationDestination.conversation(ConversationKey(site: .teswirler, id: "42"))

        // Duplicate delivery while still buffered
        queue.enqueue(.init(id: "req-1|200", destination: target))
        queue.enqueue(.init(id: "req-1|200", destination: target))
        queue.markReady { delivered.append($0) }
        XCTAssertEqual(delivered, [target])

        // Duplicate delivery after already handled
        XCTAssertNil(queue.enqueue(.init(id: "req-1|200", destination: target)))
        XCTAssertEqual(delivered.count, 1)

        // Distinct subsequent tap delivers immediately once ready
        let next = NotificationDestination.chats(.makalam)
        XCTAssertEqual(queue.enqueue(.init(id: "req-2|201", destination: next)), next)
        XCTAssertEqual(delivered, [target, next])
    }

    func testLatestEarlyTapWinsBeforeReady() {
        let queue = NotificationTapQueue()
        var delivered: [NotificationDestination] = []

        queue.enqueue(.init(id: "first|1", destination: .notifications(.makalam)))
        queue.enqueue(.init(id: "second|2", destination: .chats(.teswirler)))

        queue.markReady { delivered.append($0) }
        XCTAssertEqual(delivered, [.chats(.teswirler)])
    }

    // MARK: - Current, Legacy & Malformed Payloads

    func testLegacyAndCurrentPayloadDecoding() {
        // Legacy `.web` payload without `site` opens native post inside the app
        let legacyPost = NotificationPayload.decodeDestination(from: [
            "kind": "web",
            "url": "https://teswirler.com/pikirler/77",
        ])
        if case .link(.post(let item)) = legacyPost {
            XCTAssertEqual(item.key, ItemKey(site: .teswirler, id: "77"))
        } else {
            XCTFail("expected native Teswirler post, got \(String(describing: legacyPost))")
        }

        // Legacy `.web` payload for a Teswirler blog with #comment fragment opens native article
        let legacyBlog = NotificationPayload.decodeDestination(from: [
            "kind": "web",
            "url": "https://teswirler.com/atasy-aridir#comment-99",
        ])
        if case .link(.article(let item)) = legacyBlog {
            XCTAssertEqual(item.key.site, .teswirler)
            XCTAssertEqual(item.detailRef, "atasy-aridir")
        } else {
            XCTFail("expected native Teswirler article, got \(String(describing: legacyBlog))")
        }

        // Legacy `.web` payload for a Teswirler chat link opens the exact conversation
        XCTAssertEqual(
            NotificationPayload.decodeDestination(from: ["kind": "web", "url": "https://teswirler.com/sahsy-hat/5"]),
            .conversation(ConversationKey(site: .teswirler, id: "5"))
        )

        // Legacy `.web` payload for /bildirisler opens notifications filtered to Teswirler
        XCTAssertEqual(
            NotificationPayload.decodeDestination(from: ["kind": "web", "url": "https://teswirler.com/bildirisler"]),
            .notifications(.teswirler)
        )

        // Summary `.site` payload preserves the exact site for the inbox filter
        XCTAssertEqual(
            NotificationPayload.decodeDestination(from: NotificationPayload.encode(.site(.makalam), site: .makalam)),
            .notifications(.makalam)
        )
        XCTAssertEqual(
            NotificationPayload.decodeDestination(from: NotificationPayload.encode(.site(.teswirler), site: .teswirler)),
            .notifications(.teswirler)
        )

        // Chat with explicit ID vs chat tab without ID
        XCTAssertEqual(
            NotificationPayload.decodeDestination(from: NotificationPayload.encode(.conversation(.teswirler, id: "c-9"), site: .teswirler)),
            .conversation(ConversationKey(site: .teswirler, id: "c-9"))
        )
        XCTAssertEqual(
            NotificationPayload.decodeDestination(from: NotificationPayload.encode(.chats(.makalam), site: .makalam)),
            .chats(.makalam)
        )
        XCTAssertEqual(
            NotificationPayload.decodeDestination(from: ["kind": "chat", "site": "teswirler", "conversationId": "   "]),
            .chats(.teswirler)
        )

        // Custom AppLink `teswirim://` payload
        XCTAssertEqual(
            NotificationPayload.decodeDestination(from: ["kind": "web", "url": "teswirim://profile/makalam/festus"]),
            .link(.profile(.makalam, "festus"))
        )
    }

    func testEmptyAndMalformedPayloadsReturnNilSafely() {
        XCTAssertNil(NotificationPayload.decodeDestination(from: [:]))
        XCTAssertNil(NotificationPayload.decodeDestination(from: ["kind": "unknown"]))
        XCTAssertNil(NotificationPayload.decodeDestination(from: ["kind": "site", "site": "unknown_site"]))
        XCTAssertNil(NotificationPayload.decodeDestination(from: ["kind": "chats"]))
        XCTAssertNil(NotificationPayload.decodeDestination(from: ["kind": "web"]))
        XCTAssertNil(NotificationPayload.decodeDestination(from: ["kind": "web", "url": ""]))
        XCTAssertNil(NotificationPayload.decodeDestination(from: ["kind": "web", "url": "javascript:alert(1)"]))
        XCTAssertNil(NotificationPayload.decodeDestination(from: ["kind": "web", "url": "file:///etc/passwd"]))
        XCTAssertNil(NotificationPayload.decodeDestination(from: ["kind": "web", "url": "https://"]))
        XCTAssertNil(NotificationPayload.decodeDestination(from: ["kind": "web", "url": "teswirim://unknown/foo"]))
        XCTAssertFalse(NotificationRouting.isSafeWebURL(URL(string: "https://")!))
        XCTAssertFalse(NotificationRouting.isSafeWebURL(URL(string: "mailto:a@b.c")!))
        XCTAssertTrue(NotificationRouting.isSafeWebURL(URL(string: "https://teswirler.com/tolegler")!))
    }

    // MARK: - In-App Notification Rows

    func testInAppNotificationRouting() {
        // Message with conversationID opens the exact chat
        let msgWithID = SiteNotification(
            site: .teswirler, id: "m1", type: "NEW_MESSAGE", actor: "Aman", text: "Salam",
            createdAt: Date(), isRead: false, webURL: URL(string: "https://teswirler.com/sahsy-hat/55"),
            actorUsername: "aman", conversationID: "55"
        )
        XCTAssertEqual(
            NotificationRouting.resolve(notification: msgWithID),
            .conversation(ConversationKey(site: .teswirler, id: "55"), fallbackTitle: "Aman")
        )

        // Message without conversationID falls back to that site's chats tab
        let msgNoID = SiteNotification(
            site: .makalam, id: "m2", type: "MESSAGE", actor: "Ata", text: "Hi",
            createdAt: Date(), isRead: false, webURL: nil, actorUsername: "ata", conversationID: nil
        )
        XCTAssertEqual(NotificationRouting.resolve(notification: msgNoID), .chats(.makalam))

        // Makalam post notification opens native post
        let makalamLike = SiteNotification(
            site: .makalam, id: "n1", type: "new_like", actor: "Ata", text: "Salam",
            createdAt: Date(), isRead: false, webURL: URL(string: "https://makalam.com/@me/post/42"),
            actorUsername: "ata"
        )
        if case .link(.post(let item)) = NotificationRouting.resolve(notification: makalamLike) {
            XCTAssertEqual(item.key, ItemKey(site: .makalam, id: "42"))
        } else {
            XCTFail("expected native Makalam post")
        }

        // Teswirler notification falling back to /bildirisler uses actorUsername when available
        let follow = SiteNotification(
            site: .teswirler, id: "f1", type: "FOLLOW", actor: "Aman", text: nil,
            createdAt: Date(), isRead: false, webURL: URL(string: "https://teswirler.com/bildirisler"),
            actorUsername: "aman"
        )
        XCTAssertEqual(NotificationRouting.resolve(notification: follow), .link(.profile(.teswirler, "aman")))

        // External announcement URL opens in-app browser
        let announcement = SiteNotification(
            site: .makalam, id: "b1", type: "announcement", actor: nil, text: "News",
            createdAt: Date(), isRead: false, webURL: URL(string: "https://example.com/news")
        )
        XCTAssertEqual(
            NotificationRouting.resolve(notification: announcement),
            .browser(URL(string: "https://example.com/news")!)
        )

        // Empty notification with no URL and no actor is a safe no-op
        let empty = SiteNotification(
            site: .teswirler, id: "e1", type: "OTHER", actor: nil, text: nil,
            createdAt: Date(), isRead: false, webURL: nil
        )
        XCTAssertNil(NotificationRouting.resolve(notification: empty))
    }

    // MARK: - Deleted Target, Expired Session & Path Hardening

    func testDeletedTargetAndExpiredSessionStates() {
        XCTAssertEqual(DestinationFailure(error: APIError.http(status: 404, message: nil)), .notFound)
        XCTAssertEqual(DestinationFailure(error: APIError.http(status: 410, message: "Gone")), .notFound)
        XCTAssertEqual(DestinationFailure(error: APIError.signInRequired), .signInRequired)
        XCTAssertEqual(DestinationFailure(error: APIError.http(status: 401, message: "Unauthorized")), .signInRequired)
        if case .other(let msg) = DestinationFailure(error: APIError.offline) {
            XCTAssertFalse(msg.isEmpty)
        } else {
            XCTFail("expected .other for offline")
        }

        // Makalam dataPath strips fragments and query strings cleanly
        XCTAssertEqual(MakalamClient.dataPath(for: "/@ata/post/42#comment-7"), "/@ata/post/42.data")
        XCTAssertEqual(MakalamClient.dataPath(for: "/slug-12/?tab=top#section"), "/slug-12/_.data")

        // Non-ASCII Turkmen usernames encode safely without returning nil
        let encodedProfile = MakalamClient.absolute("/@Edepli_Gödek/")
        XCTAssertNotNil(encodedProfile)
        XCTAssertEqual(encodedProfile?.host, "makalam.com")
    }

    // MARK: - Site Isolation (Teswirler vs Makalam)

    func testSiteIsolationBetweenTeswirlerAndMakalam() {
        // Cross-site mismatch in payload must be rejected
        XCTAssertNil(NotificationPayload.decodeDestination(from: [
            "kind": "web",
            "site": "teswirler",
            "url": "https://makalam.com/@festus/post/10627",
        ]))
        XCTAssertNil(NotificationPayload.decodeDestination(from: [
            "kind": "web",
            "site": "makalam",
            "url": "https://teswirler.com/pikirler/77",
        ]))
        XCTAssertNil(NotificationPayload.decodeDestination(from: [
            "kind": "web",
            "site": "teswirler",
            "url": "teswirim://profile/makalam/festus",
        ]))

        // Cross-site webURL on a SiteNotification never opens the other site
        let mismatched = SiteNotification(
            site: .teswirler, id: "x1", type: "LIKE", actor: nil, text: nil,
            createdAt: Date(), isRead: false, webURL: URL(string: "https://makalam.com/@festus/post/10627")
        )
        XCTAssertNil(NotificationRouting.resolve(notification: mismatched))

        // Same conversation ID on both sites maps to distinct site-scoped keys
        let tChat = NotificationPayload.decodeDestination(from: ["kind": "chat", "site": "teswirler", "conversationId": "42"])
        let mChat = NotificationPayload.decodeDestination(from: ["kind": "chat", "site": "makalam", "conversationId": "42"])
        XCTAssertNotEqual(tChat, mChat)
        XCTAssertEqual(tChat, .conversation(ConversationKey(site: .teswirler, id: "42")))
        XCTAssertEqual(mChat, .conversation(ConversationKey(site: .makalam, id: "42")))
    }

    // MARK: - Re-Sign-In Reload (Same userID, Site Isolation, In-Flight Races)

    func testReSignInWithSameUserIDReloadsScreenOnce() {
        var revisions = SiteSignInRevision()
        let sameAccount = Account(site: .teswirler, userID: "u-42", username: "aman", name: "Aman")

        // Initial sign-in already existed before opening the screen.
        let initialRev = revisions.recordSignIn(for: sameAccount.site)
        XCTAssertEqual(initialRev, 1)

        var gate = DestinationLoadGate(site: .teswirler)
        let gen1 = gate.beginLoad(signInRevision: revisions.revision(for: .teswirler))
        XCTAssertEqual(gate.finishFailure(.signInRequired, generation: gen1), .apply)
        XCTAssertEqual(gate.failure, .signInRequired)

        // User re-signs into the exact same account (`userID` unchanged: "u-42").
        let reSignInRev = revisions.recordSignIn(for: sameAccount.site)
        XCTAssertEqual(reSignInRev, 2)
        XCTAssertTrue(gate.didSignIn(on: .teswirler, revision: reSignInRev), "same userID re-sign-in must trigger one reload")

        // Duplicate notification of the same revision must not trigger a second reload.
        XCTAssertFalse(gate.didSignIn(on: .teswirler, revision: reSignInRev))

        let gen2 = gate.beginLoad(signInRevision: revisions.revision(for: .teswirler))
        XCTAssertEqual(gate.finishSuccess(generation: gen2), .apply)
        XCTAssertNil(gate.failure)

        // Subsequent sign-in on an already loaded screen must not reload it.
        let rev3 = revisions.recordSignIn(for: .teswirler)
        XCTAssertFalse(gate.didSignIn(on: .teswirler, revision: rev3))
    }

    func testSignInReloadIsIsolatedBySite() {
        var revisions = SiteSignInRevision()
        var teswirlerGate = DestinationLoadGate(site: .teswirler)
        var makalamGate = DestinationLoadGate(site: .makalam)

        let tGen = teswirlerGate.beginLoad(signInRevision: revisions.revision(for: .teswirler))
        XCTAssertEqual(teswirlerGate.finishFailure(.signInRequired, generation: tGen), .apply)
        let mGen = makalamGate.beginLoad(signInRevision: revisions.revision(for: .makalam))
        XCTAssertEqual(makalamGate.finishFailure(.signInRequired, generation: mGen), .apply)

        // Signing into Makalam increments only Makalam's revision and never reloads Teswirler.
        let makalamRev = revisions.recordSignIn(for: .makalam)
        XCTAssertEqual(revisions.revision(for: .makalam), 1)
        XCTAssertEqual(revisions.revision(for: .teswirler), 0)
        XCTAssertFalse(teswirlerGate.didSignIn(on: .makalam, revision: makalamRev))
        XCTAssertFalse(teswirlerGate.didSignIn(on: .teswirler, revision: revisions.revision(for: .teswirler)))
        XCTAssertTrue(makalamGate.didSignIn(on: .makalam, revision: makalamRev))

        // Signing into Teswirler reloads Teswirler and never reloads Makalam.
        let teswirlerRev = revisions.recordSignIn(for: .teswirler)
        XCTAssertFalse(makalamGate.didSignIn(on: .teswirler, revision: teswirlerRev))
        XCTAssertTrue(teswirlerGate.didSignIn(on: .teswirler, revision: teswirlerRev))
    }

    func testInFlightLoadNeverDropsRetryAndStaleErrorNeverOverwritesLoadedScreen() {
        var revisions = SiteSignInRevision()

        // Case 1: Screen already in `.signInRequired` starts a manual retry (`gen1`),
        // user signs in while `gen1` is still in flight -> `gen2` starts and succeeds,
        // then stale `gen1` finishes with `.signInRequired` and MUST be ignored.
        var gate = DestinationLoadGate(site: .teswirler)
        let initial = gate.beginLoad(signInRevision: 0)
        XCTAssertEqual(gate.finishFailure(.signInRequired, generation: initial), .apply)

        let staleRetry = gate.beginLoad(signInRevision: 0)
        XCTAssertTrue(gate.isLoading)

        let rev1 = revisions.recordSignIn(for: .teswirler)
        XCTAssertTrue(gate.didSignIn(on: .teswirler, revision: rev1), "retry must not be lost while an older load is in flight")

        let freshLoad = gate.beginLoad(signInRevision: rev1)
        XCTAssertEqual(gate.finishSuccess(generation: freshLoad), .apply)
        XCTAssertFalse(gate.isLoading)
        XCTAssertNil(gate.failure)

        // Stale pre-login load finishes late with an error -> completely ignored.
        XCTAssertEqual(gate.finishFailure(.signInRequired, generation: staleRetry), .ignored)
        XCTAssertNil(gate.failure, "stale error must not overwrite loaded screen")
        XCTAssertFalse(gate.isLoading)

        // Case 2: Initial load (`genA`, failure == nil) is in flight when user signs in;
        // when `genA` returns `.signInRequired`, gate signals `.retryForNewSignIn` once.
        var gate2 = DestinationLoadGate(site: .makalam)
        let genA = gate2.beginLoad(signInRevision: 0)
        let mRev = revisions.recordSignIn(for: .makalam)
        XCTAssertFalse(gate2.didSignIn(on: .makalam, revision: mRev))
        XCTAssertEqual(gate2.finishFailure(.signInRequired, generation: genA), .retryForNewSignIn)

        let genB = gate2.beginLoad(signInRevision: mRev)
        XCTAssertEqual(gate2.finishSuccess(generation: genB), .apply)
        XCTAssertNil(gate2.failure)
    }
}
