import SwiftUI
import UIKit

/// A pikir and its replies, loaded from the site the post belongs to.
struct PostDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openRoute) private var openRoute
    @Environment(\.dismiss) private var dismiss
    let item: FeedItem

    @State private var post: FeedItem?
    @State private var ancestors: [ThreadAncestor] = []
    @State private var ancestorsTruncated = false
    @State private var continuation: [FeedItem] = []
    @State private var replies: [Comment] = []
    @State private var nextCursor: String?
    @State private var error: String?
    @State private var loadGate: DestinationLoadGate
    @State private var loadingMore = false
    @State private var replyingTo: Comment?
    @State private var addedReplies: [ItemKey: [Comment]] = [:]

    init(item: FeedItem) {
        self.item = item
        _loadGate = State(initialValue: DestinationLoadGate(site: item.key.site))
    }

    private var client: SiteClient? { model.clients[item.key.site] }
    private var loading: Bool { loadGate.isLoading || loadingMore }

    var body: some View {
        let shown = model.postActions.current(post ?? item)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if shown.isLinkStub && post == nil {
                    LinkStubState(site: item.key.site, url: item.webURL, error: error, failure: loadGate.failure,
                                  notFoundKey: "dest.deleted.post", loading: loading) { Task { await load() } }
                } else {
                if !ancestors.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        if ancestorsTruncated {
                            HStack(spacing: 10) {
                                VStack(spacing: 3) {
                                    ForEach(0..<3, id: \.self) { _ in
                                        Circle().fill(Theme.border).frame(width: 3, height: 3)
                                    }
                                }
                                .frame(width: 34)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, Theme.Metrics.rowPadding)
                            .padding(.top, 10)
                            .padding(.bottom, 2)
                        }
                        ForEach(ancestors) { ancestor in
                            ThreadAncestorRow(ancestor: ancestor)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    if let by = item.repostedBy { RepostHeader(author: by, site: item.key.site) }
                    HStack(spacing: 10) {
                        AvatarView(url: shown.author.avatarURL, name: shown.author.displayName, size: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(shown.author.displayName).font(Theme.Fonts.headline).foregroundStyle(Theme.fg)
                                if shown.author.isVerified == true { VerifiedBadge() }
                                SourceBadge(site: shown.key.site)
                            }
                            Text("@\(shown.author.username)").font(Theme.Fonts.subheadline).foregroundStyle(Theme.muted)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { openRoute(.profile(shown.key.site, shown.author.username)) }
                    .accessibilityAddTraits(.isButton)
                    ModerationStatusBadges(item: shown)
                    if !shown.text.isEmpty {
                        RichText(shown.text, site: shown.key.site)
                            .font(Theme.Fonts.body)
                            .lineSpacing(4)
                            .foregroundStyle(Theme.body)
                            .textSelection(.enabled)
                    }
                    PostAttachments(item: shown)
                    HStack(spacing: 6) {
                        Text(RelativeTime.full(shown.publishedAt))
                        if shown.editedAt != nil {
                            Text("·")
                            Text(L10n.t("post.edited"))
                        }
                    }
                    .font(Theme.Fonts.footnote)
                    .foregroundStyle(Theme.muted)
                    .padding(.top, 2)
                    CountersRow(item: shown)
                }
                .padding(.horizontal, Theme.Metrics.rowPadding)
                .padding(.top, ancestors.isEmpty ? Theme.Metrics.rowPadding : 8)
                .padding(.bottom, Theme.Metrics.rowPadding)
                if !continuation.isEmpty {
                    Hairline()
                    ForEach(continuation) { nextItem in
                        let currentNext = model.postActions.current(nextItem)
                        if !model.postActions.isRemoved(currentNext) {
                            ThreadContinuationRow(item: currentNext)
                            Hairline()
                        }
                    }
                } else {
                    Hairline()
                }
                }

                CommentsSection(comments: replies, error: error, loading: loading, hasMore: nextCursor != nil,
                                emptyKey: "post.noReplies", post: shown, added: addedReplies,
                                onReply: { replyingTo = $0 }) { Task { await loadMore() } } retry: { Task { await load() } }
            }
        }
        .background(Theme.bg)
        .navigationTitle(L10n.t("post.title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: shown.webURL) { Image(systemName: "square.and.arrow.up") }
                    .accessibilityLabel(L10n.t("action.share"))
            }
            if model.postActions.canEdit(shown) || model.postActions.canDelete(shown) || model.postActions.canQuote(shown)
                || model.postActions.canReport(shown.key.site) || model.moderation.canModerate(shown) {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu { PostMenuItems(item: shown) } label: { Image(systemName: "ellipsis.circle") }
                        .accessibilityLabel(L10n.t("post.more"))
                }
            }
        }
        .onChange(of: model.postActions.isRemoved(item) || model.postActions.isRemoved(shown)) { _, gone in
            if gone { dismiss() }
        }
        .onChange(of: model.signInRevision(item.key.site)) { _, revision in
            if loadGate.didSignIn(on: item.key.site, revision: revision) {
                Task { await load() }
            }
        }
        .refreshable { await load() }
        .task { if post == nil { await load() } }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ReplyComposer(post: shown, replyingTo: $replyingTo) { reply, parent in
                if let reply, let parent {
                    addedReplies[parent.key, default: []].append(reply)
                } else if let reply, !replies.contains(where: { $0.key == reply.key }) {
                    replies.append(reply)
                } else {
                    Task { await load() }
                }
            }
        }
    }

    private func load() async {
        guard let client else { return }
        let generation = loadGate.beginLoad(signInRevision: model.signInRevision(item.key.site))
        do {
            let thread = try await client.thread(for: item)
            guard loadGate.finishSuccess(generation: generation) == .apply else { return }
            post = thread.post
            ancestors = thread.ancestors
            ancestorsTruncated = thread.ancestorsTruncated
            continuation = thread.continuation
            replies = thread.replies.comments
            nextCursor = thread.replies.nextCursor
            error = nil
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
                case .notFound: self.error = L10n.t("dest.deleted.post")
                case .signInRequired: self.error = L10n.t("dest.sessionExpired")
                case .other(let message): self.error = message
                }
            }
        }
    }

    private func loadMore() async {
        guard let client, let cursor = nextCursor, !loading else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let page = try await client.moreReplies(for: item, cursor: cursor)
            let known = Set(replies.map(\.key))
            replies += page.comments.filter { !known.contains($0.key) }
            nextCursor = page.nextCursor
        } catch {
            self.error = APIError.from(error).userMessage
        }
    }
}

struct CommentsSection: View {
    @Environment(AppModel.self) private var model
    let comments: [Comment]
    let error: String?
    let loading: Bool
    let hasMore: Bool
    let emptyKey: String
    /// Post the replies belong to (needed to load answers to a reply); nil = flat list.
    var post: FeedItem? = nil
    /// Replies just written, by the reply they answer, shown in place without reloading.
    var added: [ItemKey: [Comment]] = [:]
    var onReply: ((Comment) -> Void)? = nil
    let more: () -> Void
    let retry: () -> Void

    var body: some View {
        let visibleComments = comments.filter {
            !model.moderation.isCommentDeleted($0.key) && !model.postActions.isCommentDeleted($0.key)
        }
        VStack(alignment: .leading, spacing: 0) {
            if let error {
                HStack {
                    Text(error).font(Theme.Fonts.subheadline).foregroundStyle(Theme.danger)
                    Spacer()
                    Button(L10n.t("action.retry"), action: retry).buttonStyle(PillButtonStyle(kind: .secondary, compact: true))
                }
                .padding(Theme.Metrics.rowPadding)
            }
            ForEach(visibleComments) { comment in
                if let post {
                    CommentThread(comment: comment, post: post, depth: 0, added: added, onReply: onReply)
                } else {
                    CommentRow(comment: comment, onReply: onReply.map { reply in { reply(comment) } })
                }
                Hairline()
            }
            if loading {
                ProgressView().frame(maxWidth: .infinity).padding(20)
            } else if hasMore {
                Button(L10n.t("comments.more"), action: more)
                    .buttonStyle(PillButtonStyle(kind: .secondary))
                    .frame(maxWidth: .infinity).padding(16)
            } else if visibleComments.isEmpty && error == nil {
                Text(L10n.t(emptyKey)).font(Theme.Fonts.subheadline).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity).padding(24)
            }
        }
    }
}

/// A reply with its answers, loaded on demand and nested to any depth (indent stops growing after 4 levels).
struct CommentThread: View {
    @Environment(AppModel.self) private var model
    let comment: Comment
    let post: FeedItem
    let depth: Int
    let added: [ItemKey: [Comment]]
    var onReply: ((Comment) -> Void)?

    @State private var children: [Comment] = []
    @State private var cursor: String?
    @State private var expanded = false
    @State private var loading = false
    @State private var error: String?

    private var indent: CGFloat { CGFloat(min(depth, 4)) * 22 }

    var body: some View {
        if !model.moderation.isCommentDeleted(comment.key) && !model.postActions.isCommentDeleted(comment.key) {
            let visibleChildren = children.filter {
                !model.moderation.isCommentDeleted($0.key) && !model.postActions.isCommentDeleted($0.key)
            }
            let fresh = (added[comment.key] ?? []).filter { new in
                !model.moderation.isCommentDeleted(new.key) && !model.postActions.isCommentDeleted(new.key)
                    && !children.contains { $0.key == new.key }
            }
            let total = max(comment.replyCount ?? 0, visibleChildren.count + fresh.count)
            VStack(alignment: .leading, spacing: 0) {
                CommentRow(comment: comment, post: post, onReply: onReply.map { reply in { reply(comment) } })
                    .padding(.leading, indent)
                    .overlay(alignment: .leading) {
                        if depth > 0 {
                            Rectangle().fill(Theme.border).frame(width: 2).padding(.leading, indent - 10).padding(.vertical, 6)
                        }
                    }
                if expanded || !fresh.isEmpty {
                    ForEach(visibleChildren + fresh) { child in
                        CommentThread(comment: child, post: post, depth: depth + 1, added: added, onReply: onReply)
                    }
                }
                Group {
                    if loading {
                        ProgressView().controlSize(.small)
                    } else if let error {
                        Button(error) { Task { await load(more: expanded) } }
                            .font(Theme.Fonts.footnote).foregroundStyle(Theme.danger)
                            .frame(minHeight: Theme.Metrics.minTouch)
                    } else if !expanded && total > 0 {
                        Button(L10n.f("comments.showReplies", total)) { Task { await load(more: false) } }
                            .frame(minHeight: Theme.Metrics.minTouch)
                    } else if expanded && cursor != nil {
                        Button(L10n.t("comments.moreReplies")) { Task { await load(more: true) } }
                            .frame(minHeight: Theme.Metrics.minTouch)
                    }
                }
                .font(Theme.Fonts.footnoteSemibold)
                .foregroundStyle(Theme.accent)
                .buttonStyle(.borderless)
                .padding(.leading, indent + Theme.Metrics.rowPadding + 44)
                .padding(.bottom, (loading || error != nil || (!expanded && total > 0) || (expanded && cursor != nil)) ? 4 : 0)
            }
        }
    }

    private func load(more: Bool) async {
        guard let client = model.clients[comment.key.site], !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let page = try await client.commentReplies(of: comment, on: post, cursor: more ? cursor : nil)
            let known = Set(children.map(\.key))
            children = (more ? children : []) + page.comments.filter { !more || !known.contains($0.key) }
            cursor = page.nextCursor
            expanded = true
            error = nil
        } catch {
            self.error = APIError.from(error).userMessage
        }
    }
}

struct CommentRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openRoute) private var openRoute
    let comment: Comment
    var post: FeedItem? = nil
    var onReply: (() -> Void)? = nil

    private var canModerate: Bool {
        guard let post else { return false }
        return model.moderation.canModerateComment(comment, on: post)
    }

    var body: some View {
        let displayText = model.postActions.currentCommentText(comment)
        let asPost = comment.asFeedItem.map { model.postActions.current($0) }
        let canEditOwn = model.postActions.canEditComment(comment)
        let canDeleteOwn = model.postActions.canDeleteComment(comment)
        let canReport = model.postActions.canReport(comment.key.site) && !canDeleteOwn
        let canRepost = asPost != nil && model.postActions.caps(comment.key.site)?.reposts == true
        let hasMenu = !displayText.isEmpty || asPost != nil || (post != nil && (canModerate || canDeleteOwn || canReport))

        HStack(alignment: .top, spacing: 10) {
            AvatarView(url: comment.author.avatarURL, name: comment.author.displayName, size: 30)
                .padding(.top, 1)
                .onTapGesture { openRoute(.profile(comment.key.site, comment.author.username)) }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Text(comment.author.displayName).font(Theme.Fonts.subheadlineSemibold).foregroundStyle(Theme.fg)
                            .onTapGesture { openRoute(.profile(comment.key.site, comment.author.username)) }
                        if comment.author.isVerified == true { VerifiedBadge() }
                    }
                    if let date = comment.createdAt {
                        Text(RelativeTime.short(date)).font(Theme.Fonts.caption).foregroundStyle(Theme.muted)
                    }
                    Spacer(minLength: 0)
                    if hasMenu {
                        Menu {
                            commentMenuItems(displayText: displayText, asPost: asPost, canEditOwn: canEditOwn,
                                             canDeleteOwn: canDeleteOwn, canReport: canReport)
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(Theme.Fonts.footnoteSemibold)
                                .foregroundStyle(Theme.muted)
                                .frame(minWidth: 32, minHeight: 22, alignment: .trailing)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(L10n.t("post.more"))
                    }
                }
                if let to = comment.replyToUsername {
                    Text(L10n.f("comment.replyTo", to)).font(Theme.Fonts.caption).foregroundStyle(Theme.muted)
                }
                if !displayText.isEmpty {
                    RichText(displayText, site: comment.key.site)
                        .font(Theme.Fonts.feedBody)
                        .lineSpacing(1.5)
                        .foregroundStyle(Theme.body)
                }
                if !comment.images.isEmpty { ImageGrid(images: comment.images, compact: true).padding(.top, 3) }
                HStack(spacing: 12) {
                    if let post, model.postActions.caps(comment.key.site)?.commentLikes == true {
                        let likeState = model.postActions.commentLikeState(comment)
                        Button {
                            Haptics.light()
                            Task { await model.postActions.toggleCommentLike(comment, on: post) }
                        } label: {
                            Label("\(max(0, likeState.likeCount ?? 0))",
                                  systemImage: likeState.liked ? "heart.fill" : "heart")
                                .symbolEffect(.bounce, value: likeState.liked)
                                .foregroundStyle(likeState.liked ? Theme.like : Theme.muted)
                                .frame(minWidth: 36, minHeight: Theme.Metrics.compactActionHeight, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(L10n.t(likeState.liked ? "action.unlike" : "action.like"))
                    } else if let likes = comment.likeCount {
                        Label("\(likes)", systemImage: "heart")
                    }
                    if canRepost, let asPost {
                        let state = model.postActions.state(asPost)
                        Button {
                            Haptics.light()
                            Task { await model.postActions.toggleRepost(asPost) }
                        } label: {
                            Label("\(max(0, state.repostCount ?? 0))", systemImage: "arrow.2.squarepath")
                                .symbolEffect(.bounce, value: state.reposted == true)
                                .foregroundStyle(state.reposted == true ? Theme.ok : Theme.muted)
                                .frame(minWidth: 36, minHeight: Theme.Metrics.compactActionHeight, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(L10n.t(state.reposted == true ? "action.unrepost" : "action.repost"))
                    }
                    if let replies = comment.replyCount, replies > 0 {
                        if let asPost {
                            Button { openRoute(.post(asPost)) } label: {
                                Label("\(replies)", systemImage: "bubble.right")
                                    .frame(minHeight: Theme.Metrics.compactActionHeight)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                        } else {
                            Label("\(replies)", systemImage: "bubble.right")
                        }
                    }
                    if let onReply {
                        Button(L10n.t("reply.action"), action: onReply)
                            .font(Theme.Fonts.captionSemibold)
                            .foregroundStyle(Theme.accent)
                            .frame(minHeight: Theme.Metrics.compactActionHeight)
                            .contentShape(Rectangle())
                            .buttonStyle(.borderless)
                    }
                }
                .labelStyle(CompactLabelStyle())
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.muted)
            }
        }
        .padding(.horizontal, Theme.Metrics.rowPadding)
        .padding(.vertical, 8)
        .contextMenu {
            commentMenuItems(displayText: displayText, asPost: asPost, canEditOwn: canEditOwn,
                             canDeleteOwn: canDeleteOwn, canReport: canReport)
        }
    }

    @ViewBuilder
    private func commentMenuItems(displayText: String, asPost: FeedItem?, canEditOwn: Bool,
                                  canDeleteOwn: Bool, canReport: Bool) -> some View {
        if let asPost {
            Button {
                openRoute(.post(asPost))
            } label: {
                Label(L10n.t("comment.openThread"), systemImage: "text.bubble")
            }
            ShareLink(item: asPost.webURL) {
                Label(L10n.t("action.share"), systemImage: "square.and.arrow.up")
            }
        }
        if !displayText.isEmpty {
            Button {
                UIPasteboard.general.string = displayText
                Haptics.light()
                model.showToast(L10n.t("toast.copied"), icon: "doc.on.doc")
            } label: {
                Label(L10n.t("action.copy"), systemImage: "doc.on.doc")
            }
        }
        if canEditOwn, let asPost {
            Button {
                model.postActions.editing = asPost
            } label: {
                Label(L10n.t("post.edit"), systemImage: "pencil")
            }
        }
        if let post, canDeleteOwn {
            Button(role: .destructive) {
                model.postActions.confirmDeleteComment = (comment, post)
            } label: {
                Label(L10n.t("post.delete"), systemImage: "trash")
            }
        }
        if let post, canReport {
            Button(role: .destructive) {
                model.postActions.reporting = ReportRequest(
                    site: comment.key.site,
                    targetType: post.kind == .article ? .blogComment : .teswirComment,
                    targetID: comment.key.id,
                    label: displayText.isEmpty ? "@\(comment.author.username)" : displayText
                )
            } label: {
                Label(L10n.t("report.action"), systemImage: "flag")
            }
        }
        if let post, canModerate {
            ModerationCommentMenuSection(comment: comment, post: post)
        }
    }
}

/// Parent post or article shown above a focused reply, connected by a vertical thread line.
private struct ThreadAncestorRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openRoute) private var openRoute
    let ancestor: ThreadAncestor

    var body: some View {
        switch ancestor {
        case .post(let raw):
            let item = model.postActions.current(raw)
            HStack(alignment: .top, spacing: 10) {
                VStack(spacing: 4) {
                    AvatarView(url: item.author.avatarURL, name: item.author.displayName, size: 34)
                        .onTapGesture { openRoute(.profile(item.key.site, item.author.username)) }
                    Rectangle()
                        .fill(Theme.border)
                        .frame(width: 2)
                        .frame(maxHeight: .infinity)
                }
                VStack(alignment: .leading, spacing: 4) {
                    AuthorLine(author: item.author, site: item.key.site, date: item.publishedAt)
                    if let title = item.title, item.kind == .article {
                        Text(title)
                            .font(Theme.Fonts.articleTitle)
                            .foregroundStyle(Theme.fg)
                            .lineLimit(2)
                    }
                    if !item.text.isEmpty {
                        RichText(item.text, site: item.key.site)
                            .font(Theme.Fonts.feedBody)
                            .lineSpacing(1.5)
                            .foregroundStyle(Theme.body)
                            .lineLimit(8)
                    }
                    PostAttachments(item: item, compact: true)
                    CountersRow(item: item, compact: true)
                }
                .padding(.bottom, 10)
            }
            .padding(.horizontal, Theme.Metrics.rowPadding)
            .padding(.top, 10)
            .contentShape(Rectangle())
            .onTapGesture { openRoute(Route.open(item)) }
            .accessibilityAddTraits(.isButton)

        case .unavailable:
            HStack(alignment: .top, spacing: 10) {
                VStack(spacing: 4) {
                    Circle()
                        .fill(Theme.surface)
                        .frame(width: 34, height: 34)
                        .overlay {
                            Image(systemName: "eye.slash")
                                .font(Theme.Fonts.caption)
                                .foregroundStyle(Theme.muted)
                        }
                    Rectangle()
                        .fill(Theme.border)
                        .frame(width: 2)
                        .frame(minHeight: 14, maxHeight: .infinity)
                }
                Text(L10n.t("thread.parentUnavailable"))
                    .font(Theme.Fonts.footnote)
                    .foregroundStyle(Theme.muted)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: Theme.Metrics.radius))
                    .padding(.bottom, 10)
            }
            .padding(.horizontal, Theme.Metrics.rowPadding)
            .padding(.top, 10)
        }
    }
}

/// Author's follow-up self-thread post shown directly beneath the focused post.
private struct ThreadContinuationRow: View {
    @Environment(\.openRoute) private var openRoute
    let item: FeedItem

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AvatarView(url: item.author.avatarURL, name: item.author.displayName, size: 34)
                .padding(.top, 1)
                .onTapGesture { openRoute(.profile(item.key.site, item.author.username)) }
            VStack(alignment: .leading, spacing: 4) {
                AuthorLine(author: item.author, site: item.key.site, date: item.publishedAt)
                if !item.text.isEmpty {
                    RichText(item.text, site: item.key.site)
                        .font(Theme.Fonts.feedBody)
                        .lineSpacing(1.5)
                        .foregroundStyle(Theme.body)
                }
                PostAttachments(item: item, compact: true)
                CountersRow(item: item, compact: true)
            }
        }
        .padding(.horizontal, Theme.Metrics.rowPadding)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture { openRoute(Route.open(item)) }
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Article reader

private struct ArticleContentFrameKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

/// Native reader: cover, title, author line, then the article HTML converted to native blocks.
/// Comments come from the site where the article is published.
struct ArticleReaderView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openRoute) private var openRoute
    @Environment(\.dismiss) private var dismiss
    let item: FeedItem

    @State private var detail: ArticleDetail?
    @State private var blocks: [HTMLBlock] = []
    @State private var comments: [Comment] = []
    @State private var commentsCursor: String?
    @State private var error: String?
    @State private var loadGate: DestinationLoadGate
    @State private var commentsError: String?
    @State private var replyingTo: Comment?
    @State private var addedReplies: [ItemKey: [Comment]] = [:]
    @State private var loadingComments = false
    @State private var readingProgress: CGFloat = 0

    init(item: FeedItem) {
        self.item = item
        _loadGate = State(initialValue: DestinationLoadGate(site: item.key.site))
    }

    private var client: SiteClient? { model.clients[item.key.site] }

    var body: some View {
        let shown = model.postActions.current(detail?.item ?? item)
        GeometryReader { outer in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        if let cover = shown.coverURL {
                            RemoteImage(url: cover, points: 430)
                                .frame(height: 220)
                                .frame(maxWidth: .infinity)
                                .clipped()
                        }
                        VStack(alignment: .leading, spacing: 14) {
                            if let title = shown.title {
                                Text(title)
                                    .font(Theme.Fonts.articleHeroTitle)
                                    .foregroundStyle(Theme.fg)
                            }
                            HStack(spacing: 10) {
                                AvatarView(url: shown.author.avatarURL, name: shown.author.displayName, size: 42)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(shown.author.displayName).font(Theme.Fonts.subheadlineSemibold).foregroundStyle(Theme.fg)
                                        if shown.author.isVerified == true { VerifiedBadge() }
                                        SourceBadge(site: shown.key.site)
                                    }
                                    Text(metaLine(shown)).font(Theme.Fonts.footnote).foregroundStyle(Theme.muted)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { openRoute(.profile(shown.key.site, shown.author.username)) }
                            .accessibilityAddTraits(.isButton)
                            ModerationStatusBadges(item: shown)
                            Hairline()
                            if let error {
                                VStack(spacing: 10) {
                                    Text(error).foregroundStyle(Theme.danger).multilineTextAlignment(.center)
                                    HStack(spacing: 10) {
                                        if loadGate.failure == .signInRequired {
                                            Button(L10n.f("login.button.site", item.key.site.displayName)) {
                                                model.loginSite = item.key.site
                                            }
                                            .buttonStyle(PillButtonStyle(kind: .primary))
                                        }
                                        Button(L10n.t("action.retry")) { Task { await load() } }.buttonStyle(PillButtonStyle(kind: .secondary))
                                        if NotificationRouting.isSafeWebURL(item.webURL) {
                                            Button(L10n.t("link.openInBrowser")) { model.openBrowser(item.webURL) }
                                                .buttonStyle(PillButtonStyle(kind: .secondary))
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity)
                            } else if detail == nil {
                                ProgressView().frame(maxWidth: .infinity).padding(30)
                            } else {
                                ArticleBody(blocks: blocks)
                                CountersRow(item: shown)
                                    .padding(.top, 8)
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 18)
                    }
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(key: ArticleContentFrameKey.self,
                                                   value: geo.frame(in: .named("articleScroll")))
                        }
                    )

                    if detail != nil {
                        Hairline()
                        Text(L10n.t("article.comments"))
                            .font(Theme.Fonts.headline).foregroundStyle(Theme.fg)
                            .padding(.horizontal, Theme.Metrics.rowPadding).padding(.top, 18).padding(.bottom, 4)
                        CommentsSection(comments: comments, error: commentsError, loading: loadingComments,
                                        hasMore: commentsCursor != nil, emptyKey: "article.noComments",
                                        post: detail?.item, added: addedReplies,
                                        onReply: { replyingTo = $0 }) {
                            Task { await loadComments(more: true) }
                        } retry: { Task { await loadComments(more: false) } }
                    }
                }
            }
            .coordinateSpace(name: "articleScroll")
            .onPreferenceChange(ArticleContentFrameKey.self) { frame in
                let scrollable = frame.height - outer.size.height
                guard scrollable > 40 else { readingProgress = 0; return }
                let next = min(max(-frame.minY / scrollable, 0), 1)
                if abs(next - readingProgress) > 0.005 {
                    readingProgress = next
                }
            }
            .overlay(alignment: .top) {
                if detail != nil && readingProgress > 0.01 {
                    GeometryReader { bar in
                        Rectangle()
                            .fill(Theme.accent)
                            .frame(width: bar.size.width * readingProgress, height: 2.5)
                    }
                    .frame(height: 2.5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
        }
        .background(Theme.bg)
        .navigationTitle(L10n.t("article.title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: shown.webURL) { Image(systemName: "square.and.arrow.up") }
                    .accessibilityLabel(L10n.t("action.share"))
            }
            if model.postActions.canEdit(shown) || model.postActions.canDelete(shown) || model.postActions.canQuote(shown)
                || model.postActions.canReport(shown.key.site) || model.moderation.canModerate(shown) {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu { PostMenuItems(item: shown) } label: { Image(systemName: "ellipsis.circle") }
                        .accessibilityLabel(L10n.t("post.more"))
                }
            }
        }
        .onChange(of: model.postActions.isRemoved(item) || model.postActions.isRemoved(shown)) { _, gone in
            if gone { dismiss() }
        }
        .onChange(of: model.signInRevision(item.key.site)) { _, revision in
            if loadGate.didSignIn(on: item.key.site, revision: revision) {
                Task { await load() }
            }
        }
        .task {
            guard detail == nil else { return }
            if let ready = model.prefetchedArticle(item) {
                apply(ready)
                await loadComments(more: false)
            } else {
                await load()
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let detail {
                ReplyComposer(post: detail.item, threadPostID: item.key.site == .makalam ? detail.commentsRef : nil,
                              replyingTo: $replyingTo) { reply, parent in
                    if let reply, let parent {
                        addedReplies[parent.key, default: []].append(reply)
                    } else if let reply, !comments.contains(where: { $0.key == reply.key }) {
                        comments.append(reply)
                    } else {
                        Task { await load() } // fresh article data carries the current discussion
                    }
                }
            }
        }
    }

    private func metaLine(_ item: FeedItem) -> String {
        var parts = [item.publishedAt.formatted(.dateTime.day().month(.abbreviated).year())]
        if let minutes = item.readMinutes { parts.append(L10n.f("article.minutes", minutes)) }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        guard let client else { return }
        let generation = loadGate.beginLoad(signInRevision: model.signInRevision(item.key.site))
        do {
            let loaded = try await client.article(for: item)
            guard loadGate.finishSuccess(generation: generation) == .apply else { return }
            apply(loaded)
            await loadComments(more: false)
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
                case .notFound: self.error = L10n.t("dest.deleted.article")
                case .signInRequired: self.error = L10n.t("dest.sessionExpired")
                case .other(let message): self.error = message
                }
            }
        }
    }

    private func apply(_ loaded: ArticleDetail) {
        blocks = HTMLBlocks.parse(loaded.html, baseURL: item.key.site.webBase)
        detail = loaded
        error = nil
    }

    private func loadComments(more: Bool) async {
        guard let client, let detail, !loadingComments else { return }
        loadingComments = true
        defer { loadingComments = false }
        do {
            let page = try await client.articleComments(detail, cursor: more ? commentsCursor : nil)
            if more {
                let known = Set(comments.map(\.key))
                comments += page.comments.filter { !known.contains($0.key) }
            } else {
                comments = page.comments
            }
            commentsCursor = page.nextCursor
            commentsError = nil
        } catch {
            commentsError = APIError.from(error).userMessage
        }
    }
}

struct ArticleBody: View {
    let blocks: [HTMLBlock]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func view(for block: HTMLBlock) -> some View {
        switch block {
        case .heading(let level, let runs):
            Text(Self.attributed(runs))
                .font(Theme.Fonts.readerHeading(level))
                .foregroundStyle(Theme.fg)
                .padding(.top, 8)
        case .paragraph(let runs):
            Text(Self.attributed(runs)).font(Theme.Fonts.readerBody).lineSpacing(6).foregroundStyle(Theme.body)
        case .image(let url, let caption):
            VStack(alignment: .leading, spacing: 6) {
                InlineRemoteImage(url: url, points: 430)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                if let caption { Text(caption).font(Theme.Fonts.footnote).foregroundStyle(Theme.muted) }
            }
        case .listItem(let marker, let depth, let runs):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker).font(Theme.Fonts.readerBody).foregroundStyle(Theme.muted)
                Text(Self.attributed(runs)).font(Theme.Fonts.readerBody).lineSpacing(5).foregroundStyle(Theme.body)
            }
            .padding(.leading, CGFloat(depth) * 18)
        case .quote(let runs):
            HStack(spacing: 12) {
                Capsule().fill(Theme.accent.opacity(0.55)).frame(width: 3)
                Text(Self.attributed(runs)).font(Theme.Fonts.readerBody.italic()).lineSpacing(5).foregroundStyle(Theme.muted)
            }
            .padding(.vertical, 4)
        case .code(let text):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(text).font(Theme.Fonts.monoFootnote).foregroundStyle(Theme.fg).padding(12)
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
        case .rule:
            Hairline()
        }
    }

    static func attributed(_ runs: [InlineRun]) -> AttributedString {
        var out = AttributedString()
        for run in runs {
            var part = AttributedString(run.text)
            var font = Theme.Fonts.readerBody
            if run.code { font = Theme.Fonts.monoFootnote }
            if run.bold { font = font.bold() }
            if run.italic { font = font.italic() }
            if run.bold || run.italic || run.code { part.font = font }
            if let link = run.link {
                part.link = link
                part.foregroundColor = Theme.accent
                part.underlineStyle = .single
            }
            out += part
        }
        return out
    }
}

/// Shown while a post or article opened from a link loads (only its address is known), with the site
/// as a fallback if it cannot be loaded.
struct LinkStubState: View {
    @Environment(AppModel.self) private var model
    let site: Site
    let url: URL
    let error: String?
    var failure: DestinationFailure? = nil
    var notFoundKey: String = "dest.deleted.post"
    let loading: Bool
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            if let error {
                Image(systemName: icon)
                    .font(.title)
                    .foregroundStyle(failure == .notFound ? Theme.muted : Theme.danger)
                Text(error).font(Theme.Fonts.subheadline).foregroundStyle(failure == .notFound ? Theme.fg : Theme.danger)
                    .multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    if failure == .signInRequired {
                        Button(L10n.f("login.button.site", site.displayName)) { model.loginSite = site }
                            .buttonStyle(PillButtonStyle(kind: .primary))
                    }
                    Button(L10n.t("action.retry"), action: retry).buttonStyle(PillButtonStyle(kind: .secondary))
                    if NotificationRouting.isSafeWebURL(url) {
                        Button(L10n.t("link.openInBrowser")) { model.openBrowser(url) }
                            .buttonStyle(PillButtonStyle(kind: .secondary))
                    }
                }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity)
        .padding(40)
    }

    private var icon: String {
        switch failure {
        case .notFound: return "doc.text.magnifyingglass"
        case .signInRequired: return "person.crop.circle.badge.exclamationmark"
        default: return "exclamationmark.triangle"
        }
    }
}
