import SwiftUI

/// Horizontal strip of currently online Teswirler users (shown on Search explore screen).
struct OnlineUsersStrip: View {
    @Environment(\.openRoute) private var openRoute
    let users: [Author]

    var body: some View {
        if !users.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Theme.ok)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    Text(L10n.t("explore.online"))
                        .font(Theme.Fonts.footnoteSemibold)
                        .foregroundStyle(Theme.muted)
                    Text("\(users.count)")
                        .font(Theme.Fonts.captionSemibold)
                        .foregroundStyle(Theme.ok)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.okSoft, in: Capsule())
                }
                .padding(.horizontal, Theme.Metrics.rowPadding)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(users, id: \.username) { user in
                            Button {
                                openRoute(.profile(.teswirler, user.username))
                            } label: {
                                VStack(spacing: 5) {
                                    ZStack(alignment: .bottomTrailing) {
                                        AvatarView(url: user.avatarURL, name: user.displayName, size: 48)
                                        Circle()
                                            .fill(Theme.ok)
                                            .frame(width: 12, height: 12)
                                            .overlay(Circle().stroke(Theme.bg, lineWidth: 2))
                                    }
                                    Text(user.displayName)
                                        .font(Theme.Fonts.caption)
                                        .foregroundStyle(Theme.fg)
                                        .lineLimit(1)
                                        .frame(width: 64)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(user.displayName), \(L10n.t("explore.online"))")
                        }
                    }
                    .padding(.horizontal, Theme.Metrics.rowPadding)
                }
            }
            .padding(.vertical, 12)
        }
    }
}

/// Editorial grid of Teswirler topics (`Mowzuklar`) shown on Search explore screen.
struct TopicsSection: View {
    @Environment(\.openRoute) private var openRoute
    let topics: [Topic]

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 10)]

    var body: some View {
        if !topics.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text(L10n.t("topics.title"))
                        .font(Theme.Fonts.headline)
                        .foregroundStyle(Theme.fg)
                    SourceBadge(site: .teswirler)
                }
                .padding(.horizontal, Theme.Metrics.rowPadding)

                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(topics) { topic in
                        Button {
                            Haptics.selection()
                            openRoute(.topic(topic))
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(topic.name)
                                    .font(Theme.Fonts.subheadlineSemibold)
                                    .foregroundStyle(Theme.fg)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                if let articles = topic.articlesCount, articles > 0 {
                                    Text(L10n.f("topics.articlesCount", articles))
                                        .font(Theme.Fonts.caption)
                                        .foregroundStyle(Theme.muted)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: Theme.Metrics.minTouch, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Metrics.radius))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, Theme.Metrics.rowPadding)
            }
            .padding(.vertical, 12)
        }
    }
}

/// Articles and posts under a Teswirler topic (`Mowzuk`), with optional follow toggle.
struct TopicScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openRoute) private var openRoute
    let topic: Topic

    @State private var kind: ContentKind = .article
    @State private var items: [FeedItem] = []
    @State private var cursor: String?
    @State private var loading = false
    @State private var error: String?
    @State private var following: Bool
    @State private var togglingFollow = false

    init(topic: Topic) {
        self.topic = topic
        _following = State(initialValue: topic.isFollowedByMe ?? false)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    SourceBadge(site: .teswirler)
                    if let followers = topic.followersCount {
                        Text("\(followers) \(L10n.t("profile.followers").lowercased())")
                            .font(Theme.Fonts.footnote)
                            .foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    if model.account(.teswirler) != nil {
                        Button(L10n.t(following ? "profile.following" : "profile.follow")) {
                            Task { await toggleFollow() }
                        }
                        .buttonStyle(PillButtonStyle(kind: following ? .secondary : .primary, compact: true))
                        .disabled(togglingFollow)
                    }
                }
                if let desc = topic.description, !desc.isEmpty {
                    Text(desc)
                        .font(Theme.Fonts.subheadline)
                        .foregroundStyle(Theme.muted)
                }
                Picker(L10n.t("topics.title"), selection: $kind) {
                    Text(L10n.t("tab.makalalar")).tag(ContentKind.article)
                    Text(L10n.t("tab.pikirler")).tag(ContentKind.pikir)
                }
                .pickerStyle(.segmented)
            }
            .padding(.horizontal, Theme.Metrics.rowPadding)
            .padding(.vertical, 10)

            Hairline()

            List {
                if let error {
                    SourceErrorBanner(site: .teswirler, message: error) { Task { await load(reset: true) } }
                        .feedRow()
                }
                ForEach(items.filter { !model.postActions.isRemoved($0) }) { item in
                    FeedRow(item: item) { openRoute(Route.open(item)) }
                        .feedRow()
                }
                if loading && items.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).padding(28).feedRow()
                } else if let cursor, !cursor.isEmpty {
                    Button(L10n.t("feed.more")) { Task { await load(reset: false) } }
                        .buttonStyle(PillButtonStyle(kind: .secondary))
                        .frame(maxWidth: .infinity)
                        .padding(12)
                        .feedRow()
                } else if items.isEmpty && error == nil {
                    EmptyStateView(systemImage: "book.pages", title: L10n.t("tag.empty"))
                        .frame(maxWidth: .infinity)
                        .feedRow()
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
            .refreshable { await load(reset: true) }
        }
        .background(Theme.bg)
        .navigationTitle(topic.name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: kind) { await load(reset: true) }
    }

    private func load(reset: Bool) async {
        guard let client = model.clients[.teswirler], !loading else { return }
        if !reset && cursor == nil { return }
        loading = true
        defer { loading = false }
        do {
            let page = try await client.topicFeed(slug: topic.slug, kind: kind, cursor: reset ? nil : cursor)
            if reset {
                items = page.items
            } else {
                let known = Set(items.map(\.key))
                items += page.items.filter { !known.contains($0.key) }
            }
            cursor = page.nextCursor
            error = nil
        } catch {
            if reset { items = [] }
            self.error = APIError.from(error).userMessage
        }
    }

    private func toggleFollow() async {
        guard let client = model.clients[.teswirler], !togglingFollow else { return }
        togglingFollow = true
        defer { togglingFollow = false }
        let before = following
        following = !before
        Haptics.selection()
        do {
            following = try await client.setTopicFollow(slug: topic.slug, on: !before)
        } catch {
            following = before
            model.postActions.error = APIError.from(error).userMessage
        }
    }
}
