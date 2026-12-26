//
//  SearchQuery.swift
//  clipboardManager
//
//  What was typed into search: words, plus filters like "from:slack",
//  "type:image" and "is:pinned".
//

import Foundation

struct SearchQuery: Equatable, Sendable {
    var terms: [String] = []
    var app: String?
    var kinds: [ClipboardKind]?
    var pinnedOnly = false

    var isEmpty: Bool { terms.isEmpty && app == nil && kinds == nil && !pinnedOnly }

    init(_ text: String) {
        for word in text.split(whereSeparator: \.isWhitespace).map(String.init) {
            guard let colon = word.firstIndex(of: ":"), colon != word.startIndex else { terms.append(word); continue }
            let value = String(word[word.index(after: colon)...])
            switch word[..<colon].lowercased() {
            // Still typing the value: don't search for "from:" itself.
            case "from" where value.isEmpty, "app" where value.isEmpty, "type" where value.isEmpty, "is" where value.isEmpty:
                continue
            case "from", "app":
                app = value
            case "type":
                if let match = Self.kinds(named: value.lowercased()) { kinds = match } else { terms.append(word) }
            case "is" where value.lowercased() == "pinned":
                pinnedOnly = true
            default:
                terms.append(word)
            }
        }
    }

    private static func kinds(named name: String) -> [ClipboardKind]? {
        switch name {
        case "text": [.text]
        case "link", "links", "url": [.url]
        case "image", "images", "photo": [.image]
        case "file", "files": [.file, .video]
        case "video", "videos": [.video]
        case "color", "colors", "colour": [.color]
        case "group", "groups": [.group]
        default: nil
        }
    }
}
