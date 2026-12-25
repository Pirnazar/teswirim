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
            FeedList(store: store, tab: tab) { route in router.path.append(route) }
                .navigationTitle(tab == .pikirler ? L10n.t("tab.pikirler") : L10n.t("tab.makalalar"))
                .navigationBarTitleDisplayMode(.large)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { NotificationsBell() }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        ComposeToolbarButton()
                        AccountsToolbarButton()
                    }
                }
                .navigationDestination(for: Route.self) { route in
                    RouteView(route: route)
                }
        }
        .routing(browse: { model.openBrowser($0) }) { route in router.path.append(route) }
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
        case .topic(let topic): TopicScreen(topic: topic)
        case .saved: SavedScreen()
        }
    }
}

/// The feed list. Built on `List` (a collection view with real cell sizing) instead of a lazy stack, whose
/// estimated row heights were corrected while scrolling back up and made the list jump at the top.
struct FeedList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let store: FeedStore
    let tab: AppTab
    let open: (Route) -> Void

    var body: some View {
        @Bindable var store = store
        let items = store.visible
        let prefetch = Set(items.suffix(6).map(\.key))
        let showingSkeletons = items.isEmpty && (store.isLoading || (store.canLoadMore && store.failed.count < store.filter.sites.count))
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
                        if showingSkeletons {
                            ForEach(0..<5, id: \.self) { _ in
                                FeedSkeletonRow(isArticle: store.kind == .article)
                                    .feedRow()
                            }
                        } else {
                            ForEach(items) { item in
                                FeedRow(item: item) { open(Route.open(item)) }
                                    .id(item.key)
                                    .feedRow()
                                    .onAppear {
                                        if prefetch.contains(item.key) { Task { await store.loadMore() } }
                                    }
                            }
                            footer
                                .frame(maxWidth: .infinity)
                                .feedRow()
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .environment(\.defaultMinListRowHeight, 0)
                    .refreshable { await store.refresh() }

                    topNotice(proxy)
                }
                .onChange(of: model.reselectCount(tab)) { _, _ in
                    Haptics.light()
                    store.revealHeld()
                    if let first = store.visible.first?.key {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                            proxy.scrollTo(first, anchor: .top)
                        }
                    }
                    Task { await store.refresh() }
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
                Haptics.light()
                store.revealHeld()
                if let first = store.visible.first?.key {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                        proxy.scrollTo(first, anchor: .top)
                    }
                }
            } label: {
                Label(L10n.f("feed.heldPill", store.heldCount), systemImage: "arrow.up")
            }
            .buttonStyle(PillButtonStyle(kind: .accent, compact: true))
            .shadow(color: .black.opacity(0.16), radius: 10, y: 3)
            .padding(.top, 10)
            .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
        } else if store.showingSnapshot || (store.isRefreshing && !store.visible.isEmpty) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L10n.t("feed.updating")).font(Theme.Fonts.footnote)
            }
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Theme.border.opacity(0.4), lineWidth: 0.5))
            .padding(.top, 10)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private var footer: some View {
        if store.isLoading || (store.visible.isEmpty && store.canLoadMore && store.failed.count < store.filter.sites.count) {
            ProgressView().padding(24).frame(maxWidth: .infinity)
        } else if store.visible.isEmpty {
            EmptyStateView(systemImage: store.kind == .article ? "book.pages" : "bubble.left.and.text.bubble.right",
                           title: L10n.t(store.failed.isEmpty ? "feed.empty" : "feed.unavailable"))
        } else if store.canLoadMore {
            Button(L10n.t("feed.more")) { Task { await store.loadMore() } }
                .buttonStyle(PillButtonStyle(kind: .secondary))
                .padding(20)
        } else {
            Text(L10n.t("feed.end"))
                .font(Theme.Fonts.footnote)
                .foregroundStyle(Theme.muted)
                .padding(24)
        }
    }
}

/// One feed row. Supports quick bookmark swipe action when the site offers bookmarks.
struct FeedRow: View {
    @Environment(AppModel.self) private var model
    let item: FeedItem
    let open: () -> Void

    var body: some View {
        let actions = model.postActions
        let shown = actions.current(item)
        let canBookmark = actions.caps(shown.key.site)?.bookmarks == true
        let isSaved = actions.state(shown).saved == true
        if !actions.isRemoved(item) {
            row(shown)
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    if canBookmark {
                        Button {
                            Haptics.light()
                            Task { await actions.toggleSaved(shown) }
                        } label: {
                            Label(L10n.t(isSaved ? "action.unsave" : "action.save"),
                                  systemImage: isSaved ? "bookmark.slash.fill" : "bookmark.fill")
                        }
                        .tint(Theme.accent)
                    }
                }
                .contextMenu {
                    ShareLink(item: shown.webURL) { Label(L10n.t("action.share"), systemImage: "square.and.arrow.up") }
                    PostMenuItems(item: shown)
                }
        }
    }

    private func row(_ shown: FeedItem) -> some View {
        VStack(spacing: 0) {
            if shown.kind == .article {
                ArticleRow(item: shown)
                Hairline().padding(.leading, Theme.Metrics.rowPadding)
            } else {
                PostRow(item: shown)
                Hairline().padding(.leading, Theme.Metrics.rowPadding + Theme.Metrics.avatar + 10)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .accessibilityAddTraits(.isButton)
        .task(id: item.key) {
            guard item.kind == .article else { return }
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            Task { await model.prefetchArticle(item) }
        }
    }
}

/// Quote, Edit, Delete, Report and Teswirler moderation actions for a post.
struct PostMenuItems: View {
    @Environment(AppModel.self) private var model
    let item: FeedItem

    var body: some View {
        let actions = model.postActions
        if actions.canQuote(item) {
            Button {
                if actions.isSignedIn(item.key.site) {
                    actions.quoting = item
                } else {
                    model.loginSite = item.key.site
                }
            } label: {
                Label(L10n.t("quote.action"), systemImage: "quote.opening")
            }
        }
        if actions.canEdit(item) {
            Button { actions.editing = item } label: { Label(L10n.t("post.edit"), systemImage: "pencil") }
        }
        if actions.canDelete(item) {
            Button(role: .destructive) { actions.confirmDelete = item } label: { Label(L10n.t("post.delete"), systemImage: "trash") }
        }
        if actions.canReport(item.key.site) && !actions.canDelete(item) {
            Button(role: .destructive) {
                actions.reporting = ReportRequest(
                    site: item.key.site,
                    targetType: item.kind == .article ? .blog : .teswir,
                    targetID: item.key.id,
                    label: item.title ?? (item.text.isEmpty ? "@\(item.author.username)" : item.text)
                )
            } label: {
                Label(L10n.t("report.action"), systemImage: "flag")
            }
        }
        ModerationContentMenuSection(item: item)
    }
}

extension View {
    /// Edge-to-edge list row: no default insets, no double system separator, semantic background.
    func feedRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Theme.bg)
    }
}

// MARK: - Rows

struct AuthorLine: View {
    @Environment(\.openRoute) private var openRoute
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let author: Author
    let site: Site
    let date: Date

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(author.displayName)
                        .font(Theme.Fonts.subheadlineSemibold)
                        .foregroundStyle(Theme.fg)
                        .onTapGesture { openRoute(.profile(site, author.username)) }
                    if author.isVerified == true { VerifiedBadge() }
                }
                HStack(spacing: 6) {
                    SourceBadge(site: site)
                    Text(RelativeTime.short(date))
                        .font(Theme.Fonts.footnote)
                        .foregroundStyle(Theme.muted)
                        .accessibilityLabel(RelativeTime.full(date))
                }
            }
        } else {
            HStack(spacing: 6) {
                Text(author.displayName)
                    .font(Theme.Fonts.subheadlineSemibold)
                    .foregroundStyle(Theme.fg)
                    .lineLimit(1)
                    .onTapGesture { openRoute(.profile(site, author.username)) }
                if author.isVerified == true { VerifiedBadge() }
                SourceBadge(site: site)
                Text("·")
                    .font(Theme.Fonts.footnote)
                    .foregroundStyle(Theme.muted.opacity(0.6))
                    .accessibilityHidden(true)
                Text(RelativeTime.short(date))
                    .font(Theme.Fonts.footnote)
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .accessibilityLabel(RelativeTime.full(date))
                Spacer(minLength: 0)
            }
        }
    }
}

struct PostRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openRoute) private var openRoute
    let item: FeedItem

    var body: some View {
        let hidden = model.moderation.isContentHidden(item) == true
        VStack(alignment: .leading, spacing: 4) {
            if let by = item.repostedBy {
                RepostHeader(author: by, site: item.key.site)
                    .padding(.leading, Theme.Metrics.avatar + 10)
            }
            HStack(alignment: .top, spacing: 10) {
                AvatarView(url: item.author.avatarURL, name: item.author.displayName)
                    .padding(.top, 1)
                    .onTapGesture { openRoute(.profile(item.key.site, item.author.username)) }
                    .accessibilityAddTraits(.isButton)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        AuthorLine(author: item.author, site: item.key.site, date: item.publishedAt)
                        CardModerationMenuButton(item: item)
                    }
                    ModerationStatusBadges(item: item)
                    if item.isReply {
                        Text(L10n.t("post.isReply"))
                            .font(Theme.Fonts.caption)
                            .foregroundStyle(Theme.muted)
                    }
                    if !item.text.isEmpty {
                        RichText(item.text, site: item.key.site)
                            .font(Theme.Fonts.feedBody)
                            .lineSpacing(1.5)
                            .foregroundStyle(Theme.body)
                            .lineLimit(6)
                            .fixedSize(horizontal: false, vertical: true)
                            .opacity(hidden ? 0.65 : 1)
                    }
                    PostAttachments(item: item, compact: true)
                        .opacity(hidden ? 0.65 : 1)
                    CountersRow(item: item, compact: true)
                }
            }
        }
        .padding(.horizontal, Theme.Metrics.rowPadding)
        .padding(.top, 10)
        .padding(.bottom, 4)
        .contentShape(Rectangle())
    }
}

/// Compact editorial card for long-form articles: New York serif title & excerpt, framed cover, reading-time pill.
struct ArticleRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openRoute) private var openRoute
    let item: FeedItem

    var body: some View {
        let hidden = model.moderation.isContentHidden(item) == true
        VStack(alignment: .leading, spacing: 6) {
            if let by = item.repostedBy { RepostHeader(author: by, site: item.key.site) }
            HStack(spacing: 6) {
                AvatarView(url: item.author.avatarURL, name: item.author.displayName, size: 20)
                    .onTapGesture { openRoute(.profile(item.key.site, item.author.username)) }
                    .accessibilityAddTraits(.isButton)
                AuthorLine(author: item.author, site: item.key.site, date: item.publishedAt)
                CardModerationMenuButton(item: item)
            }
            ModerationStatusBadges(item: item)
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    if let title = item.title {
                        Text(title)
                            .font(Theme.Fonts.articleTitle)
                            .foregroundStyle(Theme.fg)
                            .lineLimit(2)
                    }
                    if !item.text.isEmpty {
                        Text(item.text)
                            .font(Theme.Fonts.articleExcerpt)
                            .foregroundStyle(Theme.muted)
                            .lineSpacing(1.5)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
                if let cover = item.coverURL {
                    RemoteImage(url: cover, points: 74)
                        .frame(width: 74, height: 74)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border.opacity(0.45), lineWidth: 0.5))
                }
            }
            .opacity(hidden ? 0.65 : 1)
            HStack(spacing: 6) {
                if let minutes = item.readMinutes {
                    Text(L10n.f("article.minutes", minutes))
                        .font(Theme.Fonts.caption2Semibold)
                        .foregroundStyle(Theme.muted)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Theme.surface, in: Capsule())
                }
                CountersRow(item: item, compact: true)
            }
        }
        .padding(.horizontal, Theme.Metrics.rowPadding)
        .padding(.top, 11)
        .padding(.bottom, 5)
        .contentShape(Rectangle())
    }
}

/// Interactive post counters: compact in feed rows, spacious in detail views.
struct CountersRow: View {
    @Environment(AppModel.self) private var model
    let item: FeedItem
    var compact: Bool = false

    private var rowHeight: CGFloat { compact ? Theme.Metrics.compactActionHeight : Theme.Metrics.minTouch }

    var body: some View {
        let actions = model.postActions
        let state = actions.state(item)
        let caps = actions.caps(item.key.site)
        HStack(spacing: compact ? 4 : 6) {
            if let replies = item.replyCount {
                Label("\(replies)", systemImage: "bubble.right")
                    .frame(minWidth: 40, minHeight: rowHeight, alignment: .leading)
                    .accessibilityLabel(L10n.f("a11y.replies", replies))
            }
            if caps?.likes == true {
                Button {
                    Haptics.light()
                    Task { await actions.toggleLike(item) }
                } label: {
                    Label("\(max(0, state.likeCount ?? 0))", systemImage: state.liked == true ? "heart.fill" : "heart")
                        .symbolEffect(.bounce, value: state.liked == true)
                        .foregroundStyle(state.liked == true ? Theme.like : Theme.muted)
                        .frame(minWidth: 44, minHeight: rowHeight, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(L10n.t(state.liked == true ? "action.unlike" : "action.like"))
                .accessibilityValue(L10n.f("a11y.likes", state.likeCount ?? 0))
            } else if let likes = state.likeCount {
                Label("\(likes)", systemImage: "heart")
                    .frame(minWidth: 40, minHeight: rowHeight, alignment: .leading)
                    .accessibilityLabel(L10n.f("a11y.likes", likes))
            }
            if caps?.reposts == true && (item.kind == .pikir || item.key.site == .makalam) {
                if caps?.quotePosts == true && item.kind == .pikir {
                    Menu {
                        Button {
                            Haptics.light()
                            Task { await actions.toggleRepost(item) }
                        } label: {
                            Label(L10n.t(state.reposted == true ? "action.unrepost" : "action.repost"),
                                  systemImage: "arrow.2.squarepath")
                        }
                        Button {
                            Haptics.light()
                            if actions.isSignedIn(item.key.site) {
                                actions.quoting = item
                            } else {
                                model.loginSite = item.key.site
                            }
                        } label: {
                            Label(L10n.t("quote.action"), systemImage: "quote.opening")
                        }
                    } label: {
                        Label("\(max(0, state.repostCount ?? 0))", systemImage: "arrow.2.squarepath")
                            .symbolEffect(.bounce, value: state.reposted == true)
                            .foregroundStyle(state.reposted == true ? Theme.ok : Theme.muted)
                            .frame(minWidth: 44, minHeight: rowHeight, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(L10n.t(state.reposted == true ? "action.unrepost" : "action.repost"))
                } else {
                    Button {
                        Haptics.light()
                        Task { await actions.toggleRepost(item) }
                    } label: {
                        Label("\(max(0, state.repostCount ?? 0))", systemImage: "arrow.2.squarepath")
                            .symbolEffect(.bounce, value: state.reposted == true)
                            .foregroundStyle(state.reposted == true ? Theme.ok : Theme.muted)
                            .frame(minWidth: 44, minHeight: rowHeight, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(L10n.t(state.reposted == true ? "action.unrepost" : "action.repost"))
                }
            }
            Spacer(minLength: 0)
            if caps?.bookmarks == true {
                Button {
                    Haptics.light()
                    Task { await actions.toggleSaved(item) }
                } label: {
                    Image(systemName: state.saved == true ? "bookmark.fill" : "bookmark")
                        .symbolEffect(.bounce, value: state.saved == true)
                        .foregroundStyle(state.saved == true ? Theme.accent : Theme.muted)
                        .frame(minWidth: 40, minHeight: rowHeight, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(L10n.t(state.saved == true ? "action.unsave" : "action.save"))
            }
        }
        .buttonStyle(.borderless)
        .labelStyle(CompactLabelStyle())
        .font(compact ? Theme.Fonts.caption : Theme.Fonts.footnote)
        .foregroundStyle(Theme.muted)
    }
}

struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) { configuration.icon; configuration.title }
    }
}

/// Plain post text with tappable links, @mentions and #tags highlighted.
struct RichText: View {
    let text: String
    let site: Site?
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
