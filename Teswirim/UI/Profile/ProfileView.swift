import SwiftUI

/// Public profile of a user on one site: header, counters, tabs (posts / articles on Teswirler;
/// posts / replies / reposts on Makalam) and "write a message" when that site's chats allow it.
struct ProfileView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openRoute) private var openRoute
    let site: Site
    let username: String

    @State private var profile: Profile?
    @State private var error: String?
    @State private var loadGate: DestinationLoadGate
    @State private var tab: ProfileTab = .posts
    @State private var items: [FeedItem] = []
    @State private var cursor: String?
    @State private var itemsError: String?
    @State private var loadingItems = false
    @State private var startingChat = false
    @State private var chatError: String?
    @State private var followSheet: FollowListSheet.Mode?

    init(site: Site, username: String) {
        self.site = site
        self.username = username
        _loadGate = State(initialValue: DestinationLoadGate(site: site))
    }

    private var client: SiteClient? { model.clients[site] }

    var body: some View {
        List {
            Group {
                if let profile {
                    ProfileHeader(profile: profile, canMessage: canMessage(profile), startingChat: startingChat,
                                  chatError: chatError,
                                  onShowFollowers: client?.capabilities.followersLists == true ? { followSheet = .followers } : nil,
                                  onShowFollowing: client?.capabilities.followersLists == true ? { followSheet = .following } : nil) {
                        Task { await startChat(profile) }
                    }
                } else if let error {
                    VStack(spacing: 12) {
                        Text(error).font(Theme.Fonts.subheadline).foregroundStyle(loadGate.failure == .notFound ? Theme.fg : Theme.danger)
                            .multilineTextAlignment(.center)
                        HStack(spacing: 10) {
                            if loadGate.failure == .signInRequired {
                                Button(L10n.f("login.button.site", site.displayName)) { model.loginSite = site }
                                    .buttonStyle(PillButtonStyle(kind: .primary))
                            }
                            Button(L10n.t("action.retry")) { Task { await load() } }.buttonStyle(PillButtonStyle(kind: .secondary))
                        }
                    }
                    .frame(maxWidth: .infinity).padding(32)
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(40)
                }
            }
            .feedRow()

            if let profile {
                if !profile.canViewContent {
                    Label(L10n.t("profile.private"), systemImage: "lock")
                        .font(Theme.Fonts.subheadline).foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity).padding(32)
                        .feedRow()
                } else {
                    if profile.tabs.count > 1 {
                        Picker(L10n.t("profile.tabs"), selection: $tab) {
                            ForEach(profile.tabs, id: \.self) { Text(L10n.t("profile.tab.\($0.rawValue)")).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal, Theme.Metrics.rowPadding)
                        .padding(.vertical, 10)
                        .feedRow()
                        Hairline().feedRow()
                    }
                    ForEach(items) { item in
                        FeedRow(item: item) { openRoute(Route.open(item)) }
                            .feedRow()
                            .onAppear { if item.key == items.last?.key { Task { await loadItems(reset: false) } } }
                    }
                    itemsFooter.frame(maxWidth: .infinity).feedRow()
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .background(Theme.bg)
        .navigationTitle(profile?.displayName ?? "@\(username)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: profile?.webURL ?? site.webBase) { Image(systemName: "square.and.arrow.up") }
                    .accessibilityLabel(L10n.t("action.share"))
            }
            if let profile {
                let modStatus = model.moderation.userStatus(for: profile)
                let canModerate = modStatus.map { model.moderation.canModerateUser($0) } ?? false
                let isOther = model.account(site)?.username.lowercased() != profile.username.lowercased()
                let canSafety = isOther && model.postActions.canReport(site)
                if canModerate || canSafety {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            if canSafety {
                                let muted = model.postActions.isMutedByMe(profile)
                                let blocked = model.postActions.isBlockedByMe(profile)
                                Button {
                                    Haptics.light()
                                    Task { await model.postActions.toggleMute(profile) }
                                } label: {
                                    Label(L10n.t(muted ? "safety.unmute" : "safety.mute"),
                                          systemImage: muted ? "speaker.wave.2" : "speaker.slash")
                                }
                                Button(role: blocked ? nil : .destructive) {
                                    Haptics.light()
                                    Task { await model.postActions.togglePersonalBlock(profile) }
                                } label: {
                                    Label(L10n.t(blocked ? "safety.unblock" : "safety.block"),
                                          systemImage: blocked ? "hand.raised.slash" : "hand.raised")
                                }
                                Button(role: .destructive) {
                                    model.postActions.reporting = ReportRequest(
                                        site: site,
                                        targetType: .user,
                                        targetID: profile.userID ?? profile.username,
                                        label: "\(profile.displayName) (@\(profile.username))"
                                    )
                                } label: {
                                    Label(L10n.t("report.action"), systemImage: "flag")
                                }
                            }
                            if canModerate, let status = modStatus {
                                Section(L10n.t("mod.section")) {
                                    if status.blocked {
                                        Button {
                                            model.moderation.beginUserAction(block: false, user: status)
                                        } label: {
                                            Label(L10n.t("mod.user.unblock"), systemImage: "person.badge.plus")
                                        }
                                        .disabled(model.moderation.isUserBusy(status.userID))
                                    } else {
                                        Button(role: .destructive) {
                                            model.moderation.beginUserAction(block: true, user: status)
                                        } label: {
                                            Label(L10n.t("mod.user.block"), systemImage: "person.slash")
                                        }
                                        .disabled(model.moderation.isUserBusy(status.userID))
                                    }
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel(L10n.t("post.more"))
                    }
                }
            }
        }
        .sheet(item: $followSheet) { mode in
            FollowListSheet(site: site, username: profile?.username ?? username, mode: mode) { targetUsername in
                openRoute(.profile(site, targetUsername))
            }
            .presentationDragIndicator(.visible)
        }
        .refreshable { await load() }
        .task { if profile == nil { await load() } }
        .task(id: moderationTaskID) {
            if let profile, site == .teswirler, model.moderation.canModerateTeswirler {
                await model.moderation.loadUserStatus(for: profile)
            }
        }
        .onChange(of: tab) { _, _ in Task { await loadItems(reset: true) } }
        .onChange(of: model.signInRevision(site)) { _, revision in
            if loadGate.didSignIn(on: site, revision: revision) {
                Task { await load() }
            }
        }
    }

    private var moderationTaskID: String {
        let me = model.account(.teswirler)
        return "\(profile?.userID ?? "")|\(profile?.username ?? "")|\(me?.userID ?? "")|\(me?.role?.rawValue ?? "")"
    }

    @ViewBuilder
    private var itemsFooter: some View {
        if loadingItems {
            ProgressView().padding(24)
        } else if let itemsError {
            VStack(spacing: 8) {
                Text(itemsError).font(Theme.Fonts.footnote).foregroundStyle(Theme.danger)
                Button(L10n.t("action.retry")) { Task { await loadItems(reset: items.isEmpty) } }
                    .buttonStyle(PillButtonStyle(kind: .secondary))
            }
            .padding(20)
        } else if items.isEmpty {
            EmptyStateView(systemImage: tab == .reposts ? "arrow.2.squarepath" : "text.bubble", title: L10n.t("profile.empty"))
        } else if cursor != nil {
            Button(L10n.t("feed.more")) { Task { await loadItems(reset: false) } }
                .buttonStyle(PillButtonStyle(kind: .secondary)).padding(20)
        } else {
            Text(L10n.t("feed.end")).font(Theme.Fonts.footnote).foregroundStyle(Theme.muted).padding(24)
        }
    }

    // MARK: Loading

    private func load() async {
        guard let client else { return }
        let generation = loadGate.beginLoad(signInRevision: model.signInRevision(site))
        do {
            let loaded = try await client.profile(username: username)
            guard loadGate.finishSuccess(generation: generation) == .apply else { return }
            profile = loaded
            error = nil
            if site == .teswirler && model.moderation.canModerateTeswirler {
                Task { await model.moderation.loadUserStatus(for: loaded, force: true) }
            }
            if !loaded.tabs.contains(tab) { tab = loaded.tabs.first ?? .posts }
            if tab == .posts, let first = loaded.firstPage {
                items = first.items
                cursor = first.nextCursor
                itemsError = nil
            } else if loaded.canViewContent {
                await loadItems(reset: true)
            }
        } catch {
            let parsed = DestinationFailure(error: error)
            switch loadGate.finishFailure(parsed, generation: generation) {
            case .ignored:
                return
            case .retryForNewSignIn:
                await load()
                return
            case .apply:
                switch parsed {
                case .notFound: self.error = L10n.t("dest.deleted.profile")
                case .signInRequired: self.error = L10n.t("dest.sessionExpired")
                case .other(let message): self.error = message
                }
            }
        }
    }

    private func loadItems(reset: Bool) async {
        guard let client, !loadingItems, profile?.canViewContent == true else { return }
        if !reset && cursor == nil { return }
        let requested = tab
        loadingItems = true
        defer { loadingItems = false }
        do {
            let page = try await client.profileItems(username: username, tab: requested, cursor: reset ? nil : cursor)
            guard requested == tab else { return } // the tab changed meanwhile
            if reset {
                items = page.items
            } else {
                let known = Set(items.map(\.key))
                items += page.items.filter { !known.contains($0.key) }
            }
            cursor = page.nextCursor
            itemsError = nil
        } catch {
            if reset { items = [] }
            itemsError = APIError.from(error).userMessage
        }
    }

    // MARK: Chat

    private func canMessage(_ profile: Profile) -> Bool {
        guard let account = model.account(site), account.username.lowercased() != profile.username.lowercased(),
              let client, client.capabilities.chats.isAvailable else { return false }
        return site == .teswirler ? profile.userID != nil : (profile.conversationID != nil || profile.canMessage)
    }

    private func startChat(_ profile: Profile) async {
        guard let client, !startingChat else { return }
        startingChat = true
        defer { startingChat = false }
        do {
            let conversation = try await client.startConversation(with: profile)
            chatError = nil
            openRoute(.conversation(conversation))
        } catch {
            chatError = APIError.from(error).userMessage
        }
    }
}

private struct ProfileHeader: View {
    @Environment(\.openURL) private var openURL
    @Environment(AppModel.self) private var model
    let profile: Profile
    let canMessage: Bool
    let startingChat: Bool
    let chatError: String?
    var onShowFollowers: (() -> Void)? = nil
    var onShowFollowing: (() -> Void)? = nil
    let message: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .bottomLeading) {
                Group {
                    if let cover = profile.coverURL {
                        RemoteImage(url: cover, points: 430)
                    } else {
                        Theme.surface
                    }
                }
                .frame(height: 110)
                .frame(maxWidth: .infinity)
                .clipped()
                AvatarView(url: profile.avatarURL, name: profile.displayName, size: 76)
                    .overlay(Circle().stroke(Theme.bg, lineWidth: 3))
                    .offset(y: 38)
                    .padding(.leading, Theme.Metrics.rowPadding)
            }
            .padding(.bottom, 38)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(profile.displayName).font(.title2.bold()).foregroundStyle(Theme.fg)
                    if profile.isVerified == true { VerifiedBadge() }
                    SourceBadge(site: profile.site)
                    if profile.isPrivate { Image(systemName: "lock.fill").font(Theme.Fonts.footnote).foregroundStyle(Theme.muted) }
                }
                HStack(spacing: 6) {
                    Text("@\(profile.username)").font(Theme.Fonts.subheadline).foregroundStyle(Theme.muted)
                    if let badge = profile.badge {
                        Text(badge).font(Theme.Fonts.captionSemibold).foregroundStyle(Theme.accent)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Theme.accentSoft, in: Capsule())
                    }
                    if let status = model.moderation.userStatus(for: profile), status.blocked {
                        Label(L10n.t("mod.badge.blockedUser"), systemImage: "person.slash")
                            .labelStyle(CompactLabelStyle())
                            .font(Theme.Fonts.captionSemibold)
                            .foregroundStyle(Theme.danger)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Theme.dangerSoft, in: Capsule())
                    }
                }
                if let subtitle = profile.subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(Theme.Fonts.subheadline).foregroundStyle(Theme.muted)
                }
                if let bio = profile.bio, !bio.isEmpty {
                    RichText(bio, site: profile.site).font(Theme.Fonts.body).lineSpacing(2).foregroundStyle(Theme.body)
                }
                counters.padding(.top, 2)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        if showFollow {
                            let state = model.postActions.followState(profile) ?? .none
                            Button {
                                Haptics.light()
                                Task { await model.postActions.toggleFollow(profile) }
                            } label: {
                                Text(L10n.t(state == .following ? "profile.following.button"
                                            : state == .requested ? "profile.requested" : "profile.follow"))
                            }
                            .buttonStyle(PillButtonStyle(kind: state == .none ? .accent : .secondary, compact: true))
                        }
                        if canMessage {
                            Button(action: message) {
                                HStack(spacing: 6) {
                                    if startingChat { ProgressView().controlSize(.small) }
                                    Text(L10n.t("profile.message"))
                                }
                            }
                            .buttonStyle(PillButtonStyle(kind: .primary, compact: true))
                            .disabled(startingChat)
                        }
                        Button(L10n.f("profile.openOnSite", profile.site.displayName)) { openURL(profile.webURL) }
                            .buttonStyle(PillButtonStyle(kind: .secondary, compact: true))
                    }
                }
                .padding(.top, 4)
                if let chatError {
                    Text(chatError).font(Theme.Fonts.footnote).foregroundStyle(Theme.danger)
                }
            }
            .padding(.horizontal, Theme.Metrics.rowPadding)
            .padding(.bottom, 12)
        }
    }

    /// Not on my own profile; signed out, the button asks to sign in on that site.
    private var showFollow: Bool {
        guard model.postActions.caps(profile.site)?.follow == true else { return false }
        return model.account(profile.site)?.username.lowercased() != profile.username.lowercased()
    }

    private var counters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 16) {
                counter(profile.followers, "profile.followers", action: onShowFollowers)
                counter(profile.following, "profile.following", action: onShowFollowing)
                counter(profile.posts, "profile.posts", action: nil)
                counter(profile.articles, "profile.articles", action: nil)
            }
            .font(Theme.Fonts.subheadline)
        }
    }

    @ViewBuilder
    private func counter(_ value: Int?, _ key: String, action: (() -> Void)?) -> some View {
        if let value {
            let label = HStack(spacing: 4) {
                Text("\(value)").fontWeight(.semibold).foregroundStyle(Theme.fg)
                Text(L10n.t(key)).foregroundStyle(Theme.muted)
            }
            if let action {
                Button(action: action) { label }
                    .buttonStyle(.plain)
            } else {
                label
            }
        }
    }
}
