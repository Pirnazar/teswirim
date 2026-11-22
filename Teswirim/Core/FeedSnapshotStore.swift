import Foundation

/// Top of each merged feed saved on disk, so the next launch shows real (if slightly old) rows at once
/// while the first pages of both sites load. Not a mock: these are the items the sites returned last time.
public struct FeedSnapshotStore: Sendable {
    public static let limit = 40
    /// Older snapshots are ignored: after a long pause a spinner is more honest than stale rows.
    public static let maxAge: TimeInterval = 3 * 24 * 3600

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private struct File: Codable {
        var savedAt: Date
        var items: [FeedItem]
    }

    private func url(_ kind: ContentKind) -> URL { directory.appendingPathComponent("feed-\(kind.rawValue).json") }

    public func load(_ kind: ContentKind, now: Date = Date()) -> [FeedItem] {
        guard let data = try? Data(contentsOf: url(kind)),
              let file = try? JSONDecoder().decode(File.self, from: data),
              now.timeIntervalSince(file.savedAt) < Self.maxAge else { return [] }
        return file.items.filter { $0.kind == kind }
    }

    public func save(_ items: [FeedItem], kind: ContentKind, now: Date = Date()) {
        guard !items.isEmpty else { return }
        let file = File(savedAt: now, items: Array(items.prefix(Self.limit)))
        if let data = try? JSONEncoder().encode(file) { try? data.write(to: url(kind), options: .atomic) }
    }

    public func clear() {
        for kind in [ContentKind.pikir, .article] { try? FileManager.default.removeItem(at: url(kind)) }
    }
}
