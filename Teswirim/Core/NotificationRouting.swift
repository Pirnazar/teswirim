import Foundation

/// Resolved in-app destination for a notification tap (both system local notifications and in-app inbox rows).
public enum NotificationDestination: Equatable, Sendable {
    /// Open a specific conversation on its own site.
    case conversation(ConversationKey, fallbackTitle: String? = nil)
    /// Open the Chats tab filtered to `site`.
    case chats(Site)
    /// Open the Notifications list filtered to `site`.
    case notifications(Site)
    /// Open a native post, article, profile, or hashtag inside the app.
    case link(SiteLink)
    /// Open a validated external or non-native HTTP(S) URL in the in-app browser.
    case browser(URL)
}

/// Normalized destination load failure used by post, article, chat, and profile screens
/// so deleted targets and expired sessions always present a clear, actionable state.
public enum DestinationFailure: Equatable, Sendable {
    case notFound
    case signInRequired
    case other(String)

    public init(error: Error) {
        let api = APIError.from(error)
        switch api {
        case .signInRequired:
            self = .signInRequired
        case .http(let status, let message):
            if status == 401 {
                self = .signInRequired
            } else if status == 404 || status == 410 {
                self = .notFound
            } else {
                self = .other(APIError.http(status: status, message: message).userMessage)
            }
        default:
            self = .other(api.userMessage)
        }
    }
}

/// Shared URL & notification routing rules (reuses `SiteLink.parse` and enforces strict site isolation).
public enum NotificationRouting {
    public static let appScheme = "teswirim"

    /// Only HTTP(S) URLs with a non-empty host are safe to hand to `SFSafariViewController`.
    public static func isSafeWebURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        guard let host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines), !host.isEmpty else { return false }
        return true
    }

    /// Identifies which of the two sites a URL belongs to, or `nil` for external domains.
    public static func site(forHost host: String) -> Site? {
        let lower = host.lowercased()
        if lower == "makalam.com" || lower.hasSuffix(".makalam.com") { return .makalam }
        if lower == "teswirler.com" || lower.hasSuffix(".teswirler.com") { return .teswirler }
        return nil
    }

    /// Parses internal `teswirim://profile/<site>/<username>` and `teswirim://tag/<tag>` links.
    public static func parseAppLink(_ url: URL) -> SiteLink? {
        guard url.scheme?.lowercased() == appScheme else { return nil }
        let host = url.host?.lowercased()
        if host == "tag" {
            let tag = String(url.path.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            return tag.isEmpty ? nil : .tag(tag)
        }
        if host == "profile" {
            let parts = url.path.split(separator: "/").map(String.init)
            guard parts.count == 2, let site = Site(rawValue: parts[0]), !parts[1].isEmpty else { return nil }
            return .profile(site, parts[1])
        }
        return nil
    }

    /// Resolves any URL (custom `teswirim://` or web URL) into a safe in-app destination.
    /// When `expectedSite` is provided, links belonging to the *other* site are rejected to preserve site isolation.
    public static func resolveURL(_ url: URL, expectedSite: Site? = nil) -> NotificationDestination? {
        if url.scheme?.lowercased() == appScheme {
            guard let appLink = parseAppLink(url) else { return nil }
            if let expectedSite, let linkSite = site(of: appLink), linkSite != expectedSite {
                return nil
            }
            return .link(appLink)
        }

        guard isSafeWebURL(url), let host = url.host else { return nil }
        let urlSite = site(forHost: host)
        if let expectedSite, let urlSite, urlSite != expectedSite {
            return nil
        }

        // Reuse SiteLink for posts, articles, profiles, and hashtags.
        if let link = SiteLink.parse(url) {
            return .link(link)
        }

        // Handle site-specific chat & notification web paths inside the app instead of bouncing to Safari.
        let parts = url.path.split(separator: "/").map { $0.removingPercentEncoding ?? String($0) }
        if let urlSite, let first = parts.first?.lowercased() {
            switch urlSite {
            case .teswirler:
                if first == "sahsy-hat" {
                    if parts.count >= 2, !parts[1].isEmpty {
                        return .conversation(ConversationKey(site: .teswirler, id: parts[1]))
                    }
                    return .chats(.teswirler)
                }
                if first == "bildirisler" {
                    return .notifications(.teswirler)
                }
            case .makalam:
                if first == "messages" || first == "chat" {
                    if parts.count >= 2, !parts[1].isEmpty {
                        return .conversation(ConversationKey(site: .makalam, id: parts[1]))
                    }
                    return .chats(.makalam)
                }
                if first == "notifications" {
                    return .notifications(.makalam)
                }
            }
        }

        return .browser(url)
    }

    /// Resolves a `LocalAlert.Target` into an in-app destination.
    public static func resolve(target: LocalAlert.Target, expectedSite: Site? = nil) -> NotificationDestination? {
        switch target {
        case .chats(let site):
            if let expectedSite, expectedSite != site { return nil }
            return .chats(site)
        case .conversation(let site, let id):
            if let expectedSite, expectedSite != site { return nil }
            let clean = id.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? .chats(site) : .conversation(ConversationKey(site: site, id: clean))
        case .site(let site):
            if let expectedSite, expectedSite != site { return nil }
            return .notifications(site)
        case .web(let url):
            return resolveURL(url, expectedSite: expectedSite)
        }
    }

    /// Resolves an in-app `SiteNotification` row tap into a safe destination, strictly scoped to `notification.site`.
    public static func resolve(notification: SiteNotification) -> NotificationDestination? {
        let site = notification.site
        if notification.isMessage {
            if let cid = notification.conversationID?.trimmingCharacters(in: .whitespacesAndNewlines), !cid.isEmpty {
                return .conversation(ConversationKey(site: site, id: cid), fallbackTitle: notification.actor)
            }
            if let url = notification.webURL,
               let resolved = resolveURL(url, expectedSite: site),
               case .conversation(let key, _) = resolved {
                return .conversation(key, fallbackTitle: notification.actor)
            }
            return .chats(site)
        }

        if let url = notification.webURL, let resolved = resolveURL(url, expectedSite: site) {
            if case .notifications = resolved,
               let username = notification.actorUsername?.trimmingCharacters(in: .whitespacesAndNewlines),
               !username.isEmpty {
                return .link(.profile(site, username))
            }
            return resolved
        }

        if let username = notification.actorUsername?.trimmingCharacters(in: .whitespacesAndNewlines), !username.isEmpty {
            return .link(.profile(site, username))
        }
        return nil
    }

    private static func site(of link: SiteLink) -> Site? {
        switch link {
        case .profile(let site, _): return site
        case .post(let item), .article(let item): return item.key.site
        case .tag: return nil
        }
    }
}

/// Encodes and safely decodes `UNNotificationContent.userInfo` payloads (current and legacy).
public enum NotificationPayload {
    public static func encode(_ target: LocalAlert.Target, site: Site? = nil) -> [String: String] {
        switch target {
        case .chats(let site):
            return ["kind": "chats", "site": site.rawValue]
        case .conversation(let site, let id):
            let clean = id.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.isEmpty { return ["kind": "chats", "site": site.rawValue] }
            return ["kind": "chat", "site": site.rawValue, "conversationId": clean]
        case .site(let site):
            return ["kind": "site", "site": site.rawValue]
        case .web(let url):
            var info = ["kind": "web", "url": url.absoluteString]
            if let site { info["site"] = site.rawValue }
            return info
        }
    }

    /// Parses current, legacy, or partial `userInfo` dictionaries into a validated destination.
    /// Empty, malformed, unknown-site, unsupported-scheme, or cross-site mismatched payloads return `nil`.
    public static func decodeDestination(from info: [AnyHashable: Any]) -> NotificationDestination? {
        guard !info.isEmpty else { return nil }

        let rawSite = (info["site"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let site: Site?
        if let rawSite, !rawSite.isEmpty {
            guard let parsed = Site(rawValue: rawSite.lowercased()) else { return nil }
            site = parsed
        } else {
            site = nil
        }

        let kind = (info["kind"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rawConvID = (info["conversationId"] as? String ?? info["conversation_id"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let convID = (rawConvID?.isEmpty == false) ? rawConvID : nil

        switch kind {
        case "chat", "conversation":
            guard let site else { return nil }
            if let convID { return .conversation(ConversationKey(site: site, id: convID)) }
            return .chats(site)
        case "chats":
            guard let site else { return nil }
            if let convID { return .conversation(ConversationKey(site: site, id: convID)) }
            return .chats(site)
        case "site", "notifications":
            guard let site else { return nil }
            return .notifications(site)
        case "web", "url":
            guard let rawURL = (info["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawURL.isEmpty,
                  let url = URL(string: rawURL) else { return nil }
            return NotificationRouting.resolveURL(url, expectedSite: site)
        case nil, "":
            // Legacy/minimal fallback: payload carrying a valid `url` without `kind`.
            if let rawURL = (info["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawURL.isEmpty,
               let url = URL(string: rawURL) {
                return NotificationRouting.resolveURL(url, expectedSite: site)
            }
            return nil
        default:
            return nil
        }
    }
}

/// Buffers system notification taps until navigation is explicitly ready (no timers),
/// guaranteeing single delivery per tap event even across cold start or duplicate callbacks.
public final class NotificationTapQueue: @unchecked Sendable {
    public struct Event: Equatable, Sendable {
        public let id: String
        public let destination: NotificationDestination

        public init(id: String, destination: NotificationDestination) {
            self.id = id
            self.destination = destination
        }
    }

    private let lock = NSLock()
    private var isReady = false
    private var pending: Event?
    private var deliveredIDs: [String] = []
    private var handler: ((NotificationDestination) -> Void)?
    private static let dedupeLimit = 64

    public init() {}

    /// Enqueues a notification tap. Runs immediately if navigation is already ready; otherwise stores
    /// the latest tap until `markReady` is called. Duplicate event IDs are ignored.
    @discardableResult
    public func enqueue(_ event: Event) -> NotificationDestination? {
        let toRun: (NotificationDestination, (NotificationDestination) -> Void)?
        lock.lock()
        if deliveredIDs.contains(event.id) || pending?.id == event.id {
            lock.unlock()
            return nil
        }
        if isReady, let handler {
            recordDeliveredLocked(event.id)
            toRun = (event.destination, handler)
        } else {
            pending = event
            toRun = nil
        }
        lock.unlock()
        if let (destination, handler) = toRun {
            handler(destination)
            return destination
        }
        return nil
    }

    /// Explicitly marks navigation ready and drains any buffered cold-start tap exactly once.
    @discardableResult
    public func markReady(handler: @escaping (NotificationDestination) -> Void) -> NotificationDestination? {
        let toRun: NotificationDestination?
        lock.lock()
        self.handler = handler
        self.isReady = true
        if let event = pending, !deliveredIDs.contains(event.id) {
            pending = nil
            recordDeliveredLocked(event.id)
            toRun = event.destination
        } else {
            pending = nil
            toRun = nil
        }
        lock.unlock()
        if let destination = toRun {
            handler(destination)
        }
        return toRun
    }

    public func markNotReady() {
        lock.lock()
        isReady = false
        handler = nil
        lock.unlock()
    }

    private func recordDeliveredLocked(_ id: String) {
        deliveredIDs.append(id)
        if deliveredIDs.count > Self.dedupeLimit {
            deliveredIDs.removeFirst(deliveredIDs.count - Self.dedupeLimit)
        }
    }
}

/// Monotonic counter of successful sign-ins per site (increments even when re-signing into the same `userID`).
/// Failed/cancelled sign-ins, sign-outs, and background token refreshes must never increment it.
public struct SiteSignInRevision: Equatable, Sendable {
    private var revisions: [Site: Int] = [:]

    public init() {}

    public func revision(for site: Site) -> Int {
        revisions[site] ?? 0
    }

    @discardableResult
    public mutating func recordSignIn(for site: Site) -> Int {
        let next = (revisions[site] ?? 0) + 1
        revisions[site] = next
        return next
    }
}

/// Per-screen load generation and `.signInRequired` retry gate.
/// Ensures re-signing into the same account reloads once, isolates sites, preserves in-flight retries,
/// and drops stale responses from superseded requests.
public struct DestinationLoadGate: Equatable, Sendable {
    public enum Completion: Equatable, Sendable {
        /// This generation is current and should update screen state.
        case apply
        /// A newer load superseded this one; discard its response or error.
        case ignored
        /// This pre-sign-in load failed with `.signInRequired` while a newer sign-in already succeeded; retry once.
        case retryForNewSignIn
    }

    public let site: Site
    public private(set) var currentGeneration = 0
    public private(set) var inFlightGeneration: Int?
    public private(set) var failure: DestinationFailure?
    private var inFlightSignInRevision = 0
    private var latestSignInRevision: Int
    private var lastRetriedSignInRevision: Int

    public init(site: Site, initialSignInRevision: Int = 0) {
        self.site = site
        self.latestSignInRevision = initialSignInRevision
        self.lastRetriedSignInRevision = initialSignInRevision
    }

    public var isLoading: Bool { inFlightGeneration != nil }

    /// Starts a new load generation. Older in-flight loads become stale and their outcomes will be ignored.
    public mutating func beginLoad(signInRevision: Int? = nil) -> Int {
        if let signInRevision, signInRevision > latestSignInRevision {
            latestSignInRevision = signInRevision
        }
        currentGeneration += 1
        inFlightGeneration = currentGeneration
        inFlightSignInRevision = latestSignInRevision
        return currentGeneration
    }

    /// Completes a load that succeeded. Returns `.apply` only if `generation` is still current.
    public mutating func finishSuccess(generation: Int) -> Completion {
        guard generation == currentGeneration else { return .ignored }
        inFlightGeneration = nil
        failure = nil
        return .apply
    }

    /// Completes a load that failed. Ignores stale errors and signals a one-time retry if a sign-in
    /// completed on `site` while this pre-sign-in load was still in flight.
    public mutating func finishFailure(_ newFailure: DestinationFailure, generation: Int) -> Completion {
        guard generation == currentGeneration else { return .ignored }
        inFlightGeneration = nil
        if newFailure == .signInRequired
            && latestSignInRevision > inFlightSignInRevision
            && latestSignInRevision > lastRetriedSignInRevision {
            lastRetriedSignInRevision = latestSignInRevision
            failure = newFailure
            return .retryForNewSignIn
        }
        failure = newFailure
        return .apply
    }

    /// Handles a successful sign-in event on `signedInSite`. Returns `true` when the screen should retry once now.
    public mutating func didSignIn(on signedInSite: Site, revision: Int) -> Bool {
        guard signedInSite == site, revision > latestSignInRevision else { return false }
        latestSignInRevision = revision
        if failure == .signInRequired && lastRetriedSignInRevision < revision {
            lastRetriedSignInRevision = revision
            return true
        }
        return false
    }
}
