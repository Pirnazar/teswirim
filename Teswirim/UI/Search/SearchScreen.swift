import SwiftUI

/// Magnifier in the feed toolbars.
struct SearchButton: View {
    @Environment(\.openRoute) private var openRoute
    var body: some View {
        Button { openRoute(.search) } label: { Image(systemName: "magnifyingglass") }
            .accessibilityLabel(L10n.t("search.title"))
    }
}

/// Search on both sites at once: people, posts or articles, merged and filterable by site. Each site pages on
/// its own ("more from Makalam / Teswirler"); a site that fails shows its error without hiding the other.
struct SearchScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openRoute) private var openRoute

    @State private var query = ""
    @State private var scope: SearchScope = .posts
    @State private var filter: SiteFilter = .all
    @State private var people: [Site: [Author]] = [:]
    @State private var items: [Site: [FeedItem]] = [:]
    @State private var cursors: [Site: String] = [:]
    @State private var errors: [Site: String] = [:]
    @State private var loading = false
    @State private var searched = ""
    @FocusState private var focused: Bool

    private var sites: [Site] {
        filter.sites.filter { model.clients[$0]?.capabilities.search == true }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted)
                    TextField(L10n.t("search.placeholder"), text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .focused($focused)
                        .onSubmit { Task { await run() } }
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.muted) }
                            .accessibilityLabel(L10n.t("action.cancel"))
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                Picker(L10n.t("search.title"), selection: $scope) {
                    ForEach(SearchScope.allCases, id: \.self) { Text(L10n.t("search.scope.\($0.rawValue)")).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            .padding(.horizontal, Theme.Metrics.rowPadding)
            .padding(.vertical, 8)
            FilterBar(filter: $filter)
            Hairline()
            List {
                ForEach(sites.filter { errors[$0] != nil }, id: \.self) { site in
                    SourceErrorBanner(site: site, message: errors[site] ?? "") { Task { await run(only: site) } }
                        .feedRow()
                }
                if scope == .people {
                    ForEach(mergedPeople, id: \.0) { _, site, person in
                        PersonRow(person: person, site: site) { openRoute(.profile(site, person.username)) }
                            .feedRow()
                    }
                } else {
                    ForEach(mergedItems) { item in
                        FeedRow(item: item) { openRoute(Route.open(item)) }
                            .feedRow()
                    }
                }
                ForEach(sites.filter { cursors[$0] != nil }, id: \.self) { site in
                    Button(L10n.f("search.more", site.displayName)) { Task { await more(site) } }
                        .buttonStyle(PillButtonStyle(kind: .secondary))
                        .frame(maxWidth: .infinity).padding(12)
                        .feedRow()
                }
                if loading {
                    ProgressView().frame(maxWidth: .infinity).padding(24).feedRow()
                } else if searched.isEmpty {
                    EmptyStateView(systemImage: "magnifyingglass", title: L10n.t("search.hint")).frame(maxWidth: .infinity).feedRow()
                } else if isEmpty {
                    EmptyStateView(systemImage: "magnifyingglass", title: L10n.t("search.empty")).frame(maxWidth: .infinity).feedRow()
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Theme.bg)
        .navigationTitle(L10n.t("search.title"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if searched.isEmpty { focused = true } }
        .onChange(of: scope) { _, _ in Task { await run() } }
        // Search while typing, after a short pause.
        .task(id: query) {
            guard query.trimmingCharacters(in: .whitespaces).count >= 2 else { return }
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            await run()
        }
    }

    private var mergedPeople: [(String, Site, Author)] {
        sites.flatMap { site in (people[site] ?? []).map { ("\(site.rawValue):\($0.username)", site, $0) } }
    }

    private var mergedItems: [FeedItem] {
        sites.flatMap { items[$0] ?? [] }.filter { !model.postActions.isRemoved($0) }
            .sorted(by: FeedMerger.newestFirst)
    }

    private var isEmpty: Bool { scope == .people ? mergedPeople.isEmpty : mergedItems.isEmpty }

    private func run(only: Site? = nil) async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let targets = only.map { [$0] } ?? Site.allCases.filter { model.clients[$0]?.capabilities.search == true }
        loading = true
        defer { loading = false }
        let scope = self.scope
        let results = await withTaskGroup(of: (Site, Result<SearchPage, APIError>).self) { group in
            for site in targets {
                guard let client = model.clients[site] else { continue }
                group.addTask {
                    do { return (site, .success(try await client.search(text, scope: scope, cursor: nil))) }
                    catch { return (site, .failure(APIError.from(error))) }
                }
            }
            var out: [(Site, Result<SearchPage, APIError>)] = []
            for await r in group { out.append(r) }
            return out
        }
        guard text == query.trimmingCharacters(in: .whitespacesAndNewlines), scope == self.scope else { return }
        searched = text
        for (site, result) in results {
            switch result {
            case .success(let page):
                people[site] = page.people
                items[site] = page.items
                cursors[site] = page.nextCursor
                errors[site] = nil
            case .failure(let error):
                people[site] = []
                items[site] = []
                cursors[site] = nil
                errors[site] = error.userMessage
            }
        }
    }

    private func more(_ site: Site) async {
        guard let client = model.clients[site], let cursor = cursors[site] else { return }
        do {
            let page = try await client.search(searched, scope: scope, cursor: cursor)
            people[site, default: []] += page.people.filter { p in !(people[site] ?? []).contains { $0.username == p.username } }
            let known = Set((items[site] ?? []).map(\.key))
            items[site, default: []] += page.items.filter { !known.contains($0.key) }
            cursors[site] = page.nextCursor
        } catch {
            errors[site] = APIError.from(error).userMessage
        }
    }
}

/// A person in search results.
struct PersonRow: View {
    let person: Author
    let site: Site
    let open: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                AvatarView(url: person.avatarURL, name: person.displayName, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(person.displayName).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.fg).lineLimit(1)
                        SourceBadge(site: site)
                    }
                    Text("@\(person.username)").font(.system(size: 14)).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Theme.Metrics.rowPadding)
            .padding(.vertical, 10)
            Hairline()
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .accessibilityAddTraits(.isButton)
    }
}

/// Posts with a hashtag from both sites, newest first.
struct TagScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openRoute) private var openRoute
    let tag: String

    @State private var items: [Site: [FeedItem]] = [:]
    @State private var cursors: [Site: String] = [:]
    @State private var errors: [Site: String] = [:]
    @State private var loading = false
    @State private var filter: SiteFilter = .all

    var body: some View {
        let merged = filter.sites.flatMap { items[$0] ?? [] }.filter { !model.postActions.isRemoved($0) }
            .sorted(by: FeedMerger.newestFirst)
        VStack(spacing: 0) {
            FilterBar(filter: $filter)
            Hairline()
            List {
                ForEach(filter.sites.filter { errors[$0] != nil }, id: \.self) { site in
                    SourceErrorBanner(site: site, message: errors[site] ?? "") { Task { await load(site, more: false) } }
                        .feedRow()
                }
                ForEach(merged) { item in
                    FeedRow(item: item) { openRoute(Route.open(item)) }
                        .feedRow()
                }
                ForEach(filter.sites.filter { cursors[$0] != nil }, id: \.self) { site in
                    Button(L10n.f("search.more", site.displayName)) { Task { await load(site, more: true) } }
                        .buttonStyle(PillButtonStyle(kind: .secondary))
                        .frame(maxWidth: .infinity).padding(12)
                        .feedRow()
                }
                if loading && merged.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).padding(24).feedRow()
                } else if !loading && merged.isEmpty && errors.isEmpty {
                    EmptyStateView(systemImage: "number", title: L10n.t("tag.empty")).frame(maxWidth: .infinity).feedRow()
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
            .refreshable { await loadAll() }
        }
        .background(Theme.bg)
        .navigationTitle("#\(tag)")
        .navigationBarTitleDisplayMode(.inline)
        .task { if items.isEmpty { await loadAll() } }
    }

    private func loadAll() async {
        loading = true
        defer { loading = false }
        await withTaskGroup(of: Void.self) { group in
            for site in Site.allCases where model.clients[site]?.capabilities.search == true {
                group.addTask { await load(site, more: false) }
            }
        }
    }

    private func load(_ site: Site, more: Bool) async {
        guard let client = model.clients[site] else { return }
        do {
            let page = try await client.tagPage(tag, cursor: more ? cursors[site] : nil)
            let known = Set((more ? items[site] ?? [] : []).map(\.key))
            items[site] = (more ? items[site] ?? [] : []) + page.items.filter { !known.contains($0.key) }
            cursors[site] = page.nextCursor
            errors[site] = nil
        } catch {
            errors[site] = APIError.from(error).userMessage
        }
    }
}
