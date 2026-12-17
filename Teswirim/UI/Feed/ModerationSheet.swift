import SwiftUI

/// Moderation menu group for a Teswirler Pikir or Article, reused in feed cards, context menus, and detail screens.
struct ModerationContentMenuSection: View {
    @Environment(AppModel.self) private var model
    let item: FeedItem

    var body: some View {
        let moderation = model.moderation
        if moderation.canModerate(item) {
            let hidden = moderation.isContentHidden(item)
            let recommended = moderation.isArticleRecommended(item)
            Section(L10n.t("mod.section")) {
                if let hidden {
                    if hidden {
                        Button {
                            moderation.beginRestore(item)
                        } label: {
                            Label(L10n.t("mod.content.restore"), systemImage: "eye")
                        }
                        .disabled(moderation.isContentBusy(item.key))
                    } else {
                        Button {
                            moderation.beginHide(item)
                        } label: {
                            Label(L10n.t("mod.content.hide"), systemImage: "eye.slash")
                        }
                        .disabled(moderation.isContentBusy(item.key))
                    }
                }
                if hidden == nil || (item.kind == .article && recommended == nil) {
                    Button {
                        Task { await moderation.verifyContentState(item) }
                    } label: {
                        Label(L10n.t("mod.status.check"), systemImage: "arrow.clockwise")
                    }
                    .disabled(moderation.isContentBusy(item.key))
                }

                if let recommended {
                    Button {
                        Task { await moderation.toggleRecommend(item) }
                    } label: {
                        Label(L10n.t(recommended ? "mod.article.unrecommend" : "mod.article.recommend"),
                              systemImage: recommended ? "star.slash" : "star")
                    }
                    .disabled(moderation.isContentBusy(item.key))
                }

                Button(role: .destructive) {
                    moderation.beginDeleteContent(item)
                } label: {
                    Label(L10n.t("mod.content.delete"), systemImage: "trash")
                }
                .disabled(moderation.isContentBusy(item.key))
            }
        }
    }
}

/// Moderation menu group for a Teswirler comment (on either a Pikir or an Article).
struct ModerationCommentMenuSection: View {
    @Environment(AppModel.self) private var model
    let comment: Comment
    let post: FeedItem

    var body: some View {
        let moderation = model.moderation
        if moderation.canModerateComment(comment, on: post) {
            Section(L10n.t("mod.section")) {
                Button(role: .destructive) {
                    moderation.beginDeleteComment(comment, on: post)
                } label: {
                    Label(L10n.t("mod.comment.delete"), systemImage: "trash")
                }
                .disabled(moderation.isCommentBusy(comment.key))
            }
        }
    }
}

/// Visible `⋯` button placed on Teswirler feed cards for MODERATOR / ADMIN users.
struct CardModerationMenuButton: View {
    @Environment(AppModel.self) private var model
    let item: FeedItem

    var body: some View {
        if model.moderation.canModerate(item) {
            Menu {
                ShareLink(item: item.webURL) { Label(L10n.t("action.share"), systemImage: "square.and.arrow.up") }
                PostMenuItems(item: item)
            } label: {
                Image(systemName: "ellipsis")
                    .font(Theme.Fonts.subheadlineSemibold)
                    .foregroundStyle(Theme.muted)
                    .frame(minWidth: Theme.Metrics.minTouch, minHeight: Theme.Metrics.minTouch)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(L10n.t("post.more"))
        }
    }
}

/// Compact pills showing confirmed moderation states (hidden, recommended) on cards and details.
struct ModerationStatusBadges: View {
    @Environment(AppModel.self) private var model
    let item: FeedItem

    var body: some View {
        let moderation = model.moderation
        let hidden = moderation.isContentHidden(item) == true
        let recommended = moderation.canModerate(item) && item.kind == .article && moderation.isArticleRecommended(item) == true
        if hidden || recommended {
            HStack(spacing: 6) {
                if hidden {
                    Label(L10n.t("mod.badge.hidden"), systemImage: "eye.slash")
                        .font(Theme.Fonts.caption2Semibold)
                        .foregroundStyle(Theme.warn)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Theme.warnSoft, in: Capsule())
                }
                if recommended {
                    Label(L10n.t("mod.badge.recommended"), systemImage: "star.fill")
                        .font(Theme.Fonts.caption2Semibold)
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Theme.accentSoft, in: Capsule())
                }
            }
            .labelStyle(CompactLabelStyle())
        }
    }
}

/// Presents moderation confirmation forms and error alerts over every tab.
struct ModerationDialogs: ViewModifier {
    @Bindable var moderation: ModerationStore

    func body(content: Content) -> some View {
        content
            .sheet(item: $moderation.activeSheet) { target in
                ModerationFormSheet(target: target)
            }
            .alert(L10n.t("mod.section"),
                   isPresented: Binding(get: { moderation.error != nil }, set: { if !$0 { moderation.error = nil } })) {
                Button("OK", role: .cancel) { moderation.error = nil }
            } message: {
                Text(moderation.error ?? "")
            }
    }
}

/// Short confirmation form shown before hiding, restoring, deleting content/comments, or blocking/unblocking a user.
struct ModerationFormSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let target: ModerationSheetTarget

    @State private var selectedRuleNo: Int?
    @State private var countsAsStrike = false
    @State private var reason = ""
    @State private var submitting = false
    @State private var submitError: String?

    var body: some View {
        let moderation = model.moderation
        NavigationStack {
            Form {
                targetSection
                if target.needsRules {
                    ruleSection(moderation)
                }
                reasonSection
                if let submitError {
                    Section {
                        Text(submitError)
                            .font(Theme.Fonts.subheadline)
                            .foregroundStyle(Theme.danger)
                    }
                }
            }
            .navigationTitle(sheetTitle)
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(submitting)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("action.cancel")) { dismiss() }
                        .disabled(submitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: target.isDestructive ? .destructive : nil) {
                        Task { await submit() }
                    } label: {
                        if submitting {
                            ProgressView()
                        } else {
                            Text(confirmLabel)
                                .foregroundStyle(target.isDestructive ? Theme.danger : Theme.accent)
                        }
                    }
                    .disabled(submitting)
                }
            }
            .task {
                if target.needsRules {
                    await moderation.loadRules()
                }
            }
            .onChange(of: selectedRuleNo) { _, newValue in
                if newValue == nil { countsAsStrike = false }
            }
        }
    }

    @ViewBuilder
    private var targetSection: some View {
        Section(L10n.t("mod.form.target")) {
            HStack(spacing: 6) {
                SourceBadge(site: .teswirler)
                Text(targetKindLabel)
                    .font(Theme.Fonts.footnoteSemibold)
                    .foregroundStyle(Theme.muted)
            }

            switch target {
            case .hideContent(let item), .restoreContent(let item), .deleteContent(let item):
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(item.author.displayName) (@\(item.author.username))")
                        .font(Theme.Fonts.subheadlineSemibold)
                        .foregroundStyle(Theme.fg)
                    if let title = item.title, !title.isEmpty {
                        Text(title)
                            .font(Theme.Fonts.headline)
                            .foregroundStyle(Theme.fg)
                            .lineLimit(2)
                    }
                    if !item.text.isEmpty {
                        Text(item.text)
                            .font(Theme.Fonts.subheadline)
                            .foregroundStyle(Theme.muted)
                            .lineLimit(3)
                    }
                }
            case .deleteComment(let comment, let post):
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(comment.author.displayName) (@\(comment.author.username))")
                        .font(Theme.Fonts.subheadlineSemibold)
                        .foregroundStyle(Theme.fg)
                    if !comment.text.isEmpty {
                        Text(comment.text)
                            .font(Theme.Fonts.subheadline)
                            .foregroundStyle(Theme.muted)
                            .lineLimit(3)
                    }
                    Text(L10n.t(post.kind == .article ? "mod.comment.onArticle" : "mod.comment.onPikir"))
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.muted)
                }
            case .blockUser(let user), .unblockUser(let user):
                VStack(alignment: .leading, spacing: 4) {
                    Text(user.displayName)
                        .font(Theme.Fonts.headline)
                        .foregroundStyle(Theme.fg)
                    Text("@\(user.username)")
                        .font(Theme.Fonts.subheadline)
                        .foregroundStyle(Theme.muted)
                    Text(L10n.f(user.blocked ? "mod.user.unblockScope" : "mod.user.blockScope",
                                user.displayName, user.username))
                        .font(Theme.Fonts.footnote)
                        .foregroundStyle(user.blocked ? Theme.muted : Theme.danger)
                        .padding(.top, 2)
                }
            }

            if case .deleteComment = target {
                Label(L10n.t("mod.comment.deleteWarning"), systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.Fonts.footnote)
                    .foregroundStyle(Theme.danger)
            } else if target.isIrreversible {
                Label(L10n.t("mod.content.deleteWarning"), systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.Fonts.footnote)
                    .foregroundStyle(Theme.danger)
            }
        }
    }

    @ViewBuilder
    private func ruleSection(_ moderation: ModerationStore) -> some View {
        Section {
            if moderation.loadingRules && moderation.rules.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.t("mod.form.loadingRules"))
                        .font(Theme.Fonts.subheadline)
                        .foregroundStyle(Theme.muted)
                }
            } else {
                Picker(L10n.t("mod.form.rule"), selection: $selectedRuleNo) {
                    Text(L10n.t("mod.form.noRule")).tag(Optional<Int>.none)
                    ForEach(moderation.rules) { rule in
                        Text("\(rule.no). \(rule.title)").tag(Optional(rule.no))
                    }
                }
                .disabled(submitting)

                if let rulesError = moderation.rulesError, moderation.rules.isEmpty {
                    HStack {
                        Text(rulesError)
                            .font(Theme.Fonts.footnote)
                            .foregroundStyle(Theme.danger)
                        Spacer()
                        Button(L10n.t("action.retry")) {
                            Task { await moderation.loadRules(force: true) }
                        }
                        .font(Theme.Fonts.footnoteSemibold)
                        .disabled(submitting)
                    }
                }

                if selectedRuleNo != nil {
                    Toggle(L10n.t("mod.form.strike"), isOn: $countsAsStrike)
                        .disabled(submitting)
                }
            }
        } header: {
            Text(L10n.t("mod.form.ruleHeader"))
        } footer: {
            Text(L10n.t(selectedRuleNo != nil ? "mod.form.ruleSelectedFooter" : "mod.form.noRuleFooter"))
        }
    }

    private var reasonSection: some View {
        Section(L10n.t("mod.form.reason")) {
            TextField(L10n.t("mod.form.reasonPlaceholder"), text: $reason, axis: .vertical)
                .lineLimit(2...5)
                .disabled(submitting)
        }
    }

    private var sheetTitle: String {
        switch target {
        case .hideContent: return L10n.t("mod.content.hide")
        case .restoreContent: return L10n.t("mod.content.restore")
        case .deleteContent: return L10n.t("mod.content.delete")
        case .deleteComment: return L10n.t("mod.comment.delete")
        case .blockUser: return L10n.t("mod.user.block")
        case .unblockUser: return L10n.t("mod.user.unblock")
        }
    }

    private var confirmLabel: String {
        switch target {
        case .hideContent: return L10n.t("mod.content.hide")
        case .restoreContent: return L10n.t("mod.content.restoreShort")
        case .deleteContent, .deleteComment: return L10n.t("mod.content.delete")
        case .blockUser: return L10n.t("mod.user.blockShort")
        case .unblockUser: return L10n.t("mod.user.unblock")
        }
    }

    private var targetKindLabel: String {
        switch target {
        case .hideContent(let item), .restoreContent(let item), .deleteContent(let item):
            return L10n.t(item.kind == .article ? "article.title" : "post.title")
        case .deleteComment:
            return L10n.t("mod.target.comment")
        case .blockUser, .unblockUser:
            return L10n.t("mod.target.user")
        }
    }

    private func submit() async {
        guard !submitting else { return }
        submitting = true
        submitError = nil
        let payload = ModerationActionPayload(
            reason: reason,
            ruleNo: target.needsRules ? selectedRuleNo : nil,
            strike: (target.needsRules && selectedRuleNo != nil) ? countsAsStrike : false
        )
        let failure = await model.moderation.submit(target, payload: payload)
        submitting = false
        if let failure {
            submitError = failure
        } else {
            dismiss()
        }
    }
}
