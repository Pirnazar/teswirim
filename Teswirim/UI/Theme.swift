import SwiftUI

/// Visual language modelled on makalam.com (tokens from its `--mk-*` CSS variables):
/// flat white/near-black surfaces, hairline dividers, one blue accent, Inter/SF text,
/// 36pt round avatars, muted metadata and rounded quote boxes.
enum Theme {
    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }

    static let bg = dynamic(light: 0xFFFFFF, dark: 0x101010)
    static let surface = dynamic(light: 0xF4F4F4, dark: 0x1D1D1D)
    static let raised = dynamic(light: 0xFFFFFF, dark: 0x181818)
    static let border = dynamic(light: 0xE5E5E5, dark: 0x2A2A2A)
    static let fg = dynamic(light: 0x0F0F0F, dark: 0xF3F3F3)
    static let body = dynamic(light: 0x0F0F0F, dark: 0xE6E6E6)
    static let muted = dynamic(light: 0x707070, dark: 0x8B8B8B)
    static let accent = dynamic(light: 0x0B63CE, dark: 0x5AA8FF)
    static let accentSoft = dynamic(light: 0xE8F1FC, dark: 0x14253A)
    static let onAccent = dynamic(light: 0xFFFFFF, dark: 0x101010)
    static let like = dynamic(light: 0xE0245E, dark: 0xFF4F7B)
    static let danger = dynamic(light: 0xC62828, dark: 0xFF6B6B)
    static let dangerSoft = dynamic(light: 0xFDEEEE, dark: 0x2A1416)
    static let warn = dynamic(light: 0x93590A, dark: 0xEEB04C)
    static let warnSoft = dynamic(light: 0xFBF0DC, dark: 0x2C2210)
    static let ok = dynamic(light: 0x0C7A48, dark: 0x41CF8F)
    static let okSoft = dynamic(light: 0xE4F4EC, dark: 0x12281E)
    static let mention = dynamic(light: 0x0B8A6F, dark: 0x41CF8F)
    static let avatar = dynamic(light: 0xE5E7EB, dark: 0x26282C)
    static let avatarFg = dynamic(light: 0x374151, dark: 0xC7CBD1)
    static let inverse = dynamic(light: 0x0F0F0F, dark: 0xF3F3F3)
    static let inverseFg = dynamic(light: 0xFFFFFF, dark: 0x101010)

    /// Source labels stay text-first; the tint only helps scanning.
    static func sourceTint(_ site: Site) -> Color {
        site == .makalam ? accent : dynamic(light: 0x6B4DE6, dark: 0xB9A6FF)
    }

    enum Metrics {
        static let avatar: CGFloat = 36
        static let rowPadding: CGFloat = 16
        static let radius: CGFloat = 12
        static let pill: CGFloat = 999
    }

    static let readerBody = Font.system(size: 18, weight: .regular)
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
    var body: some View { Rectangle().fill(Theme.border).frame(height: 1 / max(scale, 1)) }
}

struct AvatarView: View {
    let url: URL?
    let name: String
    var size: CGFloat = Theme.Metrics.avatar

    var body: some View {
        AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.15))) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                ZStack {
                    Theme.avatar
                    Text(String(name.prefix(1)).uppercased())
                        .font(.system(size: size * 0.42, weight: .semibold))
                        .foregroundStyle(Theme.avatarFg)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

/// Text label "Makalam" / "Teswirler" shown next to the author.
struct SourceBadge: View {
    let site: Site
    var body: some View {
        Text(site.displayName)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Theme.sourceTint(site))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Theme.sourceTint(site).opacity(0.12), in: Capsule())
            .accessibilityLabel(Text(L10n.f("a11y.source", site.displayName)))
    }
}

struct FilterBar: View {
    @Binding var filter: SiteFilter

    var body: some View {
        HStack(spacing: 8) {
            ForEach(SiteFilter.allCases) { option in
                let selected = option == filter
                Button {
                    filter = option
                } label: {
                    Text(option.title)
                        .font(.system(size: 14, weight: .semibold))
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .foregroundStyle(selected ? Theme.inverseFg : Theme.fg)
                        .background(selected ? Theme.inverse : Color.clear, in: Capsule())
                        .overlay(Capsule().stroke(selected ? Color.clear : Theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Metrics.rowPadding)
        .padding(.vertical, 8)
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
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.f("source.unavailable", site.displayName)).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.fg)
                Text(message).font(.system(size: 13)).foregroundStyle(Theme.muted).lineLimit(2)
            }
            Spacer()
            Button(L10n.t("action.retry"), action: retry)
                .font(.system(size: 14, weight: .semibold))
                .buttonStyle(PillButtonStyle(kind: .secondary))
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

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .padding(.horizontal, 16)
            .frame(minHeight: 36)
            .foregroundStyle(foreground)
            .background(background, in: Capsule())
            .overlay(Capsule().stroke(kind == .secondary ? Theme.border : .clear, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.75 : 1)
    }

    private var foreground: Color {
        switch kind { case .primary: return Theme.inverseFg; case .secondary: return Theme.fg; case .accent: return Theme.onAccent }
    }

    private var background: Color {
        switch kind { case .primary: return Theme.inverse; case .secondary: return Theme.bg; case .accent: return Theme.accent }
    }
}

struct EmptyStateView: View {
    let systemImage: String
    let title: String
    var message: String? = nil

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage).font(.system(size: 28)).foregroundStyle(Theme.muted)
            Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.fg)
            if let message { Text(message).font(.system(size: 14)).foregroundStyle(Theme.muted).multilineTextAlignment(.center) }
        }
        .padding(32)
        .frame(maxWidth: .infinity)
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
