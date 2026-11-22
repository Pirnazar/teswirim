import Foundation
import Observation

/// Realtime for one open Makalam chat over the site's Centrifugo WebSocket:
/// - `typing:{conversation}` for "…typing" (shown a few seconds after each signal; mine sent at most every 3 s);
/// - my personal channel `chat:user#{id}`: every publication there (new message, read, reaction) calls
///   `onActivity`, so the chat refreshes at once instead of waiting for the next poll.
/// Any failure just leaves the chat on polling.
@MainActor
@Observable
final class TypingSession {
    private(set) var peerTyping = false
    /// True once the personal channel is subscribed (the chat then polls rarely).
    private(set) var live = false
    var onActivity: (() -> Void)?

    private let client: SiteClient
    private let conversation: ConversationKey
    private var socket: URLSessionWebSocketTask?
    private var credentials: TypingCredentials?
    private var nextID = 1
    private var lastPublish = Date.distantPast
    private var clearTask: Task<Void, Never>?
    private var receiveTask: Task<Void, Never>?

    static let visibleFor: TimeInterval = 6
    static let publishEvery: TimeInterval = 3

    init(client: SiteClient, conversation: ConversationKey) {
        self.client = client
        self.conversation = conversation
    }

    func start() async {
        guard client.capabilities.chatTyping, socket == nil,
              let credentials = try? await client.typingCredentials(for: conversation) else { return }
        self.credentials = credentials
        var request = URLRequest(url: Centrifugo.endpoint)
        request.setValue("https://makalam.com", forHTTPHeaderField: "Origin")
        let socket = URLSession.shared.webSocketTask(with: request)
        self.socket = socket
        socket.resume()
        do {
            try await socket.send(.string(Centrifugo.connect(id: takeID(), token: credentials.connectionToken)))
            try await socket.send(.string(Centrifugo.subscribe(id: takeID(), channel: credentials.channel,
                                                               token: credentials.channelToken)))
            try await socket.send(.string(Centrifugo.subscribe(id: takeID(), channel: Centrifugo.userChannel(credentials.myUserID))))
            live = true
        } catch {
            stop()
            return
        }
        receiveTask = Task { [weak self] in await self?.receiveLoop() }
    }

    func stop() {
        receiveTask?.cancel()
        clearTask?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        peerTyping = false
        live = false
    }

    /// Called on every text change of the composer.
    func userIsTyping() {
        guard let socket, let channel = credentials?.channel,
              Date().timeIntervalSince(lastPublish) >= Self.publishEvery else { return }
        lastPublish = Date()
        let command = Centrifugo.publishTyping(id: takeID(), channel: channel)
        Task { try? await socket.send(.string(command)) }
    }

    /// A message from the other side arrived: they are no longer typing it.
    func peerSentMessage() {
        clearTask?.cancel()
        peerTyping = false
    }

    private func takeID() -> Int {
        defer { nextID += 1 }
        return nextID
    }

    private func receiveLoop() async {
        while !Task.isCancelled, let socket {
            guard let message = try? await socket.receive() else { break }
            let text: String
            switch message {
            case .string(let string): text = string
            case .data(let data): text = String(decoding: data, as: UTF8.self)
            @unknown default: continue
            }
            for event in Centrifugo.events(in: text) {
                switch event {
                case .ping:
                    try? await socket.send(.string(Centrifugo.pong))
                case .typing(let channel, let user):
                    guard channel == credentials?.channel else { continue }
                    // My own publications come back on the channel too: skip them by user id, or, when the server
                    // sends no id, right after I published.
                    if let user, user == credentials?.myUserID { continue }
                    if user == nil, Date().timeIntervalSince(lastPublish) < 1.5 { continue }
                    showPeerTyping()
                case .publication(let channel):
                    if channel == Centrifugo.userChannel(credentials?.myUserID ?? "") { onActivity?() }
                case .reply(_, let error):
                    if error != nil, live { live = false } // a refused subscription: keep polling
                case .other:
                    break
                }
            }
        }
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        live = false
    }

    private func showPeerTyping() {
        peerTyping = true
        clearTask?.cancel()
        clearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.visibleFor * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.peerTyping = false
        }
    }
}
