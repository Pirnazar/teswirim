import Foundation

/// Storage for tokens and session cookies. The app uses `KeychainStore`; tests use `MemorySecretStore`.
public protocol SecretStore: Sendable {
    func read(_ account: String) -> Data?
    func write(_ data: Data, account: String)
    func delete(_ account: String)
}

public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private var values: [String: Data] = [:]
    private let lock = NSLock()
    public init() {}
    public func read(_ account: String) -> Data? { lock.lock(); defer { lock.unlock() }; return values[account] }
    public func write(_ data: Data, account: String) { lock.lock(); values[account] = data; lock.unlock() }
    public func delete(_ account: String) { lock.lock(); values[account] = nil; lock.unlock() }
}

/// Per-site credentials. Each site gets its own Keychain item namespace (`<site>.session`),
/// so signing out of one site never touches the other.
public struct StoredSession: Codable, Sendable, Equatable {
    public var accessToken: String?
    public var refreshToken: String?
    public var cookies: Data?
    public var account: Account?
    public init(accessToken: String? = nil, refreshToken: String? = nil, cookies: Data? = nil, account: Account? = nil) {
        self.accessToken = accessToken; self.refreshToken = refreshToken; self.cookies = cookies; self.account = account
    }
}

public struct SessionVault: Sendable {
    let store: SecretStore
    let site: Site
    private let key: String
    public init(store: SecretStore, site: Site, sessionVariant: String? = nil) {
        self.store = store
        self.site = site
        let prefix = sessionVariant.map { "\(site.rawValue).\($0)" } ?? site.rawValue
        key = "\(prefix).session"
    }

    public func load() -> StoredSession? {
        guard let data = store.read(key) else { return nil }
        return try? JSONDecoder().decode(StoredSession.self, from: data)
    }

    public func save(_ session: StoredSession) {
        if let data = try? JSONEncoder().encode(session) { store.write(data, account: key) }
    }

    public func clear() { store.delete(key) }
}
