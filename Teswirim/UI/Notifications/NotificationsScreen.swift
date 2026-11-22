import SwiftUI

/// Notifications of both sites in one list: who did what, on which site, unread first in colour.
/// Tapping opens the post, article, profile or chat it is about, inside the app.
struct NotificationsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openRoute) private var openRoute
    @Environment(\.openURL) private var openURL

    var body: some View {
        let store = model.notificationList
        @Bindable var bindable = store
        let items = store.list
        VStack(spacing: 0) {
            FilterBar(filter: $bindable.filter)
            Hairline()
            List {
                ForEach(store.filter.sites, id: \.self) { site in
                    sourceStatus(site, store.states[site] ?? .idle)
                        .feedRow()
                }
                if store.isFirstLoading && items.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).padding(28)
                        .feedRow()
                }
                ForEach(items, id: \.key) { notification in
                    NotificationRow(notification: notification)
                        .contentShape(Rectangle())
                        .onTapGesture { open(notification) }
                        .accessibilityAddTraits(.isButton)
                        .feedRow()
                }
                ForEach(store.filter.sites.filter { store.hasMore($0) }, id: \.self) { site in
                    Button(L10n.f("notifications.more", site.displayName)) { Task { await store.loadMore(site) } }
                        .buttonStyle(PillButtonStyle(kind: .secondary))
                        .frame(maxWidth: .infinity)
                        .padding(14)
                        .feedRow()
                }
                if items.isEmpty && store.filter.sites.allSatisfy({ store.states[$0] == .loaded }) {
                    EmptyStateView(systemImage: "bell", title: L10n.t("notifications.empty"))
                        .frame(maxWidth: .infinity)
                        .feedRow()
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
            .refreshable { await store.reload() }
        }
        .background(Theme.bg)
        .navigationTitle(L10n.t("notifications.title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(L10n.t("notifications.readAll")) { Task { await store.markAllRead() } }
                    .disabled(!items.contains { !$0.isRead })
            }
        }
        .task { await store.reload() }
    }

    @ViewBuilder
    private func sourceStatus(_ site: Site, _ state: NotificationsStore.SourceState) -> some View {
        switch state {
        case .signedOut:
            HStack(spacing: 8) {
                SourceBadge(site: site)
                Text(L10n.f("notifications.signedOut", site.displayName)).font(.system(size: 13)).foregroundStyle(Theme.muted)
                Spacer()
                Button(L10n.f("login.button.site", site.displayName)) { model.loginSite = site }
                    .font(.system(size: 13, weight: .semibold))
                    .buttonStyle(.borderless)
            }
            .padding(.horizontal, Theme.Metrics.rowPadding).padding(.vertical, 10)
        case .failed(let message):
            SourceErrorBanner(site: site, message: message) { Task { await model.notificationList.reload(site) } }
        case .idle, .loading, .loaded:
            EmptyView() // loading is shown once for the whole list
        }
    }

    private func open(_ notification: SiteNotification) {
        model.notificationList.markRead(notification)
        if notification.isMessage {
            model.open(.chats(notification.site))
        } else if let url = notification.webURL {
            openURL(url) // site links open natively (post, article, profile), others in the in-app browser
        } else if let username = notification.actorUsername {
            openRoute(.profile(notification.site, username))
        }
    }
}

private struct NotificationRow: View {
    @Environment(\.openRoute) private var openRoute
    let notification: SiteNotification

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                ZStack(alignment: .bottomTrailing) {
                    if notification.actorUsername != nil {
                        AvatarView(url: notification.actorAvatarURL, name: notification.actor ?? "?", size: 40)
                    } else {
                        Image(systemName: icon).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.accent)
                            .frame(width: 40, height: 40).background(Theme.surface, in: Circle())
                    }
                    Image(systemName: icon).font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.onAccent)
                        .frame(width: 18, height: 18).background(tint, in: Circle())
                        .overlay(Circle().stroke(Theme.bg, lineWidth: 2))
                        .offset(x: 3, y: 3)
                }
                .onTapGesture {
                    if let username = notification.actorUsername { openRoute(.profile(notification.site, username)) }
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        SourceBadge(site: notification.site)
                        if let date = notification.createdAt {
                            Text(RelativeTime.short(date)).font(.system(size: 13)).foregroundStyle(Theme.muted)
                        }
                        Spacer(minLength: 0)
                        if !notification.isRead {
                            Circle().fill(Theme.accent).frame(width: 8, height: 8)
                                .accessibilityLabel(L10n.t("notifications.unread"))
                        }
                    }
                    headline.font(.system(size: 15)).foregroundStyle(Theme.fg).fixedSize(horizontal: false, vertical: true)
                    if let text = notification.text?.split(whereSeparator: \.isWhitespace).joined(separator: " "), !text.isEmpty {
                        Text(text).font(.system(size: 14)).foregroundStyle(Theme.muted).lineLimit(3)
                    }
                }
            }
            .padding(.horizontal, Theme.Metrics.rowPadding)
            .padding(.vertical, 12)
            .background(notification.isRead ? Theme.bg : Theme.accent.opacity(0.06))
            Hairline()
        }
    }

    /// "**Aman** we ýene 2 adam · Täze halanma"
    private var headline: Text {
        let label = Text(L10n.t(notification.category.labelKey))
        guard let actor = notification.actor, !actor.isEmpty else { return label.fontWeight(.semibold) }
        let who = notification.actorCount > 1 ? L10n.f("notif.actorAndOthers", actor, notification.actorCount - 1) : actor
        return Text(who).fontWeight(.semibold) + Text(" · ") + label
    }

    private var icon: String {
        switch notification.category {
        case .like: return "heart.fill"
        case .reply: return "bubble.left.fill"
        case .follow: return "person.fill.badge.plus"
        case .mention: return "at"
        case .repost: return "arrow.2.squarepath"
        case .quote: return "quote.bubble.fill"
        case .message: return "envelope.fill"
        case .newPost: return "text.bubble.fill"
        case .newArticle: return "doc.richtext.fill"
        case .poll: return "chart.bar.fill"
        case .announcement: return "megaphone.fill"
        case .payment: return "creditcard.fill"
        case .other: return "bell.fill"
        }
    }

    private var tint: Color {
        switch notification.category {
        case .like: return Theme.danger
        case .follow: return Theme.ok
        default: return Theme.accent
        }
    }
}

/// Bell in the feed toolbars, with the number of unread notifications of both sites.
struct NotificationsBell: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openRoute) private var openRoute

    var body: some View {
        let unread = max(model.notificationList.unreadCount, model.notifications.unread.values.reduce(0, +))
        Button { openRoute(.notifications) } label: {
            Image(systemName: unread > 0 ? "bell.badge" : "bell")
                .overlay(alignment: .topTrailing) {
                    if unread > 0 {
                        Text(unread > 99 ? "99+" : "\(unread)")
                            .font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(Theme.danger, in: Capsule())
                            .offset(x: 10, y: -8)
                    }
                }
        }
        .accessibilityLabel(L10n.t("notifications.title"))
        .accessibilityValue(unread > 0 ? L10n.f("notifications.unreadCount", unread) : "")
    }
}
