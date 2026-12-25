import SwiftUI

struct ChatsScreen: View {
    @Environment(AppModel.self) private var model
    @State private var showNewChat = false

    var body: some View {
        @Bindable var router = model.router(.hatlar)
        NavigationStack(path: $router.path) {
            ConversationList()
                .navigationTitle(L10n.t("tab.hatlar"))
                .navigationBarTitleDisplayMode(.large)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button {
                            Haptics.light()
                            showNewChat = true
                        } label: {
                            Image(systemName: "square.and.pencil")
                        }
                        .accessibilityLabel(L10n.t("chat.new"))
                        AccountsToolbarButton()
                    }
                }
                .navigationDestination(for: Route.self) { RouteView(route: $0) }
        }
        .routing(browse: { model.openBrowser($0) }) { route in router.path.append(route) }
        .sheet(isPresented: $showNewChat) {
            NewChatSheet { conversation in router.path.append(.conversation(conversation)) }
                .presentationDragIndicator(.visible)
        }
    }
}

/// Conversations of both sites in one filterable `List`.
struct ConversationList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openRoute) private var openRoute
    @State private var deleting: Conversation?
    @State private var deleteError: String?

    var body: some View {
        let store = model.chats
        @Bindable var bindable = store
        let conversations = store.list
        VStack(spacing: 0) {
            FilterBar(filter: $bindable.filter)
            Hairline()
            ScrollViewReader { proxy in
                List {
                    ForEach(store.filter.sites, id: \.self) { site in
                        sourceStatus(site, store.states[site] ?? .idle)
                            .feedRow()
                    }
                    if store.isFirstLoading && conversations.isEmpty {
                        ProgressView().frame(maxWidth: .infinity).padding(28)
                            .feedRow()
                    }
                    ForEach(conversations) { conversation in
                        let canDelete = model.clients[conversation.key.site]?.capabilities.deleteConversations == true
                        VStack(spacing: 0) {
                            ConversationRow(conversation: conversation)
                            Hairline()
                        }
                        .id(conversation.key)
                        .contentShape(Rectangle())
                        .onTapGesture { openRoute(.conversation(conversation)) }
                        .accessibilityAddTraits(.isButton)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if canDelete {
                                Button(role: .destructive) {
                                    deleting = conversation
                                } label: {
                                    Label(L10n.t("chat.delete"), systemImage: "trash")
                                }
                            }
                        }
                        .feedRow()
                    }
                    ForEach(store.filter.sites.filter { store.hasMore($0) }, id: \.self) { site in
                        Button(L10n.f("chats.more", site.displayName)) { Task { await store.loadMore(site) } }
                            .buttonStyle(PillButtonStyle(kind: .secondary))
                            .frame(maxWidth: .infinity)
                            .padding(12)
                            .feedRow()
                    }
                    if conversations.isEmpty && store.filter.sites.allSatisfy({ store.states[$0] == .loaded }) {
                        EmptyStateView(systemImage: "envelope", title: L10n.t("chats.empty"))
                            .frame(maxWidth: .infinity)
                            .feedRow()
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, 0)
                .refreshable { await store.loadAll() }
                .onChange(of: model.reselectCount(.hatlar)) { _, _ in
                    Haptics.light()
                    if let first = conversations.first?.key {
                        withAnimation(.easeOut(duration: 0.25)) {
                            proxy.scrollTo(first, anchor: .top)
                        }
                    }
                    Task { await store.loadAll() }
                }
            }
        }
        .background(Theme.bg)
        .task { await store.loadAll() }
        .confirmationDialog(L10n.t("chat.deleteConversationConfirm"),
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button(L10n.t("chat.delete"), role: .destructive) {
                if let target = deleting {
                    Task {
                        if let err = await store.delete(target) { deleteError = err }
                    }
                }
                deleting = nil
            }
            Button(L10n.t("action.cancel"), role: .cancel) { deleting = nil }
        }
        .alert(L10n.t("chat.actionFailed"),
               isPresented: Binding(get: { deleteError != nil }, set: { if !$0 { deleteError = nil } })) {
            Button("OK", role: .cancel) { deleteError = nil }
        } message: {
            Text(deleteError ?? "")
        }
    }

    @ViewBuilder
    private func sourceStatus(_ site: Site, _ state: ChatsStore.SourceState) -> some View {
        switch state {
        case .signedOut:
            statusCard(site: site, text: L10n.f("chats.signedOut", site.displayName)) {
                Button(L10n.f("login.button.site", site.displayName)) { model.loginSite = site }
                    .buttonStyle(PillButtonStyle(kind: .accent, compact: true))
            }
        case .unavailable(let key):
            statusCard(site: site, text: L10n.t(key)) { EmptyView() }
        case .failed(let message):
            SourceErrorBanner(site: site, message: message) { Task { await model.chats.reload(site, signedIn: nil) } }
        case .idle, .loading, .loaded:
            EmptyView()
        }
    }

    private func statusCard<Action: View>(site: Site, text: String, @ViewBuilder action: () -> Action) -> some View {
        HStack(spacing: 10) {
            SourceBadge(site: site)
            Text(text)
                .font(Theme.Fonts.footnote)
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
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
        HStack(spacing: 11) {
            AvatarView(url: conversation.peer?.avatarURL, name: conversation.title, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(conversation.title)
                        .font(unread ? Theme.Fonts.headline : Theme.Fonts.subheadlineSemibold)
                        .foregroundStyle(Theme.fg)
                        .lineLimit(1)
                    SourceBadge(site: conversation.key.site)
                    if conversation.isRequest {
                        Text(L10n.t("chat.request.badge"))
                            .font(Theme.Fonts.caption2Semibold)
                            .foregroundStyle(Theme.warn)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.warn.opacity(0.14), in: Capsule())
                    }
                    Spacer(minLength: 0)
                    if let date = conversation.lastMessageAt {
                        Text(RelativeTime.short(date))
                            .font(Theme.Fonts.footnote)
                            .foregroundStyle(unread ? Theme.accent : Theme.muted)
                    }
                }
                HStack(spacing: 6) {
                    if conversation.isRequest {
                        Text(L10n.t("chats.request"))
                            .font(Theme.Fonts.captionSemibold)
                            .foregroundStyle(Theme.warn)
                    }
                    Text(preview)
                        .font(Theme.Fonts.subheadline)
                        .foregroundStyle(unread ? Theme.fg : Theme.muted)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if let count = conversation.unreadCount, count > 0 {
                        Text("\(count)")
                            .font(Theme.Fonts.captionSemibold)
                            .foregroundStyle(Theme.onAccent)
                            .padding(.horizontal, 7)
                            .frame(minWidth: 22, minHeight: 22)
                            .background(Theme.accent, in: Capsule())
                    } else if conversation.hasUnread == true {
                        Circle().fill(Theme.accent).frame(width: 9, height: 9)
                    }
                }
            }
        }
        .padding(.horizontal, Theme.Metrics.rowPadding)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(unread ? L10n.t("a11y.unread") : "")
    }

    private var preview: String {
        guard let text = conversation.lastMessageText else { return "" }
        return conversation.lastMessageIsMine == true ? L10n.f("chats.you", text) : text
    }
}
