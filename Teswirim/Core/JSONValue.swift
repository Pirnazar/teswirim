import Foundation

/// Loosely typed JSON used to read site responses whose shape is only partially documented.
/// Every accessor is tolerant: a missing or mistyped field yields `nil` instead of failing the whole page.
public enum JSONValue: Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(data: Data) throws {
        let raw = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        self = JSONValue(any: raw)
    }

    public init(any: Any?) {
        switch any {
        case nil, is NSNull: self = .null
        case let v as JSONValue: self = v
        case let v as String: self = .string(v)
        case let v as NSNumber:
            // JSONSerialization encodes booleans as NSNumber; CFBoolean check keeps them distinct.
            if JSONValue.isBoolean(v) { self = .bool(v.boolValue) } else { self = .number(v.doubleValue) }
        case let v as Bool: self = .bool(v)
        case let v as Int: self = .number(Double(v))
        case let v as Double: self = .number(v)
        case let v as [Any]: self = .array(v.map { JSONValue(any: $0) })
        case let v as [String: Any]: self = .object(v.mapValues { JSONValue(any: $0) })
        default: self = .null
        }
    }

    private static func isBoolean(_ n: NSNumber) -> Bool {
        #if canImport(Darwin)
        return CFGetTypeID(n) == CFBooleanGetTypeID()
        #else
        return String(cString: n.objCType) == "c"
        #endif
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    public subscript(index: Int) -> JSONValue? {
        if case .array(let a) = self, a.indices.contains(index) { return a[index] }
        return nil
    }

    public var string: String? {
        switch self {
        case .string(let s): return s
        case .number(let n): return n.rounded() == n ? String(Int64(n)) : String(n)
        default: return nil
        }
    }

    /// Non-empty string, trimmed.
    public var text: String? {
        guard let s = string?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }

    public var int: Int? {
        switch self {
        case .number(let n): return Int(exactly: n.rounded())
        case .string(let s): return Int(s)
        default: return nil
        }
    }

    public var bool: Bool? {
        switch self {
        case .bool(let b): return b
        case .number(let n): return n != 0
        case .string(let s): return ["true", "1"].contains(s.lowercased()) ? true : (["false", "0"].contains(s.lowercased()) ? false : nil)
        default: return nil
        }
    }

    public var array: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var object: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    public var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    public var url: URL? {
        guard let s = text else { return nil }
        return URL(string: s)
    }

    /// ISO-8601 text (with or without time zone) or a Unix timestamp in seconds or milliseconds.
    public var date: Date? {
        if case .number(let n) = self { return SiteDate.fromEpoch(n) }
        return text.flatMap(SiteDate.parse)
    }

    /// First non-nil value among several candidate keys (APIs differ between list and detail shapes).
    public func first(_ keys: String...) -> JSONValue? {
        for key in keys {
            if let v = self[key], !v.isNull { return v }
        }
        return nil
    }

    /// Accepts both `[...]` and `{items|results: [...]}` list envelopes.
    public var listItems: [JSONValue] {
        if let a = array { return a }
        return (first("items", "results", "data")?.array) ?? []
    }

    /// Depth-first search for the first object that has at least one of `keys`
    /// (used where a response wraps its payload in a shape that is not fixed, e.g. route action data).
    public func findObject(containing keys: [String]) -> JSONValue? {
        switch self {
        case .object(let o):
            if keys.contains(where: { o[$0] != nil }) { return self }
            for key in o.keys.sorted() {
                if let found = o[key]?.findObject(containing: keys) { return found }
            }
            return nil
        case .array(let a):
            for v in a { if let found = v.findObject(containing: keys) { return found } }
            return nil
        default:
            return nil
        }
    }

    public func serialized() -> Data {
        (try? JSONSerialization.data(withJSONObject: toAny(), options: [.fragmentsAllowed])) ?? Data()
    }

    public func toAny() -> Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .number(let n):
            if let i = Int64(exactly: n) { return i }
            return n
        case .string(let s): return s
        case .array(let a): return a.map { $0.toAny() }
        case .object(let o): return o.mapValues { $0.toAny() }
        }
    }
}

public enum SiteDate {
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private static let lock = NSLock()

    /// Parses timestamps from both sites: Teswirler `2026-11-21T20:58:22.538Z`, Makalam
    /// `2026-11-22T00:30:48.532441+05:00` (microseconds). Also accepted, as the Teswirler bot does: a time without
    /// a zone (taken as UTC, not as the phone's local time), a space instead of `T`, and Unix timestamps.
    public static func parse(_ input: String) -> Date? {
        var raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let number = Double(raw), raw.allSatisfy({ $0.isNumber || $0 == "." }) { return fromEpoch(number) }
        if raw.count > 10, raw[raw.index(raw.startIndex, offsetBy: 10)] == " " {
            raw.replaceSubrange(raw.index(raw.startIndex, offsetBy: 10)...raw.index(raw.startIndex, offsetBy: 10), with: "T")
        }
        if raw.contains("T"), !hasZone(raw) { raw += "Z" }
        lock.lock(); defer { lock.unlock() }
        if let d = fractional.date(from: raw) ?? plain.date(from: raw) { return d }
        // ISO8601DateFormatter accepts at most milliseconds on some platforms: trim extra fraction digits.
        guard let dot = raw.firstIndex(of: ".") else { return nil }
        var end = raw.index(after: dot)
        while end < raw.endIndex, raw[end].isNumber { end = raw.index(after: end) }
        let digits = raw[raw.index(after: dot)..<end]
        let millis = String(digits.prefix(3)).padding(toLength: 3, withPad: "0", startingAt: 0)
        let normalized = String(raw[..<dot]) + "." + millis + String(raw[end...])
        return fractional.date(from: normalized) ?? plain.date(from: String(raw[..<dot]) + String(raw[end...]))
    }

    /// `Z`, `+05:00`, `+0500` or `-03` after the time part.
    static func hasZone(_ raw: String) -> Bool {
        guard let t = raw.firstIndex(of: "T") else { return false }
        let time = raw[raw.index(after: t)...]
        return time.hasSuffix("Z") || time.contains("+") || time.contains("-")
    }

    /// Seconds, or milliseconds when the number is too large to be seconds.
    public static func fromEpoch(_ value: Double) -> Date? {
        guard value > 0 else { return nil }
        return Date(timeIntervalSince1970: value > 100_000_000_000 ? value / 1000 : value)
    }
}
