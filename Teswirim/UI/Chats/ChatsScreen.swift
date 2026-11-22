import SwiftUI

struct ChatsScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var router = model.router(.hatlar)
        NavigationStack(path: $router.path) {
            ConversationList()
                .navigationTitle(L10n.t("tab.hatlar"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) { ScreenTitle(text: L10n.t("tab.hatlar")) }
                    ToolbarItem(placement: .topBarTrailing) { AccountsToolbarButton() }
                }
                .navigationDestination(for: Route.self) { RouteView(route: $0) }
        }
        .routing(browse: { model.browser = BrowserLink(url: $0) }) { route in router.path.append(route) }
    }
}

struct ConversationList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.chats
        @Bindable var bindable = store
        ScrollView {
            LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    ForEach(store.filter.sites, id: \.self) { site in
                        sourceStatus(site, store.states[site] ?? .idle)
                    }
                    ForEach(store.list) { conversation in
                        NavigationLink(value: Route.conversation(conversation)) {
                            ConversationRow(conversation: conversation)
                        }
                        .buttonStyle(.plain)
                        Hairline()
                    }
                    ForEach(store.filter.sites.filter { store.hasMore($0) }, id: \.self) { site in
                        Button(L10n.f("chats.more", site.displayName)) { Task { await store.loadMore(site) } }
                            .buttonStyle(PillButtonStyle(kind: .secondary)).padding(12)
                    }
                    if store.list.isEmpty && store.filter.sites.allSatisfy({ store.states[$0] == .loaded }) {
                        EmptyStateView(systemImage: "envelope", title: L10n.t("chats.empty"))
                    }
                } header: {
                    FilterBar(filter: $bindable.filter)
                    Hairline()
                }
            }
        }
        .background(Theme.bg)
        .refreshable { await store.loadAll() }
        .task { await store.loadAll() }
    }

    @ViewBuilder
    private func sourceStatus(_ site: Site, _ state: ChatsStore.SourceState) -> some View {
        switch state {
        case .signedOut:
            statusCard(site: site, text: L10n.f("chats.signedOut", site.displayName)) {
                Button(L10n.f("login.button.site", site.displayName)) { model.loginSite = site }
                    .buttonStyle(PillButtonStyle(kind: .primary))
            }
        case .unavailable(let key):
            statusCard(site: site, text: L10n.t(key)) { EmptyView() }
        case .failed(let message):
            SourceErrorBanner(site: site, message: message) { Task { await model.chats.reload(site, signedIn: nil) } }
        case .loading:
            HStack(spacing: 8) { ProgressView(); Text(site.displayName).foregroundStyle(Theme.muted) }
                .font(.system(size: 13)).padding(10)
        case .idle, .loaded:
            EmptyView()
        }
    }

    private func statusCard<Action: View>(site: Site, text: String, @ViewBuilder action: () -> Action) -> some View {
        HStack(spacing: 10) {
            SourceBadge(site: site)
            Text(text).font(.system(size: 13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            action()
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Metrics.radius))
        .padding(.horizontal, Theme.Metrics.rowPadding)
        .padding(.vertical, 6)
    }
}

struct ConversationRow: View {
    let conversation: Conversation

    private var unread: Bool { (conversation.unreadCount ?? 0) > 0 || conversation.hasUnread == true }

    var body: some View {
        HStack(spacing: 12) {
            AvatarView(url: conversation.peer?.avatarURL, name: conversation.title, size: 48)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(conversation.title).font(.system(size: 15, weight: unread ? .bold : .semibold))
                        .foregroundStyle(Theme.fg).lineLimit(1)
                    SourceBadge(site: conversation.key.site)
                    Spacer(minLength: 0)
                    if let date = conversation.lastMessageAt {
                        Text(RelativeTime.short(date)).font(.system(size: 13)).foregroundStyle(unread ? Theme.accent : Theme.muted)
                    }
                }
                HStack(spacing: 6) {
                    if conversation.isRequest {
                        Text(L10n.t("chats.request")).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.warn)
                    }
                    Text(preview).font(.system(size: 14)).foregroundStyle(unread ? Theme.fg : Theme.muted).lineLimit(1)
                    Spacer(minLength: 0)
                    if let count = conversation.unreadCount, count > 0 {
                        Text("\(count)").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.onAccent)
                            .padding(.horizontal, 7).frame(minHeight: 20).background(Theme.accent, in: Capsule())
                    } else if conversation.hasUnread == true {
                        Circle().fill(Theme.accent).frame(width: 9, height: 9)
                    }
                }
            }
        }
        .padding(.horizontal, Theme.Metrics.rowPadding)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(unread ? L10n.t("a11y.unread") : "")
    }

    private var preview: String {
        guard let text = conversation.lastMessageText else { return "" }
        return conversation.lastMessageIsMine == true ? L10n.f("chats.you", text) : text
    }
}
