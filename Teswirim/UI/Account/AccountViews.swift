import SwiftUI
import UIKit

/// Sign-in for exactly one site. The password is sent only to that site's API and never stored;
/// the resulting tokens/cookies go to that site's own Keychain item.
struct LoginView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let site: Site

    @State private var identifier = ""
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        let caps = model.clients[site]!.capabilities
        let googleNote: String? = {
            if case .unavailable(let key) = caps.googleLogin { return L10n.t(key) }
            return nil
        }()
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 10) {
                        SourceBadge(site: site)
                        Text(L10n.f("login.only", site.displayName))
                            .font(Theme.Fonts.subheadline)
                            .foregroundStyle(Theme.muted)
                    }
                }
                switch caps.login {
                case .available:
                    Section {
                        TextField(L10n.t(site == .teswirler ? "login.identifier.teswirler" : "login.identifier.makalam"), text: $identifier)
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField(L10n.t("login.password"), text: $password)
                            .textContentType(.password)
                    } footer: {
                        Text(L10n.t("login.footer"))
                    }
                    if let error {
                        Section {
                            Text(error)
                                .font(Theme.Fonts.subheadline)
                                .foregroundStyle(Theme.danger)
                        }
                    }
                    Section {
                        Button {
                            Task { await signIn() }
                        } label: {
                            HStack(spacing: 8) {
                                if busy { ProgressView() }
                                Text(L10n.f("login.button.site", site.displayName))
                                    .font(Theme.Fonts.headline)
                                    .frame(maxWidth: .infinity)
                            }
                            .frame(minHeight: 28)
                        }
                        .disabled(busy || identifier.isEmpty || password.isEmpty)
                    }
                case .unverified(let key), .unavailable(let key):
                    Section {
                        Text(L10n.t(key))
                            .font(Theme.Fonts.subheadline)
                            .foregroundStyle(Theme.muted)
                    }
                }
                Section(L10n.t("login.google")) {
                    if let googleNote {
                        Text(googleNote)
                            .font(Theme.Fonts.footnote)
                            .foregroundStyle(Theme.muted)
                    }
                    Link(L10n.f("login.openSite", site.displayName), destination: site.webBase)
                }
            }
            .navigationTitle(site.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.t("action.close")) { dismiss() } }
            }
        }
    }

    private func signIn() async {
        busy = true
        defer { busy = false }
        do {
            try await model.signIn(site, identifier: identifier.trimmingCharacters(in: .whitespaces), password: password)
            password = ""
            Haptics.success()
            dismiss()
        } catch {
            self.error = APIError.from(error).userMessage
        }
    }
}

struct AccountsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var onSignIn: ((Site) -> Void)? = nil
    @State private var path: [Route] = []

    private var hasSavedSupport: Bool {
        Site.allCases.contains { model.account($0) != nil && model.clients[$0]?.capabilities.savedLists == true }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if hasSavedSupport {
                    Section {
                        NavigationLink(value: Route.saved) {
                            Label(L10n.t("saved.title"), systemImage: "bookmark")
                                .font(Theme.Fonts.body)
                        }
                    }
                }
                ForEach(Site.allCases) { site in
                    Section {
                        if let account = model.account(site) {
                            HStack(spacing: 12) {
                                AvatarView(url: account.avatarURL, name: account.username, size: 44)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(account.name.isEmpty ? account.username : account.name)
                                        .font(Theme.Fonts.headline)
                                        .foregroundStyle(Theme.fg)
                                    HStack(spacing: 6) {
                                        Text("@\(account.username)")
                                            .font(Theme.Fonts.footnote)
                                            .foregroundStyle(Theme.muted)
                                        if account.canModerateTeswirler, let role = account.role {
                                            Text(L10n.t(role == .admin ? "mod.role.admin" : "mod.role.moderator"))
                                                .font(Theme.Fonts.caption2Semibold)
                                                .foregroundStyle(Theme.accent)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2)
                                                .background(Theme.accentSoft, in: Capsule())
                                        }
                                    }
                                }
                            }
                            .padding(.vertical, 4)
                            Button(L10n.t("accounts.signOut"), role: .destructive) {
                                Task { await model.signOut(site) }
                            }
                        } else {
                            Text(L10n.t("accounts.signedOut"))
                                .font(Theme.Fonts.subheadline)
                                .foregroundStyle(Theme.muted)
                            Button(L10n.f("login.button.site", site.displayName)) {
                                if let onSignIn {
                                    onSignIn(site)
                                    dismiss()
                                    return
                                }
                                dismiss()
                                Task {
                                    try? await Task.sleep(nanoseconds: 350_000_000)
                                    model.loginSite = site
                                }
                            }
                        }
                    } header: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(Theme.sourceTint(site))
                                .frame(width: 6, height: 6)
                            Text(site.displayName)
                        }
                    }
                }
                NotificationsSection()
            }
            .navigationTitle(L10n.t("accounts.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L10n.t("action.close")) { dismiss() } }
            }
            .navigationDestination(for: Route.self) { RouteView(route: $0) }
        }
        .routing(browse: { model.openBrowser($0) }) { route in path.append(route) }
    }
}

/// On/off switch for notifications from both sites, with an honest note on how they arrive.
struct NotificationsSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var busy = false

    var body: some View {
        let service = model.notifications
        Section {
            Toggle(isOn: Binding(get: { service.enabled }, set: { on in
                busy = true
                Task {
                    await service.setEnabled(on)
                    busy = false
                }
            })) {
                Text(L10n.t("notif.toggle"))
            }
            .disabled(busy)
            if service.authorization == .denied {
                Text(L10n.t("notif.denied"))
                    .font(Theme.Fonts.footnote)
                    .foregroundStyle(Theme.danger)
                Button(L10n.t("notif.openSettings")) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
            if service.enabled, model.account(.makalam) == nil, model.account(.teswirler) == nil {
                Text(L10n.t("notif.signedOut"))
                    .font(Theme.Fonts.footnote)
                    .foregroundStyle(Theme.muted)
            }
            if service.enabled, let last = service.lastCheck {
                Text(L10n.f("notif.lastCheck", last.formatted(date: .omitted, time: .shortened)))
                    .font(Theme.Fonts.footnote)
                    .foregroundStyle(Theme.muted)
            }
            if let error = service.lastError {
                Text(error)
                    .font(Theme.Fonts.footnote)
                    .foregroundStyle(Theme.danger)
            }
        } header: {
            Text(L10n.t("notif.section"))
        } footer: {
            Text(L10n.t("notif.footer"))
        }
        .task { await service.refreshAuthorization() }
    }
}
