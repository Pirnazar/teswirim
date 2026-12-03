import SwiftUI
import Observation

/// Active moderation sheet request presented from RootView.
enum ModerationSheetTarget: Identifiable {
    case hideContent(FeedItem)
    case restoreContent(FeedItem)
    case deleteContent(FeedItem)
    case deleteComment(comment: Comment, post: FeedItem)
    case blockUser(ModerationUserStatus)
    case unblockUser(ModerationUserStatus)

    var id: String {
        switch self {
        case .hideContent(let item): return "hide:\(item.key)"
        case .restoreContent(let item): return "restore:\(item.key)"
        case .deleteContent(let item): return "delete:\(item.key)"
        case .deleteComment(let comment, _): return "comment:\(comment.key)"
        case .blockUser(let user): return "blockUser:\(user.userID)"
        case .unblockUser(let user): return "unblockUser:\(user.userID)"
        }
    }

    var needsRules: Bool {
        switch self {
        case .hideContent, .deleteContent, .deleteComment: return true
        case .restoreContent, .blockUser, .unblockUser: return false
        }
    }

    var isDestructive: Bool {
        switch self {
        case .hideContent, .deleteContent, .deleteComment, .blockUser: return true
        case .restoreContent, .unblockUser: return false
        }
    }

    var isIrreversible: Bool {
        switch self {
        case .deleteContent, .deleteComment: return true
        default: return false
        }
    }
}

/// Confirmed tri-state value so an unverified timeout overrides stale feed flags until checked.
enum ConfirmedFlag: Equatable {
    case known(Bool)
    case unknown
}

/// Shared Teswirler moderation state across feeds, post/article details, comments, and profiles.
/// Never mutates card, comment, or profile state until the server confirms success.
@MainActor
@Observable
final class ModerationStore {
    private let clients: [Site: SiteClient]
    private let coordinator = ModerationCoordinator()

    var accounts: () -> [Site: Account] = { [:] }
    var onAccountUpdated: ((Site, Account?) -> Void)?
    var onContentRemoved: ((ItemKey) -> Void)?
    var signInSite: ((Site) -> Void)?

    /// Active moderation form sheet presented by RootView.
    var activeSheet: ModerationSheetTarget?
    /// Error shown as an alert for non-sheet actions (e.g. recommend toggle or profile lookup).
    var error: String?

    /// Cached rules from `GET /moderation/rules` for the active Teswirler session.
    private(set) var rules: [ModerationRule] = []
    private(set) var loadingRules = false
    private(set) var rulesError: String?
    private var rulesLoaded = false
    @ObservationIgnored private var sessionRevision = 0

    /// Confirmed moderation state overrides keyed by object identity.
    private(set) var contentHidden: [ItemKey: ConfirmedFlag] = [:]
    private(set) var articleRecommended: [ItemKey: ConfirmedFlag] = [:]
    private(set) var deletedComments: Set<ItemKey> = []
    private(set) var userStatuses: [String: ModerationUserStatus] = [:] // keyed by lowercased username
    private(set) var userStatusesByID: [String: ModerationUserStatus] = [:]

    /// Targets with an in-flight request (blocks duplicate taps) or awaiting state verification after a timeout.
    private(set) var inFlight: Set<String> = []
    private(set) var needsVerification: Set<String> = []

    init(clients: [Site: SiteClient]) {
        self.clients = clients
    }

    private var teswirlerAccount: Account? { accounts()[.teswirler] }
    private var teswirlerClient: SiteClient? { clients[.teswirler] }

    var canModerateTeswirler: Bool {
        ModerationPolicy.canModerate(account: teswirlerAccount, targetSite: .teswirler)
    }

    // MARK: - Access & Confirmed State Queries

    func canModerate(_ item: FeedItem) -> Bool {
        ModerationPolicy.canModerateContent(account: teswirlerAccount, item: item)
    }

    func canModerateComment(_ comment: Comment, on post: FeedItem) -> Bool {
        ModerationPolicy.canModerateComment(account: teswirlerAccount, comment: comment, on: post)
    }

    func canModerateUser(_ status: ModerationUserStatus) -> Bool {
        ModerationPolicy.canModerateUser(account: teswirlerAccount, target: status)
    }

    /// Returns confirmed hidden state (`true` / `false`), or `nil` if unknown (e.g. stale snapshot or unverified timeout).
    func isContentHidden(_ item: FeedItem) -> Bool? {
        if let override = contentHidden[item.key] {
            switch override {
            case .known(let flag): return flag
            case .unknown: return nil
            }
        }
        return item.isHiddenByModeration
    }

    /// Returns confirmed recommendation state for a Teswirler article, or `nil` when unknown.
    func isArticleRecommended(_ item: FeedItem) -> Bool? {
        guard item.kind == .article else { return nil }
        if let override = articleRecommended[item.key] {
            switch override {
            case .known(let flag): return flag
            case .unknown: return nil
            }
        }
        return item.isRecommended
    }

    func isCommentDeleted(_ key: ItemKey) -> Bool {
        deletedComments.contains(key)
    }

    func userStatus(for profile: Profile) -> ModerationUserStatus? {
        guard profile.site == .teswirler, canModerateTeswirler else { return nil }
        if let id = profile.userID {
            if let cached = userStatusesByID[id] { return cached }
            guard let role = profile.role, let blocked = profile.isBlocked else { return nil }
            return ModerationUserStatus(userID: id, username: profile.username, name: profile.name, role: role, blocked: blocked)
        }
        return userStatuses[profile.username.lowercased()]
    }

    func isContentBusy(_ key: ItemKey) -> Bool {
        inFlight.contains("content:\(key)") || inFlight.contains("recommend:\(key)")
    }
    func isCommentBusy(_ key: ItemKey) -> Bool { inFlight.contains("comment:\(key)") }
    func isUserBusy(_ userID: String) -> Bool { inFlight.contains("user:\(userID)") }

    // MARK: - Reset on Account Change / Sign Out

    func reset(site: Site = .teswirler) {
        guard site == .teswirler else { return }
        sessionRevision += 1
        activeSheet = nil
        error = nil
        rules = []
        loadingRules = false
        rulesLoaded = false
        rulesError = nil
        contentHidden = [:]
        articleRecommended = [:]
        deletedComments = []
        userStatuses = [:]
        userStatusesByID = [:]
        inFlight = []
        needsVerification = []
    }

    // MARK: - Presenting Forms

    func beginHide(_ item: FeedItem) {
        guard canModerate(item), !isContentBusy(item.key) else { return }
        activeSheet = .hideContent(item)
    }

    func beginRestore(_ item: FeedItem) {
        guard canModerate(item), !isContentBusy(item.key) else { return }
        activeSheet = .restoreContent(item)
    }

    func beginDeleteContent(_ item: FeedItem) {
        guard canModerate(item), !isContentBusy(item.key) else { return }
        activeSheet = .deleteContent(item)
    }

    func beginDeleteComment(_ comment: Comment, on post: FeedItem) {
        guard canModerateComment(comment, on: post), !isCommentBusy(comment.key) else { return }
        activeSheet = .deleteComment(comment: comment, post: post)
    }

    func beginUserAction(block: Bool, user: ModerationUserStatus) {
        guard canModerateUser(user), !isUserBusy(user.userID) else { return }
        activeSheet = block ? .blockUser(user) : .unblockUser(user)
    }

    // MARK: - Loading Rules & Confirming Unknown States

    func loadRules(force: Bool = false) async {
        guard canModerateTeswirler, let client = teswirlerClient else { return }
        if loadingRules || (rulesLoaded && !force) { return }
        let revision = sessionRevision
        loadingRules = true
        defer { if revision == sessionRevision { loadingRules = false } }
        do {
            let loadedRules = try await client.moderationRules()
            guard revision == sessionRevision else { return }
            rules = loadedRules
            rulesLoaded = true
            rulesError = nil
        } catch {
            guard revision == sessionRevision else { return }
            let failure = APIError.from(error)
            rulesError = failure.userMessage
            await handleCommonFailure(failure, dismissSheet: false)
        }
    }

    /// Queries `GET /admin/users` to confirm exact user ID, role, and blocked status for a Teswirler profile.
    func loadUserStatus(for profile: Profile, force: Bool = false) async {
        guard profile.site == .teswirler, canModerateTeswirler, let client = teswirlerClient else { return }
        let opKey = "lookup-user:\(profile.username.lowercased())"
        guard !inFlight.contains(opKey) else { return }
        if !force, userStatus(for: profile) != nil { return }
        let revision = sessionRevision
        inFlight.insert(opKey)
        defer { if revision == sessionRevision { inFlight.remove(opKey) } }
        do {
            let status = try await client.moderationUserStatus(username: profile.username, userID: profile.userID)
            guard revision == sessionRevision else { return }
            if let status {
                storeUserStatus(status)
                needsVerification.remove("user:\(status.userID)")
            }
        } catch {
            guard revision == sessionRevision else { return }
            let failure = APIError.from(error)
            await handleCommonFailure(failure, dismissSheet: false)
        }
    }

    /// Reconciles content status (hidden / recommended / deleted) from the server.
    func verifyContentState(_ item: FeedItem) async {
        guard canModerate(item), let client = teswirlerClient else { return }
        let opKey = "content:\(item.key)"
        guard !isContentBusy(item.key) else { return }
        let revision = sessionRevision
        inFlight.insert(opKey)
        defer { if revision == sessionRevision { inFlight.remove(opKey) } }
        do {
            let status = try await client.verifyContentModerationStatus(item)
            guard revision == sessionRevision else { return }
            if let status {
                applyContentStatus(status, for: item.key)
                if !status.exists || status.isHidden != nil { needsVerification.remove(opKey) }
            } else {
                error = L10n.t("mod.error.verifyFailed")
            }
        } catch {
            guard revision == sessionRevision else { return }
            let failure = APIError.from(error)
            self.error = failure.userMessage
            await handleCommonFailure(failure, dismissSheet: false)
        }
    }

    // MARK: - Executing Actions

    /// Submits the active sheet's action. Returns `nil` on confirmed success, or an error string to display in the sheet.
    func submit(_ target: ModerationSheetTarget, payload: ModerationActionPayload) async -> String? {
        guard let client = teswirlerClient else { return L10n.t("mod.unsupported") }
        switch target {
        case .hideContent(let item):
            return await runContentAction(item, action: .hide, payload: payload, client: client)
        case .restoreContent(let item):
            return await runContentAction(item, action: .restore, payload: payload, client: client)
        case .deleteContent(let item):
            return await runContentAction(item, action: .delete, payload: payload, client: client)
        case .deleteComment(let comment, let post):
            return await runDeleteComment(comment, on: post, payload: payload, client: client)
        case .blockUser(let user):
            return await runUserBlock(user, blocked: true, reason: payload.reason, client: client)
        case .unblockUser(let user):
            return await runUserBlock(user, blocked: false, reason: payload.reason, client: client)
        }
    }

    /// Toggles recommendation state of a confirmed Teswirler article (`PATCH /admin/blogs/{id}/recommend`).
    func toggleRecommend(_ item: FeedItem) async {
        guard canModerate(item), item.kind == .article,
              let current = isArticleRecommended(item),
              let client = teswirlerClient else { return }
        let opKey = "recommend:\(item.key)"
        guard !isContentBusy(item.key) else { return }
        let revision = sessionRevision
        inFlight.insert(opKey)
        defer { if revision == sessionRevision { inFlight.remove(opKey) } }

        let wanted = !current
        let outcome = await coordinator.setArticleRecommended(item, recommended: wanted, account: teswirlerAccount, client: client)
        guard revision == sessionRevision else { return }
        switch outcome {
        case .confirmed(let updated):
            articleRecommended[item.key] = .known(updated)
        case .failed(let failure, let refreshed):
            applyRefreshedAccount(refreshed)
            error = message(for: failure)
            await handleCommonFailure(failure, alreadyRefreshed: refreshed != nil, dismissSheet: true)
        case .timedOutUnchanged(let currentServer):
            if let currentServer { articleRecommended[item.key] = .known(currentServer) }
            error = L10n.t("mod.error.timeoutUnchanged")
        case .timedOutUnverified:
            articleRecommended[item.key] = .unknown
            error = L10n.t("mod.error.timeoutUnverified")
        }
    }

    // MARK: - Private Execution Helpers

    private func runContentAction(_ item: FeedItem, action: ContentModerationAction,
                                  payload: ModerationActionPayload, client: SiteClient) async -> String? {
        let opKey = "content:\(item.key)"
        guard !isContentBusy(item.key) else { return nil }
        let revision = sessionRevision
        inFlight.insert(opKey)
        defer { if revision == sessionRevision { inFlight.remove(opKey) } }

        if needsVerification.contains(opKey) {
            let verified = try? await client.verifyContentModerationStatus(item)
            guard revision == sessionRevision else { return L10n.t("mod.error.forbidden") }
            if let verified {
                guard action == .delete || !verified.exists || verified.isHidden != nil else {
                    return L10n.t("mod.error.verifyFailed")
                }
                applyContentStatus(verified, for: item.key)
                needsVerification.remove(opKey)
                let alreadyDone: Bool
                switch action {
                case .hide: alreadyDone = verified.exists && verified.isHidden == true
                case .restore: alreadyDone = verified.exists && verified.isHidden == false
                case .delete: alreadyDone = !verified.exists
                }
                return alreadyDone ? nil : L10n.t("mod.error.verifiedRetry")
            }
            return L10n.t("mod.error.verifyFailed")
        }

        let outcome = await coordinator.moderateContent(item, action: action, payload: payload,
                                                        account: teswirlerAccount, client: client)
        guard revision == sessionRevision else { return L10n.t("mod.error.forbidden") }
        switch outcome {
        case .confirmed(let status):
            applyContentStatus(status, for: item.key)
            needsVerification.remove(opKey)
            return nil
        case .failed(let failure, let refreshed):
            applyRefreshedAccount(refreshed)
            await handleCommonFailure(failure, alreadyRefreshed: refreshed != nil, dismissSheet: false)
            return message(for: failure)
        case .timedOutUnchanged(let verified):
            if let verified { applyContentStatus(verified, for: item.key) }
            needsVerification.remove(opKey)
            return L10n.t("mod.error.timeoutUnchanged")
        case .timedOutUnverified:
            contentHidden[item.key] = .unknown
            needsVerification.insert(opKey)
            return L10n.t("mod.error.timeoutUnverified")
        }
    }

    private func runDeleteComment(_ comment: Comment, on post: FeedItem,
                                  payload: ModerationActionPayload, client: SiteClient) async -> String? {
        let opKey = "comment:\(comment.key)"
        guard !inFlight.contains(opKey) else { return nil }
        let revision = sessionRevision
        inFlight.insert(opKey)
        defer { if revision == sessionRevision { inFlight.remove(opKey) } }

        if needsVerification.contains(opKey) {
            let exists = try? await client.verifyCommentExists(comment, on: post)
            guard revision == sessionRevision else { return L10n.t("mod.error.forbidden") }
            if let exists {
                needsVerification.remove(opKey)
                if !exists {
                    deletedComments.insert(comment.key)
                    return nil
                }
                return L10n.t("mod.error.verifiedRetry")
            }
            return L10n.t("mod.error.verifyFailed")
        }

        let outcome = await coordinator.deleteComment(comment, on: post, payload: payload,
                                                      account: teswirlerAccount, client: client)
        guard revision == sessionRevision else { return L10n.t("mod.error.forbidden") }
        switch outcome {
        case .confirmed:
            deletedComments.insert(comment.key)
            needsVerification.remove(opKey)
            return nil
        case .failed(let failure, let refreshed):
            applyRefreshedAccount(refreshed)
            await handleCommonFailure(failure, alreadyRefreshed: refreshed != nil, dismissSheet: false)
            return message(for: failure)
        case .timedOutUnchanged:
            needsVerification.remove(opKey)
            return L10n.t("mod.error.timeoutUnchanged")
        case .timedOutUnverified:
            needsVerification.insert(opKey)
            return L10n.t("mod.error.timeoutUnverified")
        }
    }

    private func runUserBlock(_ user: ModerationUserStatus, blocked: Bool,
                              reason: String?, client: SiteClient) async -> String? {
        let opKey = "user:\(user.userID)"
        guard !inFlight.contains(opKey) else { return nil }
        let revision = sessionRevision
        inFlight.insert(opKey)
        defer { if revision == sessionRevision { inFlight.remove(opKey) } }

        if needsVerification.contains(opKey) {
            let verified = try? await client.moderationUserStatus(username: user.username, userID: user.userID)
            guard revision == sessionRevision else { return L10n.t("mod.error.forbidden") }
            if let verified {
                storeUserStatus(verified)
                needsVerification.remove(opKey)
                if verified.blocked == blocked { return nil }
                return L10n.t("mod.error.verifiedRetry")
            }
            return L10n.t("mod.error.verifyFailed")
        }

        let outcome = await coordinator.setUserBlocked(user, blocked: blocked, reason: reason,
                                                       account: teswirlerAccount, client: client)
        guard revision == sessionRevision else { return L10n.t("mod.error.forbidden") }
        switch outcome {
        case .confirmed(let updated):
            storeUserStatus(updated)
            needsVerification.remove(opKey)
            return nil
        case .failed(let failure, let refreshed):
            applyRefreshedAccount(refreshed)
            await handleCommonFailure(failure, alreadyRefreshed: refreshed != nil, dismissSheet: false)
            return message(for: failure)
        case .timedOutUnchanged(let verified):
            if let verified { storeUserStatus(verified) }
            needsVerification.remove(opKey)
            return L10n.t("mod.error.timeoutUnchanged")
        case .timedOutUnverified:
            needsVerification.insert(opKey)
            return L10n.t("mod.error.timeoutUnverified")
        }
    }

    private func applyContentStatus(_ status: ContentModerationStatus, for key: ItemKey) {
        if !status.exists {
            onContentRemoved?(key)
            contentHidden[key] = nil
            articleRecommended[key] = nil
            return
        }
        if let hidden = status.isHidden {
            contentHidden[key] = .known(hidden)
        }
        if let rec = status.isRecommended {
            articleRecommended[key] = .known(rec)
        }
    }

    private func storeUserStatus(_ status: ModerationUserStatus) {
        userStatuses[status.username.lowercased()] = status
        userStatusesByID[status.userID] = status
    }

    private func applyRefreshedAccount(_ refreshed: Account?) {
        guard let refreshed else { return }
        onAccountUpdated?(.teswirler, refreshed)
        if !refreshed.canModerateTeswirler {
            reset(site: .teswirler)
        }
    }

    private func handleCommonFailure(_ failure: APIError, alreadyRefreshed: Bool = false, dismissSheet: Bool) async {
        if failure == .signInRequired {
            onAccountUpdated?(.teswirler, nil)
            reset(site: .teswirler)
            signInSite?(.teswirler)
            return
        }
        if case .http(403, _) = failure {
            let revision = sessionRevision
            if !alreadyRefreshed, let client = teswirlerClient {
                let refreshed = try? await client.refreshAccount()
                guard revision == sessionRevision else { return }
                applyRefreshedAccount(refreshed)
            }
            if dismissSheet { activeSheet = nil }
        }
    }

    private func message(for failure: APIError) -> String {
        if case .http(403, let server) = failure {
            if let server, !server.isEmpty { return server }
            return L10n.t("mod.error.forbidden")
        }
        return failure.userMessage
    }
}
