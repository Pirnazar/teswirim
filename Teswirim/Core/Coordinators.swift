import Foundation

/// Drafts are stored per site as JSON files (Application Support). They hold text and photos,
/// not credentials, so they do not go to the Keychain.
public struct DraftStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func url(_ site: Site) -> URL { directory.appendingPathComponent("draft-\(site.rawValue).json") }

    public func load(_ site: Site) -> PikirDraft {
        guard let data = try? Data(contentsOf: url(site)),
              let draft = try? JSONDecoder().decode(PikirDraft.self, from: data), draft.site == site else {
            return PikirDraft(site: site)
        }
        return draft
    }

    public func save(_ draft: PikirDraft) {
        if draft.isEmpty { clear(draft.site); return }
        if let data = try? JSONEncoder().encode(draft) { try? data.write(to: url(draft.site), options: .atomic) }
    }

    public func clear(_ site: Site) { try? FileManager.default.removeItem(at: url(site)) }
}

public enum PublishResult: Sendable, Equatable {
    /// Confirmed by the server (directly or by finding the post after a lost response).
    case published(FeedItem?)
    case failed(APIError)
    /// No answer and the post could not be found; the draft is kept. For sites with an idempotency
    /// key (Makalam) a retry is safe; for others the user must decide.
    case uncertain(retrySafe: Bool)
}

/// Sends a pikir to exactly one site: the one stored in the draft.
public struct PublishCoordinator: Sendable {
    public init() {}

    public func publish(_ draft: PikirDraft, using clients: [Site: SiteClient], now: Date = Date()) async -> PublishResult {
        guard let client = clients[draft.site], client.site == draft.site else { return .failed(.notSupported("error.wrongsite")) }
        if let limit = client.capabilities.textLimit, draft.text.count > limit {
            return .failed(.http(status: 400, message: L10n.f("compose.tooLong", limit)))
        }
        if draft.photos.count > client.capabilities.maxImages {
            return .failed(.http(status: 400, message: L10n.f("compose.tooManyPhotos", client.capabilities.maxImages)))
        }
        do {
            switch try await client.publish(draft) {
            case .published(let item): return .published(item)
            case .publishedWithoutItem: return .published(nil)
            }
        } catch let error as APIError where error == .uncertain {
            // The request may have been stored. Look before offering a retry.
            if let found = try? await client.findPublished(draft, since: now) { return .published(found) }
            return .uncertain(retrySafe: draft.site == .makalam)
        } catch {
            return .failed(APIError.from(error))
        }
    }
}

/// Sends a chat reply through the client of the conversation's own site and reports the
/// server-confirmed status.
public struct ChatSendCoordinator: Sendable {
    public init() {}

    public func send(_ text: String, to conversation: ConversationKey, clientID: String,
                     using clients: [Site: SiteClient], now: Date = Date()) async -> ChatMessage {
        await send(OutgoingMessage(text: text), to: conversation, clientID: clientID, using: clients, now: now)
    }

    public func send(_ message: OutgoingMessage, to conversation: ConversationKey, clientID: String,
                     using clients: [Site: SiteClient], now: Date = Date()) async -> ChatMessage {
        let text = message.text
        var pending = ChatMessage(id: "local:\(clientID)", conversation: conversation, text: text, createdAt: now,
                                  isMine: true, clientID: clientID, delivery: .sending)
        guard let client = clients[conversation.site], client.site == conversation.site else {
            pending.delivery = .failed(APIError.notSupported("error.wrongsite").userMessage)
            return pending
        }
        do {
            var sent = message.isPlainText
                ? try await client.send(text, to: conversation, clientID: clientID)
                : try await client.send(message, to: conversation, clientID: clientID)
            sent.clientID = clientID
            sent.delivery = .sent
            return sent
        } catch let error as APIError where error == .uncertain {
            // Re-read the history of this very conversation to learn whether the server stored it.
            if let page = try? await client.messages(in: conversation, olderThan: nil),
               var match = page.messages.last(where: { m in
                   m.clientID == clientID ||
                   (m.isMine && m.text == text && (m.createdAt ?? .distantPast) >= now.addingTimeInterval(-60))
               }) {
                match.delivery = .sent
                match.clientID = clientID
                return match
            }
            pending.delivery = .unknown
            return pending
        } catch {
            pending.delivery = .failed(APIError.from(error).userMessage)
            return pending
        }
    }
}
