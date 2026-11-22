import SwiftUI

/// Pushes a route on the navigation stack of the current tab. Set on every `NavigationStack`, so rows,
/// avatars, quotes and @mentions deep inside a screen can open posts and profiles.
private struct OpenRouteKey: EnvironmentKey {
    static let defaultValue: @MainActor (Route) -> Void = { _ in }
}

extension EnvironmentValues {
    var openRoute: @MainActor (Route) -> Void {
        get { self[OpenRouteKey.self] }
        set { self[OpenRouteKey.self] = newValue }
    }
}

/// In-app links in post text: `teswirim://profile/<site>/<username>`.
enum AppLink {
    static let scheme = "teswirim"

    static func profile(_ site: Site, _ username: String) -> URL? {
        var c = URLComponents()
        c.scheme = scheme
        c.host = "profile"
        c.path = "/\(site.rawValue)/\(username)"
        return c.url
    }

    static func route(for url: URL) -> Route? {
        guard url.scheme == scheme, url.host == "profile" else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count == 2, let site = Site(rawValue: parts[0]) else { return nil }
        return .profile(site, parts[1])
    }

    /// Profile links of the two sites opened natively instead of in Safari.
    static func route(forWeb url: URL) -> Route? {
        guard let host = url.host?.lowercased() else { return nil }
        let site: Site? = host.hasSuffix("makalam.com") ? .makalam : (host.hasSuffix("teswirler.com") ? .teswirler : nil)
        guard let site else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count == 1, parts[0].hasPrefix("@"), parts[0].count > 1 else { return nil }
        return .profile(site, String(parts[0].dropFirst()))
    }
}

extension View {
    /// Wires `openRoute` and in-app link handling for one navigation stack.
    func routing(_ push: @escaping @MainActor (Route) -> Void) -> some View {
        environment(\.openRoute, push)
            .environment(\.openURL, OpenURLAction { url in
                if let route = AppLink.route(for: url) ?? AppLink.route(forWeb: url) {
                    push(route)
                    return .handled
                }
                return .systemAction
            })
    }
}

/// Full-screen media viewer request (images and videos of one post or message).
struct MediaViewerItem: Identifiable {
    let id = UUID()
    let media: [MediaImage]
    let index: Int
}
