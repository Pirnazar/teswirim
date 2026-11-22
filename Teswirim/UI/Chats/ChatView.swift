import SwiftUI

/// One conversation. History and replies always go through the API of the conversation's own site,
/// and the header shows which account the reply will be sent from.
struct ChatView: View {
    @Environment(AppModel.self) private var model
    let conversation: Conversation

    @State private var messages: [ChatMessage] = []
    @State private var olderCursor: String?
    @State private var loading = false
    @State private var error: String?
    @State private var text = ""
    @State private var sending = false
    @FocusState private var focused: Bool

    private var site: Site { conversation.key.site }
    private var client: SiteClient? { model.clients[site] }

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 6) {
                        if olderCursor != nil {
                            Button(L10n.t("chat.older")) { Task { await loadOlder() } }
                                .buttonStyle(PillButtonStyle(kind: .secondary)).padding(8)
                        }
                        if let error {
                            Text(error).font(.system(size: 13)).foregroundStyle(Theme.danger).padding(8)
                        }
                        ForEach(messages) { message in
                            MessageBubble(message: message) { Task { await resend(message) } }
                                .id(message.id)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                .onChange(of: messages.last?.id) { _, id in
                    if let id { withAnimation { proxy.scrollTo(id, anchor: .bottom) } }
                }
            }
            Hairline()
            composer
        }
        .background(Theme.bg)
        .navigationTitle(conversation.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await load()
            // Lightweight polling while the chat is open (neither site exposes a documented push channel).
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                if !Task.isCancelled { await refreshLatest() }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            SourceBadge(site: site)
            if let account = model.account(site) {
                Text(L10n.f("chat.sendingAs", account.username, site.displayName))
                    .font(.system(size: 13)).foregroundStyle(Theme.muted).lineLimit(1)
            } else {
                Text(L10n.f("chats.signedOut", site.displayName)).font(.system(size: 13)).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Metrics.rowPadding)
        .padding(.vertical, 8)
        .background(Theme.surface)
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(L10n.f("chat.placeholder", site.displayName), text: $text, axis: .vertical)
                .lineLimit(1...5)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20))
                .focused($focused)
            Button {
                Task { await send() }
            } label: {
                Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Theme.onAccent)
                    .frame(width: 36, height: 36)
                    .background(Theme.accent, in: Circle())
            }
            .disabled(sending || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.account(site) == nil)
            .opacity(sending || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.4 : 1)
            .accessibilityLabel(L10n.f("chat.send", site.displayName))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.bg)
    }

    // MARK: Loading

    private func load() async {
        guard let client else { return }
        loading = true
        defer { loading = false }
        do {
            let page = try await client.messages(in: conversation.key, olderThan: nil)
            merge(page.messages)
            olderCursor = page.olderCursor
            error = nil
            await client.markRead(conversation.key, upTo: page.messages.last)
            model.chats.update(conversation.key, lastMessage: nil, read: true)
        } catch {
            self.error = APIError.from(error).userMessage
        }
    }

    private func refreshLatest() async {
        guard let client, !sending else { return }
        if let page = try? await client.messages(in: conversation.key, olderThan: nil) {
            merge(page.messages)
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
        for m in incoming {
            if let cid = m.clientID, let local = byID.values.first(where: { $0.clientID == cid && $0.id != m.id }) {
                byID[local.id] = nil
            }
            byID[m.id] = m
        }
        messages = byID.values.sorted {
            if let a = $0.seq, let b = $1.seq { return a < b }
            return ($0.createdAt ?? .distantFuture) < ($1.createdAt ?? .distantFuture)
        }
    }

    // MARK: Sending

    private func send() async {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !sending else { return }
        sending = true
        text = ""
        let clientID = UUID().uuidString.lowercased()
        let placeholder = ChatMessage(id: "local:\(clientID)", conversation: conversation.key, text: body, createdAt: Date(),
                                      isMine: true, clientID: clientID, delivery: .sending)
        messages.append(placeholder)
        let result = await ChatSendCoordinator().send(body, to: conversation.key, clientID: clientID, using: model.clients)
        replace(placeholderID: placeholder.id, with: result)
        if result.delivery == .sent { model.chats.update(conversation.key, lastMessage: result, read: true) }
        sending = false
    }

    private func resend(_ message: ChatMessage) async {
        guard !sending, let clientID = message.clientID else { return }
        sending = true
        var retry = message
        retry.delivery = .sending
        replace(placeholderID: message.id, with: retry)
        // Makalam de-duplicates by client_id, so its retry reuses it; Teswirler gets a fresh attempt.
        let id = site == .makalam ? clientID : UUID().uuidString.lowercased()
        let result = await ChatSendCoordinator().send(message.text, to: conversation.key, clientID: id, using: model.clients)
        replace(placeholderID: retry.id, with: result)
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
    let message: ChatMessage
    let retry: () -> Void

    var body: some View {
        HStack {
            if message.isMine { Spacer(minLength: 48) }
            VStack(alignment: message.isMine ? .trailing : .leading, spacing: 3) {
                Text(message.text)
                    .font(.system(size: 15))
                    .foregroundStyle(message.isMine ? Theme.onAccent : Theme.fg)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(message.isMine ? Theme.accent : Theme.surface, in: RoundedRectangle(cornerRadius: 18))
                    .textSelection(.enabled)
                status
            }
            if !message.isMine { Spacer(minLength: 48) }
        }
    }

    @ViewBuilder
    private var status: some View {
        HStack(spacing: 4) {
            if let date = message.createdAt {
                Text(date.formatted(date: .omitted, time: .shortened))
            }
            if message.isMine {
                switch message.delivery {
                case .sending:
                    Image(systemName: "clock"); Text(L10n.t("chat.status.sending"))
                case .sent:
                    Image(systemName: "checkmark").accessibilityLabel(L10n.t("chat.status.sent"))
                case .failed(let reason):
                    Image(systemName: "exclamationmark.circle").foregroundStyle(Theme.danger)
                    Text(reason).foregroundStyle(Theme.danger).lineLimit(1)
                    Button(L10n.t("action.retry"), action: retry).font(.system(size: 12, weight: .semibold))
                case .unknown:
                    Image(systemName: "questionmark.circle").foregroundStyle(Theme.warn)
                    Text(L10n.t("chat.status.unknown")).foregroundStyle(Theme.warn)
                    Button(L10n.t("action.retry"), action: retry).font(.system(size: 12, weight: .semibold))
                }
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(Theme.muted)
    }
}
