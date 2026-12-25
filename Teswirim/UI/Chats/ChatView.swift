import SwiftUI
import UIKit
import PhotosUI

/// One conversation. History and replies always go through the API of the conversation's own site,
/// and the header shows which account the reply will be sent from.
struct ChatView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openRoute) private var openRoute
    let conversation: Conversation

    @State private var messages: [ChatMessage] = []
    @State private var olderCursor: String?
    @State private var error: String?
    @State private var loadGate: DestinationLoadGate
    @State private var text = ""
    @State private var sending = false
    @State private var files: [OutgoingFile] = []
    @State private var picker: [PhotosPickerItem] = []
    @State private var importError: String?
    @State private var replyingTo: ChatMessage?
    /// Photos and quote of messages still unsent, by client id, so "retry" resends the same content.
    @State private var outbox: [String: OutgoingMessage] = [:]
    @State private var typing: TypingSession?
    @State private var deleting: ChatMessage?
    @State private var actionError: String?
    @State private var atBottom = true
    @FocusState private var focused: Bool

    init(conversation: Conversation) {
        self.conversation = conversation
        _loadGate = State(initialValue: DestinationLoadGate(site: conversation.key.site))
    }

    private var site: Site { conversation.key.site }
    private var loading: Bool { loadGate.isLoading }
    private var activeConversation: Conversation { model.chats.conversations[conversation.key] ?? conversation }
    private var client: SiteClient? { model.clients[site] }
    private var caps: SiteCapabilities? { client?.capabilities }

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            if isPendingRequest {
                requestBanner
                Hairline()
            }
            ScrollViewReader { proxy in
                ZStack(alignment: .bottomTrailing) {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            if olderCursor != nil {
                                Button(L10n.t("chat.older")) { Task { await loadOlder() } }
                                    .buttonStyle(PillButtonStyle(kind: .secondary)).padding(8)
                            }
                            if let error {
                                VStack(spacing: 10) {
                                    Text(error).font(Theme.Fonts.footnote).foregroundStyle(loadGate.failure == .notFound ? Theme.fg : Theme.danger)
                                        .multilineTextAlignment(.center)
                                    HStack(spacing: 10) {
                                        if loadGate.failure == .signInRequired {
                                            Button(L10n.f("login.button.site", site.displayName)) { model.loginSite = site }
                                                .buttonStyle(PillButtonStyle(kind: .primary))
                                        }
                                        Button(L10n.t("action.retry")) { Task { await load() } }
                                            .buttonStyle(PillButtonStyle(kind: .secondary))
                                    }
                                }
                                .padding(12)
                            }
                            if messages.isEmpty && !loading && error == nil {
                                Text(L10n.t("chat.empty")).font(Theme.Fonts.subheadline).foregroundStyle(Theme.muted).padding(32)
                            }
                            ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                                if let day = dayLabel(at: index) {
                                    Text(day).font(Theme.Fonts.captionSemibold).foregroundStyle(Theme.muted)
                                        .padding(.horizontal, 10).padding(.vertical, 4)
                                        .background(Theme.surface, in: Capsule())
                                        .padding(.vertical, 8)
                                }
                                let ends = endsRun(at: index)
                                MessageBubble(message: message, site: site,
                                              showSender: isGroup && !message.isMine && startsRun(at: index),
                                              showStatus: ends || message.delivery != .sent || !message.reactions.isEmpty,
                                              onReply: canQuote(message) ? {
                                                  withAnimation(.spring(duration: 0.22)) { replyingTo = message }
                                                  focused = true
                                              } : nil,
                                              reactions: canAct(on: message) ? (caps?.chatReactions ?? []) : [],
                                              onReact: { emoji in Task { await react(message, emoji) } },
                                              onDelete: canDelete(message) ? { deleting = message } : nil) {
                                    Task { await resend(message) }
                                }
                                .padding(.bottom, ends ? 8 : 2)
                                .id(message.id)
                            }
                            Color.clear
                                .frame(height: 1)
                                .id("chat-bottom")
                                .onAppear { atBottom = true }
                                .onDisappear { atBottom = false }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .defaultScrollAnchor(.bottom)
                    .onChange(of: messages.last?.id) { old, id in
                        guard let id else { return }
                        if old == nil {
                            proxy.scrollTo(id, anchor: .bottom)
                        } else if atBottom || messages.last?.isMine == true {
                            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .bottom) }
                        }
                    }

                    if !atBottom && messages.count > 6 {
                        Button {
                            Haptics.light()
                            withAnimation(.easeOut(duration: 0.25)) {
                                proxy.scrollTo("chat-bottom", anchor: .bottom)
                            }
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(Theme.Fonts.subheadlineSemibold)
                                .foregroundStyle(Theme.fg)
                                .frame(width: Theme.Metrics.minTouch, height: Theme.Metrics.minTouch)
                                .background(.ultraThinMaterial, in: Circle())
                                .overlay(Circle().stroke(Theme.border.opacity(0.45), lineWidth: 0.5))
                                .shadow(color: .black.opacity(0.14), radius: 8, y: 2)
                        }
                        .padding(.trailing, 14)
                        .padding(.bottom, 10)
                        .accessibilityLabel(L10n.t("a11y.scrollToBottom"))
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                    }
                }
                .animation(.easeOut(duration: 0.18), value: atBottom)
            }
            Hairline()
            composer
        }
        .background(Theme.bg)
        .navigationTitle(activeConversation.title)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: model.signInRevision(site)) { _, revision in
            if loadGate.didSignIn(on: site, revision: revision) {
                Task { await load() }
            }
        }
        .confirmationDialog(L10n.t("chat.deleteConfirm"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button(L10n.t("chat.delete"), role: .destructive) {
                if let message = deleting { Task { await delete(message) } }
                deleting = nil
            }
            Button(L10n.t("action.cancel"), role: .cancel) { deleting = nil }
        }
        .alert(L10n.t("chat.actionFailed"), isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
        .task {
            if let client, caps?.chatTyping == true, model.account(site) != nil {
                let session = TypingSession(client: client, conversation: conversation.key)
                session.onActivity = { Task { await refreshLatest() } }
                typing = session
                Task { await session.start() }
            }
        }
        .onDisappear { typing?.stop() }
        .onChange(of: text) { _, value in if !value.isEmpty { typing?.userIsTyping() } }
        .task {
            await load()
            // Lightweight polling while the chat is open (neither site exposes a documented push channel).
            while !Task.isCancelled {
                // Neither site offers the app a realtime channel; a short poll keeps new messages and read ticks fresh.
                // With the realtime channel up, polling is only a safety net.
                try? await Task.sleep(nanoseconds: typing?.live == true ? 20_000_000_000 : 5_000_000_000)
                if !Task.isCancelled { await refreshLatest() }
            }
        }
    }

    private var isGroup: Bool { conversation.peer == nil }

    @State private var requestAnswered = false
    @State private var answering = false

    private var isPendingRequest: Bool {
        conversation.isRequest && !requestAnswered && (caps?.chatRequests ?? false) && model.account(site) != nil
    }

    /// Message request (Makalam `requests` folder): accept moves it to the chats, decline removes it.
    private var requestBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.t("chat.request.title")).font(Theme.Fonts.subheadlineSemibold).foregroundStyle(Theme.fg)
            Text(L10n.f("chat.request.text", conversation.peer?.displayName ?? conversation.title))
                .font(Theme.Fonts.footnote).foregroundStyle(Theme.muted)
            HStack(spacing: 10) {
                Button(L10n.t("chat.request.accept")) { Task { await answerRequest(true) } }
                    .buttonStyle(PillButtonStyle(kind: .primary))
                Button(L10n.t("chat.request.decline"), role: .destructive) { Task { await answerRequest(false) } }
                    .buttonStyle(PillButtonStyle(kind: .secondary))
            }
            .disabled(answering)
        }
        .padding(Theme.Metrics.rowPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface)
    }

    @Environment(\.dismiss) private var dismissChat

    private func answerRequest(_ accept: Bool) async {
        guard let client else { return }
        answering = true
        defer { answering = false }
        do {
            try await client.answerRequest(conversation.key, accept: accept)
            requestAnswered = true
            await model.chats.reload(site, signedIn: true)
            if !accept { dismissChat() }
        } catch {
            actionError = APIError.from(error).userMessage
        }
    }

    /// Date chip above the first message of each day.
    private func dayLabel(at index: Int) -> String? {
        guard let date = messages[index].createdAt else { return nil }
        if index > 0, let previous = messages[index - 1].createdAt, Calendar.current.isDate(previous, inSameDayAs: date) {
            return nil
        }
        if Calendar.current.isDateInToday(date) { return L10n.t("chat.today") }
        if Calendar.current.isDateInYesterday(date) { return L10n.t("chat.yesterday") }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    /// First message of a run from the same sender (sender name is shown once per run in groups).
    private func startsRun(at index: Int) -> Bool {
        index == 0 || messages[index - 1].senderName != messages[index].senderName || messages[index - 1].isMine
    }

    /// Last message of a consecutive run from the same sender within 3 minutes.
    private func endsRun(at index: Int) -> Bool {
        guard index + 1 < messages.count else { return true }
        let cur = messages[index], next = messages[index + 1]
        if cur.isMine != next.isMine || cur.senderName != next.senderName { return true }
        if let a = cur.createdAt, let b = next.createdAt {
            if !Calendar.current.isDate(a, inSameDayAs: b) || b.timeIntervalSince(a) > 180 { return true }
        }
        return false
    }

    private var header: some View {
        HStack(spacing: 8) {
            if let peer = conversation.peer {
                AvatarView(url: peer.avatarURL, name: peer.displayName, size: 28)
                    .onTapGesture { openRoute(.profile(site, peer.username)) }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel(L10n.f("chat.openProfile", peer.displayName))
            }
            SourceBadge(site: site)
            if typing?.peerTyping == true {
                Text(L10n.f("chat.typing", conversation.peer?.displayName ?? conversation.title))
                    .font(Theme.Fonts.footnoteSemibold).foregroundStyle(Theme.accent).lineLimit(1)
                    .transition(.opacity)
            } else if let account = model.account(site) {
                Text(L10n.f("chat.sendingAs", account.username, site.displayName))
                    .font(Theme.Fonts.footnote).foregroundStyle(Theme.muted).lineLimit(1)
            } else {
                Text(L10n.f("chats.signedOut", site.displayName)).font(Theme.Fonts.footnote).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Metrics.rowPadding)
        .padding(.vertical, 8)
        .background(Theme.surface)
    }

    /// Reactions and deletion work on stored messages only (Makalam addresses them by `seq`).
    private func canAct(on message: ChatMessage) -> Bool {
        model.account(site) != nil && message.delivery == .sent && !message.isDeleted && !message.id.hasPrefix("local:")
            && (site != .makalam || message.seq != nil)
    }

    private func canDelete(_ message: ChatMessage) -> Bool {
        (caps?.chatDelete ?? false) && message.isMine && canAct(on: message)
    }

    /// Toggles my reaction at once, then keeps what the site answers (or what the next refresh brings).
    private func react(_ message: ChatMessage, _ emoji: String) async {
        guard let client, let index = messages.firstIndex(where: { $0.id == message.id }) else { return }
        Haptics.light()
        let before = messages[index].reactions
        let on = !before.contains { $0.emoji == emoji && $0.mine }
        messages[index].reactions = Self.toggled(before, emoji: emoji, on: on)
        do {
            if let server = try await client.react(to: message, emoji: emoji, on: on),
               let current = messages.firstIndex(where: { $0.id == message.id }) {
                messages[current].reactions = server
            }
        } catch {
            if let current = messages.firstIndex(where: { $0.id == message.id }) { messages[current].reactions = before }
            actionError = APIError.from(error).userMessage
        }
    }

    static func toggled(_ reactions: [Reaction], emoji: String, on: Bool) -> [Reaction] {
        var list = reactions
        if let i = list.firstIndex(where: { $0.emoji == emoji }) {
            let count = max(0, list[i].count + (on ? 1 : -1))
            if count == 0 { list.remove(at: i) } else { list[i] = Reaction(emoji: emoji, count: count, mine: on) }
        } else if on {
            list.append(Reaction(emoji: emoji, count: 1, mine: true))
        }
        return list
    }

    private func delete(_ message: ChatMessage) async {
        guard let client else { return }
        do {
            try await client.deleteMessage(message)
            if let index = messages.firstIndex(where: { $0.id == message.id }) {
                messages[index].isDeleted = true
                messages[index].text = L10n.t("chat.deleted")
                messages[index].attachments = []
                messages[index].reactions = []
            }
        } catch {
            actionError = APIError.from(error).userMessage
        }
    }

    /// Quoting needs the site's support and a stored message (Makalam quotes by `seq`).
    private func canQuote(_ message: ChatMessage) -> Bool {
        (caps?.chatReplies ?? false) && message.delivery == .sent && !message.isDeleted && (site != .makalam || message.seq != nil)
    }

    private var canSend: Bool {
        !sending && model.account(site) != nil
            && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let reply = replyingTo {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 2).fill(Theme.accent).frame(width: 3, height: 32)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(reply.isMine ? L10n.t("chat.replyToSelf") : L10n.f("chat.replyTo", reply.senderName ?? conversation.title))
                            .font(Theme.Fonts.captionSemibold).foregroundStyle(Theme.accent)
                        Text(reply.text.isEmpty ? L10n.t("chat.attachment.photo") : reply.text)
                            .font(Theme.Fonts.footnote).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                    Spacer()
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) { replyingTo = nil }
                    } label: {
                        Image(systemName: "xmark")
                            .font(Theme.Fonts.captionSemibold)
                            .frame(minWidth: Theme.Metrics.minTouch, minHeight: Theme.Metrics.minTouch)
                            .contentShape(Rectangle())
                    }
                    .foregroundStyle(Theme.muted)
                    .accessibilityLabel(L10n.t("action.cancel"))
                }
                .padding(.leading, 8)
                .padding(.trailing, 2)
                .padding(.vertical, 2)
                .background(Theme.surface.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if !files.isEmpty {
                PendingPhotosStrip(files: files) { files.remove(at: $0) }
            }
            if let importError {
                Text(importError).font(Theme.Fonts.caption).foregroundStyle(Theme.danger)
            }
            HStack(alignment: .bottom, spacing: 6) {
                if let caps, caps.chatPhotos, model.account(site) != nil {
                    PhotosPicker(selection: $picker, maxSelectionCount: max(1, caps.chatMaxPhotos - files.count),
                                 matching: caps.chatVideos ? .any(of: [.images, .videos]) : .images) {
                        Image(systemName: "photo").font(.title3).foregroundStyle(Theme.accent)
                            .frame(minWidth: Theme.Metrics.minTouch, minHeight: Theme.Metrics.minTouch)
                            .contentShape(Rectangle())
                    }
                    .disabled(sending || files.count >= caps.chatMaxPhotos)
                    .accessibilityLabel(L10n.t("chat.addPhoto"))
                }
                TextField(L10n.f("chat.placeholder", site.displayName), text: $text, axis: .vertical)
                    .font(Theme.Fonts.body)
                    .lineLimit(1...5)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20))
                    .focused($focused)
                Button {
                    Haptics.light()
                    Task { await send() }
                } label: {
                    Image(systemName: "arrow.up")
                        .font(Theme.Fonts.callout.weight(.bold))
                        .foregroundStyle(Theme.onAccent)
                        .frame(width: 36, height: 36)
                        .background(Theme.accent, in: Circle())
                        .frame(minWidth: Theme.Metrics.minTouch, minHeight: Theme.Metrics.minTouch)
                        .contentShape(Rectangle())
                }
                .disabled(!canSend)
                .opacity(canSend ? 1 : 0.4)
                .accessibilityLabel(L10n.f("chat.send", site.displayName))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
        .onChange(of: picker) { _, items in
            guard !items.isEmpty, let caps else { return }
            Task {
                let result = await PhotoImport.files(items, maxImageBytes: caps.maxImageBytes,
                                                     videos: caps.chatVideos, maxVideoBytes: caps.chatMaxVideoBytes)
                files = Array((files + result.files).prefix(caps.chatMaxPhotos))
                importError = result.error
                picker = []
            }
        }
    }

    // MARK: Loading

    private func load() async {
        guard let client else { return }
        let generation = loadGate.beginLoad(signInRevision: model.signInRevision(site))
        do {
            let page = try await client.messages(in: conversation.key, olderThan: nil)
            guard loadGate.finishSuccess(generation: generation) == .apply else { return }
            merge(page.messages)
            olderCursor = page.olderCursor
            error = nil
            await client.markRead(conversation.key, upTo: page.messages.last)
            model.chats.update(conversation.key, lastMessage: nil, read: true)
        } catch {
            let parsed = DestinationFailure(error: error)
            switch loadGate.finishFailure(parsed, generation: generation) {
            case .ignored:
                return
            case .retryForNewSignIn:
                await load()
                return
            case .apply:
                switch parsed {
                case .notFound: self.error = L10n.t("dest.deleted.chat")
                case .signInRequired: self.error = L10n.t("dest.sessionExpired")
                case .other(let message): self.error = message
                }
            }
        }
    }

    private func refreshLatest() async {
        guard let client, !sending else { return }
        guard let page = try? await client.messages(in: conversation.key, olderThan: nil) else { return }
        let known = Set(messages.map(\.id))
        merge(page.messages)
        // New messages from the other side arrived while the chat is open: they are read now.
        if let last = page.messages.last(where: { !$0.isMine }), !known.contains(last.id) {
            typing?.peerSentMessage()
            await client.markRead(conversation.key, upTo: page.messages.last)
            model.chats.update(conversation.key, lastMessage: page.messages.last, read: true)
        }
    }

    private func loadOlder() async {
        guard let client, let cursor = olderCursor else { return }
        do {
            let page = try await client.messages(in: conversation.key, olderThan: cursor)
            merge(page.messages)
            olderCursor = page.olderCursor
        } catch {
            self.error = APIError.from(error).userMessage
        }
    }

    /// Server messages replace local placeholders with the same client id; order by time/seq.
    private func merge(_ incoming: [ChatMessage]) {
        var byID = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        for var m in incoming {
            if let cid = m.clientID, let local = byID.values.first(where: { $0.clientID == cid && $0.id != m.id }) {
                byID[local.id] = nil
            }
            // "Read" never goes back to "sent" (a refresh may come without the read state).
            if byID[m.id]?.isReadByPeer == true { m.isReadByPeer = true }
            byID[m.id] = m
        }
        // One consistent order: by time, then by the site's sequence number (Makalam), then by id.
        messages = byID.values.sorted {
            let a = $0.createdAt ?? .distantFuture, b = $1.createdAt ?? .distantFuture
            if a != b { return a < b }
            if let x = $0.seq, let y = $1.seq, x != y { return x < y }
            return $0.id < $1.id
        }
    }

    // MARK: Sending

    private func send() async {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend else { return }
        sending = true
        let outgoing = OutgoingMessage(text: body, files: files, replyTo: replyingTo)
        text = ""
        files = []
        importError = nil
        replyingTo = nil
        let clientID = UUID().uuidString.lowercased()
        outbox[clientID] = outgoing
        messages.append(placeholder(for: outgoing, clientID: clientID))
        let result = await ChatSendCoordinator().send(outgoing, to: conversation.key, clientID: clientID, using: model.clients)
        replace(placeholderID: "local:\(clientID)", with: result)
        if result.delivery == .sent {
            outbox[clientID] = nil
            model.chats.update(conversation.key, lastMessage: result, read: true)
        }
        sending = false
    }

    /// Local bubble while sending: the text, a photo count, and the quoted message.
    private func placeholder(for outgoing: OutgoingMessage, clientID: String) -> ChatMessage {
        var text = outgoing.text
        if !outgoing.files.isEmpty {
            let label = L10n.t(outgoing.videos.isEmpty ? "chat.attachment.photo" : "chat.attachment.video")
            let files = label + (outgoing.files.count > 1 ? " ×\(outgoing.files.count)" : "")
            text = text.isEmpty ? files : files + "\n" + text
        }
        return ChatMessage(id: "local:\(clientID)", conversation: conversation.key, text: text, createdAt: Date(),
                           isMine: true, clientID: clientID, delivery: .sending,
                           replyTo: outgoing.replyTo.map { ReplyPreview(senderName: $0.senderName, text: $0.text) })
    }

    private func resend(_ message: ChatMessage) async {
        guard !sending, let clientID = message.clientID else { return }
        sending = true
        var retry = message
        retry.delivery = .sending
        replace(placeholderID: message.id, with: retry)
        // Makalam de-duplicates by client_id, so its retry reuses it; Teswirler gets a fresh attempt.
        let id = site == .makalam ? clientID : UUID().uuidString.lowercased()
        let outgoing = outbox[clientID] ?? OutgoingMessage(text: message.text)
        let result = await ChatSendCoordinator().send(outgoing, to: conversation.key, clientID: id, using: model.clients)
        replace(placeholderID: retry.id, with: result)
        if result.delivery == .sent { outbox[clientID] = nil }
        sending = false
    }

    private func replace(placeholderID: String, with message: ChatMessage) {
        if let index = messages.firstIndex(where: { $0.id == placeholderID }) {
            messages[index] = message
        } else {
            messages.append(message)
        }
        merge([])
    }
}

struct MessageBubble: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let site: Site
    var showSender = false
    var showStatus = true
    var onReply: (() -> Void)? = nil
    /// Quick reactions of the site (empty when reacting is not possible here).
    var reactions: [String] = []
    var onReact: (String) -> Void = { _ in }
    var onDelete: (() -> Void)? = nil
    let retry: () -> Void

    @State private var dragOffset: CGFloat = 0
    @State private var swipeTriggered = false
    @State private var isHorizontalDrag: Bool? = nil

    private let replyThreshold: CGFloat = 46

    var body: some View {
        let progress = min(1, abs(dragOffset) / replyThreshold)
        ZStack(alignment: .trailing) {
            if onReply != nil && dragOffset < -4 {
                Image(systemName: "arrowshape.turn.up.left.fill")
                    .font(Theme.Fonts.footnoteSemibold)
                    .foregroundStyle(swipeTriggered ? Theme.onAccent : Theme.accent)
                    .frame(width: 32, height: 32)
                    .background(swipeTriggered ? Theme.accent : Theme.surface, in: Circle())
                    .overlay(Circle().stroke(Theme.accent.opacity(swipeTriggered ? 0 : 0.35), lineWidth: 1))
                    .scaleEffect(0.6 + 0.4 * progress)
                    .opacity(Double(progress))
                    .padding(.trailing, 4)
                    .accessibilityHidden(true)
            }

            HStack(alignment: .bottom) {
                if message.isMine { Spacer(minLength: 48) }
                VStack(alignment: message.isMine ? .trailing : .leading, spacing: 3) {
                    if showSender, let name = message.senderName {
                        Text(name).font(Theme.Fonts.captionSemibold).foregroundStyle(Theme.muted).padding(.horizontal, 6)
                    }
                    bubble
                        .onTapGesture(count: 2) {
                            if !message.isDeleted && reactions.contains("❤️") {
                                onReact("❤️")
                            }
                        }
                        .contextMenu {
                            if !reactions.isEmpty {
                                ControlGroup {
                                    ForEach(reactions, id: \.self) { emoji in
                                        Button(emoji) { onReact(emoji) }
                                    }
                                }
                                .controlGroupStyle(.compactMenu)
                            }
                            if let onReply {
                                Button(action: onReply) { Label(L10n.t("reply.action"), systemImage: "arrowshape.turn.up.left") }
                            }
                            if !message.text.isEmpty && !message.isDeleted {
                                Button {
                                    UIPasteboard.general.string = message.text
                                    Haptics.light()
                                    model.showToast(L10n.t("toast.copied"))
                                } label: {
                                    Label(L10n.t("action.copy"), systemImage: "doc.on.doc")
                                }
                            }
                            ForEach(Array(message.attachments.enumerated()), id: \.offset) { _, media in
                                ShareLink(item: media.url) { Label(L10n.t("action.share"), systemImage: "square.and.arrow.up") }
                            }
                            if let onDelete {
                                Button(role: .destructive, action: onDelete) { Label(L10n.t("chat.delete"), systemImage: "trash") }
                            }
                        }
                    if !message.reactions.isEmpty {
                        HStack(spacing: 4) {
                            ForEach(message.reactions, id: \.emoji) { reaction in
                                Text(reaction.count > 1 ? "\(reaction.emoji) \(reaction.count)" : reaction.emoji)
                                    .font(Theme.Fonts.footnote)
                                    .padding(.horizontal, 8).padding(.vertical, 4)
                                    .background(reaction.mine ? Theme.accent.opacity(0.18) : Theme.surface, in: Capsule())
                                    .overlay(Capsule().stroke(reaction.mine ? Theme.accent : Theme.border, lineWidth: 1))
                                    .onTapGesture { if !reactions.isEmpty { onReact(reaction.emoji) } }
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if showStatus {
                        status
                    }
                }
                if !message.isMine { Spacer(minLength: 48) }
            }
            .offset(x: dragOffset)
            .contentShape(Rectangle())
            .simultaneousGesture(swipeToReplyGesture)
        }
    }

    private var swipeToReplyGesture: some Gesture {
        DragGesture(minimumDistance: 16, coordinateSpace: .local)
            .onChanged { value in
                guard onReply != nil else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                if isHorizontalDrag == nil {
                    guard abs(dx) > 8 || abs(dy) > 8 else { return }
                    // Lock only for clear leftward horizontal swipes (never steals vertical scroll or back-swipe).
                    isHorizontalDrag = dx < 0 && abs(dx) > abs(dy) * 1.35
                }
                guard isHorizontalDrag == true else { return }
                let clamped = max(-72, min(0, dx * 0.72))
                dragOffset = clamped
                if clamped <= -replyThreshold && !swipeTriggered {
                    swipeTriggered = true
                    Haptics.light()
                } else if clamped > -replyThreshold && swipeTriggered {
                    swipeTriggered = false
                }
            }
            .onEnded { _ in
                let shouldReply = swipeTriggered
                withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                    dragOffset = 0
                }
                swipeTriggered = false
                isHorizontalDrag = nil
                if shouldReply {
                    onReply?()
                }
            }
    }

    private var foreground: Color { message.isMine ? Theme.onAccent : Theme.fg }

    private var bubble: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let reply = message.replyTo {
                HStack(spacing: 6) {
                    Rectangle().fill(message.isMine ? Theme.onAccent.opacity(0.6) : Theme.accent).frame(width: 3)
                    VStack(alignment: .leading, spacing: 1) {
                        if let name = reply.senderName {
                            Text(name).font(Theme.Fonts.captionSemibold)
                        }
                        Text(reply.text).font(Theme.Fonts.footnote).lineLimit(2)
                    }
                    .foregroundStyle(foreground.opacity(0.85))
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if !message.attachments.isEmpty {
                let visual = message.attachments.filter { $0.kind != .audio }
                ForEach(Array(message.attachments.filter { $0.kind == .audio }.enumerated()), id: \.offset) { _, voice in
                    VoiceNoteView(url: voice.url, durationMs: voice.durationMs, onAccent: message.isMine)
                }
                ForEach(Array(visual.enumerated()), id: \.offset) { index, media in
                    MediaTile(media: media, points: 240)
                        .frame(width: 220, height: media.isVideo ? 140 : 220 / (media.aspectRatio ?? 1).clamped(0.6, 1.8))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .onTapGesture { model.showMedia(visual, at: index) }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel(media.isVideo ? L10n.t("a11y.video") : L10n.t("a11y.image"))
                }
            }
            if message.isDeleted {
                Label(L10n.t("chat.deleted"), systemImage: "nosign").font(Theme.Fonts.subheadline.italic())
                    .foregroundStyle(foreground.opacity(0.7))
            } else if !message.text.isEmpty {
                RichText(message.text, site: site, onAccent: message.isMine)
                    .font(Theme.Fonts.callout)
                    .foregroundStyle(foreground)
                    .tint(message.isMine ? Theme.onAccent : Theme.accent)
            }
            // Cards the site attached: link previews and a post shared into the chat.
            ForEach(message.linkCards, id: \.url) { card in
                LinkCardView(link: card)
                    .background(Theme.bg, in: RoundedRectangle(cornerRadius: Theme.Metrics.radius))
                    .frame(maxWidth: 260)
            }
            if let shared = message.sharedPost {
                QuoteCard(quote: shared)
                    .background(Theme.bg, in: RoundedRectangle(cornerRadius: Theme.Metrics.radius))
                    .frame(maxWidth: 260)
            }
        }
        .padding(.horizontal, message.attachments.isEmpty ? 12 : 6)
        .padding(.vertical, message.attachments.isEmpty ? 8 : 6)
        .background(message.isMine ? Theme.accent : Theme.surface, in: RoundedRectangle(cornerRadius: 18))
    }

    @ViewBuilder
    private var status: some View {
        HStack(spacing: 4) {
            if let date = message.createdAt {
                // 24-hour clock in the phone's time zone, as both sites show it.
                Text(date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))
                    .monospacedDigit()
            }
            if message.isMine {
                switch message.delivery {
                case .sending:
                    Image(systemName: "clock"); Text(L10n.t("chat.status.sending"))
                case .sent where message.isReadByPeer:
                    // Two ticks in the accent colour: seen by the other side.
                    HStack(spacing: -5) {
                        Image(systemName: "checkmark")
                        Image(systemName: "checkmark")
                    }
                    .foregroundStyle(Theme.accent)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(L10n.t("chat.status.read"))
                case .sent:
                    Image(systemName: "checkmark").accessibilityLabel(L10n.t("chat.status.sent"))
                case .failed(let reason):
                    Image(systemName: "exclamationmark.circle").foregroundStyle(Theme.danger)
                    Text(reason).foregroundStyle(Theme.danger).lineLimit(1)
                    Button(L10n.t("action.retry"), action: retry).font(Theme.Fonts.captionSemibold)
                case .unknown:
                    Image(systemName: "questionmark.circle").foregroundStyle(Theme.warn)
                    Text(L10n.t("chat.status.unknown")).foregroundStyle(Theme.warn)
                    Button(L10n.t("action.retry"), action: retry).font(Theme.Fonts.captionSemibold)
                }
            }
        }
        .font(Theme.Fonts.caption2)
        .foregroundStyle(Theme.muted)
        .padding(.horizontal, 4)
    }
}

private extension CGFloat {
    func clamped(_ low: CGFloat, _ high: CGFloat) -> CGFloat { Swift.min(Swift.max(self, low), high) }
}
