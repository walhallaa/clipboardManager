//
//  ClipboardIntents.swift
//  clipboardManager
//
//  Mahmut in Shortcuts and Spotlight. Sensitive items are never handed out.
//

import AppIntents
import ComposableArchitecture
import Foundation

struct GetLatestClipIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Latest Text"
    static let description = IntentDescription("Returns the text you copied most recently.")

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: try await ClipLookup.texts(matching: "", limit: 1).first ?? "")
    }
}

struct SearchClipsIntent: AppIntent {
    static let title: LocalizedStringResource = "Search Clipboard History"
    static let description = IntentDescription("Finds text in your clipboard history. Filters such as from:safari, type:link and is:pinned work too.")

    @Parameter(title: "Search for") var query: String
    @Parameter(title: "Limit", default: 10, inclusiveRange: (1, 100)) var limit: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Search clipboard history for \(\.$query)") { \.$limit }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        .result(value: try await ClipLookup.texts(matching: query, limit: limit))
    }
}

struct GetSnippetIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Snippet"
    static let description = IntentDescription("Returns a snippet with its dates and clipboard text filled in.")

    @Parameter(title: "Snippet") var snippet: SnippetEntity

    static var parameterSummary: some ParameterSummary { Summary("Get \(\.$snippet)") }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        @Shared(.snippets) var snippets
        guard let found = snippets[id: snippet.id] else { throw ClipLookup.Problem.missingSnippet }
        let clipboard = await PasteClient.liveValue.currentText()
        let text = SnippetTemplate.render(found.body, answers: [:], clipboard: clipboard)
        return .result(value: text)
    }
}

struct SetCaptureIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause or Resume Capturing"
    static let description = IntentDescription("Stops or restarts recording what you copy.")

    @Parameter(title: "Capture", default: true) var isOn: Bool

    static var parameterSummary: some ParameterSummary { Summary("Set capturing to \(\.$isOn)") }

    func perform() async throws -> some IntentResult {
        @Shared(.capturePaused) var capturePaused
        $capturePaused.withLock { $0 = !isOn }
        return .result()
    }
}

struct SnippetEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Snippet"
    static let defaultQuery = SnippetQuery()

    let id: UUID
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct SnippetQuery: EntityQuery {
    func entities(for identifiers: [UUID]) async throws -> [SnippetEntity] {
        all().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [SnippetEntity] { all() }

    private func all() -> [SnippetEntity] {
        @Shared(.snippets) var snippets
        return snippets.map { SnippetEntity(id: $0.id, name: $0.displayTitle) }
    }
}

private enum ClipLookup {
    enum Problem: Error, CustomLocalizedStringResourceConvertible {
        case missingSnippet
        var localizedStringResource: LocalizedStringResource { "That snippet doesn't exist any more." }
    }

    /// Newest first. Pins come first in the panel, but "latest" means latest.
    static func texts(matching query: String, limit: Int) async throws -> [String] {
        let store = ClipboardStore.shared
        let items = try await store.load(ItemQuery(search: query))
            .filter { !$0.isSensitive && [.text, .url, .color].contains($0.kind) }
            .sorted { $0.timestamp > $1.timestamp }
        var texts: [String] = []
        for item in items.prefix(limit) {
            if let text = try await store.payload(for: item.id)?.text { texts.append(text) }
        }
        return texts
    }
}

struct MahmutShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: GetLatestClipIntent(),
            phrases: ["Get the latest clip from \(.applicationName)"],
            shortTitle: "Latest Text", systemImageName: "clipboard"
        )
        AppShortcut(
            intent: SetCaptureIntent(),
            phrases: ["Pause or resume \(.applicationName)"],
            shortTitle: "Pause or Resume", systemImageName: "pause.circle"
        )
    }
}
