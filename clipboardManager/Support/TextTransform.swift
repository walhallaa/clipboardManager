//
//  TextTransform.swift
//  clipboardManager
//

import CryptoKit
import Foundation

enum TextTransform: String, CaseIterable, Sendable, Equatable, Identifiable {
    case lowercased
    case uppercased
    case capitalized
    case trimmed
    case singleLine
    case prettyJSON
    case minifiedJSON
    // Pro
    case cleanLinks
    case extractLinks
    case extractEmails
    case sortLines
    case uniqueLines
    case removeBlankLines
    case reverseLines
    case bulletList
    case numberedList
    case camelCase
    case snakeCase
    case kebabCase
    case base64Encode
    case base64Decode
    case urlEncode
    case urlDecode
    case sha256

    var id: String { rawValue }

    /// The ones everybody has, numbered 2 to 8 in Paste As.
    static let basic: [TextTransform] = [.lowercased, .uppercased, .capitalized, .trimmed, .singleLine, .prettyJSON, .minifiedJSON]
    static let pro: [TextTransform] = allCases.filter(\.isPro)
    var isPro: Bool { !Self.basic.contains(self) }

    var title: String {
        switch self {
        case .lowercased: "lowercase"
        case .uppercased: "UPPERCASE"
        case .capitalized: "Capitalized Words"
        case .trimmed: "Trimmed"
        case .singleLine: "Single Line"
        case .prettyJSON: "Pretty-Printed JSON"
        case .minifiedJSON: "Minified JSON"
        case .cleanLinks: "Links Without Tracking"
        case .extractLinks: "Only the Links"
        case .extractEmails: "Only the Email Addresses"
        case .sortLines: "Sorted Lines"
        case .uniqueLines: "Without Duplicate Lines"
        case .removeBlankLines: "Without Blank Lines"
        case .reverseLines: "Reversed Lines"
        case .bulletList: "Bulleted List"
        case .numberedList: "Numbered List"
        case .camelCase: "camelCase"
        case .snakeCase: "snake_case"
        case .kebabCase: "kebab-case"
        case .base64Encode: "Base64 Encoded"
        case .base64Decode: "Base64 Decoded"
        case .urlEncode: "URL Encoded"
        case .urlDecode: "URL Decoded"
        case .sha256: "SHA-256 Hash"
        }
    }

    var symbol: String {
        switch self {
        case .lowercased: "characters.lowercase"
        case .uppercased: "characters.uppercase"
        case .capitalized: "textformat"
        case .trimmed: "scissors"
        case .singleLine: "text.line.first.and.arrowtriangle.forward"
        case .prettyJSON: "curlybraces"
        case .minifiedJSON: "arrow.down.right.and.arrow.up.left"
        case .cleanLinks: "sparkles"
        case .extractLinks: "link"
        case .extractEmails: "envelope"
        case .sortLines: "arrow.up.arrow.down"
        case .uniqueLines: "line.3.horizontal.decrease"
        case .removeBlankLines: "text.alignleft"
        case .reverseLines: "arrow.uturn.up"
        case .bulletList: "list.bullet"
        case .numberedList: "list.number"
        case .camelCase, .snakeCase, .kebabCase: "chevron.left.forwardslash.chevron.right"
        case .base64Encode, .urlEncode: "lock"
        case .base64Decode, .urlDecode: "lock.open"
        case .sha256: "number"
        }
    }

    /// Shown when `apply` returns nil.
    var failureMessage: String {
        switch self {
        case .prettyJSON, .minifiedJSON: "Not valid JSON"
        case .extractLinks, .cleanLinks: "No links in this text"
        case .extractEmails: "No email addresses in this text"
        case .base64Decode: "Not Base64 text"
        case .urlDecode: "Not URL encoded text"
        default: "Nothing to transform"
        }
    }

    /// Returns `nil` when the transform can't be applied (e.g. the text isn't JSON).
    func apply(to text: String) -> String? {
        switch self {
        case .lowercased:
            return text.lowercased()
        case .uppercased:
            return text.uppercased()
        case .capitalized:
            return text.capitalized
        case .trimmed:
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        case .singleLine:
            return text
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        case .prettyJSON:
            return Self.reserializeJSON(text, options: [.prettyPrinted, .withoutEscapingSlashes])
        case .minifiedJSON:
            return Self.reserializeJSON(text, options: [.withoutEscapingSlashes])
        case .cleanLinks:
            return Self.cleaningLinks(in: text)
        case .extractLinks:
            return Self.unique(Self.links(in: text).filter { $0.url.scheme != "mailto" }.map(\.url.absoluteString))
        case .extractEmails:
            return Self.unique(Self.links(in: text).filter { $0.url.scheme == "mailto" }.map { String($0.url.absoluteString.dropFirst(7)) })
        case .sortLines:
            return Self.lines(text).sorted { $0.localizedStandardCompare($1) == .orderedAscending }.joined(separator: "\n")
        case .uniqueLines:
            var seen: Set<String> = []
            return Self.lines(text).filter { seen.insert($0).inserted }.joined(separator: "\n")
        case .removeBlankLines:
            return Self.filledLines(text).joined(separator: "\n")
        case .reverseLines:
            return Self.lines(text).reversed().joined(separator: "\n")
        case .bulletList:
            return Self.filledLines(text).map { "• " + $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
        case .numberedList:
            return Self.filledLines(text).enumerated()
                .map { "\($0.offset + 1). " + $0.element.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
        case .camelCase:
            let words = Self.words(text)
            guard let first = words.first else { return nil }
            return ([first] + words.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }).joined()
        case .snakeCase:
            return Self.nonEmpty(Self.words(text).joined(separator: "_"))
        case .kebabCase:
            return Self.nonEmpty(Self.words(text).joined(separator: "-"))
        case .base64Encode:
            return Data(text.utf8).base64EncodedString()
        case .base64Decode:
            let compact = text.filter { !$0.isWhitespace }
                .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            let padded = compact + String(repeating: "=", count: (4 - compact.count % 4) % 4)
            return Data(base64Encoded: padded).flatMap { String(data: $0, encoding: .utf8) }.flatMap(Self.nonEmpty)
        case .urlEncode:
            // Unreserved characters only, so the result is safe anywhere in a URL.
            let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            return text.addingPercentEncoding(withAllowedCharacters: allowed)
        case .urlDecode:
            return text.removingPercentEncoding
        case .sha256:
            return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        }
    }

    // MARK: Helpers

    private static func nonEmpty(_ text: String) -> String? { text.isEmpty ? nil : text }

    private static func lines(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    }

    private static func filledLines(_ text: String) -> [String] {
        lines(text).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// "HTTPServer error-code" becomes http, server, error, code.
    private static func words(_ text: String) -> [String] {
        text.replacing(/([a-z0-9])([A-Z])/) { "\($0.output.1) \($0.output.2)" }
            .replacing(/([A-Z]+)([A-Z][a-z])/) { "\($0.output.1) \($0.output.2)" }
            .split { !$0.isLetter && !$0.isNumber }
            .map { $0.lowercased() }
    }

    private static func links(in text: String) -> [(range: Range<String.Index>, url: URL)] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        return detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let url = match.url, let range = Range(match.range, in: text) else { return nil }
            return (range, url)
        }
    }

    private static func unique(_ values: [String]) -> String? {
        var seen: Set<String> = []
        return nonEmpty(values.filter { seen.insert($0).inserted }.joined(separator: "\n"))
    }

    private static let trackers: Set<String> = [
        "fbclid", "gclid", "dclid", "gbraid", "wbraid", "msclkid", "twclid", "ttclid", "yclid", "igshid", "igsh",
        "mc_cid", "mc_eid", "_hsenc", "_hsmi", "mkt_tok", "vero_id", "oly_anon_id", "oly_enc_id", "ref_src", "ref_url",
    ]

    /// Drops campaign and click-ID parameters; the rest of the text is untouched.
    private static func cleaningLinks(in text: String) -> String? {
        let found = links(in: text).filter { $0.url.scheme?.hasPrefix("http") == true }
        guard !found.isEmpty else { return nil }
        var result = text
        for link in found.reversed() {
            guard var components = URLComponents(string: String(text[link.range])),
                  let items = components.percentEncodedQueryItems else { continue }
            let kept = items.filter { !$0.name.lowercased().hasPrefix("utm_") && !trackers.contains($0.name.lowercased()) }
            guard kept.count != items.count else { continue }
            components.percentEncodedQueryItems = kept.isEmpty ? nil : kept
            // Ranges run back to front, so earlier ones stay valid.
            if let cleaned = components.string { result.replaceSubrange(link.range, with: cleaned) }
        }
        return result
    }

    private static func reserializeJSON(_ text: String, options: JSONSerialization.WritingOptions) -> String? {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              JSONSerialization.isValidJSONObject(object) || object is NSNumber || object is NSString || object is NSNull,
              let output = try? JSONSerialization.data(withJSONObject: object, options: options.union(.fragmentsAllowed)),
              let string = String(data: output, encoding: .utf8)
        else { return nil }
        return string
    }
}
