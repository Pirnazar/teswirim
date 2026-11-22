import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum APIError: Error, Equatable, Sendable {
    /// Server answered with an error status. `message` is the server's own text when it sent one.
    case http(status: Int, message: String?)
    /// The request certainly did not reach the server (offline, DNS, refused connection).
    case offline
    /// The request may have reached the server but no answer arrived (timeout, dropped connection).
    case uncertain
    case decoding(String)
    case signInRequired
    /// The site has no API for this operation; the String is a localization key explaining why.
    case notSupported(String)

    public var isRetriableWithoutRisk: Bool {
        switch self {
        case .offline: return true
        case .http(let status, _): return status >= 500 || status == 429
        default: return false
        }
    }

    public var userMessage: String {
        switch self {
        case .http(let status, let message):
            if let message, !message.isEmpty { return message }
            return "HTTP \(status)"
        case .offline: return L10n.t("error.offline")
        case .uncertain: return L10n.t("error.uncertain")
        case .decoding: return L10n.t("error.decoding")
        case .signInRequired: return L10n.t("error.signin")
        case .notSupported(let key): return L10n.t(key)
        }
    }

    static func from(_ error: Error) -> APIError {
        if let api = error as? APIError { return api }
        if let url = error as? URLError {
            switch url.code {
            case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                 .internationalRoamingOff, .dataNotAllowed, .secureConnectionFailed, .appTransportSecurityRequiresSecureConnection:
                return .offline
            default:
                return .uncertain
            }
        }
        return .uncertain
    }
}

/// Response body plus metadata.
public struct HTTPResult: Sendable {
    public var status: Int
    public var data: Data
    public var headers: [String: String]
    public var url: URL?
}

/// Claims of a JWT payload (no signature check: only used to read `sub` and `exp` of our own tokens).
public enum JWT {
    public static func claims(_ token: String) -> JSONValue? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var b64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64) else { return nil }
        return try? JSONValue(data: data)
    }

    public static func expiry(_ token: String) -> Date? {
        guard let exp = claims(token)?["exp"]?.int else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(exp))
    }
}

/// Coalesces concurrent identical requests into one.
actor InFlightRequests {
    private var tasks: [String: Task<HTTPResult, Error>] = [:]

    func run(_ key: String, _ work: @escaping @Sendable () async throws -> HTTPResult) async throws -> HTTPResult {
        if let running = tasks[key] { return try await running.value }
        let task = Task { try await work() }
        tasks[key] = task
        defer { tasks[key] = nil }
        return try await task.value
    }
}

/// One isolated HTTP stack per site: its own ephemeral URLSession and cookie jar, so the two
/// accounts never share cookies, caches or credentials.
public final class SiteHTTP: @unchecked Sendable {
    public let session: URLSession
    public let cookies: HTTPCookieStorage
    private let userAgent: String

    /// `protocolClasses`: test doubles for the network (`URLProtocol` subclasses).
    public init(userAgent: String = "Teswirim/1.0 (iOS)", timeout: TimeInterval = 20, protocolClasses: [AnyClass]? = nil) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        if let protocolClasses { config.protocolClasses = protocolClasses }
        config.httpShouldSetCookies = true
        config.httpCookieAcceptPolicy = .always
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        #if canImport(Darwin)
        // Ephemeral configurations get their own in-memory cookie jar on Apple platforms.
        let jar = config.httpCookieStorage ?? HTTPCookieStorage.shared
        #else
        let jar = HTTPCookieStorage.sharedCookieStorage(forGroupContainerIdentifier: "teswirim-" + UUID().uuidString)
        #endif
        config.httpCookieStorage = jar
        session = URLSession(configuration: config)
        cookies = jar
        self.userAgent = userAgent
    }

    private let inFlight = InFlightRequests()

    /// Identical GET requests running at the same time (two screens, a notification check and the chat list…)
    /// share one network call. Writes are never shared.
    public func send(_ request: URLRequest) async throws -> HTTPResult {
        var request = request
        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        }
        let prepared = request
        guard (prepared.httpMethod ?? "GET") == "GET", prepared.httpBody == nil, let url = prepared.url else {
            return try await perform(prepared)
        }
        let key = [url.absoluteString, prepared.value(forHTTPHeaderField: "Authorization") ?? "",
                   prepared.value(forHTTPHeaderField: "Accept") ?? ""].joined(separator: "|")
        return try await inFlight.run(key) { try await self.perform(prepared) }
    }

    private func perform(_ request: URLRequest) async throws -> HTTPResult {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw APIError.uncertain }
            var headers: [String: String] = [:]
            for (k, v) in http.allHeaderFields {
                if let k = k as? String, let v = v as? String { headers[k.lowercased()] = v }
            }
            return HTTPResult(status: http.statusCode, data: data, headers: headers, url: http.url)
        } catch {
            throw APIError.from(error)
        }
    }

    // MARK: Cookie persistence (values go to the Keychain via SecretStore)

    public func exportCookies() -> Data {
        let list: [[String: String]] = (cookies.cookies ?? []).map { cookie in
            var d = ["name": cookie.name, "value": cookie.value, "domain": cookie.domain, "path": cookie.path]
            if let expires = cookie.expiresDate { d["expires"] = String(expires.timeIntervalSince1970) }
            if cookie.isSecure { d["secure"] = "1" }
            return d
        }
        return (try? JSONSerialization.data(withJSONObject: list)) ?? Data()
    }

    public func importCookies(_ data: Data) {
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: String]] else { return }
        for d in list {
            var props: [HTTPCookiePropertyKey: Any] = [
                .name: d["name"] ?? "", .value: d["value"] ?? "", .domain: d["domain"] ?? "", .path: d["path"] ?? "/",
            ]
            if let e = d["expires"], let t = Double(e) {
                let date = Date(timeIntervalSince1970: t)
                if date < Date() { continue }
                props[.expires] = date
            }
            if d["secure"] == "1" { props[.secure] = "TRUE" }
            if let cookie = HTTPCookie(properties: props) { cookies.setCookie(cookie) }
        }
    }

    public func clearCookies() {
        for cookie in cookies.cookies ?? [] { cookies.deleteCookie(cookie) }
    }

    public func cookieValue(_ name: String, for url: URL) -> String? {
        cookies.cookies(for: url)?.first { $0.name == name }?.value
    }
}

extension URLRequest {
    static func get(_ url: URL, accept: String = "application/json") -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = "GET"
        r.setValue(accept, forHTTPHeaderField: "Accept")
        return r
    }

    static func json(_ method: String, _ url: URL, body: JSONValue?) -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = body.serialized()
        }
        return r
    }
}

/// Minimal multipart/form-data builder for photo uploads and Django form posts.
public struct MultipartForm {
    public let boundary = "teswirim-" + UUID().uuidString
    private var body = Data()

    public init() {}

    public mutating func field(_ name: String, _ value: String) {
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
    }

    public mutating func file(_ name: String, filename: String, mime: String, data: Data) {
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\nContent-Type: \(mime)\r\n\r\n".data(using: .utf8)!)
        body.append(data)
        body.append("\r\n".data(using: .utf8)!)
    }

    public func finish() -> (contentType: String, body: Data) {
        var out = body
        out.append("--\(boundary)--\r\n".data(using: .utf8)!)
        return ("multipart/form-data; boundary=\(boundary)", out)
    }
}

extension String {
    /// Form URL encoding for application/x-www-form-urlencoded bodies.
    var formEncoded: String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._*")
        return addingPercentEncoding(withAllowedCharacters: allowed)?.replacingOccurrences(of: "%20", with: "+") ?? self
    }
}
