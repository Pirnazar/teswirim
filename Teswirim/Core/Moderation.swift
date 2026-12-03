import Foundation

/// Server-assigned role on Teswirler (`USER`, `MODERATOR`, `ADMIN`).
/// Unknown future values are preserved without granting moderation privileges.
public enum AccountRole: Hashable, Sendable, Codable {
    case user
    case moderator
    case admin
    case other(String)

    public init(rawRole: String) {
        switch rawRole.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "USER": self = .user
        case "MODERATOR": self = .moderator
        case "ADMIN": self = .admin
        case let value: self = .other(value)
        }
    }

    public var rawValue: String {
        switch self {
        case .user: return "USER"
        case .moderator: return "MODERATOR"
        case .admin: return "ADMIN"
        case .other(let value): return value
        }
    }

    /// Only `MODERATOR` and `ADMIN` have moderation access on Teswirler.
    public var canModerate: Bool { self == .moderator || self == .admin }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self.init(rawRole: raw)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// Rule entry returned by `GET /moderation/rules`.
public struct ModerationRule: Identifiable, Hashable, Codable, Sendable {
    public var no: Int
    public var title: String
    public var id: Int { no }

    public init(no: Int, title: String) {
        self.no = no
        self.title = title
    }
}

/// Payload sent with hide/delete/restore/user-block moderation endpoints.
/// `ruleNo` and `strike` are included only when a rule is selected (matching the admin panel).
public struct ModerationActionPayload: Hashable, Sendable {
    public var reason: String?
    public var ruleNo: Int?
    public var strike: Bool

    public init(reason: String? = nil, ruleNo: Int? = nil, strike: Bool = false) {
        self.reason = reason
        self.ruleNo = ruleNo
        self.strike = strike
    }

    /// Encodes JSON for hide/delete (`includeRule = true`) or unblock/user-block (`includeRule = false`).
    public func jsonBody(includeRule: Bool) -> JSONValue {
        var object: [String: JSONValue] = [:]
        if let trimmed = reason?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            object["reason"] = .string(trimmed)
        }
        if includeRule, let ruleNo {
            object["ruleNo"] = .number(Double(ruleNo))
            object["strike"] = .bool(strike)
        }
        return .object(object)
    }
}

/// Content moderation operation for a Teswirler Pikir or Blog article.
public enum ContentModerationAction: Hashable, Sendable {
    case hide
    case restore
    case delete
}

/// Server-confirmed moderation state for a Teswirler user from `GET /admin/users`.
public struct ModerationUserStatus: Identifiable, Hashable, Sendable {
    public var userID: String
    public var username: String
    public var name: String
    public var role: AccountRole?
    public var blocked: Bool

    public var id: String { userID }
    public var displayName: String { name.isEmpty ? username : name }

    public init(userID: String, username: String, name: String, role: AccountRole?, blocked: Bool) {
        self.userID = userID
        self.username = username
        self.name = name
        self.role = role
        self.blocked = blocked
    }
}

/// Server-confirmed state of a Teswirler Pikir or Blog article after a reconciliation lookup.
public struct ContentModerationStatus: Hashable, Sendable {
    public var exists: Bool
    public var isHidden: Bool?
    public var isRecommended: Bool?

    public init(exists: Bool, isHidden: Bool? = nil, isRecommended: Bool? = nil) {
        self.exists = exists
        self.isHidden = isHidden
        self.isRecommended = isRecommended
    }
}

/// Pure permission and route rules for Teswirler moderation.
public enum ModerationPolicy {
    /// True only for a signed-in Teswirler account with `MODERATOR` or `ADMIN` role acting on Teswirler.
    public static func canModerate(account: Account?, targetSite: Site) -> Bool {
        guard targetSite == .teswirler, let account, account.site == .teswirler else { return false }
        return account.role?.canModerate == true
    }

    /// Content moderation requires Teswirler moderator/admin role and a reliable (non-stub) item ID.
    public static func canModerateContent(account: Account?, item: FeedItem) -> Bool {
        guard canModerate(account: account, targetSite: item.key.site) else { return false }
        return !item.key.id.isEmpty && !item.isLinkStub
    }

    /// Comment moderation requires Teswirler moderator/admin role, matching Teswirler parent post, and non-empty IDs.
    public static func canModerateComment(account: Account?, comment: Comment, on post: FeedItem) -> Bool {
        guard canModerate(account: account, targetSite: comment.key.site),
              post.key.site == .teswirler else { return false }
        return !comment.key.id.isEmpty
    }

    /// User block/unblock applies only to regular (`USER`) Teswirler accounts that are not the current moderator.
    public static func canModerateUser(account: Account?, target: ModerationUserStatus) -> Bool {
        guard canModerate(account: account, targetSite: .teswirler), let account else { return false }
        guard !target.userID.isEmpty, target.role == .user else { return false }
        if account.userID == target.userID { return false }
        if account.username.lowercased() == target.username.lowercased() { return false }
        return true
    }

    /// Returns the DELETE path for moderating a comment: Pikir and Blog comments use distinct routes.
    public static func deleteCommentPath(commentID: String, postKind: ContentKind) -> String {
        let escaped = commentID.urlPathEscaped
        switch postKind {
        case .pikir: return "/admin/pikir-comments/\(escaped)"
        case .article: return "/admin/blog-comments/\(escaped)"
        }
    }

    /// Returns the HTTP method and path for moderating a Pikir or Blog article.
    public static func contentActionEndpoint(id: String, kind: ContentKind, action: ContentModerationAction) -> (method: String, path: String) {
        let collection = kind == .article ? "blogs" : "pikirler"
        let escaped = id.urlPathEscaped
        switch action {
        case .hide: return ("PATCH", "/admin/\(collection)/\(escaped)/block")
        case .restore: return ("PATCH", "/admin/\(collection)/\(escaped)/unblock")
        case .delete: return ("DELETE", "/admin/\(collection)/\(escaped)")
        }
    }

    /// Returns the JSON body for `PATCH /admin/blogs/{id}/recommend`.
    public static func recommendBody(recommended: Bool) -> JSONValue {
        if recommended {
            return .object(["recommended": .bool(true), "priority": .number(0)])
        }
        return .object(["recommended": .bool(false)])
    }
}

/// Outcome of a moderation write with 403 role refresh and timeout reconciliation.
public enum ModerationOutcome<Value: Equatable & Sendable>: Equatable, Sendable {
    /// Confirmed by server directly, or verified as already applied after a timeout.
    case confirmed(Value)
    /// Server rejected or network failed before reaching server. On 403, `refreshedAccount` carries `/auth/me`.
    case failed(APIError, refreshedAccount: Account? = nil)
    /// Write timed out and server check showed the requested state was NOT applied.
    case timedOutUnchanged(Value?)
    /// Write timed out and current server state could not be verified yet.
    case timedOutUnverified
}

/// Platform-independent orchestrator for Teswirler moderation writes.
/// Enforces role/site checks, refreshes the account role on 403, and verifies server state on timeouts.
public struct ModerationCoordinator: Sendable {
    public init() {}

    public func moderateContent(_ item: FeedItem, action: ContentModerationAction, payload: ModerationActionPayload,
                                account: Account?, client: SiteClient) async -> ModerationOutcome<ContentModerationStatus> {
        guard ModerationPolicy.canModerateContent(account: account, item: item) else {
            return .failed(.http(status: 403, message: L10n.t("mod.error.forbidden")))
        }
        do {
            try await client.moderateContent(item, action: action, payload: payload)
            switch action {
            case .hide:
                return .confirmed(ContentModerationStatus(exists: true, isHidden: true))
            case .restore:
                return .confirmed(ContentModerationStatus(exists: true, isHidden: false))
            case .delete:
                return .confirmed(ContentModerationStatus(exists: false))
            }
        } catch {
            let failure = APIError.from(error)
            if case .http(403, _) = failure {
                let refreshed = try? await client.refreshAccount()
                return .failed(failure, refreshedAccount: refreshed)
            }
            if failure == .uncertain {
                if let verified = try? await client.verifyContentModerationStatus(item) {
                    let applied: Bool
                    switch action {
                    case .hide, .restore:
                        guard verified.exists, let hidden = verified.isHidden else { return .timedOutUnverified }
                        applied = hidden == (action == .hide)
                    case .delete: applied = !verified.exists
                    }
                    return applied ? .confirmed(verified) : .timedOutUnchanged(verified)
                }
                return .timedOutUnverified
            }
            return .failed(failure)
        }
    }

    public func setArticleRecommended(_ item: FeedItem, recommended: Bool,
                                      account: Account?, client: SiteClient) async -> ModerationOutcome<Bool> {
        guard ModerationPolicy.canModerateContent(account: account, item: item), item.kind == .article else {
            return .failed(.http(status: 403, message: L10n.t("mod.error.forbidden")))
        }
        do {
            try await client.setArticleRecommended(item, recommended: recommended)
            return .confirmed(recommended)
        } catch {
            let failure = APIError.from(error)
            if case .http(403, _) = failure {
                let refreshed = try? await client.refreshAccount()
                return .failed(failure, refreshedAccount: refreshed)
            }
            if failure == .uncertain {
                if let verified = try? await client.verifyContentModerationStatus(item),
                   verified.exists, let current = verified.isRecommended {
                    return current == recommended ? .confirmed(current) : .timedOutUnchanged(current)
                }
                return .timedOutUnverified
            }
            return .failed(failure)
        }
    }

    public func deleteComment(_ comment: Comment, on post: FeedItem, payload: ModerationActionPayload,
                              account: Account?, client: SiteClient) async -> ModerationOutcome<Bool> {
        guard ModerationPolicy.canModerateComment(account: account, comment: comment, on: post) else {
            return .failed(.http(status: 403, message: L10n.t("mod.error.forbidden")))
        }
        do {
            try await client.deleteModerationComment(comment, on: post, payload: payload)
            return .confirmed(true)
        } catch {
            let failure = APIError.from(error)
            if case .http(403, _) = failure {
                let refreshed = try? await client.refreshAccount()
                return .failed(failure, refreshedAccount: refreshed)
            }
            if failure == .uncertain {
                if let exists = try? await client.verifyCommentExists(comment, on: post) {
                    return exists ? .timedOutUnchanged(false) : .confirmed(true)
                }
                return .timedOutUnverified
            }
            return .failed(failure)
        }
    }

    public func setUserBlocked(_ user: ModerationUserStatus, blocked: Bool, reason: String?,
                               account: Account?, client: SiteClient) async -> ModerationOutcome<ModerationUserStatus> {
        guard ModerationPolicy.canModerateUser(account: account, target: user) else {
            return .failed(.http(status: 403, message: L10n.t("mod.error.forbidden")))
        }
        do {
            try await client.setUserBlocked(user.userID, blocked: blocked, reason: reason)
            var updated = user
            updated.blocked = blocked
            return .confirmed(updated)
        } catch {
            let failure = APIError.from(error)
            if case .http(403, _) = failure {
                let refreshed = try? await client.refreshAccount()
                return .failed(failure, refreshedAccount: refreshed)
            }
            if failure == .uncertain {
                if let verified = try? await client.moderationUserStatus(username: user.username, userID: user.userID) {
                    return verified.blocked == blocked ? .confirmed(verified) : .timedOutUnchanged(verified)
                }
                return .timedOutUnverified
            }
            return .failed(failure)
        }
    }
}
