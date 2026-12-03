import SwiftUI
import Observation

/// Likes, reposts, bookmarks, poll votes, edits and deletions, shared by every screen that shows a post:
/// a change made in the feed is visible in the post screen and the profile, and the other way round.
/// Each action shows at once and is rolled back with a message if the site refuses it.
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
    /// Last failure, shown as an alert by the root view.
    var error: String?
    /// Post waiting for the delete confirmation / being edited (presented by the root view).
    var confirmDelete: FeedItem?
    var editing: FeedItem?
    var signInSite: ((Site) -> Void)?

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
    }

    func canDelete(_ item: FeedItem) -> Bool {
        guard let caps = caps(item.key.site), caps.deletePosts, let me = accounts()[item.key.site] else { return false }
        return item.canDelete ?? (me.username.lowercased() == item.author.username.lowercased())
    }

    func canEdit(_ item: FeedItem) -> Bool {
        guard let caps = caps(item.key.site), caps.editPosts, isSignedIn(item.key.site) else { return false }
        return item.canEdit ?? false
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

    private func report(_ error: Error, site: Site) {
        let failure = APIError.from(error)
        if failure == .signInRequired { signInSite?(site) } else { self.error = failure.userMessage }
    }
}
