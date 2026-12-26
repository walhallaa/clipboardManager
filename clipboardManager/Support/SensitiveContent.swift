//
//  SensitiveContent.swift
//  clipboardManager
//
//  Detects payment cards (Luhn), IBANs (mod-97), well-known API key/token
//  shapes, private keys and credential lines, and produces masked previews so
//  the raw value never appears in the list.
//

import Foundation

enum SensitiveKind: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case creditCard
    case iban
    case apiKey
    case privateKey
    case credential
    /// A lone token that reads like a generated password.
    case password
    /// Marked by the user; nothing about the text gave it away.
    case marked

    var title: String {
        switch self {
        case .creditCard: "Card"
        case .iban: "IBAN"
        case .apiKey: "Secret Key"
        case .privateKey: "Private Key"
        case .credential: "Credential"
        case .password: "Password"
        case .marked: "Sensitive"
        }
    }

    var symbol: String {
        switch self {
        case .creditCard: "creditcard.fill"
        case .iban: "building.columns.fill"
        case .apiKey: "key.fill"
        case .privateKey: "lock.doc.fill"
        case .credential: "person.badge.key.fill"
        case .password: "key.horizontal.fill"
        case .marked: "lock.fill"
        }
    }
}

struct SensitiveMatch: Sendable, Equatable {
    var kind: SensitiveKind
    /// Preview-safe text with the secret replaced by bullets.
    var masked: String
    /// Extra label, e.g. the card brand.
    var detail: String?
}

enum SensitiveContent {
    private static let scanLimit = 8000

    static func detect(in rawText: String) -> SensitiveMatch? {
        let text = String(rawText.prefix(scanLimit))
        if let match = detectPrivateKey(text) { return match }
        // Every secret is masked, not only the first one found; that one names the item.
        var masked = text
        let found = [maskAPIKeys, maskCards, maskIBANs, maskCredentials].compactMap { $0(&masked) }
        if let first = found.first {
            return SensitiveMatch(kind: first.kind, masked: TextClassifier.preview(for: masked), detail: first.detail)
        }
        if let match = detectPassword(text) { return match }
        return nil
    }

    private typealias Found = (kind: SensitiveKind, detail: String?)

    /// Replaces each match `replacement` accepts, and returns the first one's detail.
    private static func mask(
        _ pattern: String, in text: inout String, group: Int = 0,
        _ replacement: (String) -> (masked: String, detail: String?)?
    ) -> (first: Bool, detail: String?) {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return (false, nil) }
        var first: (Bool, String?) = (false, nil)
        // Back to front, so earlier ranges stay valid.
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range(at: group), in: text), let result = replacement(String(text[range])) else { continue }
            text.replaceSubrange(range, with: result.masked)
            first = (true, result.detail)
        }
        return first
    }

    /// The masked preview for an item the user marked sensitive by hand.
    static func markedByUser(_ text: String) -> SensitiveMatch {
        SensitiveMatch(kind: .marked, masked: bullets, detail: nil)
    }

    /// A fixed run, never one bullet per character: a mask that shows the
    /// length gives away how strong (or short) the secret is.
    private static let bullets = String(repeating: "•", count: 12)

    // MARK: - Passwords

    /// Characters common in versions, paths and identifiers. A password needs a
    /// symbol outside these, so "v1.2.3-beta" isn't one. `@` only counts as
    /// everyday inside an email address.
    private static let everydaySymbols = CharacterSet(charactersIn: "._-/:")
    private static let trailingPunctuation = CharacterSet(charactersIn: "!?.,;:")

    /// One whitespace-free token of 8–64 characters with a digit, a real symbol
    /// (not just trailing punctuation) and at least three character classes,
    /// e.g. `Ath4664#?gl!` or `P@ssw0rd`. Paths, URLs, emails and key=value
    /// pairs are left alone; anything misjudged can be unmarked with ⌘L.
    private static func detectPassword(_ text: String) -> SensitiveMatch? {
        let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (8...64).contains(token.count),
              !token.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) }),
              !token.contains("://"), !token.contains("="),
              !token.hasPrefix("/"), !token.hasPrefix("~")
        else { return nil }
        let isEmail = token.range(of: #"^[^@]+@[^@]+\.[A-Za-z]{2,}$"#, options: .regularExpression) != nil
        guard !isEmail else { return nil }

        var lower = false, upper = false, digit = false, symbol = false, realSymbol = false
        let core = String(String.UnicodeScalarView(token.unicodeScalars.reversed().drop(while: { trailingPunctuation.contains($0) }).reversed()))
        for scalar in token.unicodeScalars {
            if CharacterSet.lowercaseLetters.contains(scalar) { lower = true }
            else if CharacterSet.uppercaseLetters.contains(scalar) { upper = true }
            else if CharacterSet.decimalDigits.contains(scalar) { digit = true }
            else { symbol = true }
        }
        for scalar in core.unicodeScalars where !CharacterSet.alphanumerics.contains(scalar) && !everydaySymbols.contains(scalar) {
            realSymbol = true
        }
        let classes = [lower, upper, digit, symbol].filter { $0 }.count
        guard digit, realSymbol, classes >= 3 else { return nil }
        return SensitiveMatch(kind: .password, masked: bullets, detail: nil)
    }

    // MARK: - Private keys

    private static func detectPrivateKey(_ text: String) -> SensitiveMatch? {
        guard text.contains("-----BEGIN"), text.contains("PRIVATE KEY-----") else { return nil }
        let lines = text.split(whereSeparator: \.isNewline).count
        return SensitiveMatch(kind: .privateKey, masked: "Private key · \(lines) lines", detail: nil)
    }

    // MARK: - API keys & tokens

    private static let apiKeyPatterns: [(pattern: String, label: String)] = [
        (#"\bsk-(?:proj-)?[A-Za-z0-9_-]{16,}"#, "OpenAI"),
        (#"\bAKIA[0-9A-Z]{16}\b"#, "AWS"),
        (#"\bgh[pousr]_[A-Za-z0-9]{30,}\b"#, "GitHub"),
        (#"\bgithub_pat_[A-Za-z0-9_]{40,}\b"#, "GitHub"),
        (#"\bxox[baprs]-[A-Za-z0-9-]{10,}"#, "Slack"),
        (#"\bAIza[0-9A-Za-z_-]{35}\b"#, "Google"),
        (#"\bsk_(?:live|test)_[A-Za-z0-9]{16,}\b"#, "Stripe"),
        (#"\bpk_(?:live|test)_[A-Za-z0-9]{16,}\b"#, "Stripe"),
        (#"\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"#, "JWT"),
        (#"\bBearer\s+[A-Za-z0-9._~+/-]{20,}=*"#, "Bearer token"),
    ]

    private static func maskAPIKeys(_ text: inout String) -> Found? {
        var label: String?
        for entry in apiKeyPatterns where mask(entry.pattern, in: &text, { (maskToken($0), nil) }).first {
            label = label ?? entry.label
        }
        return label.map { (.apiKey, $0) }
    }

    private static func maskToken(_ token: String) -> String {
        guard token.count > 10 else { return String(repeating: "•", count: token.count) }
        let head = token.prefix(token.hasPrefix("Bearer ") ? 7 : 4)
        let tail = token.suffix(4)
        return "\(head)••••••••\(tail)"
    }

    // MARK: - Payment cards

    private static func maskCards(_ text: inout String) -> Found? {
        let result = mask(#"(?<!\d)(?:\d[ -]?){12,18}\d(?!\d)"#, in: &text) { raw in
            let digits = raw.filter(\.isNumber)
            guard (13...19).contains(digits.count), luhnValid(digits), let brand = cardBrand(digits) else { return nil }
            return ("•••• •••• •••• \(digits.suffix(4))", brand)
        }
        return result.first ? (.creditCard, result.detail) : nil
    }

    static func luhnValid(_ digits: String) -> Bool {
        var sum = 0
        for (offset, char) in digits.reversed().enumerated() {
            guard var value = char.wholeNumberValue else { return false }
            if offset % 2 == 1 {
                value *= 2
                if value > 9 { value -= 9 }
            }
            sum += value
        }
        return sum % 10 == 0
    }

    static func cardBrand(_ digits: String) -> String? {
        if digits.hasPrefix("4") { return "Visa" }
        if let two = Int(digits.prefix(2)), (51...55).contains(two) { return "Mastercard" }
        if let four = Int(digits.prefix(4)), (2221...2720).contains(four) { return "Mastercard" }
        if digits.hasPrefix("34") || digits.hasPrefix("37") { return "American Express" }
        if digits.hasPrefix("6011") || digits.hasPrefix("65") { return "Discover" }
        if digits.hasPrefix("35") { return "JCB" }
        if digits.hasPrefix("36") || digits.hasPrefix("38") { return "Diners Club" }
        if digits.hasPrefix("9792") { return "Troy" }
        return digits.count >= 15 ? "Card" : nil
    }

    // MARK: - IBAN

    private static func maskIBANs(_ text: inout String) -> Found? {
        let result = mask(#"\b[A-Z]{2}\d{2}(?:[ ]?[A-Z0-9]{4}){2,7}(?:[ ]?[A-Z0-9]{1,4})?\b"#, in: &text) { raw in
            let compact = raw.replacingOccurrences(of: " ", with: "")
            guard (15...34).contains(compact.count), ibanValid(compact) else { return nil }
            return ("\(compact.prefix(2))•• •••• •••• \(compact.suffix(4))", String(compact.prefix(2)))
        }
        return result.first ? (.iban, result.detail) : nil
    }

    static func ibanValid(_ iban: String) -> Bool {
        let rearranged = iban.dropFirst(4) + iban.prefix(4)
        var remainder = 0
        for char in rearranged {
            let value: Int
            if let digit = char.wholeNumberValue {
                value = digit
            } else if let ascii = char.asciiValue, char.isLetter {
                value = Int(ascii) - 55 // A = 10
            } else {
                return false
            }
            let digits = value >= 10 ? 2 : 1
            remainder = (remainder * (digits == 2 ? 100 : 10) + value) % 97
        }
        return remainder == 1
    }

    // MARK: - Credential lines

    private static func maskCredentials(_ text: inout String) -> Found? {
        let pattern = #"(?im)^\s*(?:export\s+)?(?:[\w.-]*(?:password|passwd|pwd|secret|api[_-]?key|access[_-]?token|auth[_-]?token|private[_-]?key)[\w.-]*)\s*[:=]\s*["']?(\S+)"#
        let result = mask(pattern, in: &text, group: 1) { value in
            // Already masked as a key above, which shows a little more.
            value.contains("••••") ? nil : ("••••••••", nil)
        }
        return result.first ? (.credential, nil) : nil
    }
}
