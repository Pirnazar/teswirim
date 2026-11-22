import SwiftUI

@main
struct TeswirimApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .tint(Theme.accent)
                .task {
                    model.notifications.onOpen = { [model] target in model.open(target) }
                    await model.restoreSessions()
                    await model.prewarm()
                }
                // While the app is open, check both accounts for new notifications every minute.
                .task(id: scenePhase == .active) {
                    guard scenePhase == .active else { return }
                    while !Task.isCancelled {
                        await model.notifications.check()
                        try? await Task.sleep(nanoseconds: UInt64(NotificationService.foregroundInterval * 1_000_000_000))
                    }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background {
                        model.saveForNextLaunch()
                        model.notifications.scheduleBackgroundCheck()
                    }
                }
        }
        // iOS grants these slots at its own discretion (README → "Уведомления").
        .backgroundTask(.appRefresh(NotificationService.refreshTaskID)) {
            await model.notifications.backgroundCheck()
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.selectedTab) {
            FeedScreen(store: model.pikirler, tab: .pikirler)
                .tabItem { Label(L10n.t("tab.pikirler"), systemImage: "text.bubble") }
                .tag(AppTab.pikirler)
            FeedScreen(store: model.makalalar, tab: .makalalar)
                .tabItem { Label(L10n.t("tab.makalalar"), systemImage: "doc.richtext") }
                .tag(AppTab.makalalar)
            ComposeScreen()
                .tabItem { Label(L10n.t("tab.yaz"), systemImage: "square.and.pencil") }
                .tag(AppTab.yaz)
            ChatsScreen()
                .tabItem { Label(L10n.t("tab.hatlar"), systemImage: "envelope") }
                .badge(model.chats.unreadTotal)
                .tag(AppTab.hatlar)
        }
        .sheet(item: $model.loginSite) { site in
            LoginView(site: site)
        }
        .sheet(isPresented: $model.showAccounts) {
            AccountsView()
        }
        .fullScreenCover(item: $model.viewer) { item in
            MediaViewer(media: item.media, start: item.index)
        }
        .sheet(item: $model.browser) { link in
            SafariView(url: link.url).ignoresSafeArea()
        }
    }
}

/// Toolbar button that opens the accounts sheet (both sites, sign in / sign out).
struct AccountsToolbarButton: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Button {
            model.showAccounts = true
        } label: {
            Image(systemName: "person.crop.circle")
        }
        .accessibilityLabel(L10n.t("accounts.title"))
    }
}

/// Lowercase wordmark-style title used in navigation bars (as on makalam.com).
struct ScreenTitle: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 20, weight: .bold)).tracking(-0.4).foregroundStyle(Theme.fg)
    }
}
