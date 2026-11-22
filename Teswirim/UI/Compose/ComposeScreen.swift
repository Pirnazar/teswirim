import SwiftUI
import PhotosUI

struct ComposeScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var router = model.router(.yaz)
        NavigationStack(path: $router.path) {
            ComposeForm()
                .navigationTitle(L10n.t("tab.yaz"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) { ScreenTitle(text: L10n.t("compose.title")) }
                    ToolbarItem(placement: .topBarTrailing) { AccountsToolbarButton() }
                }
                .navigationDestination(for: Route.self) { RouteView(route: $0) }
        }
        .routing(browse: { model.browser = BrowserLink(url: $0) }) { route in router.path.append(route) }
    }
}

struct ComposeForm: View {
    @Environment(AppModel.self) private var model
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
                // 1. Destination first
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.t("compose.where")).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                    Picker(L10n.t("compose.where"), selection: $bindable.site) {
                        ForEach(Site.allCases) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(compose.isPublishing)
                }

                // 2. Account of the selected site
                accountRow(account: account, caps: caps)

                // 3. What this site supports
                capabilityNotes(caps)

                // 4. Editor
                if caps.publish.isAvailable {
                    editor(compose: compose, caps: caps, account: account)
                }

                if let notice {
                    Text(notice).font(.system(size: 14)).foregroundStyle(Theme.ok)
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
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
                    Text(account.name.isEmpty ? account.username : account.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.fg)
                    Text(L10n.f("compose.activeAccount", account.username, site.displayName)).font(.system(size: 13)).foregroundStyle(Theme.muted)
                }
                Spacer()
            } else {
                Image(systemName: "person.crop.circle.badge.questionmark").font(.system(size: 28)).foregroundStyle(Theme.muted)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.f("compose.signedOut", site.displayName)).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.fg)
                    Text(L10n.t("compose.draftKept")).font(.system(size: 13)).foregroundStyle(Theme.muted)
                }
                Spacer()
                if caps.login.isAvailable {
                    Button(L10n.f("login.button.site", site.displayName)) { model.loginSite = site }
                        .buttonStyle(PillButtonStyle(kind: .primary))
                }
            }
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Metrics.radius))
    }

    @ViewBuilder
    private func capabilityNotes(_ caps: SiteCapabilities) -> some View {
        let site = model.compose.site
        switch caps.publish {
        case .available:
            VStack(alignment: .leading, spacing: 4) {
                Label(caps.textLimit.map { L10n.f("compose.limit", $0) } ?? L10n.t("compose.limit.server"), systemImage: "textformat.size")
                if caps.photos.isAvailable {
                    Label(L10n.f("compose.photos", caps.maxImages), systemImage: "photo.on.rectangle")
                } else {
                    Label(L10n.t("compose.photos.none"), systemImage: "photo.badge.exclamationmark")
                }
                Label(L10n.t("compose.fields"), systemImage: "list.bullet.rectangle")
            }
            .font(.system(size: 13))
            .foregroundStyle(Theme.muted)
        case .unverified(let key), .unavailable(let key):
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.f("compose.unavailable.title", site.displayName)).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.fg)
                Text(L10n.t(key)).font(.system(size: 14)).foregroundStyle(Theme.muted)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.warnSoft, in: RoundedRectangle(cornerRadius: Theme.Metrics.radius))
        }
    }

    @ViewBuilder
    private func editor(compose: ComposeModel, caps: SiteCapabilities, account: Account?) -> some View {
        let site = compose.site
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topLeading) {
                if compose.draft.text.isEmpty {
                    Text(L10n.t("compose.placeholder")).font(.system(size: 17)).foregroundStyle(Theme.muted)
                        .padding(.top, 8).padding(.leading, 5)
                }
                TextEditor(text: Binding(get: { compose.draft.text }, set: { compose.updateText($0) }))
                    .font(.system(size: 17))
                    .foregroundStyle(Theme.body)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 160)
                    .focused($editorFocused)
                    .disabled(compose.isPublishing)
            }
            .padding(8)
            .overlay(RoundedRectangle(cornerRadius: Theme.Metrics.radius).stroke(Theme.border, lineWidth: 1))

            if !compose.draft.photos.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(compose.draft.photos.enumerated()), id: \.offset) { index, data in
                            ZStack(alignment: .topTrailing) {
                                if let image = UIImage(data: data) {
                                    Image(uiImage: image).resizable().scaledToFill().frame(width: 84, height: 84).clipped()
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                }
                                Button { compose.removePhoto(at: index) } label: {
                                    Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                                        .foregroundStyle(.white, .black.opacity(0.6))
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
                        Image(systemName: "photo").font(.system(size: 20))
                    }
                    .disabled(compose.draft.photos.count >= caps.maxImages || compose.isPublishing)
                    .accessibilityLabel(L10n.t("compose.addPhoto"))
                }
                Spacer()
                if let limit = caps.textLimit {
                    Text("\(compose.textCount)/\(limit)").font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(compose.overLimit ? Theme.danger : Theme.muted)
                } else {
                    Text("\(compose.textCount)").font(.system(size: 13, design: .monospaced)).foregroundStyle(Theme.muted)
                }
            }

            phaseView(compose)

            // Destination is restated on the button itself.
            Button {
                Task { await publish() }
            } label: {
                HStack {
                    if compose.isPublishing { ProgressView().tint(Theme.inverseFg) }
                    Text(compose.isPublishing ? L10n.f("compose.publishing", site.displayName) : L10n.f("compose.publish", site.displayName))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(PillButtonStyle(kind: .primary))
            .disabled(!compose.canPublish || account == nil)
            .opacity(!compose.canPublish || account == nil ? 0.45 : 1)
        }
    }

    @ViewBuilder
    private func phaseView(_ compose: ComposeModel) -> some View {
        switch compose.phase {
        case .failed(let message):
            Label(L10n.f("compose.failed", message), systemImage: "exclamationmark.circle")
                .font(.system(size: 14)).foregroundStyle(Theme.danger)
        case .uncertain(let retrySafe):
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.t(retrySafe ? "compose.uncertain.safe" : "compose.uncertain.unsafe"))
                    .font(.system(size: 14)).foregroundStyle(Theme.warn)
                Button(L10n.t("compose.uncertain.ok")) { compose.acknowledgeUncertain() }
                    .buttonStyle(PillButtonStyle(kind: .secondary))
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
            model.showPublished(item)
        case .published(nil):
            notice = L10n.f("compose.done", site.displayName)
            Task { await model.pikirler.refresh() }
        case .needsSignIn:
            model.loginSite = site
        case .notPublished:
            break
        }
    }

    private func importPhotos(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data),
                  let jpeg = Self.jpeg(image, maxBytes: model.compose.capabilities.maxImageBytes) else { continue }
            model.compose.addPhoto(jpeg)
        }
        pickerItems = []
    }

    /// Re-encodes to JPEG (also strips location metadata) and shrinks to the site's size limit.
    static func jpeg(_ image: UIImage, maxBytes: Int?) -> Data? {
        var current = image
        let longest = max(image.size.width, image.size.height)
        if longest > 2048 {
            let scale = 2048 / longest
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            current = UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        }
        for quality in stride(from: 0.85, through: 0.35, by: -0.1) {
            guard let data = current.jpegData(compressionQuality: quality) else { return nil }
            if maxBytes == nil || data.count <= maxBytes! { return data }
        }
        return nil
    }
}
