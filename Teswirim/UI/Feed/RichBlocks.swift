import SwiftUI
import AVFoundation

// MARK: - Media

/// Up to four photos or videos in a fixed-height grid. Every tile has its final height before any bytes
/// arrive (no layout jumps); tapping opens the full-screen viewer at that item.
struct ImageGrid: View {
    @Environment(AppModel.self) private var model
    let images: [MediaImage]
    var compact: Bool = false

    var body: some View {
        let shown = Array(images.prefix(4))
        let height: CGFloat = {
            if shown.count == 1 { return singleHeight(shown[0]) }
            if shown.count == 2 { return compact ? 132 : 160 }
            return compact ? 94 : 130
        }()
        Group {
            switch shown.count {
            case 1:
                tile(0, height: height)
            case 2:
                HStack(spacing: 3) { tile(0, height: height); tile(1, height: height) }
            case 3:
                HStack(spacing: 3) {
                    tile(0, height: height * 2 + 3)
                    VStack(spacing: 3) { tile(1, height: height); tile(2, height: height) }
                }
            default:
                VStack(spacing: 3) {
                    HStack(spacing: 3) { tile(0, height: height); tile(1, height: height) }
                    HStack(spacing: 3) { tile(2, height: height); tile(3, height: height) }
                }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if images.count > 4 {
                Text("+\(images.count - 4)")
                    .font(Theme.Fonts.captionSemibold).foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(.black.opacity(0.65), in: Capsule())
                    .padding(6)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.Metrics.radius))
        .overlay(RoundedRectangle(cornerRadius: Theme.Metrics.radius).stroke(Theme.border.opacity(0.55), lineWidth: 0.75))
    }

    /// One photo keeps its aspect ratio within compact feed bounds or fuller detail bounds.
    private func singleHeight(_ media: MediaImage) -> CGFloat {
        guard let ratio = media.aspectRatio else { return compact ? 172 : 220 }
        if compact {
            return min(max(290 / ratio, 128), 220)
        }
        return min(max(340 / ratio, 160), 380)
    }

    private func tile(_ index: Int, height: CGFloat) -> some View {
        let media = images[index]
        return MediaTile(media: media, points: images.count == 1 ? 400 : 220)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .contentShape(Rectangle())
            .onTapGesture { model.showMedia(images, at: index) }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(media.isVideo ? L10n.t("a11y.video") : (media.alt ?? L10n.t("a11y.image")))
    }
}

/// Photo (small rendition when available) or video (first frame + play badge).
struct MediaTile: View {
    let media: MediaImage
    let points: CGFloat

    var body: some View {
        if media.isVideo {
            VideoThumbnail(url: media.url, points: points)
                .overlay {
                    Image(systemName: "play.fill")
                        .font(.title3.weight(.bold)).foregroundStyle(.white)
                        .frame(width: 48, height: 48)
                        .background(.black.opacity(0.55), in: Circle())
                }
        } else {
            RemoteImage(url: media.thumbURL ?? media.url, points: points)
        }
    }
}

/// First frame of a remote video, generated once and kept in the decoded-image cache.
struct VideoThumbnail: View {
    let url: URL
    let points: CGFloat
    @State private var image: UIImage?

    init(url: URL, points: CGFloat) {
        self.url = url
        self.points = points
        _image = State(initialValue: ImagePipeline.shared.memory.get(Self.key(url)))
    }

    static func key(_ url: URL) -> String { "video|" + url.absoluteString }

    var body: some View {
        Color.black
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
            }
            .clipped()
            .task(id: url) {
                guard image == nil else { return }
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: points * 3, height: points * 3)
                guard let frame = try? await generator.image(at: CMTime(seconds: 0.5, preferredTimescale: 600)).image else { return }
                let thumb = UIImage(cgImage: frame)
                ImagePipeline.shared.memory.set(thumb, for: Self.key(url))
                withAnimation(.easeOut(duration: 0.15)) { image = thumb }
            }
    }
}

// MARK: - Repost, quote, poll, link, match

/// "↻ Name repost etdi" above a reposted post; tapping opens the reposter's profile.
struct RepostHeader: View {
    @Environment(\.openRoute) private var openRoute
    let author: Author
    let site: Site

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.2.squarepath").font(Theme.Fonts.captionSemibold)
            Text(L10n.f("post.repostedBy", author.displayName)).lineLimit(1)
        }
        .font(Theme.Fonts.footnote)
        .foregroundStyle(Theme.muted)
        .contentShape(Rectangle())
        .onTapGesture { openRoute(.profile(site, author.username)) }
        .accessibilityAddTraits(.isButton)
    }
}

/// Quoted post in a bordered box; tapping opens it.
struct QuoteCard: View {
    @Environment(\.openRoute) private var openRoute
    let quote: QuotedPost
    var compact: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 6) {
            HStack(spacing: 5) {
                AvatarView(url: quote.author.avatarURL, name: quote.author.displayName, size: compact ? 18 : 22)
                Text(quote.author.displayName).font(Theme.Fonts.captionSemibold).foregroundStyle(Theme.fg).lineLimit(1)
                Text("@\(quote.author.username)").font(Theme.Fonts.caption).foregroundStyle(Theme.muted).lineLimit(1)
                if let date = quote.publishedAt {
                    Text(RelativeTime.short(date)).font(Theme.Fonts.caption).foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 0)
            }
            if let title = quote.title {
                Text(title)
                    .font(quote.isArticle ? Theme.Fonts.articleTitle : Theme.Fonts.footnoteSemibold)
                    .foregroundStyle(Theme.fg)
                    .lineLimit(2)
            }
            if !quote.text.isEmpty {
                Text(quote.text)
                    .font(compact ? Theme.Fonts.footnote : Theme.Fonts.subheadline)
                    .foregroundStyle(Theme.body)
                    .lineLimit(compact ? 3 : 6)
            }
            if let first = quote.images.first {
                MediaTile(media: first, points: 260)
                    .frame(maxWidth: .infinity).frame(height: compact ? 104 : 140)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(compact ? 9 : 12)
        .background(Theme.surface.opacity(0.55), in: RoundedRectangle(cornerRadius: Theme.Metrics.radius))
        .overlay(RoundedRectangle(cornerRadius: Theme.Metrics.radius).stroke(Theme.border.opacity(0.55), lineWidth: 0.75))
        .contentShape(Rectangle())
        .onTapGesture { openRoute(Route.open(quote.asFeedItem)) }
        .accessibilityAddTraits(.isButton)
    }
}

/// The post's poll from the shared post state; options are buttons until I have voted (signed in, poll open).
struct VotablePoll: View {
    @Environment(AppModel.self) private var model
    let item: FeedItem
    var compact: Bool = false

    var body: some View {
        let actions = model.postActions
        if let poll = actions.poll(item) {
            let open = !(poll.isEnded || (poll.endsAt.map { $0 < Date() } ?? false))
            let canVote = actions.caps(item.key.site)?.pollVoting == true && open && poll.myChoice == nil
            PollView(poll: poll, compact: compact, vote: canVote ? { option in Task { await actions.vote(item, option: option) } } : nil)
        }
    }
}

/// Poll as bars; with `vote`, options are buttons (results appear after voting, as on the sites).
struct PollView: View {
    let poll: Poll
    var compact: Bool = false
    var vote: ((String) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 8) {
            ForEach(poll.options, id: \.id) { option in
                let showResults = vote == nil && poll.resultsVisible && option.percent != nil
                ZStack(alignment: .leading) {
                    GeometryReader { geo in
                        RoundedRectangle(cornerRadius: compact ? 8 : 10)
                            .fill(option.isWinner || poll.myChoice == option.id ? Theme.accent.opacity(0.22) : Theme.surface)
                            .frame(width: showResults ? geo.size.width * CGFloat((option.percent ?? 0) / 100) : geo.size.width)
                    }
                    HStack(spacing: 6) {
                        Text(option.text)
                            .font(compact
                                  ? (option.isWinner ? Theme.Fonts.footnoteSemibold : Theme.Fonts.footnote)
                                  : (option.isWinner ? Theme.Fonts.subheadlineSemibold : Theme.Fonts.subheadline))
                            .foregroundStyle(Theme.fg)
                            .lineLimit(2)
                        if poll.myChoice == option.id {
                            Image(systemName: "checkmark.circle.fill").font(Theme.Fonts.caption).foregroundStyle(Theme.accent)
                                .accessibilityLabel(L10n.t("poll.yourVote"))
                        }
                        Spacer(minLength: 4)
                        if showResults, let percent = option.percent {
                            Text("\(Int(percent.rounded()))%").font(Theme.Fonts.captionSemibold).foregroundStyle(Theme.muted)
                        }
                    }
                    .padding(.horizontal, compact ? 10 : 12)
                    .padding(.vertical, compact ? 7 : 10)
                }
                .frame(minHeight: compact ? 36 : Theme.Metrics.minTouch)
                .overlay(RoundedRectangle(cornerRadius: compact ? 8 : 10).stroke(vote == nil ? Theme.border.opacity(0.55) : Theme.accent, lineWidth: 0.75))
                .contentShape(Rectangle())
                .onTapGesture {
                    if let vote {
                        Haptics.selection()
                        vote(option.id)
                    }
                }
                .accessibilityAddTraits(vote == nil ? [] : .isButton)
            }
            Text(vote == nil ? footer : L10n.t("poll.tapToVote") + (footer.isEmpty ? "" : " · " + footer))
                .font(Theme.Fonts.caption).foregroundStyle(Theme.muted)
        }
        .accessibilityElement(children: vote == nil ? .combine : .contain)
    }

    private var footer: String {
        var parts: [String] = []
        if let total = poll.totalVotes { parts.append(L10n.f("poll.votes", total)) }
        if poll.isEnded || (poll.endsAt.map { $0 < Date() } ?? false) {
            parts.append(L10n.t("poll.ended"))
        } else if let ends = poll.endsAt {
            parts.append(L10n.f("poll.endsIn", RelativeTime.short(ends)))
        }
        if !poll.resultsVisible { parts.append(L10n.t("poll.hidden")) }
        return parts.joined(separator: " · ")
    }
}

/// Link card with domain, title and image; opens the link (profiles of the two sites open in the app).
struct LinkCardView: View {
    @Environment(\.openURL) private var openURL
    let link: LinkPreview

    var body: some View {
        HStack(spacing: 0) {
            if let image = link.imageURL {
                RemoteImage(url: image, points: 72).frame(width: 68, height: 58)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(link.domain ?? link.url.host ?? "").font(Theme.Fonts.caption).foregroundStyle(Theme.muted).lineLimit(1)
                Text(link.title ?? link.url.absoluteString).font(Theme.Fonts.footnoteSemibold)
                    .foregroundStyle(Theme.fg).lineLimit(2)
            }
            .padding(.horizontal, 9)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(Theme.Fonts.caption).foregroundStyle(Theme.muted).padding(.trailing, 9)
        }
        .frame(minHeight: 54)
        .background(Theme.surface.opacity(0.45), in: RoundedRectangle(cornerRadius: Theme.Metrics.radius))
        .clipShape(RoundedRectangle(cornerRadius: Theme.Metrics.radius))
        .overlay(RoundedRectangle(cornerRadius: Theme.Metrics.radius).stroke(Theme.border.opacity(0.6), lineWidth: 0.75))
        .contentShape(Rectangle())
        .onTapGesture { openURL(link.url) }
        .accessibilityAddTraits(.isLink)
    }
}

/// Football match attached to a Makalam post.
struct MatchCardView: View {
    let match: MatchCard

    var body: some View {
        VStack(spacing: 6) {
            if let competition = match.competition {
                Text(competition).font(Theme.Fonts.caption).foregroundStyle(Theme.muted)
            }
            HStack(spacing: 10) {
                team(match.home, match.homeLogo, alignment: .trailing)
                VStack(spacing: 2) {
                    if let home = match.homeScore, let away = match.awayScore {
                        Text("\(home) : \(away)").font(Theme.Fonts.headline).foregroundStyle(Theme.fg).monospacedDigit()
                    } else {
                        Text("–").font(Theme.Fonts.headline).foregroundStyle(Theme.muted)
                    }
                    if let label = match.statusLabel {
                        Text(label).font(match.isLive ? Theme.Fonts.captionSemibold : Theme.Fonts.caption)
                            .foregroundStyle(match.isLive ? Theme.danger : Theme.muted)
                    }
                }
                .frame(minWidth: 64)
                team(match.away, match.awayLogo, alignment: .leading)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Metrics.radius))
        .accessibilityElement(children: .combine)
    }

    private func team(_ name: String, _ logo: URL?, alignment: HorizontalAlignment) -> some View {
        HStack(spacing: 6) {
            if alignment == .leading, let logo { RemoteImage(url: logo, points: 22, fill: false, placeholder: .clear).frame(width: 22, height: 22) }
            Text(name).font(Theme.Fonts.subheadlineSemibold).foregroundStyle(Theme.fg).lineLimit(1)
            if alignment == .trailing, let logo { RemoteImage(url: logo, points: 22, fill: false, placeholder: .clear).frame(width: 22, height: 22) }
        }
        .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .trailing)
    }
}

/// Everything attached to a post below its text, in the order the sites show it.
struct PostAttachments: View {
    let item: FeedItem
    var compact: Bool = false

    var body: some View {
        let gap: CGFloat = compact ? 4 : 6
        if !item.images.isEmpty { ImageGrid(images: item.images, compact: compact).padding(.top, gap) }
        if item.poll != nil { VotablePoll(item: item, compact: compact).padding(.top, gap) }
        if let match = item.match { MatchCardView(match: match).padding(.top, gap) }
        if let link = item.link, item.images.isEmpty { LinkCardView(link: link).padding(.top, gap) }
        if let quote = item.quote { QuoteCard(quote: quote, compact: compact).padding(.top, gap) }
    }
}
