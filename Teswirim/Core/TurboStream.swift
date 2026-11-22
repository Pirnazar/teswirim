import Foundation

/// Decoder for React Router "single fetch" responses (`*.data`, content-type `text/x-script`),
/// which makalam.com uses to deliver route loader data. The payload is a flat JSON array where
/// objects are `{"_<keyIndex>": valueIndex}` and arrays hold value indices.
/// Only the synchronous first line is decoded; deferred promises are ignored (Makalam doesn't use them for feeds).
public enum TurboStream {
    public enum DecodeError: Error, Equatable {
        case empty
        case notAnArray
        case redirect(String)
    }

    // turbo-stream sentinel indices
    private static let hole = -1, nan = -2, negInf = -3, negZero = -4, null = -5, posInf = -6, undefined = -7

    public static func decode(_ data: Data) throws -> JSONValue {
        guard let text = String(data: data, encoding: .utf8) else { throw DecodeError.empty }
        let firstLine = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? ""
        guard !firstLine.isEmpty else { throw DecodeError.empty }
        guard let raw = try JSONSerialization.jsonObject(with: Data(firstLine.utf8), options: [.fragmentsAllowed]) as? [Any] else {
            throw DecodeError.notAnArray
        }
        var decoder = Decoder(table: raw)
        let root = decoder.value(at: 0)
        if let target = root["__redirect"]?["redirect"]?.string {
            throw DecodeError.redirect(target)
        }
        return root
    }

    /// Route payload for a given route id, e.g. `routes/home` → `data`.
    public static func routeData(_ root: JSONValue, route: String) -> JSONValue? {
        root[route]?["data"]
    }

    private struct Decoder {
        let table: [Any]
        var cache: [Int: JSONValue] = [:]
        var depth = 0

        init(table: [Any]) { self.table = table }

        mutating func value(at index: Int) -> JSONValue {
            switch index {
            case TurboStream.null, TurboStream.undefined, TurboStream.hole, TurboStream.nan: return .null
            case TurboStream.negZero: return .number(0)
            case TurboStream.posInf, TurboStream.negInf: return .null
            default: break
            }
            guard index >= 0, index < table.count else { return .null }
            if let cached = cache[index] { return cached }
            depth += 1
            defer { depth -= 1 }
            guard depth < 200 else { return .null } // protects against reference cycles
            let decoded = resolve(table[index])
            cache[index] = decoded
            return decoded
        }

        private mutating func resolve(_ raw: Any) -> JSONValue {
            switch raw {
            case let object as [String: Any]:
                var out: [String: JSONValue] = [:]
                for (rawKey, rawValue) in object {
                    guard rawKey.hasPrefix("_"), let keyIndex = Int(rawKey.dropFirst()),
                          keyIndex >= 0, keyIndex < table.count, let key = table[keyIndex] as? String else { continue }
                    if let valueIndex = (rawValue as? NSNumber)?.intValue {
                        out[key] = value(at: valueIndex)
                    }
                }
                return .object(out)
            case let array as [Any]:
                if let tag = array.first as? String {
                    return typed(tag, Array(array.dropFirst()))
                }
                return .array(array.map { element in
                    if let index = (element as? NSNumber)?.intValue { return value(at: index) }
                    return .null
                })
            default:
                return JSONValue(any: raw)
            }
        }

        private mutating func typed(_ tag: String, _ rest: [Any]) -> JSONValue {
            switch tag {
            case "D": // Date as epoch milliseconds
                if let ms = (rest.first as? NSNumber)?.doubleValue {
                    let date = Date(timeIntervalSince1970: ms / 1000)
                    return .string(ISO8601DateFormatter().string(from: date))
                }
                return .null
            case "SingleFetchRedirect":
                if let index = (rest.first as? NSNumber)?.intValue {
                    return .object(["__redirect": value(at: index)])
                }
                return .null
            case "E": // Error
                return .object(["__error": .string((rest.first as? String) ?? "error")])
            default:
                // Promises (P), Maps (M), Sets (S), RegExps (R), Symbols (Y) etc. are not used by the routes we read.
                return .null
            }
        }
    }
}
