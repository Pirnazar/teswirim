import SwiftUI

/// Shared screen for "Pikirler" (short posts) and "Makalalar" (articles).
/// Navigation path and scroll anchor live in the tab's `TabRouter`, so switching tabs keeps both.
struct FeedScreen: View {
    @Environment(AppModel.self) private var model
    let store: FeedStore
    let tab: AppTab

    var body: some View {
        @Bindable var router = model.router(tab)
        NavigationStack(path: $router.path) {
            FeedList(store: store, anchor: $router.scrollAnchor)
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

struct FeedList: View {
    @Environment(AppModel.self) private var model
    let store: FeedStore
    @Binding var anchor: ItemKey?

    var body: some View {
        @Bindable var store = store
        ScrollView {
            LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    ForEach(store.failed, id: \.self) { site in
                        SourceErrorBanner(site: site, message: store.failureMessage(site)) {
                            Task { await store.retry(site) }
                        }
                    }
                    ForEach(store.visible) { item in
                        NavigationLink(value: item.kind == .article ? Route.article(item) : Route.post(item)) {
                            Group {
                                if item.kind == .article { ArticleRow(item: item) } else { PostRow(item: item) }
                            }
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            // Canonical public web link of the source site.
                            ShareLink(item: item.webURL) { Label(L10n.t("action.share"), systemImage: "square.and.arrow.up") }
                        }
                        .id(item.key)
                        .onAppear {
                            if item.key == store.visible.last?.key { Task { await store.loadMore() } }
                        }
                        Hairline()
                    }
                    footer
                } header: {
                    FilterBar(filter: $store.filter)
                    Hairline()
                }
            }
            .scrollTargetLayout()
        }
        .scrollPosition(id: $anchor, anchor: .top)
        .background(Theme.bg)
        .refreshable { await store.refresh() }
        .task { await store.start() }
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
                    AsyncImage(url: cover) { phase in
                        if let image = phase.image { image.resizable().scaledToFill() } else { Theme.surface }
                    }
                    .frame(width: 88, height: 88)
                    .background(Theme.surface)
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

struct ImageGrid: View {
    let images: [MediaImage]

    var body: some View {
        let shown = Array(images.prefix(4))
        let columns = shown.count == 1 ? 1 : 2
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: columns), spacing: 4) {
            ForEach(shown, id: \.url) { image in
                AsyncImage(url: image.url) { phase in
                    if let img = phase.image { img.resizable().scaledToFill() } else { Theme.surface }
                }
                .frame(height: shown.count == 1 ? 220 : 130)
                .frame(maxWidth: .infinity)
                .clipped()
                .accessibilityLabel(image.alt ?? L10n.t("a11y.image"))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.Metrics.radius))
        .overlay(RoundedRectangle(cornerRadius: Theme.Metrics.radius).stroke(Theme.border, lineWidth: 1))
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
