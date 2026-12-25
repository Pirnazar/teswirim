import SwiftUI
import UIKit

/// Native iOS visual system for Teswirim:
/// - Semantic iOS system surfaces (automatic Dark Mode base/elevated layers and Increase Contrast)
/// - Caspian Teal-Blue brand accent (`#0E5A8A` light / `#58B4E8` dark, >= 7.3:1)
/// - Distinct, non-colliding editorial source tints (Makalam Indigo / Teswirler Plum)
/// - Dynamic Type typography pairing SF Pro (UI & Pikirler) with New York serif (Makalalar)
/// - 44pt Apple HIG touch targets across interactive controls
enum Theme {
    static func dynamic(light: UInt32, dark: UInt32,
                        highContrastLight: UInt32? = nil,
                        highContrastDark: UInt32? = nil) -> Color {
        Color(UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let isHigh = traits.accessibilityContrast == .high
            if isDark {
                return UIColor(hex: isHigh ? (highContrastDark ?? dark) : dark)
            } else {
                return UIColor(hex: isHigh ? (highContrastLight ?? light) : light)
            }
        })
    }

    // MARK: Semantic System Surfaces & Foreground
    static let bg = Color(UIColor.systemBackground)
    static let surface = Color(UIColor.secondarySystemBackground)
    static let raised = Color(UIColor.tertiarySystemBackground)
    static let border = Color(UIColor.separator)
    static let fg = Color(UIColor.label)
    static let body = Color(UIColor.label)
    static let muted = Color(UIColor.secondaryLabel)

    // MARK: Brand Accent (Caspian Teal-Blue, >= 7.3:1 on light and dark)
    static let accent = dynamic(light: 0x0E5A8A, dark: 0x58B4E8,
                                highContrastLight: 0x094166, highContrastDark: 0x80CAFF)
    static let accentSoft = dynamic(light: 0xE6F2F9, dark: 0x112838)
    static let onAccent = dynamic(light: 0xFFFFFF, dark: 0x000000)

    // MARK: Signals (all >= 5.1:1 against their target surfaces)
    static let like = dynamic(light: 0xD12055, dark: 0xFF6B93,
                              highContrastLight: 0xA81440, highContrastDark: 0xFF8CAE)
    static let danger = dynamic(light: 0xC62828, dark: 0xFF6B6B,
                                highContrastLight: 0x9E1C1C, highContrastDark: 0xFF8A8A)
    /// Solid red fill for white-text badges (5.62:1 light, 5.45:1 dark with #FFFFFF).
    static let dangerFill = dynamic(light: 0xC62828, dark: 0xC92A2D,
                                    highContrastLight: 0xA31B1B, highContrastDark: 0xB81F22)
    static let dangerSoft = dynamic(light: 0xFDEEEE, dark: 0x2A1416)
    static let warn = dynamic(light: 0x8C5208, dark: 0xF0B44F,
                              highContrastLight: 0x6E3E04, highContrastDark: 0xFFC76E)
    static let warnSoft = dynamic(light: 0xFBF0DC, dark: 0x2C2210)
    static let ok = dynamic(light: 0x0B7042, dark: 0x41CF8F,
                            highContrastLight: 0x075431, highContrastDark: 0x6CE3AD)
    static let okSoft = dynamic(light: 0xE4F4EC, dark: 0x12281E)
    /// Accessible @mention color (6.21:1 light, 9.53:1 dark).
    static let mention = dynamic(light: 0x0A6E58, dark: 0x4CD8B0,
                                 highContrastLight: 0x075242, highContrastDark: 0x7AE8C8)

    static let avatar = Color(UIColor.secondarySystemFill)
    static let avatarFg = Color(UIColor.secondaryLabel)
    static let inverse = Color(UIColor.label)
    static let inverseFg = Color(UIColor.systemBackground)

    // MARK: Distinct Source Tints (never colliding with global accent)
    static let makalamTint = dynamic(light: 0x3D4DB7, dark: 0x9AA8FF,
                                     highContrastLight: 0x2B3894, highContrastDark: 0xBCC6FF)
    static let teswirlerTint = dynamic(light: 0x7C3A8C, dark: 0xD49CE2,
                                       highContrastLight: 0x5E286B, highContrastDark: 0xE4BAF0)

    static func sourceTint(_ site: Site) -> Color {
        site == .makalam ? makalamTint : teswirlerTint
    }

    enum Metrics {
        static let avatar: CGFloat = 34
        static let rowPadding: CGFloat = 14
        static let radius: CGFloat = 12
        static let cardRadius: CGFloat = 14
        static let pill: CGFloat = 999
        static let minTouch: CGFloat = 44
        static let compactActionHeight: CGFloat = 32
    }

    // MARK: Dynamic Type Typography Scale
    enum Fonts {
        static let body = Font.body
        static let feedBody = Font.subheadline
        static let callout = Font.callout
        static let headline = Font.headline
        static let subheadline = Font.subheadline
        static let subheadlineSemibold = Font.subheadline.weight(.semibold)
        static let footnote = Font.footnote
        static let footnoteSemibold = Font.footnote.weight(.semibold)
        static let caption = Font.caption
        static let captionSemibold = Font.caption.weight(.semibold)
        static let caption2 = Font.caption2
        static let caption2Semibold = Font.caption2.weight(.semibold)
        static let monoFootnote = Font.system(.footnote, design: .monospaced)

        /// New York serif pairing for long-form editorial articles (Makalalar).
        static let articleTitle = Font.system(.headline, design: .serif, weight: .bold)
        static let articleHeroTitle = Font.system(.title, design: .serif, weight: .bold)
        static let articleExcerpt = Font.system(.footnote, design: .serif)
        static let readerBody = Font.system(.body, design: .serif)

        static func readerHeading(_ level: Int) -> Font {
            switch level {
            case ...2: return Font.system(.title2, design: .serif, weight: .bold)
            case 3: return Font.system(.title3, design: .serif, weight: .bold)
            default: return Font.system(.headline, design: .serif, weight: .bold)
            }
        }
    }

    /// Kept for compatibility with existing reader views.
    static let readerBody = Fonts.readerBody
}

enum Haptics {
    static func light() {
        #if canImport(UIKit)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }

    static func selection() {
        #if canImport(UIKit)
        UISelectionFeedbackGenerator().selectionChanged()
        #endif
    }

    static func success() {
        #if canImport(UIKit)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        #endif
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

// MARK: - Shared building blocks

struct Hairline: View {
    @Environment(\.displayScale) private var scale
    var body: some View { Rectangle().fill(Theme.border.opacity(0.65)).frame(height: 1 / max(scale, 1)) }
}

struct AvatarView: View {
    let url: URL?
    let name: String
    var size: CGFloat = Theme.Metrics.avatar

    var body: some View {
        ZStack {
            Theme.avatar
            Text(String(name.prefix(1)).uppercased())
                .font(.system(size: max(11, size * 0.40), weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.avatarFg)
            if url != nil {
                RemoteImage(url: url, points: size, placeholder: .clear)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().stroke(Theme.border.opacity(0.5), lineWidth: 0.5))
        .accessibilityHidden(true)
    }
}

/// Editorial source indicator ("Makalam" / "Teswirler") with distinct color and compact capsule.
struct SourceBadge: View {
    let site: Site
    var body: some View {
        let tint = Theme.sourceTint(site)
        HStack(spacing: 3) {
            Circle()
                .fill(tint)
                .frame(width: 4.5, height: 4.5)
            Text(site.displayName)
                .font(Theme.Fonts.caption2Semibold)
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 1.5)
        .background(tint.opacity(0.11), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(L10n.f("a11y.source", site.displayName)))
    }
}

/// Verified account seal shown next to verified authors (Teswirler `isVerified`).
struct VerifiedBadge: View {
    var body: some View {
        Image(systemName: "checkmark.seal.fill")
            .font(Theme.Fonts.caption)
            .foregroundStyle(Theme.accent)
            .accessibilityLabel(L10n.t("a11y.verified"))
    }
}

struct FilterBar: View {
    @Binding var filter: SiteFilter

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(SiteFilter.allCases) { option in
                    let selected = option == filter
                    Button {
                        if filter != option {
                            Haptics.selection()
                            filter = option
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if option != .all, let site = option.sites.first {
                                Circle()
                                    .fill(selected ? Theme.inverseFg : Theme.sourceTint(site))
                                    .frame(width: 5, height: 5)
                            }
                            Text(option.title)
                                .font(Theme.Fonts.footnoteSemibold)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .foregroundStyle(selected ? Theme.inverseFg : Theme.fg)
                        .background(selected ? Theme.inverse : Theme.surface, in: Capsule())
                        .overlay(Capsule().stroke(selected ? Color.clear : Theme.border.opacity(0.45), lineWidth: 0.5))
                        .frame(minHeight: 34)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, Theme.Metrics.rowPadding)
        }
        .padding(.vertical, 4)
        .background(Theme.bg)
    }
}

extension SiteFilter {
    var title: String {
        switch self {
        case .all: return L10n.t("filter.all")
        case .makalam: return "Makalam"
        case .teswirler: return "Teswirler"
        }
    }
}

/// Banner for a source that failed while the other one keeps working.
struct SourceErrorBanner: View {
    let site: Site
    let message: String
    let retry: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(Theme.Fonts.headline)
                .foregroundStyle(Theme.warn)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.f("source.unavailable", site.displayName))
                    .font(Theme.Fonts.subheadlineSemibold)
                    .foregroundStyle(Theme.fg)
                Text(message)
                    .font(Theme.Fonts.footnote)
                    .foregroundStyle(Theme.muted)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Button(L10n.t("action.retry"), action: retry)
                .buttonStyle(PillButtonStyle(kind: .secondary, compact: true))
        }
        .padding(12)
        .background(Theme.warnSoft, in: RoundedRectangle(cornerRadius: Theme.Metrics.radius))
        .padding(.horizontal, Theme.Metrics.rowPadding)
        .padding(.vertical, 6)
    }
}

struct PillButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, accent }
    var kind: Kind = .primary
    var compact: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(compact ? Theme.Fonts.footnoteSemibold : Theme.Fonts.subheadlineSemibold)
            .padding(.horizontal, compact ? 14 : 18)
            .padding(.vertical, compact ? 8 : 10)
            .frame(minHeight: Theme.Metrics.minTouch)
            .foregroundStyle(foreground)
            .background(background, in: Capsule())
            .overlay(Capsule().stroke(kind == .secondary ? Theme.border : .clear, lineWidth: 0.75))
            .opacity(configuration.isPressed ? 0.78 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }

    private var foreground: Color {
        switch kind {
        case .primary: return Theme.inverseFg
        case .secondary: return Theme.fg
        case .accent: return Theme.onAccent
        }
    }

    private var background: Color {
        switch kind {
        case .primary: return Theme.inverse
        case .secondary: return Theme.surface
        case .accent: return Theme.accent
        }
    }
}

struct EmptyStateView: View {
    let systemImage: String
    let title: String
    var message: String? = nil

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            if let message {
                Text(message)
            }
        }
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity)
    }
}

/// Floating pill toast used for quick non-blocking feedback (e.g. copied text).
struct ToastBanner: View {
    let message: String

    var body: some View {
        Text(message)
            .font(Theme.Fonts.footnoteSemibold)
            .foregroundStyle(Theme.inverseFg)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(Theme.inverse.opacity(0.92), in: Capsule())
            .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
            .allowsHitTesting(false)
            .accessibilityAddTraits(.isStaticText)
    }
}

/// Subtle skeleton placeholder shown while a feed is performing its initial cold load.
struct FeedSkeletonRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isArticle: Bool
    @State private var pulse = false

    var body: some View {
        VStack(spacing: 0) {
            if isArticle {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Circle().fill(Theme.surface).frame(width: 20, height: 20)
                        RoundedRectangle(cornerRadius: 4).fill(Theme.surface).frame(width: 110, height: 11)
                        Spacer()
                    }
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            RoundedRectangle(cornerRadius: 4).fill(Theme.surface).frame(height: 15)
                            RoundedRectangle(cornerRadius: 4).fill(Theme.surface).frame(width: 180, height: 15)
                            RoundedRectangle(cornerRadius: 4).fill(Theme.surface).frame(height: 11)
                        }
                        RoundedRectangle(cornerRadius: 10).fill(Theme.surface).frame(width: 74, height: 74)
                    }
                }
                .padding(.horizontal, Theme.Metrics.rowPadding)
                .padding(.vertical, 12)
                Hairline().padding(.leading, Theme.Metrics.rowPadding)
            } else {
                HStack(alignment: .top, spacing: 10) {
                    Circle().fill(Theme.surface).frame(width: Theme.Metrics.avatar, height: Theme.Metrics.avatar)
                    VStack(alignment: .leading, spacing: 7) {
                        RoundedRectangle(cornerRadius: 4).fill(Theme.surface).frame(width: 130, height: 12)
                        RoundedRectangle(cornerRadius: 4).fill(Theme.surface).frame(height: 13)
                        RoundedRectangle(cornerRadius: 4).fill(Theme.surface).frame(width: 210, height: 13)
                        HStack(spacing: 24) {
                            RoundedRectangle(cornerRadius: 4).fill(Theme.surface).frame(width: 34, height: 10)
                            RoundedRectangle(cornerRadius: 4).fill(Theme.surface).frame(width: 34, height: 10)
                            RoundedRectangle(cornerRadius: 4).fill(Theme.surface).frame(width: 34, height: 10)
                        }
                        .padding(.top, 2)
                    }
                }
                .padding(.horizontal, Theme.Metrics.rowPadding)
                .padding(.vertical, 12)
                Hairline().padding(.leading, Theme.Metrics.rowPadding + Theme.Metrics.avatar + 10)
            }
        }
        .opacity(pulse ? 0.52 : 1.0)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
        .accessibilityHidden(true)
    }
}

enum RelativeTime {
    /// Compact relative time like makalam.com ("1 sag", "5 min", "20 noý").
    static func short(_ date: Date, now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return L10n.t("time.now") }
        if seconds < 3600 { return L10n.f("time.minutes", Int(seconds / 60)) }
        if seconds < 86_400 { return L10n.f("time.hours", Int(seconds / 3600)) }
        if seconds < 7 * 86_400 { return L10n.f("time.days", Int(seconds / 86_400)) }
        let style = Date.FormatStyle.dateTime.day().month(.abbreviated)
        let calendar = Calendar.current
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return date.formatted(style)
        }
        return date.formatted(style.year())
    }

    static func full(_ date: Date) -> String {
        date.formatted(date: .long, time: .shortened)
    }
}
