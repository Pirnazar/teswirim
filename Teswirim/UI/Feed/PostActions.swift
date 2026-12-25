import SwiftUI
import Observation

struct ReportRequest: Identifiable {
    let id = UUID()
    let site: Site
    let targetType: ReportTarget
    let targetID: String
    let label: String
}

/// Likes, reposts, bookmarks, poll votes, edits, quotes, comment actions, safety and deletions,
/// shared by every screen that shows a post or profile.
@MainActor
@Observable
final class PostActions {
    private let clients: [Site: SiteClient]
    /// Signed-in accounts (set by the app model).
    var accounts: () -> [Site: Account] = { [:] }
    private(set) var states: [ItemKey: PostState] = [:]
    private(set) var polls: [ItemKey: Poll] = [:]
    private(set) var removed: Set<ItemKey> = []
    private(set) var edited: [ItemKey: FeedItem] = [:]
    private(set) var follows: [String: FollowState] = [:]
    private(set) var commentLikes: [ItemKey: CommentLikeState] = [:]
    private(set) var deletedComments: Set<ItemKey> = []
    private(set) var blockedUsers: Set<String> = []
    private(set) var mutedUsers: Set<String> = []
    /// Last failure, shown as an alert by the root view.
    var error: String?
    /// Brief success confirmation (e.g. report sent).
    var notice: String?
    /// Post waiting for the delete confirmation / being edited / being quoted (presented by the root view).
    var confirmDelete: FeedItem?
    var confirmDeleteComment: (Comment, FeedItem)?
    var editing: FeedItem?
    var quoting: FeedItem?
    var reporting: ReportRequest?
    var signInSite: ((Site) -> Void)?
    var onQuotedPublished: ((FeedItem) -> Void)?

    init(clients: [Site: SiteClient]) {
        self.clients = clients
    }

    func caps(_ site: Site) -> SiteCapabilities? { clients[site]?.capabilities }
    func isSignedIn(_ site: Site) -> Bool { accounts()[site] != nil }

    // MARK: Reading the current state

    func current(_ item: FeedItem) -> FeedItem { edited[item.key] ?? item }
    func state(_ item: FeedItem) -> PostState { states[item.key].map { $0.merged(over: item.state) } ?? item.state }
    func poll(_ item: FeedItem) -> Poll? { polls[item.key] ?? item.poll }
    func isRemoved(_ item: FeedItem) -> Bool { removed.contains(item.key) }
    func markRemoved(_ key: ItemKey) { removed.insert(key) }
    func clearSiteState(_ site: Site) {
        states = states.filter { $0.key.site != site }
        polls = polls.filter { $0.key.site != site }
        removed = removed.filter { $0.site != site }
        edited = edited.filter { $0.key.site != site }
        follows = follows.filter { !$0.key.hasPrefix("\(site.rawValue):") }
        commentLikes = commentLikes.filter { $0.key.site != site }
        deletedComments = deletedComments.filter { $0.site != site }
        blockedUsers = blockedUsers.filter { !$0.hasPrefix("\(site.rawValue):") }
        mutedUsers = mutedUsers.filter { !$0.hasPrefix("\(site.rawValue):") }
    }

    func canDelete(_ item: FeedItem) -> Bool {
        guard let caps = caps(item.key.site), caps.deletePosts, let me = accounts()[item.key.site] else { return false }
        return item.canDelete ?? (me.username.lowercased() == item.author.username.lowercased())
    }

    func canEdit(_ item: FeedItem) -> Bool {
        guard let caps = caps(item.key.site), caps.editPosts, let me = accounts()[item.key.site] else { return false }
        if let explicit = item.canEdit { return explicit }
        return item.kind == .pikir && me.username.lowercased() == item.author.username.lowercased()
    }

    func canQuote(_ item: FeedItem) -> Bool {
        guard let caps = caps(item.key.site), caps.quotePosts, item.kind == .pikir else { return false }
        return true
    }

    func canReport(_ site: Site) -> Bool {
        caps(site)?.userSafety == true && isSignedIn(site)
    }

    func canDeleteComment(_ comment: Comment) -> Bool {
        guard let caps = caps(comment.key.site), caps.deleteComments, let me = accounts()[comment.key.site] else { return false }
        return comment.canDelete ?? (me.username.lowercased() == comment.author.username.lowercased())
    }

    func canEditComment(_ comment: Comment) -> Bool {
        guard let item = comment.asFeedItem else { return false }
        return canEdit(item)
    }

    func currentCommentText(_ comment: Comment) -> String {
        edited[comment.key]?.text ?? comment.text
    }

    func isCommentDeleted(_ key: ItemKey) -> Bool { deletedComments.contains(key) || removed.contains(key) }

    func commentLikeState(_ comment: Comment) -> CommentLikeState {
        if let local = commentLikes[comment.key] { return local }
        if let postState = states[comment.key], postState.liked != nil || postState.likeCount != nil {
            return CommentLikeState(
                liked: postState.liked ?? comment.likedByMe ?? false,
                likeCount: postState.likeCount ?? comment.likeCount
            )
        }
        return CommentLikeState(liked: comment.likedByMe ?? false, likeCount: comment.likeCount)
    }

    private func userKey(_ site: Site, _ username: String) -> String {
        "\(site.rawValue):\(username.lowercased())"
    }

    func isBlockedByMe(_ profile: Profile) -> Bool {
        let key = userKey(profile.site, profile.username)
        return blockedUsers.contains(key) || profile.isBlockedByMe == true
    }

    func isMutedByMe(_ profile: Profile) -> Bool {
        let key = userKey(profile.site, profile.username)
        return mutedUsers.contains(key) || profile.isMutedByMe == true
    }

    func followState(_ profile: Profile) -> FollowState? {
        follows["\(profile.site.rawValue):\(profile.username.lowercased())"] ?? profile.followState
    }

    // MARK: Actions

    private func needsSignIn(_ site: Site) -> Bool {
        guard isSignedIn(site) else { signInSite?(site); return true }
        return false
    }

    func toggleLike(_ item: FeedItem) async {
        guard !needsSignIn(item.key.site), let client = clients[item.key.site] else { return }
        let before = state(item)
        let on = !(before.liked ?? false)
        states[item.key] = PostState(liked: on, likeCount: (before.likeCount ?? 0) + (on ? 1 : -1)).merged(over: before)
        await apply(item, before: before) { try await client.setLike(item, on: on) }
    }

    func toggleRepost(_ item: FeedItem) async {
        guard !needsSignIn(item.key.site), let client = clients[item.key.site] else { return }
        let before = state(item)
        let on = !(before.reposted ?? false)
        states[item.key] = PostState(reposted: on, repostCount: (before.repostCount ?? 0) + (on ? 1 : -1)).merged(over: before)
        await apply(item, before: before) { try await client.setRepost(item, on: on) }
    }

    func toggleSaved(_ item: FeedItem) async {
        guard !needsSignIn(item.key.site), let client = clients[item.key.site] else { return }
        let before = state(item)
        states[item.key] = PostState(saved: !(before.saved ?? false)).merged(over: before)
        await apply(item, before: before) { try await client.setSaved(item, on: !(before.saved ?? false)) }
    }

    private func apply(_ item: FeedItem, before: PostState, _ call: () async throws -> PostState?) async {
        do {
            if let answer = try await call() { states[item.key] = answer.merged(over: states[item.key] ?? before) }
        } catch {
            states[item.key] = before
            report(error, site: item.key.site)
        }
    }

    func vote(_ item: FeedItem, option: String) async {
        guard !needsSignIn(item.key.site), let client = clients[item.key.site], let poll = poll(item) else { return }
        // Show my choice at once; the site's answer brings the results.
        var mine = poll
        mine.myChoice = option
        mine.resultsVisible = true
        mine.options = poll.options.map { o in
            var o = o
            if o.id == option { o.votes = (o.votes ?? 0) + 1 }
            o.percent = nil
            return o
        }
        mine.totalVotes = (poll.totalVotes ?? 0) + 1
        polls[item.key] = mine.withPercentages()
        do {
            if let answer = try await client.vote(item, option: option) {
                var answered = answer
                if answered.myChoice == nil { answered.myChoice = option }
                polls[item.key] = answered
            }
        } catch {
            polls[item.key] = poll
            report(error, site: item.key.site)
        }
    }

    func delete(_ item: FeedItem) async {
        guard let client = clients[item.key.site] else { return }
        do {
            try await client.deletePost(item)
            removed.insert(item.key)
        } catch {
            report(error, site: item.key.site)
        }
    }

    /// Returns true when saved; the screens then show the edited text.
    func edit(_ item: FeedItem, text: String) async -> Bool {
        guard let client = clients[item.key.site] else { return false }
        do {
            var updated = try await client.editPost(item, text: text) ?? item
            if updated.text == item.text { updated.text = text.trimmingCharacters(in: .whitespacesAndNewlines) }
            edited[item.key] = updated
            return true
        } catch {
            report(error, site: item.key.site)
            return false
        }
    }

    func toggleFollow(_ profile: Profile) async {
        guard !needsSignIn(profile.site), let client = clients[profile.site] else { return }
        let key = "\(profile.site.rawValue):\(profile.username.lowercased())"
        let before = followState(profile) ?? .none
        let on = before == .none
        follows[key] = on ? (profile.isPrivate ? .requested : .following) : FollowState.none
        do {
            var current = profile
            current.followState = before
            follows[key] = try await client.setFollow(current, on: on)
        } catch {
            follows[key] = before
            report(error, site: profile.site)
        }
    }

    func quote(_ item: FeedItem, text: String, photos: [Data]) async -> Bool {
        guard !needsSignIn(item.key.site), let client = clients[item.key.site] else { return false }
        do {
            let outcome = try await client.quotePost(item, text: text, photos: photos)
            if case .published(let created) = outcome {
                onQuotedPublished?(created)
            }
            return true
        } catch {
            report(error, site: item.key.site)
            return false
        }
    }

    func toggleCommentLike(_ comment: Comment, on post: FeedItem) async {
        guard !needsSignIn(comment.key.site), let client = clients[comment.key.site] else { return }
        let before = commentLikeState(comment)
        let beforePostState = states[comment.key]
        let on = !before.liked
        let nextCount = max(0, (before.likeCount ?? 0) + (on ? 1 : -1))
        commentLikes[comment.key] = CommentLikeState(liked: on, likeCount: nextCount)
        if comment.key.site == .makalam {
            states[comment.key] = PostState(liked: on, likeCount: nextCount).merged(over: beforePostState ?? PostState())
        }
        do {
            let server = try await client.setCommentLike(comment, on: post, on: on)
            let resolvedCount = server.likeCount ?? nextCount
            commentLikes[comment.key] = CommentLikeState(liked: server.liked, likeCount: resolvedCount)
            if comment.key.site == .makalam {
                states[comment.key] = PostState(liked: server.liked, likeCount: resolvedCount).merged(over: states[comment.key] ?? PostState())
            }
        } catch {
            commentLikes[comment.key] = before
            if comment.key.site == .makalam { states[comment.key] = beforePostState }
            report(error, site: comment.key.site)
        }
    }

    func deleteComment(_ comment: Comment, on post: FeedItem) async {
        guard let client = clients[comment.key.site] else { return }
        do {
            try await client.deleteComment(comment, on: post)
            deletedComments.insert(comment.key)
            if comment.key.site == .makalam { removed.insert(comment.key) }
        } catch {
            report(error, site: comment.key.site)
        }
    }

    func togglePersonalBlock(_ profile: Profile) async {
        guard !needsSignIn(profile.site), let client = clients[profile.site] else { return }
        let key = userKey(profile.site, profile.username)
        let on = !isBlockedByMe(profile)
        if on { blockedUsers.insert(key) } else { blockedUsers.remove(key) }
        do {
            try await client.setPersonalBlock(profile.username, on: on)
        } catch {
            if on { blockedUsers.remove(key) } else { blockedUsers.insert(key) }
            report(error, site: profile.site)
        }
    }

    func toggleMute(_ profile: Profile) async {
        guard !needsSignIn(profile.site), let client = clients[profile.site] else { return }
        let key = userKey(profile.site, profile.username)
        let on = !isMutedByMe(profile)
        if on { mutedUsers.insert(key) } else { mutedUsers.remove(key) }
        do {
            try await client.setUserMuted(profile.username, on: on)
        } catch {
            if on { mutedUsers.remove(key) } else { mutedUsers.insert(key) }
            report(error, site: profile.site)
        }
    }

    func loadRelations(_ site: Site) async {
        guard isSignedIn(site), caps(site)?.userSafety == true, let client = clients[site] else { return }
        if let rel = try? await client.userRelations() {
            blockedUsers = blockedUsers.filter { !$0.hasPrefix("\(site.rawValue):") }
            mutedUsers = mutedUsers.filter { !$0.hasPrefix("\(site.rawValue):") }
            for u in rel.blockedUsernames { blockedUsers.insert(userKey(site, u)) }
            for u in rel.mutedUsernames { mutedUsers.insert(userKey(site, u)) }
        }
    }

    func submitReport(_ request: ReportRequest, reason: ReportReason, details: String?) async -> Bool {
        guard !needsSignIn(request.site), let client = clients[request.site] else { return false }
        do {
            try await client.report(targetType: request.targetType, targetID: request.targetID,
                                    reason: reason.rawValue, details: details)
            notice = L10n.t("report.sent")
            return true
        } catch {
            report(error, site: request.site)
            return false
        }
    }

    private func report(_ error: Error, site: Site) {
        let failure = APIError.from(error)
        if failure == .signInRequired { signInSite?(site) } else { self.error = failure.userMessage }
    }
}
