import SwiftUI

/// Shared screen for "Pikirler" (short posts) and "Makalalar" (articles).
/// The navigation path lives in the tab's `TabRouter`; the list itself stays alive inside the `TabView`,
/// so switching tabs or coming back from a post keeps the scroll position without re-anchoring.
struct FeedScreen: View {
    @Environment(AppModel.self) private var model
    let store: FeedStore
    let tab: AppTab

    var body: some View {
        @Bindable var router = model.router(tab)
        NavigationStack(path: $router.path) {
            FeedList(store: store) { route in router.path.append(route) }
                .navigationTitle(tab == .pikirler ? L10n.t("tab.pikirler") : L10n.t("tab.makalalar"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        ScreenTitle(text: tab == .pikirler ? L10n.t("tab.pikirler") : L10n.t("tab.makalalar"))
                    }
                    ToolbarItem(placement: .topBarLeading) {
                        HStack(spacing: 14) {
                            NotificationsBell()
                            SearchButton()
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) { AccountsToolbarButton() }
                }
                .toolbarBackground(Theme.bg, for: .navigationBar)
                .navigationDestination(for: Route.self) { route in
                    RouteView(route: route)
                }
        }
        .routing(browse: { model.browser = BrowserLink(url: $0) }) { route in router.path.append(route) }
    }
}

struct RouteView: View {
    let route: Route
    var body: some View {
        switch route {
        case .post(let item): PostDetailView(item: item)
        case .article(let item): ArticleReaderView(item: item)
        case .conversation(let conversation): ChatView(conversation: conversation)
        case .profile(let site, let username): ProfileView(site: site, username: username)
        case .notifications: NotificationsScreen()
        case .search: SearchScreen()
        case .tag(let tag): TagScreen(tag: tag)
        }
    }
}

/// The feed list. Built on `List` (a collection view with real cell sizing) instead of a lazy stack, whose
/// estimated row heights were corrected while scrolling back up and made the list jump at the top.
/// The filter bar sits above the list rather than as a pinned header, and the list never re-anchors
/// itself: rows on screen only change by appending at the end. Late rows from Makalam's ranked feed
/// wait behind the "N more" pill, which scrolls to the top and merges them in.
struct FeedList: View {
    let store: FeedStore
    let open: (Route) -> Void

    var body: some View {
        @Bindable var store = store
        let items = store.visible
        // Start the next page a few rows before the end, so scrolling rarely meets the spinner.
        let prefetch = Set(items.suffix(6).map(\.key))
        VStack(spacing: 0) {
            FilterBar(filter: $store.filter)
            Hairline()
            ScrollViewReader { proxy in
                ZStack(alignment: .top) {
                    List {
                        ForEach(store.failed, id: \.self) { site in
                            SourceErrorBanner(site: site, message: store.failureMessage(site)) {
                                Task { await store.retry(site) }
                            }
                            .feedRow()
                        }
                        ForEach(items) { item in
                            FeedRow(item: item) { open(Route.open(item)) }
                            .feedRow()
                            .onAppear {
                                if prefetch.contains(item.key) { Task { await store.loadMore() } }
                            }
                        }
                        footer
                            .frame(maxWidth: .infinity)
                            .feedRow()
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .environment(\.defaultMinListRowHeight, 0)
                    .refreshable { await store.refresh() }

                    topNotice(proxy)
                }
            }
        }
        .background(Theme.bg)
        .task { await store.start() }
    }

    @ViewBuilder
    private func topNotice(_ proxy: ScrollViewProxy) -> some View {
        if store.heldCount > 0 {
            Button {
                store.revealHeld()
                if let first = store.visible.first?.key {
                    withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(first, anchor: .top) }
                }
            } label: {
                Label(L10n.f("feed.heldPill", store.heldCount), systemImage: "arrow.up")
                    .font(.system(size: 14, weight: .semibold))
            }
            .buttonStyle(PillButtonStyle(kind: .primary))
            .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
            .padding(.top, 10)
            .transition(.move(edge: .top).combined(with: .opacity))
        } else if store.showingSnapshot {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L10n.t("feed.updating")).font(.system(size: 13))
            }
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Theme.surface, in: Capsule())
            .padding(.top, 10)
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var footer: some View {
        if store.isLoading || (store.visible.isEmpty && store.canLoadMore && store.failed.count < store.filter.sites.count) {
            ProgressView().padding(24).frame(maxWidth: .infinity)
        } else if store.visible.isEmpty {
            EmptyStateView(systemImage: store.kind == .article ? "doc.text" : "text.bubble",
                           title: L10n.t(store.failed.isEmpty ? "feed.empty" : "feed.unavailable"))
        } else if store.canLoadMore {
            Button(L10n.t("feed.more")) { Task { await store.loadMore() } }
                .buttonStyle(PillButtonStyle(kind: .secondary))
                .padding(20)
        } else {
            Text(L10n.t("feed.end")).font(.system(size: 13)).foregroundStyle(Theme.muted).padding(24)
        }
    }
}

/// One feed row. The row opens its post with a tap gesture rather than a Button: in a `List` a Button
/// swallows every tap in the row, while avatars, quotes, media and links need taps of their own.
struct FeedRow: View {
    @Environment(AppModel.self) private var model
    let item: FeedItem
    let open: () -> Void

    var body: some View {
        let actions = model.postActions
        let shown = actions.current(item)
        if !actions.isRemoved(item) {
            row(shown)
                .contextMenu {
                    ShareLink(item: shown.webURL) { Label(L10n.t("action.share"), systemImage: "square.and.arrow.up") }
                    PostMenuItems(item: shown)
                }
        }
    }

    private func row(_ shown: FeedItem) -> some View {
        VStack(spacing: 0) {
            if shown.kind == .article { ArticleRow(item: shown) } else { PostRow(item: shown) }
            Hairline()
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .accessibilityAddTraits(.isButton)
        .task(id: item.key) {
            // An article that stays on screen for a moment is loaded ahead of the tap.
            guard item.kind == .article else { return }
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            Task { await model.prefetchArticle(item) }
        }
    }
}

/// "Edit" and "Delete" for my own posts, plus Teswirler moderation actions when signed in as MODERATOR / ADMIN.
struct PostMenuItems: View {
    @Environment(AppModel.self) private var model
    let item: FeedItem

    var body: some View {
        let actions = model.postActions
        if actions.canEdit(item) {
            Button { actions.editing = item } label: { Label(L10n.t("post.edit"), systemImage: "pencil") }
        }
        if actions.canDelete(item) {
            Button(role: .destructive) { actions.confirmDelete = item } label: { Label(L10n.t("post.delete"), systemImage: "trash") }
        }
        ModerationContentMenuSection(item: item)
    }
}

extension View {
    /// Edge-to-edge list row in the site's style: no insets, no system separator, page background.
    func feedRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Theme.bg)
    }
}

// MARK: - Rows

struct AuthorLine: View {
    @Environment(\.openRoute) private var openRoute
    let author: Author
    let site: Site
    let date: Date

    var body: some View {
        HStack(spacing: 6) {
            Text(author.displayName).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.fg).lineLimit(1)
                .onTapGesture { openRoute(.profile(site, author.username)) }
            SourceBadge(site: site)
            Text(RelativeTime.short(date)).font(.system(size: 14)).foregroundStyle(Theme.muted).lineLimit(1)
                .accessibilityLabel(RelativeTime.full(date))
            Spacer(minLength: 0)
        }
    }
}

struct PostRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openRoute) private var openRoute
    let item: FeedItem

    var body: some View {
        let hidden = model.moderation.isContentHidden(item) == true
        VStack(alignment: .leading, spacing: 6) {
            if let by = item.repostedBy {
                RepostHeader(author: by, site: item.key.site).padding(.leading, Theme.Metrics.avatar + 12)
            }
            HStack(alignment: .top, spacing: 12) {
                AvatarView(url: item.author.avatarURL, name: item.author.displayName)
                    .onTapGesture { openRoute(.profile(item.key.site, item.author.username)) }
                    .accessibilityAddTraits(.isButton)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        AuthorLine(author: item.author, site: item.key.site, date: item.publishedAt)
                        CardModerationMenuButton(item: item)
                    }
                    ModerationStatusBadges(item: item)
                    if item.isReply {
                        Text(L10n.t("post.isReply")).font(.system(size: 13)).foregroundStyle(Theme.muted)
                    }
                    if !item.text.isEmpty {
                        RichText(item.text, site: item.key.site)
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.body)
                            .lineLimit(12)
                            .fixedSize(horizontal: false, vertical: true)
                            .opacity(hidden ? 0.65 : 1)
                    }
                    PostAttachments(item: item)
                        .opacity(hidden ? 0.65 : 1)
                    CountersRow(item: item).padding(.top, 6)
                }
            }
        }
        .padding(.horizontal, Theme.Metrics.rowPadding)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}

struct ArticleRow: View {
    @Environment(AppModel.self) private var model
    let item: FeedItem

    var body: some View {
        let hidden = model.moderation.isContentHidden(item) == true
        VStack(alignment: .leading, spacing: 10) {
            if let by = item.repostedBy { RepostHeader(author: by, site: item.key.site) }
            HStack(spacing: 8) {
                AvatarView(url: item.author.avatarURL, name: item.author.displayName, size: 24)
                AuthorLine(author: item.author, site: item.key.site, date: item.publishedAt)
                CardModerationMenuButton(item: item)
            }
            ModerationStatusBadges(item: item)
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    if let title = item.title {
                        Text(title).font(.system(size: 18, weight: .bold)).tracking(-0.2).foregroundStyle(Theme.fg).lineLimit(3)
                    }
                    if !item.text.isEmpty {
                        Text(item.text).font(.system(size: 14)).foregroundStyle(Theme.muted).lineLimit(3)
                    }
                }
                Spacer(minLength: 0)
                if let cover = item.coverURL {
                    RemoteImage(url: cover, points: 88)
                    .frame(width: 88, height: 88)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
            .opacity(hidden ? 0.65 : 1)
            HStack(spacing: 6) {
                if let minutes = item.readMinutes {
                    Text(L10n.f("article.minutes", minutes))
                }
                CountersRow(item: item)
            }
            .font(.system(size: 13))
            .foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, Theme.Metrics.rowPadding)
        .padding(.vertical, 14)
        .contentShape(Rectangle())
    }
}

/// Replies, like, repost and bookmark of a post. Like / repost / bookmark are buttons where the post's site
/// offers them (Teswirler: like, bookmark; Makalam: like, repost); signed out, a tap asks to sign in there.
struct CountersRow: View {
    @Environment(AppModel.self) private var model
    let item: FeedItem

    var body: some View {
        let actions = model.postActions
        let state = actions.state(item)
        let caps = actions.caps(item.key.site)
        HStack(spacing: 22) {
            if let replies = item.replyCount {
                Label("\(replies)", systemImage: "bubble.right").accessibilityLabel(L10n.f("a11y.replies", replies))
            }
            if caps?.likes == true {
                Button { Task { await actions.toggleLike(item) } } label: {
                    Label("\(max(0, state.likeCount ?? 0))", systemImage: state.liked == true ? "heart.fill" : "heart")
                        .foregroundStyle(state.liked == true ? Theme.danger : Theme.muted)
                }
                .accessibilityLabel(L10n.t(state.liked == true ? "action.unlike" : "action.like"))
                .accessibilityValue(L10n.f("a11y.likes", state.likeCount ?? 0))
            } else if let likes = state.likeCount {
                Label("\(likes)", systemImage: "heart").accessibilityLabel(L10n.f("a11y.likes", likes))
            }
            if caps?.reposts == true {
                Button { Task { await actions.toggleRepost(item) } } label: {
                    Label("\(max(0, state.repostCount ?? 0))", systemImage: "arrow.2.squarepath")
                        .foregroundStyle(state.reposted == true ? Theme.ok : Theme.muted)
                }
                .accessibilityLabel(L10n.t(state.reposted == true ? "action.unrepost" : "action.repost"))
            }
            Spacer(minLength: 0)
            if caps?.bookmarks == true {
                Button { Task { await actions.toggleSaved(item) } } label: {
                    Image(systemName: state.saved == true ? "bookmark.fill" : "bookmark")
                        .foregroundStyle(state.saved == true ? Theme.accent : Theme.muted)
                }
                .accessibilityLabel(L10n.t(state.saved == true ? "action.unsave" : "action.save"))
            }
        }
        .buttonStyle(.borderless)
        .labelStyle(CompactLabelStyle())
        .font(.system(size: 13))
        .foregroundStyle(Theme.muted)
    }
}

struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) { configuration.icon; configuration.title }
    }
}

/// Plain post text with tappable links, @mentions and #tags highlighted like on makalam.com.
struct RichText: View {
    let text: String
    let site: Site?
    /// Text drawn on the accent colour (own chat bubbles): links and mentions use the bubble's text colour,
    /// underlined, instead of the accent colour that would vanish there.
    var onAccent = false
    init(_ text: String, site: Site? = nil, onAccent: Bool = false) {
        self.text = text; self.site = site; self.onAccent = onAccent
    }

    var body: some View { Text(Self.attributed(text, site: site, onAccent: onAccent)) }

    static func attributed(_ text: String, site: Site? = nil, onAccent: Bool = false) -> AttributedString {
        var out = AttributedString(text)
        let ns = text as NSString
        var linkRanges: [NSRange] = []
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            for match in detector.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                guard let url = match.url, let range = Range(match.range, in: out) else { continue }
                linkRanges.append(match.range)
                out[range].link = url
                out[range].foregroundColor = onAccent ? Theme.onAccent : Theme.accent
                out[range].underlineStyle = .single
            }
        }
        if let regex = try? NSRegularExpression(pattern: #"(?<![\w@/.])[@#][\p{L}\p{N}_.]+"#) {
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                // A @name inside a link (makalam.com/@name) stays part of that link.
                guard !linkRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }),
                      let range = Range(match.range, in: out) else { continue }
                let token = ns.substring(with: match.range)
                let mention = token.hasPrefix("@")
                out[range].foregroundColor = onAccent ? Theme.onAccent : (mention ? Theme.mention : Theme.accent)
                if onAccent { out[range].inlinePresentationIntent = .stronglyEmphasized }
                if mention, let site,
                   let link = AppLink.profile(site, String(token.dropFirst()).trimmingCharacters(in: CharacterSet(charactersIn: "."))) {
                    out[range].link = link
                } else if !mention, token.count > 1, let link = AppLink.tag(Hashtag.slug(token)) {
                    out[range].link = link
                }
            }
        }
        return out
    }
}
