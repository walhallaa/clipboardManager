//
//  Snippet.swift
//  clipboardManager
//
//  Reusable text. Placeholders are filled in when it's pasted:
//  {date}, {date+7}, {time}, {clipboard} and {ask:Name}.
//

import ComposableArchitecture
import Foundation

struct Snippet: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var title: String
    var body: String
    var updatedAt = Date()

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled snippet" : trimmed
    }
}

extension URL {
    static func appData(_ name: String) -> URL {
        .applicationSupportDirectory.appending(path: name)
    }
}

extension SharedReaderKey where Self == FileStorageKey<IdentifiedArrayOf<Snippet>>.Default {
    static var snippets: Self { Self[.fileStorage(.appData("snippets.json")), default: []] }
}

enum SnippetTemplate {
    private static var token: Regex<(Substring, Substring, Substring?, Substring?)> {
        /\{(date|time|clipboard|ask)(?:([+-]\d{1,4})|:([^{}\n]{1,40}))?\}/
    }

    /// The blanks to ask for, in order, each once.
    static func questions(in body: String) -> [String] {
        var seen: [String] = []
        for match in body.matches(of: token) where match.output.1 == "ask" {
            let name = label(match.output.3)
            if !seen.contains(name) { seen.append(name) }
        }
        return seen
    }

    /// Replaces every placeholder in one pass, so a brace inside a pasted value
    /// is never read as another placeholder.
    static func render(_ body: String, answers: [String: String], clipboard: String?, now: Date = Date()) -> String {
        body.replacing(token) { match -> String in
            let (whole, name, offset, argument) = match.output
            switch name {
            case "date":
                let days = offset.flatMap { Int($0) } ?? 0
                let date = Calendar.current.date(byAdding: .day, value: days, to: now) ?? now
                return date.formatted(date: .long, time: .omitted)
            case "time": return now.formatted(date: .omitted, time: .shortened)
            case "clipboard": return clipboard ?? ""
            case "ask": return answers[label(argument)] ?? ""
            default: return String(whole)
            }
        }
    }

    private static func label(_ argument: Substring?) -> String {
        let name = argument.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return name.isEmpty ? "Text" : name
    }
}
