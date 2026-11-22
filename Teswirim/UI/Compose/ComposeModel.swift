import SwiftUI
import Observation

@MainActor
@Observable
final class ComposeModel {
    enum Phase: Equatable {
        case editing
        case publishing
        case failed(String)
        /// No answer from the server and the post was not found. `retrySafe` = site de-duplicates by key.
        case uncertain(retrySafe: Bool)
    }

    let clients: [Site: SiteClient]
    private let drafts: DraftStore
    private let coordinator = PublishCoordinator()

    /// Selected destination. Persisted so the form reopens on the same site.
    var site: Site {
        didSet {
            guard site != oldValue else { return }
            UserDefaults.standard.set(site.rawValue, forKey: "compose.site")
            draft = drafts.load(site)
            phase = .editing
        }
    }

    var draft: PikirDraft
    private(set) var phase: Phase = .editing

    init(clients: [Site: SiteClient], drafts: DraftStore) {
        self.clients = clients
        self.drafts = drafts
        let saved = UserDefaults.standard.string(forKey: "compose.site").flatMap(Site.init(rawValue:)) ?? .teswirler
        self.site = saved
        self.draft = drafts.load(saved)
    }

    var capabilities: SiteCapabilities { clients[site]!.capabilities }

    var isPublishing: Bool { phase == .publishing }

    var textCount: Int { draft.text.count }

    var overLimit: Bool { capabilities.textLimit.map { textCount > $0 } ?? false }

    var canPublish: Bool {
        capabilities.publish.isAvailable && !isPublishing && !draft.isEmpty && !overLimit
            && draft.photos.count <= capabilities.maxImages
            && (draft.photos.isEmpty || capabilities.photos.isAvailable)
    }

    func updateText(_ text: String) {
        draft.text = text
        persist()
    }

    func addPhoto(_ jpeg: Data) {
        guard draft.photos.count < capabilities.maxImages else { return }
        draft.photos.append(jpeg)
        persist()
    }

    func removePhoto(at index: Int) {
        guard draft.photos.indices.contains(index) else { return }
        draft.photos.remove(at: index)
        persist()
    }

    private func persist() {
        draft.updatedAt = Date()
        drafts.save(draft)
        if case .failed = phase { phase = .editing }
    }

    enum Outcome { case published(FeedItem?), needsSignIn, notPublished }

    /// Publishes to the selected site only. Double taps are ignored while a request is in flight.
    /// The draft is persisted before sending and kept on every failure.
    func publish() async -> Outcome {
        guard canPublish else { return .notPublished }
        phase = .publishing
        let sending = draft
        drafts.save(sending)
        let result = await coordinator.publish(sending, using: clients)
        switch result {
        case .published(let item):
            drafts.clear(sending.site)
            if draft.site == sending.site { draft = PikirDraft(site: sending.site) }
            phase = .editing
            return .published(item)
        case .failed(.signInRequired):
            phase = .editing
            return .needsSignIn
        case .failed(let error):
            phase = .failed(error.userMessage)
            return .notPublished
        case .uncertain(let retrySafe):
            phase = .uncertain(retrySafe: retrySafe)
            return .notPublished
        }
    }

    /// After an uncertain result the user decides; a fresh idempotency key is only issued for
    /// sites that de-duplicate by key when the user explicitly discards the old attempt.
    func acknowledgeUncertain() { phase = .editing }
}
