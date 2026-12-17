import SwiftUI
import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// Picked photos re-encoded for one site (JPEG under its size limit, location metadata stripped).
enum PhotoImport {
    static func jpegs(_ items: [PhotosPickerItem], maxBytes: Int?) async -> [Data] {
        var out: [Data] = []
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data),
                  let jpeg = Self.jpeg(image, maxBytes: maxBytes) else { continue }
            out.append(jpeg)
        }
        return out
    }

    /// Photos (re-encoded JPEG) and, when the site accepts them, videos as picked (size-checked).
    static func files(_ items: [PhotosPickerItem], maxImageBytes: Int?, videos: Bool, maxVideoBytes: Int?) async
        -> (files: [OutgoingFile], error: String?) {
        var out: [OutgoingFile] = []
        var error: String?
        for item in items {
            if let type = item.supportedContentTypes.first(where: { $0.conforms(to: .movie) }) {
                guard videos else { error = L10n.t("chat.videos.unsupported"); continue }
                guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
                if let limit = maxVideoBytes, data.count > limit {
                    error = L10n.f("chat.videoTooBig", limit / 1_048_576)
                    continue
                }
                out.append(OutgoingFile(data: data, kind: .video, mimeType: type.preferredMIMEType ?? "video/mp4",
                                        fileExtension: type.preferredFilenameExtension ?? "mp4"))
            } else if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data),
                      let jpeg = jpeg(image, maxBytes: maxImageBytes) {
                out.append(.jpeg(jpeg))
            }
        }
        return (out, error)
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

/// Thumbnails of photos about to be sent, each with a remove button.
struct PendingPhotosStrip: View {
    let files: [OutgoingFile]
    let remove: (Int) -> Void

    init(photos: [Data], remove: @escaping (Int) -> Void) {
        self.files = photos.map(OutgoingFile.jpeg)
        self.remove = remove
    }

    init(files: [OutgoingFile], remove: @escaping (Int) -> Void) {
        self.files = files
        self.remove = remove
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(files.enumerated()), id: \.offset) { index, file in
                    ZStack(alignment: .topTrailing) {
                        Group {
                            if file.kind == .video {
                                Color.black.overlay {
                                    Image(systemName: "video.fill").foregroundStyle(.white)
                                }
                            } else if let image = UIImage(data: file.data) {
                                Image(uiImage: image).resizable().scaledToFill()
                            } else {
                                Theme.surface
                            }
                        }
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        Button { remove(index) } label: {
                            Image(systemName: "xmark.circle.fill").font(.title3)
                                .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.65))
                                .frame(minWidth: Theme.Metrics.minTouch, minHeight: Theme.Metrics.minTouch, alignment: .topTrailing)
                                .contentShape(Rectangle())
                        }
                        .offset(x: 6, y: -6)
                        .accessibilityLabel(L10n.t("chat.removePhoto"))
                    }
                }
            }
            .padding(.top, 6)
            .padding(.horizontal, 2)
        }
    }
}

/// Bottom bar of a post or article: writes a reply on the post's own site, optionally to one of its replies.
/// Shows the target site on the send button, keeps the text on failure and blocks double taps.
struct ReplyComposer: View {
    @Environment(AppModel.self) private var model
    let post: FeedItem
    /// Makalam article: the post that carries the discussion.
    var threadPostID: String?
    @Binding var replyingTo: Comment?
    /// Called with the stored reply (nil when the outcome is unknown and replies should be reloaded) and the
    /// reply it answers (nil for an answer to the post itself).
    let onSent: (Comment?, Comment?) -> Void

    @State private var text = ""
    @State private var photos: [Data] = []
    @State private var picker: [PhotosPickerItem] = []
    @State private var sending = false
    @State private var error: String?
    @State private var key = UUID()
    @FocusState private var focused: Bool

    private var site: Site { post.key.site }
    private var caps: SiteCapabilities? { model.clients[site]?.capabilities }

    var body: some View {
        if let caps, caps.replies.isAvailable {
            VStack(alignment: .leading, spacing: 6) {
                if model.account(site) == nil {
                    Button(L10n.f("reply.signIn", site.displayName)) { model.loginSite = site }
                        .buttonStyle(PillButtonStyle(kind: .secondary))
                        .frame(maxWidth: .infinity)
                } else {
                    if let comment = replyingTo {
                        HStack(spacing: 6) {
                            Image(systemName: "arrowshape.turn.up.left").font(Theme.Fonts.caption)
                            Text(L10n.f("reply.to", comment.author.username)).lineLimit(1)
                            Spacer()
                            Button { replyingTo = nil } label: {
                                Image(systemName: "xmark")
                                    .font(Theme.Fonts.captionSemibold)
                                    .frame(minWidth: Theme.Metrics.minTouch, minHeight: Theme.Metrics.minTouch, alignment: .trailing)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel(L10n.t("action.cancel"))
                        }
                        .font(Theme.Fonts.footnote).foregroundStyle(Theme.muted)
                    }
                    if !photos.isEmpty {
                        PendingPhotosStrip(photos: photos) { photos.remove(at: $0); key = UUID() }
                    }
                    if let error {
                        Text(error).font(Theme.Fonts.footnote).foregroundStyle(Theme.danger)
                    }
                    HStack(alignment: .bottom, spacing: 8) {
                        if caps.replyImages > 0 {
                            PhotosPicker(selection: $picker, maxSelectionCount: max(1, caps.replyImages - photos.count), matching: .images) {
                                Image(systemName: "photo").font(.title3).foregroundStyle(Theme.accent)
                                    .frame(width: Theme.Metrics.minTouch, height: Theme.Metrics.minTouch)
                                    .contentShape(Rectangle())
                            }
                            .disabled(sending || photos.count >= caps.replyImages)
                            .accessibilityLabel(L10n.t("chat.addPhoto"))
                        }
                        TextField(L10n.f("reply.placeholder", site.displayName), text: $text, axis: .vertical)
                            .font(Theme.Fonts.body)
                            .lineLimit(1...6)
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20))
                            .focused($focused)
                            .disabled(sending)
                        Button { Task { await send() } } label: {
                            Group {
                                if sending { ProgressView().tint(Theme.onAccent) } else {
                                    Image(systemName: "arrow.up").font(.body.weight(.bold))
                                }
                            }
                            .foregroundStyle(Theme.onAccent)
                            .frame(width: 38, height: 38)
                            .background(Theme.accent, in: Circle())
                            .frame(width: Theme.Metrics.minTouch, height: Theme.Metrics.minTouch)
                            .contentShape(Rectangle())
                        }
                        .disabled(!canSend)
                        .opacity(canSend ? 1 : 0.4)
                        .accessibilityLabel(L10n.f("reply.send", site.displayName))
                    }
                    if let limit = caps.textLimit, text.count > limit - 50 {
                        Text("\(text.count) / \(limit)").font(Theme.Fonts.monoFootnote)
                            .foregroundStyle(text.count > limit ? Theme.danger : Theme.muted)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
            .overlay(alignment: .top) { Hairline() }
            .onChange(of: picker) { _, items in
                guard !items.isEmpty else { return }
                Task {
                    let added = await PhotoImport.jpegs(items, maxBytes: caps.maxImageBytes)
                    photos = Array((photos + added).prefix(caps.replyImages))
                    picker = []
                    key = UUID()
                }
            }
            .onChange(of: replyingTo) { _, target in if target != nil { focused = true } }
            .onChange(of: text) { _, _ in if error != nil { error = nil } }
        }
    }

    private var canSend: Bool {
        !sending && model.account(site) != nil
            && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !photos.isEmpty)
    }

    private func send() async {
        guard canSend else { return }
        sending = true
        defer { sending = false }
        let parent = replyingTo
        let draft = ReplyDraft(target: ReplyTarget(post: post, comment: parent, threadPostID: threadPostID),
                               text: text, photos: photos, idempotencyKey: key)
        switch await ReplyCoordinator().send(draft, using: model.clients) {
        case .sent(let reply):
            text = ""; photos = []; replyingTo = nil; error = nil; key = UUID(); focused = false
            onSent(reply, parent)
        case .failed(let failure):
            if failure == .signInRequired { model.loginSite = site }
            error = failure.userMessage
        case .uncertain(let retrySafe):
            // Keep the text; reload replies so the reader sees whether it was stored. On Makalam a retry
            // with the same key cannot duplicate it.
            if !retrySafe { key = UUID() }
            error = L10n.t("reply.uncertain")
            onSent(nil, parent)
        }
    }
}
