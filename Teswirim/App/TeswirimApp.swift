import SwiftUI
import UIKit

/// Installs the notification center delegate before launch finishes so cold-start taps are never missed.
final class TeswirimAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        NotificationCenterBridge.shared.install()
        return true
    }
}

@main
struct TeswirimApp: App {
    @UIApplicationDelegateAdaptor(TeswirimAppDelegate.self) private var appDelegate
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .tint(Theme.accent)
                .onAppear {
                    model.markNavigationReady()
                }
                .task {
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

    private var tabSelection: Binding<AppTab> {
        Binding(
            get: { model.selectedTab },
            set: { tapped in
                if tapped == model.selectedTab {
                    model.reselectTab(tapped)
                } else {
                    model.selectedTab = tapped
                }
            }
        )
    }

    var body: some View {
        @Bindable var model = model
        TabView(selection: tabSelection) {
            FeedScreen(store: model.pikirler, tab: .pikirler)
                .tabItem { Label(L10n.t("tab.pikirler"), systemImage: "bubble.left.and.text.bubble.right.fill") }
                .tag(AppTab.pikirler)
            FeedScreen(store: model.makalalar, tab: .makalalar)
                .tabItem { Label(L10n.t("tab.makalalar"), systemImage: "book.pages.fill") }
                .tag(AppTab.makalalar)
            ChatsScreen()
                .tabItem { Label(L10n.t("tab.hatlar"), systemImage: "envelope.fill") }
                .badge(model.chats.unreadTotal)
                .tag(AppTab.hatlar)
            SearchTabScreen()
                .tabItem { Label(L10n.t("search.title"), systemImage: "magnifyingglass") }
                .tag(AppTab.gozleg)
        }
        .overlay(alignment: .bottom) {
            if let toast = model.toast {
                ToastBanner(message: toast)
                    .padding(.bottom, 64)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.28), value: model.toast)
        .sheet(isPresented: $model.showCompose) {
            ComposeScreen()
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $model.loginSite) { site in
            LoginView(site: site)
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $model.showAccounts) {
            AccountsView()
                .presentationDragIndicator(.visible)
        }
        .fullScreenCover(item: $model.viewer) { item in
            MediaViewer(media: item.media, start: item.index)
        }
        .sheet(item: $model.browser) { link in
            SafariView(url: link.url).ignoresSafeArea()
        }
        .modifier(PostActionDialogs(actions: model.postActions))
        .modifier(ModerationDialogs(moderation: model.moderation))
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

/// Toolbar button that opens the compose sheet; shows a subtle indicator when a draft is saved.
struct ComposeToolbarButton: View {
    @Environment(AppModel.self) private var model

    private var hasDraft: Bool {
        !model.compose.draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !model.compose.draft.photos.isEmpty
    }

    var body: some View {
        Button {
            Haptics.light()
            model.showCompose = true
        } label: {
            Image(systemName: "square.and.pencil")
                .overlay(alignment: .topTrailing) {
                    if hasDraft {
                        Circle()
                            .fill(Theme.accent)
                            .frame(width: 7, height: 7)
                            .offset(x: 4, y: -3)
                    }
                }
        }
        .accessibilityLabel(L10n.t("tab.yaz"))
    }
}

/// Delete confirmation, the edit sheet and action errors for posts, shown over every tab.
private struct PostActionDialogs: ViewModifier {
    @Bindable var actions: PostActions

    func body(content: Content) -> some View {
        content
            .confirmationDialog(L10n.t("post.deleteConfirm"),
                                isPresented: Binding(get: { actions.confirmDelete != nil }, set: { if !$0 { actions.confirmDelete = nil } }),
                                titleVisibility: .visible) {
                Button(L10n.t("post.delete"), role: .destructive) {
                    if let item = actions.confirmDelete { Task { await actions.delete(item) } }
                    actions.confirmDelete = nil
                }
                Button(L10n.t("action.cancel"), role: .cancel) { actions.confirmDelete = nil }
            }
            .confirmationDialog(L10n.t("comment.deleteConfirm"),
                                isPresented: Binding(get: { actions.confirmDeleteComment != nil }, set: { if !$0 { actions.confirmDeleteComment = nil } }),
                                titleVisibility: .visible) {
                Button(L10n.t("post.delete"), role: .destructive) {
                    if let (comment, post) = actions.confirmDeleteComment {
                        Task { await actions.deleteComment(comment, on: post) }
                    }
                    actions.confirmDeleteComment = nil
                }
                Button(L10n.t("action.cancel"), role: .cancel) { actions.confirmDeleteComment = nil }
            }
            .sheet(item: $actions.editing) { item in
                EditPostSheet(item: item)
                    .presentationDragIndicator(.visible)
            }
            .sheet(item: $actions.quoting) { item in
                QuotePostSheet(item: item)
                    .presentationDragIndicator(.visible)
            }
            .sheet(item: $actions.reporting) { req in
                ReportSheet(request: req)
                    .presentationDragIndicator(.visible)
            }
            .alert(L10n.t("chat.actionFailed"), isPresented: Binding(get: { actions.error != nil }, set: { if !$0 { actions.error = nil } })) {
                Button("OK", role: .cancel) { actions.error = nil }
            } message: {
                Text(actions.error ?? "")
            }
            .alert(L10n.t("report.title"), isPresented: Binding(get: { actions.notice != nil }, set: { if !$0 { actions.notice = nil } })) {
                Button("OK", role: .cancel) { actions.notice = nil }
            } message: {
                Text(actions.notice ?? "")
            }
    }
}
