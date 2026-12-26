//
//  PanelClient.swift
//  clipboardManager
//
//  The floating panel is AppKit; the reducer talks to it only through this client.
//

import ComposableArchitecture
import Foundation

enum KeyCommand: Equatable, Sendable {
    case escape
    case confirm(plainText: Bool)
    case previous
    case next
    case first
    case last
    case deleteSelected
    case focusSearch
    case typeToSearch(String)
    case pasteIndex(Int)
    case copyOnly
    case togglePin
    case togglePreview
    case openSettings
    case quit
    case toggleFocus
    case previousScope
    case nextScope
    /// ⌥⌘1 is History, ⌥⌘2… the folders in menu order.
    case selectScope(Int)
    case commandPalette
    case toggleSensitive
    /// ↑/↓ and friends: scroll the open preview, or move through items when closed.
    case vertical(VerticalMove)
    /// ⌘D / ⇧⌘D: the item's own first and second action.
    case joker(Int)
    case newFolder
    case renameFolder
    case deleteFolder
    case setFilter(Int)
    case togglePause
    case openUpdate
    case saveToFolder
    case pasteAs
    case secondaryCopy
    case reveal
    case open
    case revealInFinder
    case copyPath
    /// ⇧← / ⇧→: grow (or shrink) the multi-selection.
    case extendSelection(Move)
    /// ⌘A: select every card in view.
    case selectAll
    /// ⌘M: merge the selected cards into a new group.
    case merge
    /// ⇧⌘M: save each item of the selected group on its own.
    case split
    /// ⌘J: line the selection up in the paste queue.
    case queue
    /// Start a queue that fills up as things are copied.
    case collect
    /// ⌘B: pick a snippet to paste.
    case snippets
    /// ⇧⌘B: keep the selected text as a snippet.
    case saveSnippet
    /// ⌘I: rewrite the selected text on device.
    case writingTools
    case transforms
    /// ⇧⌘E: change the selected text.
    case edit

    enum Move: Equatable, Sendable { case previous, next }
}

enum VerticalMove: Equatable, Sendable {
    case lineUp, lineDown, pageUp, pageDown, top, bottom
}

/// Modifier keys held down on their own, which reveal the shortcuts they unlock.
enum HeldModifiers: Equatable, Sendable {
    case none
    case command
    case commandOption
    /// ⌥ alone: the ⌥1–6 filters.
    case option
}

enum PanelEvent: Equatable, Sendable {
    case didResignKey
    case clickedOutside
    case key(KeyCommand)
    case modifiers(HeldModifiers)
}

struct PanelClient: Sendable {
    var show: @Sendable () async -> Void
    var hide: @Sendable () async -> Void
    /// Animates the panel to a new height, keeping its bottom edge in place.
    var resize: @Sendable (CGFloat) async -> Void
    var events: @Sendable () -> AsyncStream<PanelEvent>
}

extension PanelClient: TestDependencyKey {
    static let previewValue = PanelClient(show: {}, hide: {}, resize: { _ in }, events: { AsyncStream { _ in } })
    static let testValue: PanelClient = previewValue
}

extension DependencyValues {
    var panel: PanelClient {
        get { self[PanelClient.self] }
        set { self[PanelClient.self] = newValue }
    }
}
