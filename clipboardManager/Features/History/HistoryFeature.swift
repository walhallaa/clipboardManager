//
//  HistoryFeature.swift
//  clipboardManager
//
//  The floating panel: presentation, capture, search & filtering, folders,
//  selection, quick preview, paste (with transforms), pinning and retention.
//  Every side effect goes through a dependency client.
//

import ComposableArchitecture
import Foundation
import OSLog
import SwiftUI

private let logger = Logger(subsystem: "com.walhallaa.clipboardManager", category: "History")

@Reducer
struct HistoryFeature {
    @ObservableState
    struct State: Equatable {
        var items: IdentifiedArrayOf<ClipboardItem> = []
        var folders: IdentifiedArrayOf<ClipboardFolder> = []
        var activeScope: HistoryScope = .history
        var selectedID: UUID?
        /// Cards picked with ⌘-click, ⇧-click, ⇧←/→ or ⌘A, to merge, paste,
        /// copy or delete together. The ring (`selectedID`) still marks the cursor.
        var markedIDs: Set<UUID> = []
        /// Where a ⇧-click range starts.
        var markAnchor: UUID?
        /// Whether the selection ring should glide (navigation) or snap (reloads).
        var selectionAnimated = true
        var searchText = ""
        var isSearchFocused = false
        var isPresented = false
        /// True for a short moment after presentation; cards stagger in only then.
        var isEntering = false
        var hasLoaded = false
        var flashID: UUID?
        var recentID: UUID?
        var flashHintKey: String?
        /// Modifiers held right now; the hint bar shows what they unlock.
        var modifierHint = HeldModifiers.none
        var isPaletteOpen = false
        var paletteQuery = ""
        var paletteSelection = 0
        var paletteMode: PaletteMode = .commands
        var editor: Editor?
        var writing: Writing?
        /// A snippet whose blanks are being asked for, one dialog at a time.
        var snippetFill: SnippetFill?
        var toast: Toast?
        /// The search the current list answers (for VoiceOver's result count).
        var loadedSearch = ""
        /// Set by keyboard navigation so the strip centres the selection.
        var scrollTarget: UUID?
        /// A card that a store round trip is about to add (merge, split): once the
        /// reload brings it in, it gets the ring and is scrolled into view.
        var pendingFocusID: UUID?
        var kindFilter: KindFilter = .all
        var previewID: UUID?
        var previewPayload: ClipboardPayload?
        /// Which item `previewPayload` belongs to. It is kept while the next item
        /// loads, so Quick Look can swap files instead of being rebuilt per keypress.
        var previewPayloadID: UUID?
        var previewFailed = false
        /// Links whose missing title or image was already re-fetched this session.
        var linkRetries: Set<UUID> = []
        /// Bumped per ↑/↓ while a long text preview is open; the sheet scrolls to match.
        var previewScroll: PreviewScrollRequest?
        var previewZoomed = false

        /// Long, unmasked plain text: ↑/↓ scroll it instead of changing items.
        var previewScrollsText: Bool {
            guard isPreviewOpen, let item = selectedItem, item.kind == .text, item.primarySmartAction == nil else { return false }
            if item.isSensitive, !previewRevealed { return false }
            return item.preview.count > 140 || item.preview.contains(where: \.isNewline)
        }
        var previewRevealed = false
        var dialog: Dialog?
        var dialogText = ""
        /// Rename starts with the old name selected; the first key typed replaces it.
        var dialogTextPristine = false

        @Shared(.retainCount) var retainCount
        @Shared(.maxAgeHours) var maxAgeHours
        @Shared(.sensitiveMaxAgeMinutes) var sensitiveMaxAgeMinutes
        @Shared(.keyboardNavigation) var keyboardNavigation
        @Shared(.autoPaste) var autoPaste
        @Shared(.panelSurface) var panelSurface
        @Shared(.panelMotion) var panelMotion
        @Shared(.selectionStyle) var selectionStyle
        @Shared(.spokenAnnouncements) var spokenAnnouncements
        @Shared(.ignoreConcealed) var ignoreConcealed
        @Shared(.recordSensitive) var recordSensitive
        @Shared(.recognizeImageText) var recognizeImageText
        @Shared(.fetchLinkTitles) var fetchLinkTitles
        @Shared(.groupMultiCopies) var groupMultiCopies
        @Shared(.dragMode) var dragMode
        @Shared(.showShortcutHints) var showShortcutHints
        @Shared(.capturePaused) var capturePaused
        @Shared(.availableUpdate) var availableUpdate
        @Shared(.isPro) var isPro
        @Shared(.writingUses) var writingUses
        @Shared(.snippets) var snippets
        @Shared(.ignoredApps) var ignoredApps

        /// Something floats over the strip and takes the keyboard.
        var isOverlayOpen: Bool { dialog != nil || isPaletteOpen || editor != nil || writing != nil }

        mutating func closeOverlays() {
            isPaletteOpen = false
            paletteQuery = ""
            paletteSelection = 0
            paletteMode = .commands
            editor = nil
            writing = nil
            snippetFill = nil
            dialog = nil
            dialogText = ""
        }

        mutating func openPalette(_ mode: PaletteMode) {
            closeOverlays()
            paletteMode = mode
            isPaletteOpen = true
            isSearchFocused = false
        }

        var isSearchExpanded: Bool { isSearchFocused || !searchText.isEmpty }

        mutating func typeIntoDialog(_ text: String) {
            if dialogTextPristine {
                dialogText = text
                dialogTextPristine = false
            } else {
                dialogText += text
            }
        }
        var isSearching: Bool { !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var isPreviewOpen: Bool { previewID != nil }
        var isMarking: Bool { !markedIDs.isEmpty }
        /// The picked cards in copy order (oldest first), the order a merge keeps.
        var markedItems: [ClipboardItem] {
            items.filter { markedIDs.contains($0.id) }.sorted { $0.timestamp < $1.timestamp }
        }

        mutating func clearMarks() {
            markedIDs = []
            markAnchor = nil
        }
        var selectedIndex: Int? { selectedID.flatMap { items.index(id: $0) } }
        var selectedItem: ClipboardItem? { selectedID.flatMap { items[id: $0] } }
        var paletteResults: [PaletteCommand] {
            CommandCatalog.matching(paletteQuery, in: CommandCatalog.commands(for: self, mode: paletteMode))
        }
        var currentFolder: ClipboardFolder? { activeScope.folderID.flatMap { folders[id: $0] } }
        var scopeTitle: String { currentFolder?.name ?? "History" }
        var sensitiveLifetime: TimeInterval? { sensitiveMaxAgeMinutes > 0 ? TimeInterval(sensitiveMaxAgeMinutes) * 60 : nil }

        var retention: RetentionPolicy {
            RetentionPolicy(retainCount: retainCount, maxAgeHours: maxAgeHours, sensitiveMaxAgeMinutes: sensitiveMaxAgeMinutes)
        }

        var query: ItemQuery { ItemQuery(search: searchText, kinds: kindFilter.kinds, scope: activeScope) }

        /// Options presented by chooser dialogs (folders, paste transforms, color formats).
        var dialogOptions: [DialogOption] {
            switch dialog {
            case let .chooseFolder(itemID):
                var options = folders.enumerated().map { index, folder in
                    DialogOption(id: index, title: folder.name, symbol: folder.symbol, isDisabled: folder.id == items[id: itemID]?.folderID)
                }
                if items[id: itemID]?.folderID != nil {
                    options.append(DialogOption(id: options.count, title: "Move to History", symbol: "clock.arrow.circlepath"))
                }
                options.append(DialogOption(id: options.count, title: "New Folder…", symbol: "folder.badge.plus"))
                return options
            case .pasteAs:
                return [DialogOption(id: 0, title: "Plain Text", symbol: "textformat")]
                    + TextTransform.basic.enumerated().map { DialogOption(id: $0.offset + 1, title: $0.element.title, symbol: $0.element.symbol) }
                    + [DialogOption(id: TextTransform.basic.count + 1, title: "More Transforms…", symbol: "ellipsis.circle")]
            case .copyAs:
                return ColorFormat.allCases.enumerated().map { DialogOption(id: $0.offset, title: $0.element.title, symbol: "swatchpalette") }
            case let .openLinks(itemID):
                // Links first, numbered as they appear in the text; "all" last (and on ↩).
                let urls = items[id: itemID]?.webLinks ?? []
                return urls.enumerated().map { index, url in
                    DialogOption(id: index, title: (url.host() ?? url.absoluteString) + (url.path().count > 1 ? url.path() : ""), symbol: "safari")
                } + [DialogOption(id: urls.count, title: "All \(urls.count) Links", symbol: "square.stack.3d.up")]
            default:
                return []
            }
        }

        /// Keeps the in-memory list consistent with the retention policy without a round trip.
        mutating func applyRetention() {
            guard activeScope == .history, let maxCount = retention.maxCount else { return }
            // Folder items only appear here as search results; they never count.
            let unpinned = items.filter { !$0.isRetentionExempt }
            guard unpinned.count > maxCount else { return }
            let doomed = Set(unpinned.suffix(unpinned.count - maxCount).map(\.id))
            items.removeAll { doomed.contains($0.id) }
            if let selectedID, doomed.contains(selectedID) { self.selectedID = items.first?.id }
        }

        mutating func resort() {
            items.sort { lhs, rhs in
                if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
                return lhs.timestamp > rhs.timestamp
            }
        }

        mutating func remove(_ id: UUID) {
            markedIDs.remove(id)
            guard let index = items.index(id: id) else { return }
            items.remove(at: index)
            if selectedID == id { selectNeighbor(after: index) }
        }

        mutating func selectNeighbor(after removedIndex: Int) {
            guard !items.isEmpty else { selectedID = nil; return }
            selectedID = items[min(removedIndex, items.count - 1)].id
        }
    }

    struct Toast: Equatable, Sendable, Identifiable {
        var id = UUID()
        var text: String
        var symbol: String
    }

    enum PaletteMode: Equatable, Sendable {
        case commands, snippets, transforms, writing
    }

    struct Editor: Equatable, Sendable {
        var itemID: UUID
        var text: String
    }

    struct Writing: Equatable, Sendable {
        enum Phase: Equatable, Sendable {
            case working, done
            case failed(String)
        }
        var tool: WritingTool
        var itemID: UUID
        var text = ""
        var phase: Phase = .working
    }

    struct SnippetFill: Equatable, Sendable {
        var snippet: Snippet
        var questions: [String]
        var answers: [String: String] = [:]
        var step = 0
    }

    struct DialogOption: Equatable, Sendable, Identifiable {
        var id: Int
        var title: String
        var symbol: String
        var isDisabled = false
    }

    struct PreviewScrollRequest: Equatable, Sendable {
        var move: VerticalMove
        var id: Int
    }

    struct PasteOptions: Equatable, Sendable {
        var plainText = false
        var transform: TextTransform?
        /// Paste this instead of the item's text (a calculation's result).
        var replacementText: String?

        static let standard = PasteOptions()
        static let plain = PasteOptions(plainText: true)
    }

    enum Dialog: Hashable, Sendable {
        case newFolder(thenAdd: UUID?)
        case renameFolder(UUID)
        case deleteFolder(UUID)
        case chooseFolder(UUID)
        case pasteAs(UUID)
        case copyAs(UUID)
        /// ⌘O on text with several links: pick one by number, or ↩ for all.
        case openLinks(UUID)
        /// A merge big enough to be worth a second look before copying it all.
        case confirmMerge(items: Int, pieces: Int, imageBytes: Int64)
        /// One blank of a snippet; the step makes each blank a dialog of its own.
        case fillSnippet(question: String, step: Int, count: Int)
        case nameSnippet(UUID)

        var takesText: Bool {
            switch self {
            case .newFolder, .renameFolder, .fillSnippet, .nameSnippet: true
            default: false
            }
        }

        var isChooser: Bool {
            switch self {
            case .chooseFolder, .pasteAs, .copyAs, .openLinks: true
            default: false
            }
        }
    }

    enum DialogChoice: Equatable, Sendable { case primary, secondary }
    enum Move: Equatable, Sendable { case previous, next, first, last }

    enum DismissReason: Equatable, Sendable {
        case userDismissed
        case pasted
        case lostFocus
    }

    enum Action: BindableAction {
        case binding(BindingAction<State>)
        case task
        case togglePresentation
        case present
        case presentationDidBegin
        case entranceFinished
        case dismiss(DismissReason)
        case dismissalDidFinish
        case reload
        case reloadFolders
        case itemsLoaded([ClipboardItem])
        case foldersLoaded([ClipboardFolder])
        case ingested(IngestResult)
        case itemUpdated(ClipboardItem)
        case itemTapped(UUID)
        /// ⌘-click: add the card to the multi-selection, or take it out.
        case toggleMark(UUID)
        /// ⇧-click: select every card from the anchor to this one.
        case extendMark(to: UUID)
        case extendSelection(KeyCommand.Move)
        case selectAll
        case clearMarks
        case mergeMarked
        case performMerge
        case merged(IngestResult, sources: [UUID])
        case split(UUID)
        case splitFinished([IngestResult])
        case pasteMarked(plainText: Bool, dismiss: Bool)
        case deleteMarked
        case paste(UUID, PasteOptions)
        case copyOnly(UUID)
        case copyText(String, toast: String)
        case copyColor(UUID, ColorFormat)
        case delete(UUID)
        case togglePin(UUID)
        case toggleSensitive(UUID)
        case toggleImageZoom
        case revealInFinder(UUID)
        case copyPath(UUID)
        case openItem(UUID)
        case performSmartAction(UUID, SmartAction)
        case setKindFilter(KindFilter)
        case setScope(HistoryScope)
        case cycleScope(Int)
        case newFolderTapped(thenAdd: UUID?)
        case renameFolderTapped
        case deleteFolderTapped
        case chooseFolderTapped(UUID)
        case pasteAsTapped(UUID)
        case copyAsTapped(UUID)
        case dialogConfirmed(DialogChoice)
        case dialogOptionChosen(Int)
        case dialogCancelled
        case folderCreated(ClipboardFolder, thenAdd: UUID?)
        case folderDeleted(UUID, FolderDeletion)
        case moveItem(UUID, toFolder: UUID?)
        case previewItem(UUID)
        case togglePreview
        case closePreview
        case toggleReveal
        case previewLoaded(UUID, ClipboardPayload?)
        case toggleCapturePaused
        case openUpdate
        case move(Move)
        case keyCommand(KeyCommand)
        case panelEvent(PanelEvent)
        case paletteRun(PaletteCommand)
        case paletteClosed
        /// The context menu's way in: select the card, then run the command on it.
        case runOnItem(UUID, PaletteCommand.Kind)
        case pasteText(String)
        case runSnippet(UUID)
        case finishSnippet(Snippet, answers: [String: String])
        case editorOpened(UUID, String)
        case editorSaveTapped
        case writingStarted(WritingTool, UUID)
        case writingUpdated(String)
        case writingFinished
        case writingFailed(String)
        case writingClosed
        case ignoreApp(SourceApp)
        /// iCloud changed the history underneath the panel.
        case synced(inserted: [ClipboardItem])
        case pruneTick
        case pruned([UUID])
        case clearAllTapped
        case cleared
        case showToast(String, symbol: String)
        case toastExpired(UUID)
        case recentExpired(UUID)
        case hintFlashExpired
        case settingsChanged
        case delegate(Delegate)

        enum Delegate: Equatable {
            case openSettings(SettingsFeature.State.Section?)
            case quit
            case queue([UUID])
            case collect
            /// Copied outside Mahmut and now in History (for the paste queue).
            case captured(UUID)
            case showPaywall(ProFeature?)
        }
    }

    /// Above either of these, merging asks first: every piece is copied.
    static let mergeWarningPieces = 30
    static let mergeWarningBytes: Int64 = 100 * 1024 * 1024

    private enum CancelID { case lifecycle, search, dismissal, toast, preview, previewResize, recent, hintFlash, entrance, writing }

    @Dependency(\.clipboardStore) var clipboardStore
    @Dependency(\.clipboardMonitor) var monitor
    @Dependency(\.paste) var paste
    @Dependency(\.panel) var panel
    @Dependency(\.workspace) var workspace
    @Dependency(\.linkMetadata) var linkMetadata
    @Dependency(\.textRecognition) var textRecognition
    @Dependency(\.writingTools) var writingTools
    @Dependency(\.continuousClock) var clock

    var body: some ReducerOf<Self> {
        BindingReducer()
        Reduce { state, action in
            switch action {
            case .binding(\.searchText):
                return debouncedReload()

            case .binding(\.dialogText):
                state.dialogTextPristine = false
                return .none

            case .binding(\.paletteQuery):
                state.paletteSelection = 0
                return .none

            case .binding:
                return .none

            case .task:
                let ignoreConcealed = state.$ignoreConcealed
                let recordSensitive = state.$recordSensitive
                let capturePaused = state.$capturePaused
                let retainCount = state.$retainCount
                let maxAgeHours = state.$maxAgeHours
                let sensitiveMaxAge = state.$sensitiveMaxAgeMinutes
                let groupMultiCopies = state.$groupMultiCopies
                let ignoredApps = state.$ignoredApps
                return .merge(
                    .run { send in
                        let backup = try await clipboardStore.prepare()
                        await send(.reload)
                        await send(.reloadFolders)
                        await send(.pruneTick)
                        if let backup {
                            await workspace.inform(
                                "Your history file was damaged",
                                "Mahmut started a new history and kept the old one in “\(backup.lastPathComponent)”."
                            )
                            await workspace.revealInFinder(backup)
                        }
                    } catch: { error, _ in
                        logger.error("Store preparation failed: \(error.localizedDescription)")
                        await workspace.inform(
                            "Mahmut couldn't open your history",
                            "Nothing was deleted. Check that your Mac has free disk space, then open Mahmut again.\n\n\(error.localizedDescription)"
                        )
                    },
                    .run { send in
                        for await snapshot in monitor.changes({ groupMultiCopies.wrappedValue }) {
                            // Paused: ignore everything except the app's own writes (so pasting still bumps items).
                            if capturePaused.wrappedValue, snapshot.ownMarkerID == nil { continue }
                            if snapshot.ownMarkerID == nil, let bundleID = snapshot.source.bundleID,
                               ignoredApps.wrappedValue[id: bundleID] != nil { continue }
                            do {
                                let options = IngestOptions(
                                    ignoreConcealed: ignoreConcealed.wrappedValue,
                                    recordSensitive: recordSensitive.wrappedValue
                                )
                                let result = try await clipboardStore.ingest(snapshot, options)
                                await send(.ingested(result), animation: .smooth(duration: 0.28))
                                if snapshot.ownMarkerID == nil {
                                    switch result {
                                    case let .inserted(item): await send(.delegate(.captured(item.id)))
                                    case let .touched(id): await send(.delegate(.captured(id)))
                                    case .ignored: break
                                    }
                                }
                            } catch {
                                logger.error("Ingest failed: \(error.localizedDescription)")
                            }
                        }
                    },
                    .run { send in
                        for await event in panel.events() { await send(.panelEvent(event)) }
                    },
                    .run { send in
                        for await _ in clock.timer(interval: .seconds(60)) { await send(.pruneTick) }
                    },
                    .run { send in
                        for await _ in retainCount.publisher.values.dropFirst() { await send(.settingsChanged) }
                    },
                    .run { send in
                        for await _ in maxAgeHours.publisher.values.dropFirst() { await send(.settingsChanged) }
                    },
                    .run { send in
                        for await _ in sensitiveMaxAge.publisher.values.dropFirst() { await send(.settingsChanged) }
                    }
                )
                .cancellable(id: CancelID.lifecycle)

            // MARK: Presentation

            case .togglePresentation:
                return state.isPresented ? .send(.dismiss(.userDismissed)) : .send(.present)

            case .present:
                // Still filtered from last time: don't offer an old match as the newest item.
                if !state.searchText.isEmpty || state.kindFilter != .all {
                    state.items = []
                    state.hasLoaded = false
                }
                state.searchText = ""
                state.isSearchFocused = false
                state.flashID = nil
                state.recentID = nil
                state.toast = nil
                state.scrollTarget = nil
                state.kindFilter = .all
                state.previewID = nil
                state.previewPayload = nil
                state.previewPayloadID = nil
                state.previewFailed = false
                state.previewZoomed = false
                state.previewRevealed = false
                state.closeOverlays()
                state.clearMarks()
                state.selectionAnimated = false
                state.selectedID = state.items.first?.id
                return .merge(
                    .cancel(id: CancelID.dismissal),
                    .run { send in
                        await panel.show()
                        await send(.presentationDidBegin)
                        await send(.reload)
                        await send(.reloadFolders)
                    }
                )

            case .presentationDidBegin:
                state.isPresented = true
                state.isEntering = true
                return .run { send in
                    try await clock.sleep(for: .milliseconds(700))
                    await send(.entranceFinished)
                }
                .cancellable(id: CancelID.entrance, cancelInFlight: true)

            case .entranceFinished:
                state.isEntering = false
                return .none

            case let .dismiss(reason):
                guard state.isPresented else { return .none }
                state.isPresented = false
                state.isEntering = false
                state.isSearchFocused = false
                state.modifierHint = .none
                state.closeOverlays()
                state.previewID = nil
                state.previewPayload = nil
                state.previewPayloadID = nil
                state.previewFailed = false
                state.previewZoomed = false
                state.previewRevealed = false
                let simulate = reason == .pasted && state.autoPaste
                return .merge(
                    .cancel(id: CancelID.previewResize),
                    .cancel(id: CancelID.writing),
                    .run { send in
                        try await clock.sleep(for: .milliseconds(200))
                        await panel.hide()
                        await send(.dismissalDidFinish)
                        if simulate {
                            try await clock.sleep(for: .milliseconds(60))
                            _ = await paste.simulatePaste()
                        }
                    }
                    .cancellable(id: CancelID.dismissal, cancelInFlight: true)
                )

            case .dismissalDidFinish:
                state.flashID = nil
                state.searchText = ""
                state.kindFilter = .all
                state.selectedID = nil
                // So the next opening starts from the full, current list.
                return .send(.reload)

            // MARK: Loading

            case .reload:
                let query = state.query
                return .run { send in
                    let items = try await clipboardStore.load(query)
                    await send(.itemsLoaded(items), animation: .smooth(duration: 0.25))
                } catch: { error, _ in
                    logger.error("Load failed: \(error.localizedDescription)")
                }
                .cancellable(id: CancelID.search, cancelInFlight: true)

            case .reloadFolders:
                return .run { send in
                    let folders = try await clipboardStore.folders()
                    await send(.foldersLoaded(folders), animation: .smooth(duration: 0.25))
                } catch: { error, _ in
                    logger.error("Folder load failed: \(error.localizedDescription)")
                }

            case let .itemsLoaded(items):
                state.items = IdentifiedArray(uniqueElements: items)
                state.markedIDs.formIntersection(items.map(\.id))
                state.hasLoaded = true
                state.loadedSearch = state.searchText
                state.selectionAnimated = false
                // One reload only: if the card isn't in this view (filtered out), let it go.
                let pending = state.pendingFocusID
                state.pendingFocusID = nil
                if let pending, state.items[id: pending] != nil {
                    state.selectedID = pending
                    state.scrollTarget = pending
                    return .none
                }
                if let selected = state.selectedID, state.items[id: selected] != nil {
                    return .none
                }
                state.selectedID = state.items.first?.id
                if state.isPreviewOpen {
                    if let id = state.selectedID {
                        state.previewID = id
                        state.previewRevealed = false
                        state.previewFailed = false
                        state.previewZoomed = false
                        return loadPreview(id)
                    }
                    return .send(.closePreview)
                }
                return .none

            case let .foldersLoaded(folders):
                state.folders = IdentifiedArray(uniqueElements: folders)
                if let folderID = state.activeScope.folderID, state.folders[id: folderID] == nil {
                    state.activeScope = .history
                    return .send(.reload)
                }
                return .none

            case let .ingested(.inserted(item)):
                guard state.activeScope == .history else { return .merge(.send(.pruneTick), enrichment(for: item)) }
                if state.isSearching { return .merge(.send(.reload), enrichment(for: item)) }
                guard state.kindFilter.matches(item) else { return .merge(.send(.pruneTick), enrichment(for: item)) }
                let insertIndex = state.items.firstIndex { !$0.isPinned } ?? state.items.endIndex
                state.items.insert(item, at: insertIndex)
                state.applyRetention()
                state.selectionAnimated = true
                if state.selectedID == nil || !state.isPresented { state.selectedID = state.items.first?.id }
                var effects: [Effect<Action>] = [.send(.pruneTick), enrichment(for: item)]
                if state.isPresented {
                    state.recentID = item.id
                    effects.append(
                        .run { send in
                            try await clock.sleep(for: .milliseconds(1600))
                            await send(.recentExpired(item.id), animation: .smooth)
                        }
                        .cancellable(id: CancelID.recent, cancelInFlight: true)
                    )
                }
                return .merge(effects)

            case let .ingested(.touched(id)):
                guard let index = state.items.index(id: id) else { return .send(.reload) }
                var item = state.items[index]
                item.timestamp = Date()
                state.items.remove(at: index)
                let insertIndex = item.isPinned ? 0 : (state.items.firstIndex { !$0.isPinned } ?? state.items.endIndex)
                state.items.insert(item, at: insertIndex)
                state.selectionAnimated = true
                // Older rows may predate enrichment (titles, OCR, thumbnails); catch them up.
                let needsEnrichment = (item.kind == .url && item.linkTitle == nil)
                    || (item.kind == .image && item.preview.isEmpty)
                    || (item.kind.isFileBacked && item.thumbnailPath == nil)
                return needsEnrichment ? enrichment(for: item) : .none

            case .ingested(.ignored):
                return .none

            case let .itemUpdated(item):
                if let groupID = item.groupID {
                    // A member caught up (thumbnail, OCR, link title): refresh it in its group.
                    if let index = state.items[id: groupID]?.members.firstIndex(where: { $0.id == item.id }) {
                        state.items[id: groupID]?.members[index] = item
                    }
                    return .none
                }
                if state.items[id: item.id] != nil {
                    var updated = item
                    updated.members = state.items[id: item.id]?.members ?? item.members
                    let moved = state.items[id: item.id]?.timestamp != item.timestamp
                    state.items[id: item.id] = updated
                    if moved { state.resort() }
                }
                if state.previewID == item.id { return loadPreview(item.id) }
                return .none

            // MARK: Item actions

            case let .itemTapped(id):
                return .send(.paste(id, .standard))

            case let .paste(id, options):
                guard state.items[id: id] != nil else { return .none }
                if options.transform?.isPro == true, !state.isPro {
                    return .send(.delegate(.showPaywall(.transforms)))
                }
                state.selectedID = id
                state.selectionAnimated = true
                state.flashID = id
                return .run { send in
                    guard var payload = try await clipboardStore.payload(id) else { return }
                    if let replacement = options.replacementText {
                        payload.text = replacement
                        payload.richText = nil
                    } else if let transform = options.transform {
                        guard let text = payload.text, let transformed = transform.apply(to: text) else {
                            await send(.showToast(transform.failureMessage, symbol: "exclamationmark.triangle.fill"), animation: .bouncy)
                            await send(.binding(.set(\.flashID, nil)))
                            return
                        }
                        payload.text = transformed
                        payload.richText = nil
                    }
                    await paste.write(payload, id, options.plainText || options.transform != nil || options.replacementText != nil)
                    await workspace.haptic(.levelChange)
                    try await clock.sleep(for: .milliseconds(150))
                    await send(.dismiss(.pasted))
                } catch: { error, _ in
                    logger.error("Paste failed: \(error.localizedDescription)")
                }

            case let .copyOnly(id):
                guard state.items[id: id] != nil else { return .none }
                state.selectedID = id
                state.selectionAnimated = true
                return .run { send in
                    guard let payload = try await clipboardStore.payload(id) else { return }
                    await paste.write(payload, id, false)
                    await workspace.haptic(.generic)
                    await send(.showToast("Copied", symbol: "checkmark.circle.fill"), animation: .bouncy)
                } catch: { error, _ in
                    logger.error("Copy failed: \(error.localizedDescription)")
                }

            case let .copyText(text, toastText):
                return .run { send in
                    await paste.write(ClipboardPayload(kind: .text, text: text), UUID(), true)
                    await workspace.haptic(.generic)
                    await send(.showToast(toastText, symbol: "checkmark.circle.fill"), animation: .bouncy)
                }

            case let .copyColor(id, format):
                guard let item = state.items[id: id], let color = ParsedColor.parse(item.preview) else { return .none }
                return .send(.copyText(format.render(color), toast: "Copied as \(format.title)"))

            case let .delete(id):
                guard state.items[id: id] != nil else { return .none }
                state.remove(id)
                state.selectionAnimated = true
                var effects: [Effect<Action>] = [
                    .run { send in
                        try await clipboardStore.delete([id])
                        await send(.reloadFolders)
                    } catch: { error, _ in
                        logger.error("Delete failed: \(error.localizedDescription)")
                    },
                ]
                if state.previewID == id { effects.append(.send(.closePreview)) }
                return .merge(effects)

            case let .togglePin(id):
                guard var item = state.items[id: id] else { return .none }
                item.isPinned.toggle()
                if !item.isPinned, item.folderID == nil { item.timestamp = Date() }
                state.items[id: id] = item
                state.resort()
                state.scrollTarget = id
                state.selectionAnimated = true
                let pinned = item.isPinned
                return .merge(
                    .run { _ in
                        try await clipboardStore.setPinned(id, pinned)
                        await workspace.haptic(.alignment)
                    } catch: { error, _ in
                        logger.error("Pin failed: \(error.localizedDescription)")
                    },
                    animated(.showToast(pinned ? "Pinned" : "Unpinned", symbol: pinned ? "pin.fill" : "pin.slash"), .bouncy)
                )

            case .toggleImageZoom:
                guard state.isPreviewOpen else { return .none }
                state.previewZoomed.toggle()
                return .none

            case let .toggleSensitive(id):
                // Only text: a password pasted from Slack is text; links and files
                // have titles and thumbnails that would leak around the mask.
                guard let item = state.items[id: id], item.kind == .text else {
                    return .run { _ in await workspace.haptic(.generic) }
                }
                let sensitive = !item.isSensitive
                if state.previewID == id { state.previewRevealed = false }
                return .merge(
                    .run { send in
                        guard let updated = try await clipboardStore.setSensitive(id, sensitive) else { return }
                        await send(.itemUpdated(updated), animation: .smooth(duration: 0.25))
                        await workspace.haptic(.alignment)
                    } catch: { error, _ in
                        logger.error("Marking sensitive failed: \(error.localizedDescription)")
                    },
                    animated(
                        .showToast(sensitive ? "Marked sensitive" : "No longer sensitive", symbol: sensitive ? "lock.fill" : "lock.open"),
                        .bouncy
                    )
                )

            case let .revealInFinder(id):
                return .run { _ in
                    guard let url = try await clipboardStore.payload(id).flatMap({ $0.fileURL ?? $0.imageFileURL }) else { return }
                    await workspace.revealInFinder(url)
                }

            case let .openItem(id):
                return .run { _ in
                    guard let payload = try await clipboardStore.payload(id) else { return }
                    if payload.kind == .group {
                        for member in payload.members {
                            if let url = member.fileURL ?? member.imageFileURL {
                                await workspace.open(url)
                            } else if member.kind == .url, let text = member.text,
                                      let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                                await workspace.open(url)
                            }
                        }
                        return
                    }
                    if let url = payload.fileURL ?? payload.imageFileURL {
                        await workspace.open(url)
                    } else if payload.kind == .url, let text = payload.text,
                              let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        await workspace.open(url)
                    }
                }

            case let .performSmartAction(id, action):
                switch action.kind {
                case let .pasteResult(result):
                    var options = PasteOptions.plain
                    options.replacementText = result
                    return .send(.paste(id, options))
                case let .showPath(path):
                    let url = URL(fileURLWithPath: UserHome.expand(path))
                    return .run { _ in await workspace.revealInFinder(url) }
                case let .openPath(path):
                    let url = URL(fileURLWithPath: UserHome.expand(path))
                    return .run { _ in await workspace.open(url) }
                case let .openLinks(urls):
                    return .run { _ in for url in urls { await workspace.open(url) } }
                case let .addToCalendar(start, duration, allDay, title):
                    return .run { send in
                        let file = try CalendarEvent.file(title: title, start: start, duration: duration, allDay: allDay)
                        await workspace.open(file)
                    } catch: { error, send in
                        logger.error("Calendar event failed: \(error.localizedDescription)")
                        await send(.showToast("Couldn’t create the event", symbol: "exclamationmark.triangle.fill"), animation: .bouncy)
                    }
                default:
                    guard let url = action.url else { return .none }
                    return .run { _ in await workspace.open(url) }
                }

            case let .copyPath(id):
                return .run { send in
                    guard let payload = try await clipboardStore.payload(id),
                          let path = (payload.fileURL ?? payload.imageFileURL)?.path
                    else { return }
                    await send(.copyText(path, toast: "Path copied"))
                }

            // MARK: Filter, scope, folders

            case let .setKindFilter(filter):
                guard filter != state.kindFilter else { return .none }
                state.kindFilter = filter
                state.clearMarks()
                state.selectedID = nil
                state.selectionAnimated = false
                return .merge(closePreviewEffect(&state), .send(.reload))

            case let .setScope(scope):
                guard scope != state.activeScope else { return .none }
                state.activeScope = scope
                state.clearMarks()
                state.selectedID = nil
                state.selectionAnimated = false
                state.searchText = ""
                return .merge(closePreviewEffect(&state), .send(.reload))

            case let .cycleScope(delta):
                let scopes: [HistoryScope] = [.history] + state.folders.map { .folder($0.id) }
                guard scopes.count > 1 else { return .none }
                let current = scopes.firstIndex(of: state.activeScope) ?? 0
                let next = (current + delta + scopes.count) % scopes.count
                return .send(.setScope(scopes[next]))

            case let .newFolderTapped(thenAdd):
                state.dialog = .newFolder(thenAdd: thenAdd)
                state.dialogText = ""
                state.dialogTextPristine = false
                state.isSearchFocused = false
                return .none

            case .renameFolderTapped:
                guard let folder = state.currentFolder else { return .none }
                state.dialog = .renameFolder(folder.id)
                state.dialogText = folder.name
                state.dialogTextPristine = true
                state.isSearchFocused = false
                return .none

            case .deleteFolderTapped:
                guard let folder = state.currentFolder else { return .none }
                state.dialog = .deleteFolder(folder.id)
                state.isSearchFocused = false
                return .none

            case let .chooseFolderTapped(id):
                guard state.items[id: id] != nil else { return .none }
                if state.folders.isEmpty { return .send(.newFolderTapped(thenAdd: id)) }
                state.selectedID = id
                state.dialog = .chooseFolder(id)
                state.isSearchFocused = false
                return .none

            case let .pasteAsTapped(id):
                guard let item = state.items[id: id], item.kind == .text || item.kind == .url else { return .none }
                state.selectedID = id
                state.dialog = .pasteAs(id)
                state.isSearchFocused = false
                return .none

            case let .copyAsTapped(id):
                guard let item = state.items[id: id], item.kind == .color else { return .none }
                state.selectedID = id
                state.dialog = .copyAs(id)
                state.isSearchFocused = false
                return .none

            case let .dialogConfirmed(choice):
                guard let dialog = state.dialog else { return .none }
                // ↩ in the link picker opens them all.
                if case let .openLinks(itemID) = dialog {
                    return .send(.dialogOptionChosen(state.items[id: itemID]?.webLinks.count ?? 0))
                }
                let text = state.dialogText.trimmingCharacters(in: .whitespacesAndNewlines)
                switch dialog {
                case let .newFolder(thenAdd):
                    guard !text.isEmpty else { return .none }
                    state.dialog = nil
                    return .run { send in
                        let folder = try await clipboardStore.createFolder(text)
                        await send(.folderCreated(folder, thenAdd: thenAdd), animation: .smooth)
                    } catch: { error, _ in
                        logger.error("Create folder failed: \(error.localizedDescription)")
                    }
                case let .renameFolder(id):
                    guard !text.isEmpty else { return .none }
                    state.dialog = nil
                    state.folders[id: id]?.name = text
                    return .run { send in
                        try await clipboardStore.renameFolder(id, text)
                        await send(.reloadFolders)
                    } catch: { error, _ in
                        logger.error("Rename folder failed: \(error.localizedDescription)")
                    }
                case let .deleteFolder(id):
                    state.dialog = nil
                    let strategy: FolderDeletion = choice == .primary ? .moveItemsToHistory : .deleteItems
                    return .run { send in
                        try await clipboardStore.deleteFolder(id, strategy)
                        await send(.folderDeleted(id, strategy), animation: .smooth)
                    } catch: { error, _ in
                        logger.error("Delete folder failed: \(error.localizedDescription)")
                    }
                case .confirmMerge:
                    state.dialog = nil
                    return .send(.performMerge)
                case let .fillSnippet(question, step, _):
                    guard !text.isEmpty, var fill = state.snippetFill, fill.step == step else { return .none }
                    fill.answers[question] = text
                    fill.step += 1
                    state.dialogText = ""
                    if fill.step < fill.questions.count {
                        state.snippetFill = fill
                        state.dialog = .fillSnippet(question: fill.questions[fill.step], step: fill.step, count: fill.questions.count)
                        return .none
                    }
                    state.dialog = nil
                    state.snippetFill = nil
                    return .send(.finishSnippet(fill.snippet, answers: fill.answers))
                case let .nameSnippet(itemID):
                    guard !text.isEmpty else { return .none }
                    state.dialog = nil
                    let snippets = state.$snippets
                    return .run { send in
                        guard let body = try await clipboardStore.payload(itemID)?.text else { return }
                        snippets.withLock { _ = $0.append(Snippet(title: text, body: body)) }
                        await send(.showToast("Saved to Snippets", symbol: "text.badge.plus"), animation: .bouncy)
                    } catch: { error, _ in
                        logger.error("Saving snippet failed: \(error.localizedDescription)")
                    }
                case .chooseFolder, .pasteAs, .copyAs, .openLinks:
                    // ↩ picks the first option in chooser dialogs.
                    return .send(.dialogOptionChosen(0))
                }

            case let .dialogOptionChosen(index):
                guard let dialog = state.dialog, state.dialogOptions.indices.contains(index) else { return .none }
                switch dialog {
                case let .chooseFolder(itemID):
                    let folderCount = state.folders.count
                    if index < folderCount {
                        state.dialog = nil
                        return .send(.moveItem(itemID, toFolder: state.folders[index].id))
                    }
                    var next = folderCount
                    if state.items[id: itemID]?.folderID != nil {
                        if index == next {
                            state.dialog = nil
                            return .send(.moveItem(itemID, toFolder: nil))
                        }
                        next += 1
                    }
                    return index == next ? .send(.newFolderTapped(thenAdd: itemID)) : .none
                case let .pasteAs(itemID):
                    state.dialog = nil
                    if index == 0 { return .send(.paste(itemID, .plain)) }
                    let transforms = TextTransform.basic
                    if index == transforms.count + 1 {
                        state.openPalette(.transforms)
                        return .none
                    }
                    guard transforms.indices.contains(index - 1) else { return .none }
                    return .send(.paste(itemID, PasteOptions(transform: transforms[index - 1])))
                case let .copyAs(itemID):
                    state.dialog = nil
                    guard ColorFormat.allCases.indices.contains(index) else { return .none }
                    return .send(.copyColor(itemID, ColorFormat.allCases[index]))
                case let .openLinks(itemID):
                    state.dialog = nil
                    let urls = state.items[id: itemID]?.webLinks ?? []
                    if urls.indices.contains(index) {
                        return .send(.performSmartAction(itemID, SmartAction(kind: .openLink(urls[index]))))
                    }
                    return .send(.performSmartAction(itemID, SmartAction(kind: .openLinks(urls))))
                default:
                    return .none
                }

            case .dialogCancelled:
                state.dialog = nil
                state.snippetFill = nil
                return .none

            case let .folderCreated(folder, thenAdd):
                state.folders.append(folder)
                if let itemID = thenAdd {
                    return .send(.moveItem(itemID, toFolder: folder.id))
                }
                state.activeScope = .folder(folder.id)
                state.selectedID = nil
                state.selectionAnimated = false
                return .merge(
                    closePreviewEffect(&state),
                    .send(.reload),
                    animated(.showToast("Folder “\(folder.name)” created", symbol: "folder.fill.badge.plus"), .bouncy)
                )

            case let .folderDeleted(id, strategy):
                state.folders.remove(id: id)
                if state.activeScope == .folder(id) {
                    state.activeScope = .history
                    state.selectedID = nil
                    state.selectionAnimated = false
                }
                let message = strategy == .moveItemsToHistory ? "Folder deleted, items moved to History" : "Folder and items deleted"
                return .merge(
                    closePreviewEffect(&state),
                    .send(.reload),
                    .send(.reloadFolders),
                    animated(.showToast(message, symbol: "folder.badge.minus"), .bouncy)
                )

            case let .moveItem(id, folderID):
                guard state.items[id: id] != nil || state.activeScope != .history else { return .none }
                // History search shows folder items too, so a move there just re-badges.
                let staysInSearch = state.activeScope == .history && state.isSearching
                let leavesList = state.activeScope.folderID != folderID && !staysInSearch
                if leavesList {
                    state.remove(id)
                    state.selectionAnimated = true
                } else {
                    state.items[id: id]?.folderID = folderID
                }
                let destination = folderID.flatMap { state.folders[id: $0]?.name }
                var effects: [Effect<Action>] = [
                    .run { send in
                        try await clipboardStore.moveItem(id, folderID)
                        await send(.reloadFolders)
                    } catch: { error, _ in
                        logger.error("Move failed: \(error.localizedDescription)")
                    },
                    animated(
                        .showToast(destination.map { "Saved to “\($0)”" } ?? "Moved to History", symbol: folderID == nil ? "clock.arrow.circlepath" : "folder.fill"),
                        .bouncy
                    ),
                ]
                if leavesList, state.previewID == id { effects.append(.send(.closePreview)) }
                return .merge(effects)

            // MARK: Preview, pause, update

            case let .previewItem(id):
                guard state.items[id: id] != nil else { return .none }
                if state.previewID == id { return .send(.closePreview) }
                state.selectedID = id
                state.scrollTarget = id
                state.selectionAnimated = true
                state.previewID = id
                state.previewRevealed = false
                state.previewFailed = false
                state.previewZoomed = false
                return .merge(
                    .cancel(id: CancelID.previewResize),
                    .run { _ in await panel.resize(PanelMetrics.expandedHeight) },
                    loadPreview(id)
                )

            case .togglePreview:
                if state.isPreviewOpen { return .send(.closePreview) }
                guard let id = state.selectedID else { return .none }
                return .send(.previewItem(id))

            case .closePreview:
                return closePreviewEffect(&state)

            case .toggleReveal:
                guard state.isPreviewOpen else { return .none }
                state.previewRevealed.toggle()
                return .none

            case let .previewLoaded(id, payload):
                guard state.previewID == id else { return .none }
                state.previewPayload = payload
                state.previewPayloadID = id
                state.previewFailed = payload == nil
                // Link details are fetched once, at copy time; if that failed (offline,
                // slow site, or copied before this existed), try again now, once a session.
                if let item = state.items[id: id], item.kind == .url,
                   item.linkTitle == nil || item.thumbnailPath == nil
                       || (MapsLink.isMaps(URL(string: item.preview)) && MapsLink.isGenericTitle(item.linkTitle)),
                   state.linkRetries.insert(id).inserted {
                    return enrichment(for: item)
                }
                return .none

            case .toggleCapturePaused:
                let paused = !state.capturePaused
                state.$capturePaused.withLock { $0 = paused }
                return animated(
                    .showToast(paused ? "Capture paused" : "Capture resumed", symbol: paused ? "pause.circle.fill" : "record.circle"),
                    .bouncy
                )

            case .openUpdate:
                guard let update = state.availableUpdate else { return .none }
                return .merge(
                    .send(.dismiss(.lostFocus)),
                    .run { _ in await workspace.open(update.listing.storeURL) }
                )

            // MARK: Selection & keyboard

            case let .move(move):
                guard !state.items.isEmpty else { return .none }
                let count = state.items.count
                let current = state.selectedIndex ?? -1
                let target: Int = switch move {
                case .previous: current - 1
                case .next: current + 1
                case .first: 0
                case .last: count - 1
                }
                guard (0..<count).contains(target), target != current else {
                    return .run { _ in await workspace.haptic(.generic) }
                }
                let id = state.items[target].id
                state.selectedID = id
                state.selectionAnimated = true
                state.scrollTarget = id
                if state.isPreviewOpen {
                    state.previewID = id
                    state.previewRevealed = false
                    state.previewFailed = false
                    state.previewZoomed = false
                    return loadPreview(id)
                }
                return .none

            case let .keyCommand(command):
                if let dialog = state.dialog {
                    switch command {
                    case .escape:
                        return .send(.dialogCancelled)
                    case let .confirm(plainText):
                        return .send(.dialogConfirmed(plainText ? .secondary : .primary))
                    case let .typeToSearch(text):
                        if dialog.isChooser, let number = Int(text), number >= 1 {
                            return .send(.dialogOptionChosen(number - 1))
                        }
                        // Typed before the name field took focus: keep it, don't drop it.
                        if dialog.takesText { state.typeIntoDialog(text) }
                        return .none
                    case .togglePreview:
                        if dialog.takesText { state.typeIntoDialog(" ") }
                        return .none
                    default:
                        return .none
                    }
                }
                if state.editor != nil {
                    switch command {
                    case .escape:
                        state.editor = nil
                        return .none
                    case .confirm: return .send(.editorSaveTapped)
                    default: return .none
                    }
                }
                if let writing = state.writing {
                    switch command {
                    case .escape: return .send(.writingClosed, animation: .easeOut(duration: 0.15))
                    case .confirm where writing.phase == .done: return .send(.pasteText(writing.text))
                    case .copyOnly where writing.phase == .done:
                        return .merge(.send(.copyText(writing.text, toast: "Copied")), .send(.writingClosed))
                    default: return .none
                    }
                }
                if state.isPaletteOpen {
                    switch command {
                    case .escape, .commandPalette:
                        return .send(.paletteClosed, animation: .easeOut(duration: 0.15))
                    case .confirm:
                        let results = state.paletteResults
                        guard results.indices.contains(state.paletteSelection) else { return .none }
                        return .send(.paletteRun(results[state.paletteSelection]))
                    case .previous, .next, .vertical(.lineUp), .vertical(.lineDown):
                        let count = state.paletteResults.count
                        guard count > 0 else { return .none }
                        let step = command == .previous || command == .vertical(.lineUp) ? -1 : 1
                        state.paletteSelection = (state.paletteSelection + step + count) % count
                        return .none
                    case let .typeToSearch(text):
                        // Typed before the palette's field took focus: keep it, don't drop it.
                        state.paletteQuery += text
                        state.paletteSelection = 0
                        return .none
                    case .togglePreview:
                        state.paletteQuery += " "
                        state.paletteSelection = 0
                        return .none
                    default:
                        return .none
                    }
                }
                let flash = hintFlashEffect(for: command, state: &state)
                switch command {
                case .commandPalette:
                    state.openPalette(.commands)
                    return flash
                case .snippets:
                    state.openPalette(.snippets)
                    return flash
                case .writingTools:
                    guard let item = state.selectedItem, item.canUseWritingTools else {
                        return .merge(flash, .run { _ in await workspace.haptic(.generic) },
                                      animated(.showToast("Writing Tools work on text", symbol: "wand.and.sparkles"), .bouncy))
                    }
                    state.openPalette(.writing)
                    return flash
                case .transforms:
                    guard let item = state.selectedItem, item.kind == .text || item.kind == .url else { return flash }
                    state.openPalette(.transforms)
                    return flash
                case .collect:
                    return .merge(.send(.dismiss(.userDismissed)), .send(.delegate(.collect)))
                case .queue:
                    if state.markedIDs.count > 1 {
                        let ids = state.markedItems.map(\.id)
                        state.clearMarks()
                        return .merge(flash, .send(.delegate(.queue(ids))), .send(.dismiss(.userDismissed)))
                    }
                    // Nothing here to line up yet: start with what's copied next.
                    guard let id = state.selectedID else {
                        return .merge(flash, .send(.dismiss(.userDismissed)), .send(.delegate(.collect)))
                    }
                    return .merge(
                        flash,
                        .send(.delegate(.queue([id]))),
                        animated(.showToast("Added to the queue", symbol: "list.number"), .bouncy)
                    )
                case .saveSnippet:
                    guard let item = state.selectedItem, item.kind == .text || item.kind == .url else { return flash }
                    // Snippets are kept as plain text for good: no place for a password.
                    guard !item.isSensitive else {
                        return .merge(flash, animated(.showToast("Sensitive items can't be snippets", symbol: "lock.fill"), .bouncy))
                    }
                    guard state.isPro || state.snippets.count < ProLimits.snippets else {
                        return .send(.delegate(.showPaywall(.snippets)))
                    }
                    state.closeOverlays()
                    state.dialog = .nameSnippet(item.id)
                    state.dialogTextPristine = false
                    state.isSearchFocused = false
                    return flash
                case .edit:
                    guard let item = state.selectedItem, [.text, .url, .color].contains(item.kind) else {
                        return .merge(flash, .run { _ in await workspace.haptic(.generic) })
                    }
                    guard !item.isSensitive else {
                        return .merge(flash, animated(.showToast("Sensitive items can't be edited", symbol: "lock.fill"), .bouncy))
                    }
                    let id = item.id
                    return .merge(flash, .run { send in
                        guard let text = try await clipboardStore.payload(id)?.text else { return }
                        await send(.editorOpened(id, text), animation: .smooth(duration: 0.25))
                    })
                case .escape:
                    if state.isSearchFocused, !state.searchText.isEmpty {
                        state.searchText = ""
                        return .merge(flash, debouncedReload())
                    }
                    if state.isSearchFocused {
                        state.isSearchFocused = false
                        return flash
                    }
                    if state.isMarking { return .merge(flash, .send(.clearMarks, animation: .smooth(duration: 0.2))) }
                    if state.isPreviewOpen { return .merge(flash, .send(.closePreview)) }
                    return .merge(flash, .send(.dismiss(.userDismissed)))
                case let .confirm(plainText):
                    if state.markedIDs.count > 1 { return .merge(flash, .send(.pasteMarked(plainText: plainText, dismiss: true))) }
                    guard let id = state.selectedID else { return flash }
                    return .merge(flash, .send(.paste(id, plainText ? .plain : .standard)))
                case let .vertical(move):
                    if state.previewScrollsText {
                        state.previewScroll = PreviewScrollRequest(move: move, id: (state.previewScroll?.id ?? 0) + 1)
                        return .none
                    }
                    switch move {
                    case .lineUp, .pageUp: return .send(.move(.previous))
                    case .lineDown, .pageDown: return .send(.move(.next))
                    case .top: return .send(.move(.first))
                    case .bottom: return .send(.move(.last))
                    }
                case .previous: return .send(.move(.previous))
                case .next: return .send(.move(.next))
                case .first: return .send(.move(.first))
                case .last: return .send(.move(.last))
                case .deleteSelected:
                    if state.markedIDs.count > 1 { return .merge(flash, animated(.deleteMarked, .smooth(duration: 0.25))) }
                    guard let id = state.selectedID else { return flash }
                    return .merge(flash, animated(.delete(id), .smooth(duration: 0.25)))
                case .focusSearch:
                    state.isSearchFocused = true
                    return flash
                case let .typeToSearch(text):
                    if state.isPreviewOpen, state.selectedItem?.kind == .image, text.lowercased() == "z" {
                        return .send(.toggleImageZoom, animation: .smooth(duration: 0.25))
                    }
                    if state.isPreviewOpen, let item = state.selectedItem, item.kind == .color,
                       let number = Int(text), ColorFormat.allCases.indices.contains(number - 1) {
                        return .send(.copyColor(item.id, ColorFormat.allCases[number - 1]))
                    }
                    state.searchText += text
                    state.isSearchFocused = true
                    return .merge(flash, debouncedReload())
                case let .pasteIndex(index):
                    guard state.items.indices.contains(index) else { return .none }
                    return .send(.paste(state.items[index].id, .standard))
                case .copyOnly:
                    if state.markedIDs.count > 1 { return .merge(flash, .send(.pasteMarked(plainText: false, dismiss: false))) }
                    guard let id = state.selectedID else { return flash }
                    return .merge(flash, .send(.copyOnly(id)))
                case .togglePin:
                    guard let id = state.selectedID else { return flash }
                    return .merge(flash, animated(.togglePin(id), .smooth(duration: 0.25)))
                case .toggleSensitive:
                    guard let id = state.selectedID else { return flash }
                    return .merge(flash, .send(.toggleSensitive(id)))
                case .togglePreview:
                    return .merge(flash, .send(.togglePreview))
                case .openSettings:
                    return .send(.delegate(.openSettings(nil)))
                case .quit:
                    return .send(.delegate(.quit))
                case .toggleFocus:
                    state.isSearchFocused.toggle()
                    return .none
                case .previousScope:
                    return .merge(flash, .send(.cycleScope(-1)))
                case .nextScope:
                    return .merge(flash, .send(.cycleScope(1)))
                case let .selectScope(index):
                    let scopes: [HistoryScope] = [.history] + state.folders.map { .folder($0.id) }
                    guard scopes.indices.contains(index) else {
                        return .run { _ in await workspace.haptic(.generic) }
                    }
                    return .merge(flash, .send(.setScope(scopes[index])))
                case .newFolder:
                    return .send(.newFolderTapped(thenAdd: nil))
                case .renameFolder:
                    return .send(.renameFolderTapped)
                case .deleteFolder:
                    return .send(.deleteFolderTapped)
                case let .setFilter(index):
                    guard KindFilter.allCases.indices.contains(index) else { return .none }
                    return .merge(flash, .send(.setKindFilter(KindFilter.allCases[index])))
                case .togglePause:
                    return .send(.toggleCapturePaused)
                case .openUpdate:
                    return .send(.openUpdate)
                case .saveToFolder:
                    guard let id = state.selectedID else { return flash }
                    return .merge(flash, .send(.chooseFolderTapped(id)))
                case .pasteAs:
                    guard let id = state.selectedID else { return .none }
                    return .send(.pasteAsTapped(id))
                case .secondaryCopy:
                    // ⇧⌘C is always "copy as text": the text form of whatever this is.
                    guard let item = state.selectedItem else { return flash }
                    switch item.kind {
                    case .color:
                        return .merge(flash, .send(.copyText(item.preview, toast: "Hex copied")))
                    case .file, .video:
                        return .merge(flash, .send(.copyPath(item.id)))
                    default:
                        let id = item.id
                        let toast = item.kind == .image ? "Image text copied" : "Plain text copied"
                        return .merge(flash, .run { send in
                            guard let text = try await clipboardStore.payload(id)?.text, !text.isEmpty else { return }
                            await send(.copyText(text, toast: toast))
                        })
                    }
                case .reveal:
                    if state.isPreviewOpen { return .send(.toggleReveal) }
                    guard let item = state.selectedItem else { return .none }
                    return .concatenate(.send(.previewItem(item.id)), item.isSensitive ? .send(.toggleReveal) : .none)
                case .open:
                    guard let item = state.selectedItem else { return flash }
                    if !item.isSensitive, item.kind == .text, item.webLinks.count >= 2 {
                        state.dialog = .openLinks(item.id)
                        state.isSearchFocused = false
                        return flash
                    }
                    // ⌘O only ever means Open: a file, a link, or a link or path found in text.
                    if let action = item.openSmartAction { return .merge(flash, .send(.performSmartAction(item.id, action))) }
                    return .merge(flash, .send(.openItem(item.id)))
                case let .joker(index):
                    guard let item = state.selectedItem, item.jokerActions.indices.contains(index) else {
                        return .merge(flash, .run { _ in await workspace.haptic(.generic) })
                    }
                    return .merge(flash, .send(.performSmartAction(item.id, item.jokerActions[index])))
                case .revealInFinder:
                    guard let item = state.selectedItem else { return flash }
                    // ⇧⌘R means Show in Finder for a copied path too, not just a copied file.
                    if let show = item.showInFinderAction {
                        return .merge(flash, .send(.performSmartAction(item.id, show)))
                    }
                    guard item.kind.isFileBacked || item.kind == .image else { return flash }
                    return .merge(flash, .send(.revealInFinder(item.id)))
                case .copyPath:
                    guard let item = state.selectedItem, item.kind.isFileBacked || item.kind == .image else { return flash }
                    return .merge(flash, .send(.copyPath(item.id)))
                case let .extendSelection(move):
                    return .merge(flash, .send(.extendSelection(move), animation: .smooth(duration: 0.2)))
                case .selectAll:
                    return .merge(flash, .send(.selectAll, animation: .smooth(duration: 0.2)))
                case .merge:
                    return .merge(flash, .send(.mergeMarked))
                case .split:
                    guard let id = state.selectedID else { return flash }
                    return .merge(flash, .send(.split(id)))
                }

            case .panelEvent(.didResignKey), .panelEvent(.clickedOutside):
                return state.isPresented ? .send(.dismiss(.lostFocus)) : .none

            case let .panelEvent(.key(command)):
                return .send(.keyCommand(command))

            case let .panelEvent(.modifiers(held)):
                state.modifierHint = held
                return .none

            case .paletteClosed:
                state.isPaletteOpen = false
                state.paletteQuery = ""
                state.paletteMode = .commands
                return .none

            case let .runOnItem(id, kind):
                guard state.items[id: id] != nil else { return .none }
                state.selectedID = id
                state.selectionAnimated = true
                return .send(.paletteRun(PaletteCommand(id: "menu", title: "", symbol: "", kind: kind)))

            case let .paletteRun(command):
                state.isPaletteOpen = false
                state.paletteQuery = ""
                state.paletteMode = .commands
                switch command.kind {
                case let .snippet(id):
                    return .send(.runSnippet(id))
                case .manageSnippets:
                    return .send(.delegate(.openSettings(.snippets)))
                case let .transform(transform):
                    guard let id = state.selectedID else { return .none }
                    return .send(.paste(id, PasteOptions(transform: transform)))
                case let .writing(tool):
                    guard let id = state.selectedID else { return .none }
                    return .send(.writingStarted(tool, id), animation: .smooth(duration: 0.25))
                case let .ignoreApp(app):
                    return .send(.ignoreApp(app))
                case let .key(key):
                    return .send(.keyCommand(key))
                case let .scope(scope):
                    return .send(.setScope(scope), animation: .smooth(duration: 0.25))
                case let .saveTo(folderID):
                    guard let id = state.selectedID else { return .none }
                    return .send(.moveItem(id, toFolder: folderID), animation: .smooth(duration: 0.25))
                case let .smart(action):
                    guard let id = state.selectedID else { return .none }
                    return .send(.performSmartAction(id, action))
                }

            // MARK: Snippets, editing, writing tools, ignored apps

            case let .pasteText(text):
                return .run { send in
                    // A fresh marker: what a snippet or rewrite produced isn't recorded.
                    await paste.write(ClipboardPayload(kind: .text, text: text), UUID(), true)
                    await workspace.haptic(.levelChange)
                    await send(.dismiss(.pasted))
                }

            case let .runSnippet(id):
                guard let snippet = state.snippets[id: id] else { return .none }
                let questions = SnippetTemplate.questions(in: snippet.body)
                guard let first = questions.first else { return .send(.finishSnippet(snippet, answers: [:])) }
                state.snippetFill = SnippetFill(snippet: snippet, questions: questions)
                state.dialogText = ""
                state.dialogTextPristine = false
                state.dialog = .fillSnippet(question: first, step: 0, count: questions.count)
                return .none

            case let .finishSnippet(snippet, answers):
                return .run { send in
                    let clipboard = await paste.currentText()
                    await send(.pasteText(SnippetTemplate.render(snippet.body, answers: answers, clipboard: clipboard)))
                }

            case let .editorOpened(id, text):
                guard state.isPresented, state.items[id: id] != nil else { return .none }
                state.closeOverlays()
                state.isSearchFocused = false
                state.editor = Editor(itemID: id, text: text)
                return .none

            case .editorSaveTapped:
                guard let editor = state.editor else { return .none }
                guard !editor.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return .run { _ in await workspace.haptic(.generic) }
                }
                state.editor = nil
                return .run { send in
                    guard let updated = try await clipboardStore.updateText(editor.itemID, editor.text) else { return }
                    await send(.itemUpdated(updated), animation: .smooth(duration: 0.25))
                    await send(.showToast("Saved", symbol: "checkmark.circle.fill"), animation: .bouncy)
                } catch: { error, send in
                    logger.error("Edit failed: \(error.localizedDescription)")
                    await send(.showToast("Couldn’t save the edit", symbol: "exclamationmark.triangle.fill"), animation: .bouncy)
                }

            case let .writingStarted(tool, id):
                guard let item = state.items[id: id], item.canUseWritingTools else { return .none }
                guard state.isPro || state.writingUses < ProLimits.writingUses else {
                    return .send(.delegate(.showPaywall(.writing)))
                }
                state.closeOverlays()
                state.isSearchFocused = false
                state.writing = Writing(tool: tool, itemID: id)
                if let problem = writingTools.availability().message {
                    state.writing?.phase = .failed(problem)
                    return .none
                }
                return .run { send in
                    guard let text = try await clipboardStore.payload(id)?.text else {
                        await send(.writingFailed("This item isn't there any more."))
                        return
                    }
                    guard text.count <= WritingToolsClient.maxCharacters else {
                        await send(.writingFailed("This text is too long for the on-device model. Try a shorter piece."))
                        return
                    }
                    for try await partial in writingTools.run(tool, text) { await send(.writingUpdated(partial)) }
                    await send(.writingFinished, animation: .smooth(duration: 0.2))
                } catch: { error, send in
                    logger.error("Writing tool failed: \(error.localizedDescription)")
                    await send(.writingFailed("The on-device model couldn't work with this text."))
                }
                .cancellable(id: CancelID.writing, cancelInFlight: true)

            case let .writingUpdated(text):
                state.writing?.text = text
                return .none

            case .writingFinished:
                guard var writing = state.writing else { return .none }
                writing.text = writing.text.trimmingCharacters(in: .whitespacesAndNewlines)
                writing.phase = writing.text.isEmpty ? .failed("The on-device model had nothing to say about this text.") : .done
                state.writing = writing
                if writing.phase == .done, !state.isPro { state.$writingUses.withLock { $0 += 1 } }
                return .none

            case let .writingFailed(message):
                state.writing?.phase = .failed(message)
                return .none

            case .writingClosed:
                state.writing = nil
                return .cancel(id: CancelID.writing)

            case let .synced(inserted):
                // Pictures and titles of the newest few; the rest catch up when used.
                let bare = inserted.filter { ($0.kind == .url && $0.linkTitle == nil) || ($0.kind == .image && $0.preview.isEmpty) }
                    .sorted { $0.timestamp > $1.timestamp }.prefix(12)
                return .merge([.send(.reload), .send(.reloadFolders)] + bare.map(enrichment(for:)))

            case let .ignoreApp(app):
                guard let bundleID = app.bundleID else { return .none }
                state.$ignoredApps.withLock { _ = $0.updateOrAppend(IgnoredApp(bundleID: bundleID, name: app.name)) }
                return animated(.showToast("Copies from \(app.name) are ignored now", symbol: "nosign"), .bouncy)

            // MARK: Multi-selection, merge & split

            case let .toggleMark(id):
                guard state.items[id: id] != nil else { return .none }
                // The first ⌘-click keeps the card under the ring too, like Finder.
                if state.markedIDs.isEmpty, let current = state.selectedID, current != id {
                    state.markedIDs.insert(current)
                }
                if state.markedIDs.remove(id) == nil { state.markedIDs.insert(id) }
                state.markAnchor = id
                state.selectedID = id
                state.selectionAnimated = true
                return .run { _ in await workspace.haptic(.alignment) }

            case let .extendMark(to: id):
                guard let target = state.items.index(id: id) else { return .none }
                let anchorID = state.markAnchor ?? state.selectedID ?? id
                let anchor = state.items.index(id: anchorID) ?? target
                let range = min(anchor, target)...max(anchor, target)
                state.markedIDs.formUnion(range.map { state.items[$0].id })
                state.markAnchor = anchorID
                state.selectedID = id
                state.selectionAnimated = true
                return .run { _ in await workspace.haptic(.alignment) }

            case let .extendSelection(move):
                guard let current = state.selectedIndex else { return .none }
                let target = current + (move == .next ? 1 : -1)
                guard state.items.indices.contains(target) else {
                    return .run { _ in await workspace.haptic(.generic) }
                }
                let currentID = state.items[current].id
                let targetID = state.items[target].id
                if state.markedIDs.contains(targetID) {
                    // Heading back over the selection shrinks it.
                    state.markedIDs.remove(currentID)
                } else {
                    state.markedIDs.insert(currentID)
                    state.markedIDs.insert(targetID)
                }
                state.markAnchor = state.markAnchor ?? currentID
                state.selectedID = targetID
                state.scrollTarget = targetID
                state.selectionAnimated = true
                if state.isPreviewOpen {
                    state.previewID = targetID
                    state.previewRevealed = false
                    state.previewFailed = false
                    state.previewZoomed = false
                    return loadPreview(targetID)
                }
                return .none

            case .selectAll:
                guard !state.items.isEmpty else { return .none }
                state.markedIDs = Set(state.items.ids)
                state.markAnchor = state.selectedID
                return .none

            case .clearMarks:
                state.clearMarks()
                return .none

            case .mergeMarked:
                let marked = state.markedItems
                guard marked.count > 1 else {
                    return .merge(
                        .run { _ in await workspace.haptic(.generic) },
                        animated(.showToast("Select items to merge with ⌘-click", symbol: "square.stack"), .bouncy)
                    )
                }
                // Merging copies every piece (and its image files), so a big
                // selection, usually from ⌘A, asks first.
                let pieces = marked.flatMap { $0.isGroup ? $0.members : [$0] }
                let imageBytes = pieces.filter { $0.kind == .image }.reduce(Int64(0)) { $0 + $1.byteCount }
                if pieces.count > HistoryFeature.mergeWarningPieces || imageBytes > HistoryFeature.mergeWarningBytes {
                    state.dialog = .confirmMerge(items: marked.count, pieces: pieces.count, imageBytes: imageBytes)
                    state.isSearchFocused = false
                    return .none
                }
                return .send(.performMerge)

            case .performMerge:
                let ids = state.markedItems.map(\.id)
                guard ids.count > 1 else { return .none }
                let folderID = state.activeScope.folderID
                return .run { send in
                    let result = try await clipboardStore.merge(ids, folderID)
                    await send(.merged(result, sources: ids), animation: .smooth(duration: 0.28))
                } catch: { error, _ in
                    logger.error("Merge failed: \(error.localizedDescription)")
                }

            case let .merged(result, sources):
                let id: UUID
                let message: String
                switch result {
                case let .inserted(item):
                    id = item.id
                    // Repeats among the picks are dropped quietly; only a merge that
                    // makes nothing new says so (below).
                    message = "Merged \(item.members.count) items into a group"
                case let .touched(existing) where sources.contains(existing):
                    // Everything picked is already inside that group: nothing new to make.
                    state.clearMarks()
                    state.selectedID = existing
                    state.scrollTarget = nil
                    state.pendingFocusID = existing
                    return .merge(
                        .send(.reload),
                        .run { _ in await workspace.haptic(.generic) },
                        animated(.showToast("Already in that group", symbol: "square.stack"), .bouncy)
                    )
                case let .touched(existing):
                    // The same group is already saved: it moves to the front instead.
                    id = existing
                    message = "Already merged, moved that group to the front"
                case .ignored:
                    return .merge(
                        .run { _ in await workspace.haptic(.generic) },
                        animated(.showToast("These are all the same item", symbol: "square.stack"), .bouncy)
                    )
                }
                state.clearMarks()
                // The new group isn't in the list until the reload lands; focus it then.
                state.scrollTarget = nil
                state.pendingFocusID = id
                state.recentID = id
                // Members are copies that already carry their thumbnails, link
                // titles and recognised text, so there is nothing to enrich.
                return .merge(
                    .send(.reload),
                    .send(.reloadFolders),
                    .run { _ in await workspace.haptic(.levelChange) },
                    animated(.showToast(message, symbol: "square.stack.fill"), .bouncy),
                    .run { send in
                        try await clock.sleep(for: .milliseconds(1600))
                        await send(.recentExpired(id), animation: .smooth)
                    }
                    .cancellable(id: CancelID.recent, cancelInFlight: true)
                )

            case let .split(id):
                guard let item = state.items[id: id], item.isGroup else {
                    return .merge(
                        .run { _ in await workspace.haptic(.generic) },
                        animated(.showToast("Only groups can be split", symbol: "square.stack"), .bouncy)
                    )
                }
                return .run { send in
                    let results = try await clipboardStore.split(id)
                    await send(.splitFinished(results), animation: .smooth(duration: 0.28))
                } catch: { error, _ in
                    logger.error("Split failed: \(error.localizedDescription)")
                }

            case let .splitFinished(results):
                let ids: [UUID] = results.compactMap {
                    switch $0 {
                    case let .inserted(item): item.id
                    case let .touched(id): id
                    case .ignored: nil
                    }
                }
                guard !ids.isEmpty else { return .none }
                // Pieces already in History are moved to the front, not saved twice.
                let existing = results.filter { if case .touched = $0 { true } else { false } }.count
                let message = switch existing {
                case ids.count: "All \(ids.count) items were already in History"
                default: "Split into \(ids.count) items"
                }
                // The pieces come back selected, ready to paste, merge again or delete.
                state.markedIDs = Set(ids)
                state.markAnchor = ids.last
                state.scrollTarget = nil
                state.pendingFocusID = ids.last
                return .merge(
                    .send(.reload),
                    .send(.reloadFolders),
                    .run { _ in await workspace.haptic(.levelChange) },
                    animated(.showToast(message, symbol: "square.stack.3d.down.right"), .bouncy)
                )

            case let .pasteMarked(plainText, dismiss):
                let ids = state.markedItems.map(\.id)
                guard ids.count > 1 else { return .none }
                if dismiss { state.flashID = state.selectedID }
                return .run { send in
                    var members: [ClipboardPayload] = []
                    for id in ids {
                        guard let payload = try await clipboardStore.payload(id) else { continue }
                        members += payload.kind == .group ? payload.members : [payload]
                    }
                    let texts = members.compactMap(\.textForm)
                    let payload = ClipboardPayload(kind: .group, text: texts.isEmpty ? nil : texts.joined(separator: "\n"), members: members)
                    // A fresh marker matches no row, so the monitor ignores this
                    // write instead of recording it: pasting together saves nothing.
                    await paste.write(payload, UUID(), plainText)
                    if dismiss {
                        await workspace.haptic(.levelChange)
                        try await clock.sleep(for: .milliseconds(150))
                        await send(.dismiss(.pasted))
                    } else {
                        await workspace.haptic(.generic)
                        await send(.showToast("Copied \(ids.count) items together", symbol: "checkmark.circle.fill"), animation: .bouncy)
                    }
                } catch: { error, _ in
                    logger.error("Paste together failed: \(error.localizedDescription)")
                }

            case .deleteMarked:
                let ids = state.items.filter { state.markedIDs.contains($0.id) }.map(\.id)
                guard !ids.isEmpty else { return .none }
                let closesPreview = state.previewID.map { ids.contains($0) } ?? false
                for id in ids { state.remove(id) }
                state.clearMarks()
                state.selectionAnimated = true
                var effects: [Effect<Action>] = [
                    .run { send in
                        try await clipboardStore.delete(ids)
                        await send(.reloadFolders)
                    } catch: { error, _ in
                        logger.error("Delete failed: \(error.localizedDescription)")
                    },
                    animated(.showToast("Deleted \(ids.count) items", symbol: "trash"), .bouncy),
                ]
                if closesPreview { effects.append(.send(.closePreview)) }
                return .merge(effects)

            // MARK: Retention

            case .pruneTick:
                let policy = state.retention
                return .run { send in
                    let removed = try await clipboardStore.prune(policy)
                    if !removed.isEmpty { await send(.pruned(removed), animation: .smooth(duration: 0.25)) }
                } catch: { error, _ in
                    logger.error("Prune failed: \(error.localizedDescription)")
                }

            case let .pruned(ids):
                let doomed = Set(ids)
                let selectedIndex = state.selectedIndex
                state.items.removeAll { doomed.contains($0.id) }
                state.markedIDs.subtract(doomed)
                if let selectedID = state.selectedID, doomed.contains(selectedID) {
                    state.selectNeighbor(after: selectedIndex ?? 0)
                    state.selectionAnimated = false
                }
                if let previewID = state.previewID, doomed.contains(previewID) { return .send(.closePreview) }
                return .none

            case .settingsChanged:
                state.applyRetention()
                return .merge(.send(.pruneTick), .send(.reload))

            case .clearAllTapped:
                return .run { send in
                    let confirmed = await workspace.confirm(
                        "Clear clipboard history?",
                        "Every item — including pinned items and folders — will be removed. This can't be undone.",
                        "Clear Everything"
                    )
                    guard confirmed else { return }
                    try await clipboardStore.deleteAll()
                    await send(.cleared, animation: .smooth)
                } catch: { error, _ in
                    logger.error("Clear failed: \(error.localizedDescription)")
                }

            case .cleared:
                state.items.removeAll()
                state.clearMarks()
                state.folders.removeAll()
                state.activeScope = .history
                state.selectedID = nil
                return closePreviewEffect(&state)

            // MARK: Transient UI state

            case let .showToast(text, symbol):
                let toast = Toast(text: text, symbol: symbol)
                state.toast = toast
                return .run { send in
                    try await clock.sleep(for: .milliseconds(1600))
                    await send(.toastExpired(toast.id), animation: .smooth)
                }
                .cancellable(id: CancelID.toast, cancelInFlight: true)

            case let .toastExpired(id):
                if state.toast?.id == id { state.toast = nil }
                return .none

            case let .recentExpired(id):
                if state.recentID == id { state.recentID = nil }
                return .none

            case .hintFlashExpired:
                state.flashHintKey = nil
                return .none

            case .delegate:
                return .none
            }
        }
    }

    // MARK: - Effect helpers

    private func animated(_ action: Action, _ animation: Animation) -> Effect<Action> {
        .run { send in await send(action, animation: animation) }
    }

    private func debouncedReload() -> Effect<Action> {
        .run { send in
            try await clock.sleep(for: .milliseconds(120))
            await send(.reload)
        }
        .cancellable(id: CancelID.search, cancelInFlight: true)
    }

    private func loadPreview(_ id: UUID) -> Effect<Action> {
        .run { send in
            let payload = try await clipboardStore.payload(id)
            await send(.previewLoaded(id, payload), animation: .smooth(duration: 0.2))
        } catch: { error, send in
            logger.error("Preview load failed: \(error.localizedDescription)")
            await send(.previewLoaded(id, nil))
        }
        .cancellable(id: CancelID.preview, cancelInFlight: true)
    }

    /// Fades the sheet out first, then shrinks the window — never both at once.
    private func closePreviewEffect(_ state: inout State) -> Effect<Action> {
        guard state.isPreviewOpen else { return .none }
        state.previewID = nil
        state.previewPayload = nil
        state.previewPayloadID = nil
        state.previewFailed = false
        state.previewZoomed = false
        state.previewRevealed = false
        return .merge(
            .cancel(id: CancelID.preview),
            .run { _ in
                try await clock.sleep(for: .milliseconds(170))
                await panel.resize(PanelMetrics.height)
            }
            .cancellable(id: CancelID.previewResize, cancelInFlight: true)
        )
    }

    /// Post-insert enrichment that never blocks capture: Quick Look thumbnails,
    /// link previews and on-device OCR, each surfacing as an `itemUpdated`.
    private func enrichment(for item: ClipboardItem) -> Effect<Action> {
        @Shared(.fetchLinkTitles) var fetchLinkTitles
        @Shared(.recognizeImageText) var recognizeImageText
        switch item.kind {
        case .group:
            return .merge(item.members.map(enrichment(for:)))
        case .file, .video:
            return .run { send in
                if let updated = try await clipboardStore.generateFileThumbnail(item.id) {
                    await send(.itemUpdated(updated), animation: .smooth)
                }
            } catch: { error, _ in
                logger.debug("Thumbnail generation failed: \(error.localizedDescription)")
            }
        case .url:
            guard fetchLinkTitles, let url = URL(string: item.preview) else { return .none }
            return .run { send in
                guard let metadata = await linkMetadata.fetch(url), !metadata.isEmpty,
                      let updated = try await clipboardStore.setLinkMetadata(metadata, item.id)
                else { return }
                await send(.itemUpdated(updated), animation: .smooth)
            } catch: { error, _ in
                logger.debug("Link metadata failed: \(error.localizedDescription)")
            }
        case .image:
            guard recognizeImageText, let path = item.imagePath else { return .none }
            let url = clipboardStore.imageURL(path)
            return .run { send in
                guard let text = await textRecognition.recognize(url),
                      let updated = try await clipboardStore.setRecognizedText(text, item.id)
                else { return }
                await send(.itemUpdated(updated), animation: .smooth)
            } catch: { error, _ in
                logger.debug("Text recognition failed: \(error.localizedDescription)")
            }
        default:
            return .none
        }
    }

    private func hintFlashEffect(for command: KeyCommand, state: inout State) -> Effect<Action> {
        let key: String? = switch command {
        case let .confirm(plainText): plainText ? "⇧↩" : "↩"
        case .togglePreview: "space"
        case .copyOnly: "⌘C"
        case .togglePin: "⌘P"
        case .deleteSelected: "⌫"
        case .focusSearch, .typeToSearch: "⌘F"
        case .escape: "esc"
        case .saveToFolder: "⌘S"
        case .commandPalette: "⌘K"
        case .toggleSensitive: "⌘L"
        case .open: "⌘O"
        case let .joker(index): SmartAction.jokerKeys[min(index, SmartAction.jokerKeys.count - 1)]
        case .revealInFinder: "⇧⌘R"
        case .copyPath: "⌥⌘C"
        case .secondaryCopy: "⇧⌘C"
        case .previousScope, .nextScope, .selectScope: KeyboardLayout.scopeKeysLabel
        case .setFilter: "⌥1–6"
        case .merge: "⌘M"
        case .split: "⇧⌘M"
        case .selectAll: "⌘A"
        case .queue: "⌘J"
        case .snippets: "⌘B"
        case .writingTools: "⌘I"
        case .edit: "⇧⌘E"
        default: nil
        }
        guard let key else { return .none }
        state.flashHintKey = key
        return .run { send in
            try await clock.sleep(for: .milliseconds(280))
            await send(.hintFlashExpired, animation: .smooth)
        }
        .cancellable(id: CancelID.hintFlash, cancelInFlight: true)
    }
}
