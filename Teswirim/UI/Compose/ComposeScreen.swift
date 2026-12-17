import SwiftUI
import PhotosUI

struct ComposeScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var loginSite: Site?
    @State private var showAccounts = false
    @State private var pendingLogin: Site?

    var body: some View {
        NavigationStack {
            ComposeForm(onSignIn: { loginSite = $0 })
                .navigationTitle(L10n.t("compose.title"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L10n.t("action.close")) { dismiss() }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showAccounts = true } label: { Image(systemName: "person.crop.circle") }
                            .accessibilityLabel(L10n.t("accounts.title"))
                    }
                }
                .navigationDestination(for: Route.self) { RouteView(route: $0) }
        }
        .routing(browse: { model.openBrowser($0) }) { route in
            model.showCompose = false
            model.router(model.selectedTab).path.append(route)
        }
        .sheet(item: $loginSite) { site in
            LoginView(site: site)
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showAccounts, onDismiss: {
            if let site = pendingLogin {
                pendingLogin = nil
                loginSite = site
            }
        }) {
            AccountsView(onSignIn: { pendingLogin = $0 })
                .presentationDragIndicator(.visible)
        }
    }
}

struct ComposeForm: View {
    @Environment(AppModel.self) private var model
    let onSignIn: (Site) -> Void
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var notice: String?
    @FocusState private var editorFocused: Bool

    var body: some View {
        let compose = model.compose
        @Bindable var bindable = compose
        let caps = compose.capabilities
        let account = model.account(compose.site)

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // 1. Destination site selector
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.t("compose.where"))
                        .font(Theme.Fonts.footnoteSemibold)
                        .foregroundStyle(Theme.muted)
                    Picker(L10n.t("compose.where"), selection: $bindable.site) {
                        ForEach(Site.allCases) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(compose.isPublishing)
                }

                // 2. Active account for the selected site
                accountRow(account: account, caps: caps)

                // 3. Editor (or honest notice only if publishing is unavailable on this site)
                switch caps.publish {
                case .available:
                    editor(compose: compose, caps: caps, account: account)
                case .unverified(let key), .unavailable(let key):
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.f("compose.unavailable.title", compose.site.displayName))
                            .font(Theme.Fonts.subheadlineSemibold)
                            .foregroundStyle(Theme.fg)
                        Text(L10n.t(key))
                            .font(Theme.Fonts.subheadline)
                            .foregroundStyle(Theme.muted)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.warnSoft, in: RoundedRectangle(cornerRadius: Theme.Metrics.radius))
                }

                if let notice {
                    Text(notice)
                        .font(Theme.Fonts.subheadline)
                        .foregroundStyle(Theme.ok)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.okSoft, in: RoundedRectangle(cornerRadius: Theme.Metrics.radius))
                }
            }
            .padding(Theme.Metrics.rowPadding)
        }
        .background(Theme.bg)
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: pickerItems) { _, items in
            Task { await importPhotos(items) }
        }
    }

    @ViewBuilder
    private func accountRow(account: Account?, caps: SiteCapabilities) -> some View {
        let site = model.compose.site
        HStack(spacing: 12) {
            if let account {
                AvatarView(url: account.avatarURL, name: account.name.isEmpty ? account.username : account.name, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(account.name.isEmpty ? account.username : account.name)
                            .font(Theme.Fonts.subheadlineSemibold)
                            .foregroundStyle(Theme.fg)
                        SourceBadge(site: site)
                    }
                    Text("@\(account.username)")
                        .font(Theme.Fonts.footnote)
                        .foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 0)
            } else {
                Image(systemName: "person.crop.circle.badge.questionmark")
                    .font(.title2)
                    .foregroundStyle(Theme.muted)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.f("compose.signedOut", site.displayName))
                        .font(Theme.Fonts.subheadlineSemibold)
                        .foregroundStyle(Theme.fg)
                    Text(L10n.t("compose.draftKept"))
                        .font(Theme.Fonts.footnote)
                        .foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 8)
                if caps.login.isAvailable {
                    Button(L10n.f("login.button.site", site.displayName)) { onSignIn(site) }
                        .buttonStyle(PillButtonStyle(kind: .accent, compact: true))
                }
            }
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Metrics.radius))
    }

    @ViewBuilder
    private func editor(compose: ComposeModel, caps: SiteCapabilities, account: Account?) -> some View {
        let site = compose.site
        VStack(alignment: .leading, spacing: 12) {
            ZStack(alignment: .topLeading) {
                if compose.draft.text.isEmpty {
                    Text(L10n.t("compose.placeholder"))
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.muted)
                        .padding(.top, 8)
                        .padding(.leading, 5)
                }
                TextEditor(text: Binding(get: { compose.draft.text }, set: { compose.updateText($0) }))
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.body)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 168)
                    .focused($editorFocused)
                    .disabled(compose.isPublishing)
            }
            .padding(10)
            .background(Theme.surface.opacity(0.45), in: RoundedRectangle(cornerRadius: Theme.Metrics.radius))
            .overlay(RoundedRectangle(cornerRadius: Theme.Metrics.radius).stroke(Theme.border.opacity(0.7), lineWidth: 1))

            if !compose.draft.photos.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(Array(compose.draft.photos.enumerated()), id: \.offset) { index, data in
                            ZStack(alignment: .topTrailing) {
                                if let image = UIImage(data: data) {
                                    Image(uiImage: image)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 88, height: 88)
                                        .clipped()
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                }
                                Button { compose.removePhoto(at: index) } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.title3)
                                        .symbolRenderingMode(.palette)
                                        .foregroundStyle(.white, .black.opacity(0.65))
                                        .frame(minWidth: Theme.Metrics.minTouch, minHeight: Theme.Metrics.minTouch, alignment: .topTrailing)
                                        .contentShape(Rectangle())
                                }
                                .padding(4)
                                .accessibilityLabel(L10n.t("compose.removePhoto"))
                                .disabled(compose.isPublishing)
                            }
                        }
                    }
                }
            }

            HStack(spacing: 12) {
                if caps.photos.isAvailable {
                    PhotosPicker(selection: $pickerItems, maxSelectionCount: max(1, caps.maxImages - compose.draft.photos.count),
                                 matching: .images) {
                        HStack(spacing: 6) {
                            Image(systemName: "photo.on.rectangle.angled")
                                .font(.title3)
                            if !compose.draft.photos.isEmpty {
                                Text("\(compose.draft.photos.count)/\(caps.maxImages)")
                                    .font(Theme.Fonts.monoFootnote)
                            }
                        }
                        .foregroundStyle(Theme.accent)
                        .frame(minWidth: Theme.Metrics.minTouch, minHeight: Theme.Metrics.minTouch)
                        .contentShape(Rectangle())
                    }
                    .disabled(compose.draft.photos.count >= caps.maxImages || compose.isPublishing)
                    .accessibilityLabel(L10n.t("compose.addPhoto"))
                }
                Spacer()
                if let limit = caps.textLimit {
                    Text("\(compose.textCount)/\(limit)")
                        .font(Theme.Fonts.monoFootnote)
                        .foregroundStyle(compose.overLimit ? Theme.danger : Theme.muted)
                } else {
                    Text("\(compose.textCount)")
                        .font(Theme.Fonts.monoFootnote)
                        .foregroundStyle(Theme.muted)
                }
            }

            phaseView(compose)

            // Destination is restated clearly on the primary action button.
            Button {
                Task { await publish() }
            } label: {
                HStack(spacing: 8) {
                    if compose.isPublishing { ProgressView().tint(Theme.onAccent) }
                    Text(compose.isPublishing ? L10n.f("compose.publishing", site.displayName) : L10n.f("compose.publish", site.displayName))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(PillButtonStyle(kind: .accent))
            .disabled(!compose.canPublish || account == nil)
            .opacity(!compose.canPublish || account == nil ? 0.45 : 1)
        }
    }

    @ViewBuilder
    private func phaseView(_ compose: ComposeModel) -> some View {
        switch compose.phase {
        case .failed(let message):
            Label(L10n.f("compose.failed", message), systemImage: "exclamationmark.circle")
                .font(Theme.Fonts.subheadline)
                .foregroundStyle(Theme.danger)
        case .uncertain(let retrySafe):
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.t(retrySafe ? "compose.uncertain.safe" : "compose.uncertain.unsafe"))
                    .font(Theme.Fonts.subheadline)
                    .foregroundStyle(Theme.warn)
                Button(L10n.t("compose.uncertain.ok")) { compose.acknowledgeUncertain() }
                    .buttonStyle(PillButtonStyle(kind: .secondary, compact: true))
            }
            .padding(12)
            .background(Theme.warnSoft, in: RoundedRectangle(cornerRadius: Theme.Metrics.radius))
        default:
            EmptyView()
        }
    }

    private func publish() async {
        editorFocused = false
        notice = nil
        let site = model.compose.site
        switch await model.compose.publish() {
        case .published(let item?):
            Haptics.success()
            model.showPublished(item)
        case .published(nil):
            Haptics.success()
            notice = L10n.f("compose.done", site.displayName)
            Task { await model.pikirler.refresh() }
        case .needsSignIn:
            onSignIn(site)
        case .notPublished:
            break
        }
    }

    private func importPhotos(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data),
                  let jpeg = PhotoImport.jpeg(image, maxBytes: model.compose.capabilities.maxImageBytes) else { continue }
            model.compose.addPhoto(jpeg)
        }
        pickerItems = []
    }
}
