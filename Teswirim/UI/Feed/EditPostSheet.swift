import SwiftUI

/// Edit the text of my post on its site (Makalam `intent: edit`); photos stay as they are.
struct EditPostSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let item: FeedItem
    @State private var text: String
    @State private var saving = false

    init(item: FeedItem) {
        self.item = item
        _text = State(initialValue: item.text)
    }

    var body: some View {
        let limit = model.postActions.caps(item.key.site)?.textLimit
        NavigationStack {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    SourceBadge(site: item.key.site)
                    Text(L10n.f("post.editOn", item.key.site.displayName)).font(Theme.Fonts.footnote).foregroundStyle(Theme.muted)
                }
                TextEditor(text: $text)
                    .font(Theme.Fonts.body)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Metrics.radius))
                if let limit {
                    Text("\(text.count) / \(limit)").font(Theme.Fonts.caption).monospacedDigit()
                        .foregroundStyle(text.count > limit ? Theme.danger : Theme.muted)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .padding(Theme.Metrics.rowPadding)
            .background(Theme.bg)
            .navigationTitle(L10n.t("post.edit"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.t("action.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task {
                            saving = true
                            if await model.postActions.edit(item, text: text) { dismiss() }
                            saving = false
                        }
                    } label: {
                        if saving { ProgressView() } else { Text(L10n.t("post.save")) }
                    }
                    .disabled(saving || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || text == item.text || (limit.map { text.count > $0 } ?? false))
                }
            }
        }
    }
}
