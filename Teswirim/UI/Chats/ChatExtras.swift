import SwiftUI
import AVFoundation

/// Voice message in a bubble: play / pause, progress and length.
struct VoiceNoteView: View {
    let url: URL
    let durationMs: Int?
    let onAccent: Bool

    @State private var player: AVPlayer?
    @State private var playing = false
    @State private var progress: Double = 0
    @State private var observer: Any?

    private var tint: Color { onAccent ? Theme.onAccent : Theme.accent }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: toggle) {
                Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill")
                    .font(.title)
                    .foregroundStyle(tint)
                    .frame(minWidth: Theme.Metrics.minTouch, minHeight: Theme.Metrics.minTouch)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(L10n.t(playing ? "chat.voice.pause" : "chat.voice.play"))
            VStack(alignment: .leading, spacing: 4) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(tint.opacity(0.25))
                        Capsule().fill(tint).frame(width: geo.size.width * progress)
                    }
                }
                .frame(height: 4)
                Text(length).font(Theme.Fonts.caption2).monospacedDigit().foregroundStyle(tint.opacity(0.8))
            }
            .frame(width: 140)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L10n.t("chat.voice"))
        .onDisappear { stop() }
    }

    private var length: String {
        guard let ms = durationMs else { return "" }
        let total = ms / 1000
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func toggle() {
        if playing { player?.pause(); playing = false; return }
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        if player == nil {
            let item = AVPlayerItem(url: url)
            let player = AVPlayer(playerItem: item)
            observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.2, preferredTimescale: 600), queue: .main) { time in
                let total = item.duration.seconds.isFinite ? item.duration.seconds : Double(durationMs ?? 0) / 1000
                progress = total > 0 ? min(1, time.seconds / total) : 0
                if progress >= 1 { playing = false; player.seek(to: .zero); progress = 0 }
            }
            self.player = player
        }
        player?.play()
        playing = true
    }

    private func stop() {
        player?.pause()
        if let observer { player?.removeTimeObserver(observer) }
        observer = nil
        player = nil
        playing = false
    }
}

/// "New message": choose the site (one of my accounts), find a person, open the conversation with them.
struct NewChatSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let open: (Conversation) -> Void

    @State private var site: Site = .teswirler
    @State private var query = ""
    @State private var people: [Author] = []
    @State private var searching = false
    @State private var starting: String?
    @State private var error: String?

    private var sites: [Site] {
        Site.allCases.filter { model.account($0) != nil && model.clients[$0]?.capabilities.chatPeopleSearch == true }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if sites.isEmpty {
                    EmptyStateView(systemImage: "person.crop.circle.badge.questionmark", title: L10n.t("chat.new.signIn"))
                        .padding(.top, 40)
                    Spacer()
                } else {
                    VStack(spacing: 10) {
                        if sites.count > 1 {
                            Picker(L10n.t("chat.new.site"), selection: $site) {
                                ForEach(sites, id: \.self) { Text($0.displayName).tag($0) }
                            }
                            .pickerStyle(.segmented)
                        }
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted)
                            TextField(L10n.t("chat.new.placeholder"), text: $query)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                        if let error { Text(error).font(Theme.Fonts.footnote).foregroundStyle(Theme.danger) }
                    }
                    .padding(Theme.Metrics.rowPadding)
                    List {
                        if searching { ProgressView().frame(maxWidth: .infinity).padding(20).feedRow() }
                        ForEach(people, id: \.username) { person in
                            PersonRow(person: person, site: site) { Task { await start(person) } }
                                .overlay(alignment: .trailing) {
                                    if starting == person.username { ProgressView().padding(.trailing, 20) }
                                }
                                .feedRow()
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .environment(\.defaultMinListRowHeight, 0)
                }
            }
            .background(Theme.bg)
            .navigationTitle(L10n.t("chat.new"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.t("action.close")) { dismiss() } }
            }
            .onAppear { if let first = sites.first, !sites.contains(site) { site = first } }
            .task(id: "\(site.rawValue)|\(query)") {
                let text = query.trimmingCharacters(in: .whitespaces)
                guard text.count >= 2 else { people = []; return }
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard !Task.isCancelled, let client = model.clients[site] else { return }
                searching = true
                defer { searching = false }
                do {
                    let found = try await client.chatPeople(text)
                    guard !Task.isCancelled else { return }
                    let me = model.account(site)?.username.lowercased()
                    people = found.filter { $0.username.lowercased() != me }
                    error = nil
                } catch {
                    if !Task.isCancelled { self.error = APIError.from(error).userMessage }
                }
            }
        }
    }

    private func start(_ person: Author) async {
        guard let client = model.clients[site], starting == nil else { return }
        starting = person.username
        defer { starting = nil }
        let profile = Profile(site: site, userID: person.id, username: person.username, name: person.name,
                              avatarURL: person.avatarURL, canMessage: true, tabs: [],
                              webURL: site.webBase.appendingPathComponent("@" + person.username))
        do {
            let conversation = try await client.startConversation(with: profile)
            dismiss()
            open(conversation)
        } catch {
            self.error = APIError.from(error).userMessage
        }
    }
}
