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
                    ToolbarItem(placement: .topBarTrailing) { AccountsToolbarButton() }
                }
                .toolbarBackground(Theme.bg, for: .navigationBar)
                .navigationDestination(for: Route.self) { route in
                    RouteView(route: route)
                }
        }
    }
}

struct RouteView: View {
    let route: Route
    var body: some View {
        switch route {
        case .post(let item): PostDetailView(item: item)
        case .article(let item): ArticleReaderView(item: item)
        case .conversation(let conversation): ChatView(conversation: conversation)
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
                            Button {
                                open(item.kind == .article ? .article(item) : .post(item))
                            } label: {
                                VStack(spacing: 0) {
                                    if item.kind == .article { ArticleRow(item: item) } else { PostRow(item: item) }
                                    Hairline()
                                }
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                // Canonical public web link of the source site.
                                ShareLink(item: item.webURL) { Label(L10n.t("action.share"), systemImage: "square.and.arrow.up") }
                            }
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
    let author: Author
    let site: Site
    let date: Date

    var body: some View {
        HStack(spacing: 6) {
            Text(author.displayName).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.fg).lineLimit(1)
            SourceBadge(site: site)
            Text(RelativeTime.short(date)).font(.system(size: 14)).foregroundStyle(Theme.muted).lineLimit(1)
                .accessibilityLabel(RelativeTime.full(date))
            Spacer(minLength: 0)
        }
    }
}

struct PostRow: View {
    let item: FeedItem

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AvatarView(url: item.author.avatarURL, name: item.author.displayName)
            VStack(alignment: .leading, spacing: 4) {
                AuthorLine(author: item.author, site: item.key.site, date: item.publishedAt)
                if item.isReply {
                    Text(L10n.t("post.isReply")).font(.system(size: 13)).foregroundStyle(Theme.muted)
                }
                if !item.text.isEmpty {
                    RichText(item.text)
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.body)
                        .lineLimit(12)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !item.images.isEmpty { ImageGrid(images: item.images).padding(.top, 6) }
                CountersRow(item: item).padding(.top, 6)
            }
        }
        .padding(.horizontal, Theme.Metrics.rowPadding)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}

struct ArticleRow: View {
    let item: FeedItem

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                AvatarView(url: item.author.avatarURL, name: item.author.displayName, size: 24)
                AuthorLine(author: item.author, site: item.key.site, date: item.publishedAt)
            }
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

struct CountersRow: View {
    let item: FeedItem

    var body: some View {
        HStack(spacing: 20) {
            if let replies = item.replyCount {
                Label("\(replies)", systemImage: "bubble.right").accessibilityLabel(L10n.f("a11y.replies", replies))
            }
            if let likes = item.likeCount {
                Label("\(likes)", systemImage: "heart").accessibilityLabel(L10n.f("a11y.likes", likes))
            }
            Spacer(minLength: 0)
        }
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

/// Up to four images in a fixed-height grid (plain stacks, not a lazy grid nested in a lazy list:
/// every row has its final height before the image bytes arrive).
struct ImageGrid: View {
    let images: [MediaImage]

    var body: some View {
        let shown = Array(images.prefix(4))
        let height: CGFloat = shown.count == 1 ? 220 : (shown.count == 2 ? 160 : 130)
        Group {
            switch shown.count {
            case 1:
                tile(shown[0], height: height)
            case 2:
                HStack(spacing: 4) { tile(shown[0], height: height); tile(shown[1], height: height) }
            case 3:
                HStack(spacing: 4) {
                    tile(shown[0], height: height * 2 + 4)
                    VStack(spacing: 4) { tile(shown[1], height: height); tile(shown[2], height: height) }
                }
            default:
                VStack(spacing: 4) {
                    HStack(spacing: 4) { tile(shown[0], height: height); tile(shown[1], height: height) }
                    HStack(spacing: 4) { tile(shown[2], height: height); tile(shown[3], height: height) }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.Metrics.radius))
        .overlay(RoundedRectangle(cornerRadius: Theme.Metrics.radius).stroke(Theme.border, lineWidth: 1))
    }

    private func tile(_ image: MediaImage, height: CGFloat) -> some View {
        RemoteImage(url: image.url, points: images.count == 1 ? 400 : 220)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .accessibilityLabel(image.alt ?? L10n.t("a11y.image"))
    }
}

/// Plain post text with tappable links, @mentions and #tags highlighted like on makalam.com.
struct RichText: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View { Text(Self.attributed(text)) }

    static func attributed(_ text: String) -> AttributedString {
        var out = AttributedString(text)
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            let ns = text as NSString
            for match in detector.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                guard let url = match.url, let range = Range(match.range, in: out) else { continue }
                out[range].link = url
                out[range].foregroundColor = Theme.accent
            }
        }
        if let regex = try? NSRegularExpression(pattern: "(?<![\\w@])[@#][\\p{L}\\p{N}_.]+") {
            let ns = text as NSString
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                guard let range = Range(match.range, in: out) else { continue }
                out[range].foregroundColor = ns.substring(with: match.range).hasPrefix("@") ? Theme.mention : Theme.accent
            }
        }
        return out
    }
}
