import SwiftUI
import PhotosUI

/// Compose a quote-post referencing an existing Pikir (Teswirler `POST /pikirler` with `quotedId`).
struct QuotePostSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let item: FeedItem

    @State private var text = ""
    @State private var photos: [Data] = []
    @State private var picker: [PhotosPickerItem] = []
    @State private var importError: String?
    @State private var publishing = false

    private var caps: SiteCapabilities? { model.postActions.caps(item.key.site) }
    private var maxPhotos: Int { caps?.maxImages ?? 4 }
    private var canPublish: Bool {
        !publishing && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !photos.isEmpty)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        SourceBadge(site: item.key.site)
                        Text(L10n.f("quote.on", item.key.site.displayName))
                            .font(Theme.Fonts.footnote)
                            .foregroundStyle(Theme.muted)
                    }

                    TextEditor(text: $text)
                        .font(Theme.Fonts.body)
                        .frame(minHeight: 110)
                        .scrollContentBackground(.hidden)
                        .padding(10)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Metrics.radius))
                        .overlay(alignment: .topLeading) {
                            if text.isEmpty {
                                Text(L10n.t("quote.placeholder"))
                                    .font(Theme.Fonts.body)
                                    .foregroundStyle(Theme.muted)
                                    .padding(.horizontal, 15)
                                    .padding(.vertical, 18)
                                    .allowsHitTesting(false)
                            }
                        }

                    if !photos.isEmpty {
                        PendingPhotosStrip(files: photos.map { .jpeg($0) }) { photos.remove(at: $0) }
                    }
                    if let importError {
                        Text(importError)
                            .font(Theme.Fonts.caption)
                            .foregroundStyle(Theme.danger)
                    }

                    if caps?.photos.isAvailable == true {
                        HStack {
                            PhotosPicker(selection: $picker, maxSelectionCount: max(1, maxPhotos - photos.count), matching: .images) {
                                Label(L10n.t("compose.addPhoto"), systemImage: "photo")
                                    .font(Theme.Fonts.subheadlineSemibold)
                                    .foregroundStyle(Theme.accent)
                                    .frame(minHeight: Theme.Metrics.minTouch)
                                    .contentShape(Rectangle())
                            }
                            .disabled(publishing || photos.count >= maxPhotos)
                            Spacer()
                        }
                    }

                    QuoteCard(quote: QuotedPost(
                        key: item.key,
                        author: item.author,
                        text: item.text,
                        title: item.title,
                        images: item.images,
                        publishedAt: item.publishedAt,
                        webURL: item.webURL,
                        detailRef: item.detailRef,
                        isArticle: item.kind == .article
                    ))
                    .allowsHitTesting(false)
                }
                .padding(Theme.Metrics.rowPadding)
            }
            .background(Theme.bg)
            .navigationTitle(L10n.t("quote.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("action.cancel")) { dismiss() }
                        .disabled(publishing)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await publish() }
                    } label: {
                        if publishing { ProgressView() } else { Text(L10n.t("compose.publish")) }
                    }
                    .disabled(!canPublish)
                }
            }
            .onChange(of: picker) { _, items in
                guard !items.isEmpty else { return }
                Task {
                    let result = await PhotoImport.files(items, maxImageBytes: caps?.maxImageBytes, videos: false, maxVideoBytes: nil)
                    photos = Array((photos + result.files.map(\.data)).prefix(maxPhotos))
                    importError = result.error
                    picker = []
                }
            }
        }
    }

    private func publish() async {
        publishing = true
        defer { publishing = false }
        let ok = await model.postActions.quote(item, text: text.trimmingCharacters(in: .whitespacesAndNewlines), photos: photos)
        if ok {
            Haptics.success()
            dismiss()
        }
    }
}

/// Report inappropriate content, comment or user (`POST /reports`).
struct ReportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: ReportRequest

    @State private var reason: ReportReason = .spam
    @State private var details = ""
    @State private var submitting = false

    var body: some View {
        NavigationStack {
            Form {
                Section(L10n.t("mod.form.target")) {
                    HStack(spacing: 8) {
                        SourceBadge(site: request.site)
                        Text(request.label)
                            .font(Theme.Fonts.subheadline)
                            .foregroundStyle(Theme.fg)
                            .lineLimit(2)
                    }
                }
                Section(L10n.t("report.reason.header")) {
                    Picker(L10n.t("report.reason.header"), selection: $reason) {
                        ForEach(ReportReason.allCases) { r in
                            Text(L10n.t(r.localizationKey)).tag(r)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                Section(L10n.t("report.details")) {
                    TextField(L10n.t("report.detailsPlaceholder"), text: $details, axis: .vertical)
                        .lineLimit(2...5)
                        .disabled(submitting)
                }
            }
            .navigationTitle(L10n.t("report.title"))
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(submitting)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("action.cancel")) { dismiss() }
                        .disabled(submitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await submit() }
                    } label: {
                        if submitting { ProgressView() } else { Text(L10n.t("report.submit")) }
                    }
                    .disabled(submitting)
                }
            }
        }
    }

    private func submit() async {
        submitting = true
        defer { submitting = false }
        if await model.postActions.submitReport(request, reason: reason, details: details) {
            Haptics.success()
            dismiss()
        }
    }
}

/// Saved bookmarks screen (`Bellikler`) supporting both Pikirler and Makalalar across signed-in sites.
struct SavedScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openRoute) private var openRoute

    @State private var kind: ContentKind = .pikir
    @State private var filter: SiteFilter = .all
    @State private var items: [Site: [FeedItem]] = [:]
    @State private var cursors: [Site: String] = [:]
    @State private var errors: [Site: String] = [:]
    @State private var loading = false

    private var eligibleSites: [Site] {
        filter.sites.filter { model.account($0) != nil && model.clients[$0]?.capabilities.savedLists == true }
    }

    private var merged: [FeedItem] {
        eligibleSites.flatMap { items[$0] ?? [] }
            .filter { !model.postActions.isRemoved($0) }
            .sorted(by: FeedMerger.newestFirst)
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker(L10n.t("saved.title"), selection: $kind) {
                Text(L10n.t("tab.pikirler")).tag(ContentKind.pikir)
                Text(L10n.t("tab.makalalar")).tag(ContentKind.article)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, Theme.Metrics.rowPadding)
            .padding(.top, 10)
            .padding(.bottom, 6)

            FilterBar(filter: $filter)
            Hairline()

            List {
                ForEach(eligibleSites.filter { errors[$0] != nil }, id: \.self) { site in
                    SourceErrorBanner(site: site, message: errors[site] ?? "") { Task { await load(site, more: false) } }
                        .feedRow()
                }
                ForEach(merged) { item in
                    FeedRow(item: item) { openRoute(Route.open(item)) }
                        .feedRow()
                }
                ForEach(eligibleSites.filter { cursors[$0] != nil }, id: \.self) { site in
                    Button(L10n.f("search.more", site.displayName)) { Task { await load(site, more: true) } }
                        .buttonStyle(PillButtonStyle(kind: .secondary))
                        .frame(maxWidth: .infinity)
                        .padding(12)
                        .feedRow()
                }
                if loading && merged.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).padding(28).feedRow()
                } else if eligibleSites.isEmpty {
                    EmptyStateView(systemImage: "bookmark", title: L10n.t("saved.signIn"))
                        .frame(maxWidth: .infinity)
                        .feedRow()
                } else if merged.isEmpty && errors.isEmpty {
                    EmptyStateView(systemImage: "bookmark", title: L10n.t("saved.empty"))
                        .frame(maxWidth: .infinity)
                        .feedRow()
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
            .refreshable { await loadAll() }
        }
        .background(Theme.bg)
        .navigationTitle(L10n.t("saved.title"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: kind) { await loadAll() }
    }

    private func loadAll() async {
        loading = true
        defer { loading = false }
        await withTaskGroup(of: Void.self) { group in
            for site in Site.allCases where model.account(site) != nil && model.clients[site]?.capabilities.savedLists == true {
                group.addTask { await self.load(site, more: false) }
            }
        }
    }

    private func load(_ site: Site, more: Bool) async {
        guard let client = model.clients[site] else { return }
        let cursor = more ? cursors[site] : nil
        if more && cursor == nil { return }
        do {
            let page = try await client.savedItems(kind: kind, cursor: cursor)
            if more {
                let known = Set((items[site] ?? []).map(\.key))
                items[site, default: []] += page.items.filter { !known.contains($0.key) }
            } else {
                items[site] = page.items
            }
            cursors[site] = page.nextCursor
            errors[site] = nil
        } catch {
            if !more { items[site] = [] }
            errors[site] = APIError.from(error).userMessage
        }
    }
}

/// Followers or following list for a user profile (Teswirler `/users/{username}/followers|following`).
struct FollowListSheet: View {
    enum Mode: String, Identifiable {
        case followers, following
        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let site: Site
    let username: String
    let mode: Mode
    let openProfile: (String) -> Void

    @State private var people: [Author] = []
    @State private var cursor: String?
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let error {
                    VStack(spacing: 8) {
                        Text(error).font(Theme.Fonts.footnote).foregroundStyle(Theme.danger)
                        Button(L10n.t("action.retry")) { Task { await load(reset: true) } }
                            .buttonStyle(PillButtonStyle(kind: .secondary, compact: true))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(20)
                    .feedRow()
                }
                ForEach(people, id: \.username) { person in
                    PersonRow(person: person, site: site) {
                        dismiss()
                        openProfile(person.username)
                    }
                    .feedRow()
                }
                if loading {
                    ProgressView().frame(maxWidth: .infinity).padding(20).feedRow()
                } else if let cursor, !cursor.isEmpty {
                    Button(L10n.t("feed.more")) { Task { await load(reset: false) } }
                        .buttonStyle(PillButtonStyle(kind: .secondary))
                        .frame(maxWidth: .infinity)
                        .padding(12)
                        .feedRow()
                } else if people.isEmpty && error == nil {
                    EmptyStateView(systemImage: "person.2", title: L10n.t("profile.empty"))
                        .frame(maxWidth: .infinity)
                        .feedRow()
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
            .background(Theme.bg)
            .navigationTitle(L10n.t(mode == .followers ? "profile.followers" : "profile.following"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L10n.t("action.close")) { dismiss() } }
            }
            .task { await load(reset: true) }
        }
    }

    private func load(reset: Bool) async {
        guard let client = model.clients[site], !loading else { return }
        if !reset && cursor == nil { return }
        loading = true
        defer { loading = false }
        do {
            let page = mode == .followers
                ? try await client.followers(username: username, cursor: reset ? nil : cursor)
                : try await client.following(username: username, cursor: reset ? nil : cursor)
            if reset {
                people = page.people
            } else {
                let known = Set(people.map(\.username))
                people += page.people.filter { !known.contains($0.username) }
            }
            cursor = page.nextCursor
            error = nil
        } catch {
            self.error = APIError.from(error).userMessage
        }
    }
}
