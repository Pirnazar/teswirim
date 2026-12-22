import Foundation

/// My state on a post as the site reports it after an action (or as the feed delivered it).
public struct PostState: Equatable, Sendable {
    public var liked: Bool?
    public var likeCount: Int?
    public var reposted: Bool?
    public var repostCount: Int?
    public var saved: Bool?
    public init(liked: Bool? = nil, likeCount: Int? = nil, reposted: Bool? = nil, repostCount: Int? = nil, saved: Bool? = nil) {
        self.liked = liked; self.likeCount = likeCount; self.reposted = reposted; self.repostCount = repostCount; self.saved = saved
    }

    /// Fields this state knows override the other's (newer answer wins field by field).
    public func merged(over older: PostState) -> PostState {
        PostState(liked: liked ?? older.liked, likeCount: likeCount ?? older.likeCount,
                  reposted: reposted ?? older.reposted, repostCount: repostCount ?? older.repostCount,
                  saved: saved ?? older.saved)
    }
}

public extension FeedItem {
    var state: PostState {
        PostState(liked: likedByMe, likeCount: likeCount, reposted: repostedByMe, repostCount: repostCount, saved: savedByMe)
    }
}

public enum FollowState: String, Sendable, Equatable {
    case none, following, requested
}

public enum SearchScope: String, CaseIterable, Sendable {
    case people, posts, articles
}

/// One page of search results from one site.
public struct SearchPage: Sendable {
    public var people: [Author]
    public var items: [FeedItem]
    public var nextCursor: String?
    public init(people: [Author] = [], items: [FeedItem] = [], nextCursor: String?) {
        self.people = people; self.items = items; self.nextCursor = nextCursor
    }
}

/// `#tag` text → the slug both sites use in their tag URLs (lowercased, without `#`).
public enum Hashtag {
    public static func slug(_ text: String) -> String {
        String(text.drop { $0 == "#" }).trimmingCharacters(in: CharacterSet(charactersIn: ".,!?:;")).lowercased()
    }
}

public extension Profile {
    func with(follow: FollowState?) -> Profile {
        var copy = self
        copy.followState = follow
        return copy
    }
}

// MARK: - Safety, Reports & Comment State

public struct CommentLikeState: Equatable, Sendable {
    public var liked: Bool
    public var likeCount: Int?
    public init(liked: Bool, likeCount: Int? = nil) {
        self.liked = liked; self.likeCount = likeCount
    }
}

public enum ReportTarget: String, Sendable, Equatable {
    case teswir = "TESWIR"
    case blog = "BLOG"
    case teswirComment = "TESWIR_COMMENT"
    case blogComment = "COMMENT"
    case user = "USER"
    case message = "MESSAGE"
}

public enum ReportReason: String, CaseIterable, Identifiable, Sendable {
    case spam = "SPAM"
    case harassment = "HARASSMENT"
    case hateSpeech = "HATE_SPEECH"
    case inappropriate = "INAPPROPRIATE"
    case misinformation = "MISINFORMATION"
    case other = "OTHER"

    public var id: String { rawValue }
    public var localizationKey: String { "report.reason.\(rawValue.lowercased())" }
}

public struct UserRelations: Equatable, Sendable {
    public var blockedUsernames: Set<String>
    public var mutedUsernames: Set<String>
    public init(blockedUsernames: Set<String> = [], mutedUsernames: Set<String> = []) {
        self.blockedUsernames = blockedUsernames
        self.mutedUsernames = mutedUsernames
    }
}
