import SwiftUI
import SafariServices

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

    static func tag(_ tag: String) -> URL? {
        var c = URLComponents()
        c.scheme = scheme
        c.host = "tag"
        c.path = "/" + String(tag.drop { $0 == "#" })
        return c.url
    }

    static func route(for url: URL) -> Route? {
        if url.scheme == scheme, url.host == "tag" {
            let tag = String(url.path.dropFirst())
            return tag.isEmpty ? nil : .tag(tag)
        }
        guard url.scheme == scheme, url.host == "profile" else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count == 2, let site = Site(rawValue: parts[0]) else { return nil }
        return .profile(site, parts[1])
    }

    /// Profiles, posts and articles of the two sites open natively instead of in a browser.
    static func route(forWeb url: URL) -> Route? {
        switch SiteLink.parse(url) {
        case .profile(let site, let username): return .profile(site, username)
        case .post(let item): return .post(item)
        case .article(let item): return .article(item)
        case .tag(let tag): return .tag(tag)
        case nil: return nil
        }
    }
}

extension View {
    /// Wires `openRoute` and link handling for one navigation stack: links to the two sites open natively,
    /// other web links in the in-app browser, everything else (mail, phone) with the system.
    func routing(browse: @escaping @MainActor (URL) -> Void, _ push: @escaping @MainActor (Route) -> Void) -> some View {
        environment(\.openRoute, push)
            .environment(\.openURL, OpenURLAction { url in
                if let route = AppLink.route(for: url) ?? AppLink.route(forWeb: url) {
                    push(route)
                    return .handled
                }
                if ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                    browse(url)
                    return .handled
                }
                return .systemAction
            })
    }
}

/// Web page shown in the in-app browser.
struct BrowserLink: Identifiable {
    let id = UUID()
    let url: URL
}

/// `SFSafariViewController`: reader mode, sharing, "open in Safari", and the app keeps its place.
struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.preferredControlTintColor = UIColor(Theme.accent)
        controller.dismissButtonStyle = .close
        return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

/// Full-screen media viewer request (images and videos of one post or message).
struct MediaViewerItem: Identifiable {
    let id = UUID()
    let media: [MediaImage]
    let index: Int
}
