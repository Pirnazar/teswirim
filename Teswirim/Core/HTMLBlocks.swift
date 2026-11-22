import Foundation

/// Converts article HTML (Teswirler `body`, Makalam `content`) into simple blocks rendered natively.
/// Supports the tags editors on both sites emit: p, h1–h6, img/figure/figcaption, ul/ol/li,
/// blockquote, pre/code, hr, br, a, strong/b, em/i. Scripts, styles and iframes are dropped.
public enum HTMLBlock: Hashable, Sendable {
    case heading(level: Int, runs: [InlineRun])
    case paragraph([InlineRun])
    case image(url: URL, caption: String?)
    case listItem(marker: String, depth: Int, runs: [InlineRun])
    case quote([InlineRun])
    case code(String)
    case rule
}

public struct InlineRun: Hashable, Sendable {
    public var text: String
    public var bold = false
    public var italic = false
    public var code = false
    public var link: URL?
    public init(text: String, bold: Bool = false, italic: Bool = false, code: Bool = false, link: URL? = nil) {
        self.text = text; self.bold = bold; self.italic = italic; self.code = code; self.link = link
    }
}

public enum HTMLBlocks {
    public static func parse(_ html: String, baseURL: URL? = nil) -> [HTMLBlock] {
        var parser = Parser(baseURL: baseURL)
        parser.run(html)
        return parser.blocks
    }

    public static func plainText(_ runs: [InlineRun]) -> String { runs.map(\.text).joined() }

    struct Tag {
        var name: String
        var closing: Bool
        var selfClosing: Bool
        var attributes: [String: String]
    }

    struct Parser {
        let baseURL: URL?
        var blocks: [HTMLBlock] = []
        var runs: [InlineRun] = []
        var bold = 0, italic = 0, code = 0
        var links: [URL?] = []
        var blockKind: String = "p"     // current text container: p, h1..h6, li, blockquote, figcaption, pre
        var headingLevel = 0
        var listStack: [(ordered: Bool, counter: Int)] = []
        var quoteDepth = 0
        var skipDepth = 0               // inside script/style/iframe etc.
        var preText = ""
        var pendingImage: (URL, String?)?
        var captionRuns: [InlineRun] = []

        init(baseURL: URL?) { self.baseURL = baseURL }

        mutating func run(_ html: String) {
            var i = html.startIndex
            while i < html.endIndex {
                if html[i] == "<" {
                    if html[i...].hasPrefix("<!--") {
                        if let end = html.range(of: "-->", range: i..<html.endIndex) { i = end.upperBound; continue }
                        break
                    }
                    guard let close = html[i...].firstIndex(of: ">") else { text(String(html[i...])); break }
                    if let tag = Self.tag(String(html[html.index(after: i)..<close])) { handle(tag) }
                    i = html.index(after: close)
                } else {
                    let next = html[i...].firstIndex(of: "<") ?? html.endIndex
                    text(Self.decodeEntities(String(html[i..<next])))
                    i = next
                }
            }
            flush()
            flushImage()
        }

        static func tag(_ raw: String) -> Tag? {
            var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !s.isEmpty, !s.hasPrefix("!"), !s.hasPrefix("?") else { return nil }
            let closing = s.hasPrefix("/")
            if closing { s.removeFirst() }
            let selfClosing = s.hasSuffix("/")
            if selfClosing { s.removeLast() }
            let nameEnd = s.firstIndex(where: { $0.isWhitespace }) ?? s.endIndex
            let name = s[..<nameEnd].lowercased()
            var attributes: [String: String] = [:]
            var rest = s[nameEnd...]
            // attr="value" | attr='value' | attr=value | attr
            while let start = rest.firstIndex(where: { !$0.isWhitespace }) {
                rest = rest[start...]
                let keyEnd = rest.firstIndex(where: { $0 == "=" || $0.isWhitespace }) ?? rest.endIndex
                let key = rest[..<keyEnd].lowercased()
                rest = rest[keyEnd...]
                if rest.first == "=" {
                    rest = rest.dropFirst()
                    if let quote = rest.first, quote == "\"" || quote == "'" {
                        rest = rest.dropFirst()
                        let end = rest.firstIndex(of: quote) ?? rest.endIndex
                        attributes[key] = decodeEntities(String(rest[..<end]))
                        rest = end < rest.endIndex ? rest[rest.index(after: end)...] : rest[end...]
                    } else {
                        let end = rest.firstIndex(where: { $0.isWhitespace }) ?? rest.endIndex
                        attributes[key] = decodeEntities(String(rest[..<end]))
                        rest = rest[end...]
                    }
                } else if !key.isEmpty {
                    attributes[key] = ""
                }
                if key.isEmpty { break }
            }
            return Tag(name: name, closing: closing, selfClosing: selfClosing, attributes: attributes)
        }

        static let skipped: Set<String> = ["script", "style", "iframe", "noscript", "svg", "video", "audio", "object", "template"]
        static let voidSkipped: Set<String> = ["source", "track", "embed", "input", "meta", "link"]

        mutating func handle(_ tag: Tag) {
            if Self.skipped.contains(tag.name) {
                if tag.closing { skipDepth = max(0, skipDepth - 1) } else if !tag.selfClosing { skipDepth += 1 }
                return
            }
            guard skipDepth == 0, !Self.voidSkipped.contains(tag.name) else { return }
            switch (tag.name, tag.closing) {
            case ("p", false), ("div", false), ("section", false), ("article", false):
                flush(); if blockKind != "li" && blockKind != "blockquote" { blockKind = "p" }
            case ("p", true), ("div", true), ("section", true), ("article", true):
                flush()
            case let (h, false) where h.count == 2 && h.hasPrefix("h") && Int(h.dropFirst()) != nil:
                flush(); blockKind = "h"; headingLevel = Int(h.dropFirst())!
            case let (h, true) where h.count == 2 && h.hasPrefix("h") && Int(h.dropFirst()) != nil:
                flush(); blockKind = "p"
            case ("br", _):
                runs.append(InlineRun(text: "\n"))
            case ("hr", _):
                flush(); blocks.append(.rule)
            case ("strong", false), ("b", false): bold += 1
            case ("strong", true), ("b", true): bold = max(0, bold - 1)
            case ("em", false), ("i", false): italic += 1
            case ("em", true), ("i", true): italic = max(0, italic - 1)
            case ("code", false): code += 1
            case ("code", true): code = max(0, code - 1)
            case ("a", false): links.append(resolve(tag.attributes["href"]))
            case ("a", true): _ = links.popLast()
            case ("ul", false), ("ol", false):
                flush(); listStack.append((tag.name == "ol", Int(tag.attributes["start"] ?? "") ?? 1))
            case ("ul", true), ("ol", true):
                flush(); _ = listStack.popLast(); blockKind = listStack.isEmpty ? "p" : "li"
            case ("li", false):
                flush(); blockKind = "li"
            case ("li", true):
                flush()
                if !listStack.isEmpty { listStack[listStack.count - 1].counter += 1 }
            case ("blockquote", false):
                flush(); quoteDepth += 1; blockKind = "blockquote"
            case ("blockquote", true):
                flush(); quoteDepth = max(0, quoteDepth - 1); blockKind = quoteDepth > 0 ? "blockquote" : "p"
            case ("pre", false):
                flush(); blockKind = "pre"; preText = ""
            case ("pre", true):
                if !preText.isEmpty { blocks.append(.code(preText.trimmingCharacters(in: .newlines))) }
                preText = ""; runs = []; blockKind = "p"
            case ("figure", false):
                flush()
            case ("figure", true):
                flushImage()
            case ("figcaption", false):
                flush(); blockKind = "figcaption"
            case ("figcaption", true):
                captionRuns = runs; runs = []; blockKind = "p"
                flushImage()
            case ("img", _):
                flush()
                flushImage()
                if let url = resolve(tag.attributes["src"] ?? tag.attributes["data-src"]) {
                    pendingImage = (url, tag.attributes["alt"].flatMap { $0.isEmpty ? nil : $0 })
                }
            default:
                break
            }
        }

        mutating func text(_ raw: String) {
            guard skipDepth == 0, !raw.isEmpty else { return }
            if blockKind == "pre" { preText += raw; return }
            // Collapse whitespace like a browser does.
            var collapsed = raw.replacingOccurrences(of: "\u{00A0}", with: "\u{00A0}")
            collapsed = collapsed.components(separatedBy: CharacterSet.whitespacesAndNewlines.subtracting(CharacterSet(charactersIn: "\u{00A0}")))
                .joined(separator: " ")
            while collapsed.contains("  ") { collapsed = collapsed.replacingOccurrences(of: "  ", with: " ") }
            if runs.isEmpty || runs.last?.text.hasSuffix("\n") == true { collapsed = String(collapsed.drop(while: { $0 == " " })) }
            guard !collapsed.isEmpty else { return }
            let link = links.last ?? nil
            let run = InlineRun(text: collapsed, bold: bold > 0, italic: italic > 0, code: code > 0, link: link)
            if var last = runs.last, last.bold == run.bold, last.italic == run.italic, last.code == run.code, last.link == run.link {
                last.text += run.text
                runs[runs.count - 1] = last
            } else {
                runs.append(run)
            }
        }

        mutating func flush() {
            var trimmed = runs
            while let last = trimmed.last, last.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { trimmed.removeLast() }
            if var last = trimmed.last {
                last.text = last.text.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
                trimmed[trimmed.count - 1] = last
            }
            let content = HTMLBlocks.plainText(trimmed).replacingOccurrences(of: "\u{00A0}", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            runs = []
            guard !content.isEmpty else { return }
            switch blockKind {
            case "h": blocks.append(.heading(level: headingLevel, runs: trimmed))
            case "li":
                let depth = max(0, listStack.count - 1)
                let marker: String
                if let top = listStack.last, top.ordered { marker = "\(top.counter)." } else { marker = "•" }
                blocks.append(.listItem(marker: marker, depth: depth, runs: trimmed))
            case "blockquote": blocks.append(.quote(trimmed))
            case "figcaption": captionRuns = trimmed
            default: blocks.append(.paragraph(trimmed))
            }
        }

        mutating func flushImage() {
            guard let (url, alt) = pendingImage else { captionRuns = []; return }
            let caption = HTMLBlocks.plainText(captionRuns).trimmingCharacters(in: .whitespacesAndNewlines)
            blocks.append(.image(url: url, caption: caption.isEmpty ? alt : caption))
            pendingImage = nil
            captionRuns = []
        }

        func resolve(_ raw: String?) -> URL? {
            guard let raw = raw?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
            if raw.lowercased().hasPrefix("javascript:") { return nil }
            if let url = URL(string: raw), url.scheme != nil { return url }
            if let baseURL { return URL(string: raw, relativeTo: baseURL)?.absoluteURL }
            return URL(string: raw)
        }

        static let namedEntities: [String: String] = [
            "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}", "mdash": "—", "ndash": "–",
            "hellip": "…", "laquo": "«", "raquo": "»", "ldquo": "“", "rdquo": "”", "lsquo": "‘", "rsquo": "’", "copy": "©",
            "times": "×", "middot": "·", "bull": "•",
        ]

        static func decodeEntities(_ s: String) -> String {
            guard s.contains("&") else { return s }
            var out = ""
            var i = s.startIndex
            while i < s.endIndex {
                if s[i] == "&", let semi = s[i...].prefix(12).firstIndex(of: ";") {
                    let name = String(s[s.index(after: i)..<semi])
                    var replacement: String?
                    if name.hasPrefix("#x") || name.hasPrefix("#X") {
                        replacement = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
                    } else if name.hasPrefix("#") {
                        replacement = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
                    } else {
                        replacement = namedEntities[name]
                    }
                    if let replacement { out += replacement; i = s.index(after: semi); continue }
                }
                out.append(s[i])
                i = s.index(after: i)
            }
            return out
        }
    }
}
