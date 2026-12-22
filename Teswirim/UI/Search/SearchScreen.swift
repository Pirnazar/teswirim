import SwiftUI

/// Dedicated Search tab wrapping `SearchScreen` in its own `NavigationStack`.
struct SearchTabScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var router = model.router(.gozleg)
        NavigationStack(path: $router.path) {
            SearchScreen(isRootTab: true)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { AccountsToolbarButton() }
                }
                .navigationDestination(for: Route.self) { RouteView(route: $0) }
        }
        .routing(browse: { model.openBrowser($0) }) { route in router.path.append(route) }
    }
}

/// Magnifier button kept for secondary screens if needed.
struct SearchButton: View {
    @Environment(\.openRoute) private var openRoute
    var body: some View {
        Button { openRoute(.search) } label: { Image(systemName: "magnifyingglass") }
            .accessibilityLabel(L10n.t("search.title"))
    }
}

/// Search on both sites at once: people, posts or articles, merged and filterable by site.
struct SearchScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openRoute) private var openRoute
    var isRootTab: Bool = false

    @State private var query = ""
    @State private var scope: SearchScope = .posts
    @State private var filter: SiteFilter = .all
    @State private var people: [Site: [Author]] = [:]
    @State private var items: [Site: [FeedItem]] = [:]
    @State private var cursors: [Site: String] = [:]
    @State private var errors: [Site: String] = [:]
    @State private var loading = false
    @State private var searched = ""
    @State private var onlineUsers: [Author] = []
    @State private var topics: [Topic] = []
    @State private var loadedExplore = false

    private var sites: [Site] {
        filter.sites.filter { model.clients[$0]?.capabilities.search == true }
    }

    var body: some View {
        VStack(spacing: 0) {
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
                        .frame(maxWidth: .infinity)
                        .padding(12)
                        .feedRow()
                }
                if loading {
                    ProgressView().frame(maxWidth: .infinity).padding(24).feedRow()
                } else if searched.isEmpty {
                    if filter != .makalam && (!onlineUsers.isEmpty || !topics.isEmpty) {
                        if !onlineUsers.isEmpty {
                            OnlineUsersStrip(users: onlineUsers)
                                .feedRow()
                            Hairline().feedRow()
                        }
                        if !topics.isEmpty {
                            TopicsSection(topics: topics)
                                .feedRow()
                        }
                    } else {
                        EmptyStateView(systemImage: "magnifyingglass", title: L10n.t("search.hint"))
                            .frame(maxWidth: .infinity)
                            .feedRow()
                    }
                } else if isEmpty {
                    ContentUnavailableView.search(text: searched)
                        .padding(.vertical, 24)
                        .frame(maxWidth: .infinity)
                        .feedRow()
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Theme.bg)
        .navigationTitle(L10n.t("search.title"))
        .navigationBarTitleDisplayMode(isRootTab ? .large : .inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text(L10n.t("search.placeholder")))
        .searchScopes($scope) {
            ForEach(SearchScope.allCases, id: \.self) { s in
                Text(L10n.t("search.scope.\(s.rawValue)")).tag(s)
            }
        }
        .onSubmit(of: .search) { Task { await run() } }
        .onChange(of: scope) { _, _ in Task { await run() } }
        .onChange(of: query) { _, value in
            if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                searched = ""
                people = [:]; items = [:]; cursors = [:]; errors = [:]
            }
        }
        // Search while typing, after a short pause.
        .task(id: query) {
            guard query.trimmingCharacters(in: .whitespaces).count >= 2 else { return }
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            await run()
        }
        .task {
            guard !loadedExplore, let client = model.clients[.teswirler] else { return }
            loadedExplore = true
            async let online = try? client.onlineUsers()
            async let topicList = try? client.topics()
            onlineUsers = await online ?? []
            topics = await topicList ?? []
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
                        Text(person.displayName)
                            .font(Theme.Fonts.subheadlineSemibold)
                            .foregroundStyle(Theme.fg)
                            .lineLimit(1)
                        if person.isVerified == true { VerifiedBadge() }
                        SourceBadge(site: site)
                    }
                    Text("@\(person.username)")
                        .font(Theme.Fonts.footnote)
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(Theme.Fonts.captionSemibold)
                    .foregroundStyle(Theme.muted.opacity(0.6))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Theme.Metrics.rowPadding)
            .padding(.vertical, 12)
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
                        .frame(maxWidth: .infinity)
                        .padding(12)
                        .feedRow()
                }
                if loading && merged.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).padding(24).feedRow()
                } else if merged.isEmpty && errors.isEmpty {
                    EmptyStateView(systemImage: "number", title: L10n.t("tag.empty"))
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
        .navigationTitle("#\(tag)")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadAll() }
    }

    private func loadAll() async {
        loading = true
        defer { loading = false }
        await withTaskGroup(of: Void.self) { group in
            for site in Site.allCases { group.addTask { await self.load(site, more: false) } }
        }
    }

    private func load(_ site: Site, more: Bool) async {
        guard let client = model.clients[site] else { return }
        let cursor = more ? cursors[site] : nil
        if more && cursor == nil { return }
        do {
            let page = try await client.tagPage(tag, cursor: cursor)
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
