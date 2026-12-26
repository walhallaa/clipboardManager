//
//  ItemCardView.swift
//  clipboardManager
//
//  A card is glass plus content plus an AppKit interaction overlay. Hover and
//  press feedback are purely visual (tint/dim) — nothing changes geometry, so the
//  overlay's tracking area never churns and hover can't flicker.
//

import ComposableArchitecture
import SwiftUI

struct ItemCardView: View {
    struct Actions {
        var tap: @MainActor () -> Void
        var pastePlain: @MainActor () -> Void
        var pasteTransformed: @MainActor (TextTransform) -> Void
        var copyOnly: @MainActor () -> Void
        var copyColor: @MainActor (ColorFormat) -> Void
        var delete: @MainActor () -> Void
        var togglePin: @MainActor () -> Void
        var toggleSensitive: @MainActor () -> Void
        var smartAction: @MainActor (SmartAction) -> Void
        var reveal: @MainActor () -> Void
        var copyPath: @MainActor () -> Void
        var open: @MainActor () -> Void
        var preview: @MainActor () -> Void
        var moveToFolder: @MainActor (UUID?) -> Void
        var newFolder: @MainActor () -> Void
        var openPrivacySettings: @MainActor () -> Void
        /// ⌘-click: add to or take out of the multi-selection.
        var toggleMark: @MainActor () -> Void = {}
        /// ⇧-click: select the range up to this card.
        var extendMark: @MainActor () -> Void = {}
        var mergeMarked: @MainActor () -> Void = {}
        var pasteMarked: @MainActor () -> Void = {}
        var deleteMarked: @MainActor () -> Void = {}
        var split: @MainActor () -> Void = {}
        /// Runs a palette command on this card.
        var run: @MainActor (PaletteCommand.Kind) -> Void = { _ in }
        var payload: @Sendable () async -> ClipboardPayload?
        var thumbnailURL: URL?
        var iconURL: URL?
        var thumbnailResolver: (String) -> URL? = { _ in nil }
    }

    let item: ClipboardItem
    let index: Int
    let isSelected: Bool
    /// Part of the multi-selection.
    var isMarked = false
    /// How many cards are in the multi-selection right now.
    var markedCount = 0
    let isFlashing: Bool
    let isRecent: Bool
    let showShortcutHint: Bool
    let highlight: String
    let dragMode: DragMode
    let reduceMotion: Bool
    let staggered: Bool
    let interactionEnabled: Bool
    let sensitiveLifetime: TimeInterval?
    let folders: [ClipboardFolder]
    /// The folder this item lives in, when it shows up outside it (search results in History).
    var folderBadge: ClipboardFolder? = nil
    let actions: Actions

    @Environment(\.marketingRender) private var marketingRender
    @State private var isHovered = false
    @State private var isPressed = false
    @State private var hasAppeared = false
    @Environment(\.resolvedAppearance) private var appearance

    private var cornerRadius: CGFloat { PanelMetrics.cardCornerRadius }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: cornerRadius) }

    private var glassTint: Color? {
        // The moving ring carries selection; a heavy tint under it only washed it out.
        if isSelected || isMarked { return .accentColor.opacity(0.16) }
        if item.isSensitive { return .red.opacity(isHovered ? 0.22 : 0.16) }
        return isHovered ? .white.opacity(0.12) : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            ItemPreviewView(item: item, thumbnailURL: actions.thumbnailURL, iconURL: actions.iconURL, thumbnailResolver: actions.thumbnailResolver, highlight: highlight, sensitiveLifetime: sensitiveLifetime)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            footer
        }
        .padding(PanelMetrics.cardPadding)
        .frame(width: PanelMetrics.cardWidth, height: PanelMetrics.cardHeight)
        // Not `interactive`: the overlay already drives hover and press, and the
        // system's flex effect on every card was ~8% of main-thread time.
        .panelGlass(tint: glassTint, in: shape)
        // Selection is otherwise carried by an accent tint alone, which is
        // invisible to anyone who can't separate it from the card behind it.
        .overlay {
            if isSelected, appearance.borderSelection {
                shape.strokeBorder(Color.primary, lineWidth: 3)
            }
        }
        .overlay { markOverlay }
        .overlay { shape.fill(.black.opacity(isPressed ? 0.08 : 0)).allowsHitTesting(false) }
        .overlay { recentGlow }
        .overlay { flashOverlay }
        .overlay {
            // ImageRenderer draws NSViewRepresentables as placeholders; skip it offline.
            if !marketingRender {
            CardInteractionOverlay(
                item: item,
                dragMode: dragMode,
                controlsVisible: isHovered,
                isEnabled: interactionEnabled,
                payloadProvider: actions.payload,
                dragPreview: { [item, thumbnailURL = actions.thumbnailURL] in
                    DragPreviewRenderer.image(for: item, thumbnailURL: thumbnailURL)
                },
                onTap: actions.tap,
                onModifiedTap: { modifier in
                    switch modifier {
                    case .toggle: actions.toggleMark()
                    case .extend: actions.extendMark()
                    }
                },
                onControl: handleControl,
                onHover: { isHovered = $0 },
                onPress: { isPressed = $0 },
                contextMenu: contextMenuEntries,
                folderMenu: folderMenuEntries
            )
            }
        }
        .overlay(alignment: .topTrailing) { hoverControls }
        .opacity(hasAppeared || marketingRender ? 1 : 0)
        .offset(y: hasAppeared || marketingRender || reduceMotion ? 0 : 18)
        .animation(.easeOut(duration: 0.12), value: isPressed)
        .animation(.easeOut(duration: 0.18), value: isHovered)
        .animation(.easeOut(duration: 0.35), value: isRecent)
        .animation(.spring(duration: 0.25, bounce: 0.3), value: isMarked)
        .anchorPreference(key: CardAnchorKey.self, value: .bounds) { [item.id: $0] }
        .onAppear {
            if reduceMotion || !staggered {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { hasAppeared = true }
            } else {
                let delay = index < 8 ? Double(index) * 0.035 : 0
                withAnimation(.spring(duration: 0.4, bounce: 0.12).delay(delay)) { hasAppeared = true }
            }
        }
        // One element per card, spoken as a sentence. `.ignore` rather than
        // `.combine` so VoiceOver reads the written description instead of
        // stitching together the header, badge, byte count and shortcut hint.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(folderBadge.map { "\(item.accessibilityLabel), in folder \($0.name)" } ?? item.accessibilityLabel)
        .accessibilityHint(item.accessibilityHint)
        .accessibilityAddTraits(isSelected || isMarked ? [.isButton, .isSelected] : .isButton)
        .accessibilityActions { accessibilityActions }
    }

    /// Every panel shortcut, reachable from the VoiceOver rotor. The keyboard
    /// chords stay, but they are hard to reach for anyone driving the Mac by
    /// voice or with a switch, and ⌘⌫ is not a gesture at all.
    @ViewBuilder
    private var accessibilityActions: some View {
        if isMarked, markedCount > 1 {
            Button("Paste \(markedCount) selected items together") { actions.pasteMarked() }
            Button("Merge \(markedCount) selected items into a group") { actions.mergeMarked() }
            Button("Delete \(markedCount) selected items") { actions.deleteMarked() }
        }
        Button(isMarked ? "Deselect" : "Select for merging") { actions.toggleMark() }
        if item.isGroup {
            Button("Split into \(item.members.count) items") { actions.split() }
        }
        Button("Paste") { actions.tap() }
        Button("Copy without pasting") { actions.copyOnly() }
        Button("Quick Look") { actions.preview() }
        Button(item.isPinned ? "Unpin" : "Pin") { actions.togglePin() }
        if item.kind == .text {
            Button(item.isSensitive ? "Not sensitive" : "Mark as sensitive") { actions.toggleSensitive() }
        }
        ForEach(item.smartActions) { action in
            Button(action.title) { actions.smartAction(action) }
        }
        Button("Paste as plain text") { actions.pastePlain() }
        if item.kind.isFileBacked {
            Button("Open") { actions.open() }
            Button("Show in Finder") { actions.reveal() }
            Button("Copy file path") { actions.copyPath() }
        }
        ForEach(folders) { folder in
            Button("Save to \(folder.name)") { actions.moveToFolder(folder.id) }
        }
        Button("New folder…") { actions.newFolder() }
        Button("Delete") { actions.delete() }
    }

    private func handleControl(_ control: CardControl) {
        switch control {
        case .preview: actions.preview()
        case .pin: actions.togglePin()
        case .delete: actions.delete()
        case .folder: break // handled by the overlay's popup menu
        }
    }

    // MARK: - Pieces

    /// The multi-selection: an accent outline, and the type badge turns into a
    /// check mark (same 20pt spot, so nothing moves).
    @ViewBuilder
    private var markOverlay: some View {
        if isMarked {
            ZStack(alignment: .topLeading) {
                shape.strokeBorder(Color.accentColor, lineWidth: 2)
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .heavy))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(Color.accentColor, in: .rect(cornerRadius: 6))
                    .padding(PanelMetrics.cardPadding)
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
            }
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    private var header: some View {
        HStack(spacing: 7) {
            // The type: a small tinted icon tile and caption, like an app's icon and
            // name on a notification.
            TypeBadge(style: item.style)
            Text(item.style.title.uppercased())
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(headerTint)
                .lineLimit(1)
            if item.isPinned {
                Image(systemName: "pin.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .transition(.opacity)
            }
            Spacer(minLength: 4)
            if showShortcutHint {
                // Lit on the selected card: that's the digit that pastes it.
                KeyCap(key: "⌘\(index + 1)", highlighted: isSelected)
                    .opacity(isHovered ? 0 : 1)
            }
        }
        .frame(height: 20)
        .animation(.easeOut(duration: 0.18), value: item.isPinned)
    }

    private var headerTint: Color { item.style.tint }

    private var footer: some View {
        HStack(spacing: 6) {
            AppIconView(source: item.source)
                .frame(width: 16, height: 16)
            Text(verbatim: "\(item.source.name) · \(item.timestamp.shortAge)")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if let folderBadge {
                Label(folderBadge.name, systemImage: folderBadge.symbol)
                    .font(.caption2.weight(.semibold))
                    .labelStyle(.titleAndIcon)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.tint.opacity(0.16), in: .capsule)
                    .layoutPriority(1)
            } else if let metaLabel {
                Text(metaLabel)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    /// Only when it says something: a count is noise on a one-liner.
    private var metaLabel: String? {
        switch item.kind {
        case .text:
            if item.isSensitive || item.primarySmartAction != nil { return nil }
            return item.byteCount > 80 ? Formatting.characterCount(Int(item.byteCount)) : nil
        case .url: return nil
        case .color: return nil
        case .image: return item.pixelSize?.label ?? Formatting.bytes(item.byteCount)
        case .file, .video:
            // Where it lives is what tells two "Report.pdf"s apart.
            guard item.isFileAvailable else { return "Missing" }
            let folder = item.parentFolderPath.map { ($0 as NSString).lastPathComponent }
            return [folder, Formatting.bytes(item.byteCount)].compactMap { $0 }.joined(separator: " · ")
        case .group:
            // Sizes only mean something for pictures and files.
            let weighty = item.members.contains { $0.kind == .image || $0.kind.isFileBacked }
            return weighty && item.byteCount > 0 ? Formatting.bytes(item.byteCount) : nil
        }
    }

    @ViewBuilder
    private var recentGlow: some View {
        if isRecent {
            shape
                .strokeBorder(Color.accentColor.opacity(0.9), lineWidth: 3)
                .blur(radius: 6)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }

    @ViewBuilder
    private var flashOverlay: some View {
        if isFlashing {
            ZStack {
                shape.fill(Color.accentColor.opacity(0.28))
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(.white, Color.accentColor)
            }
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    /// Drawn by SwiftUI, hit-tested by the AppKit overlay (see `CardControl`).
    @ViewBuilder
    private var hoverControls: some View {
        if isHovered && interactionEnabled {
            HStack(spacing: CardControl.spacing) {
                controlLabel("eye", tint: .primary)
                controlLabel("folder.badge.plus", tint: .primary)
                controlLabel(item.isPinned ? "pin.slash.fill" : "pin.fill", tint: .primary)
                controlLabel("trash.fill", tint: .red)
            }
            .padding(CardControl.padding)
            .transition(.opacity)
            .allowsHitTesting(false)
        }
    }

    /// Solid (not glass) so it stays legible on top of the glass card.
    private func controlLabel(_ symbol: String, tint: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(tint)
            .frame(width: CardControl.size, height: CardControl.size)
            .background(Circle().fill(.background).shadow(color: .black.opacity(0.28), radius: 3, y: 1))
            .overlay(Circle().strokeBorder(.primary.opacity(0.12), lineWidth: 1))
    }

    // MARK: - Menus

    private func folderMenuEntries() -> [ContextMenuEntry] {
        var entries: [ContextMenuEntry] = folders.map { folder in
            .item(title: folder.name + (folder.id == item.folderID ? "  ✓" : ""), symbol: folder.symbol) { actions.moveToFolder(folder.id) }
        }
        if !entries.isEmpty { entries.append(.separator) }
        if item.folderID != nil {
            entries.append(.item(title: "Move to History", symbol: "clock.arrow.circlepath") { actions.moveToFolder(nil) })
        }
        entries.append(.item(title: "New Folder…", symbol: "folder.badge.plus", action: actions.newFolder))
        return entries
    }

    private func contextMenuEntries() -> [ContextMenuEntry] {
        var entries: [ContextMenuEntry] = []
        if isMarked, markedCount > 1 {
            // Right-clicking into a multi-selection acts on all of it first.
            entries += [
                .item(title: "Paste \(markedCount) Items Together\t↩", symbol: "arrow.down.doc.fill", action: actions.pasteMarked),
                .item(title: "Merge \(markedCount) Items into a Group\t⌘M", symbol: "square.stack.fill", action: actions.mergeMarked),
                .item(title: "Delete \(markedCount) Items\t⌫", symbol: "trash", isDestructive: true, action: actions.deleteMarked),
                .separator,
            ]
        }
        entries.append(.item(title: "Paste\t↩", symbol: "arrow.down.doc", action: actions.tap))
        if item.kind == .text || item.kind == .url {
            entries.append(.submenu(
                title: "Paste As\t⌘T",
                symbol: "text.badge.checkmark",
                entries: [.item(title: "Plain Text\t⇧↩", symbol: "textformat", action: actions.pastePlain), .separator]
                    + TextTransform.basic.map { transform in
                        .item(title: transform.title, symbol: transform.symbol) { actions.pasteTransformed(transform) }
                    }
                    + [.separator, .submenu(title: "More", symbol: "ellipsis.circle", entries: TextTransform.pro.map { transform in
                        .item(title: transform.title, symbol: transform.symbol) { actions.pasteTransformed(transform) }
                    })]
            ))
        }
        if item.canUseWritingTools {
            entries.append(.submenu(title: "Writing Tools\t⌘I", symbol: "wand.and.sparkles", entries: WritingTool.allCases.map { tool in
                .item(title: tool.title, symbol: tool.symbol) { actions.run(.writing(tool)) }
            }))
        }
        entries.append(.item(title: "Copy Without Pasting\t⌘C", symbol: "doc.on.doc", action: actions.copyOnly))
        entries.append(.item(title: "Add to Paste Queue\t⌘J", symbol: "list.number") { actions.run(.key(.queue)) })
        if item.kind == .color {
            entries.append(.submenu(
                title: "Copy As",
                symbol: "paintpalette",
                entries: ColorFormat.allCases.map { format in
                    .item(title: format.title, symbol: "swatchpalette") { actions.copyColor(format) }
                }
            ))
        }
        entries.append(.item(title: item.isSensitive ? "Quick Look (masked)\tspace" : "Quick Look\tspace", symbol: "eye", action: actions.preview))
        entries.append(.item(title: item.isPinned ? "Unpin\t⌘P" : "Pin\t⌘P", symbol: item.isPinned ? "pin.slash" : "pin", action: actions.togglePin))
        entries.append(.item(
            title: isMarked ? "Deselect\t⌘-click" : "Select to Merge\t⌘-click",
            symbol: isMarked ? "checkmark.circle.fill" : "checkmark.circle",
            action: actions.toggleMark
        ))
        if item.isGroup {
            entries.append(.item(title: "Split into \(item.members.count) Items\t⇧⌘M", symbol: "square.stack.3d.down.right", action: actions.split))
        }
        if !item.smartActions.isEmpty {
            entries.append(.separator)
            for action in item.smartActions {
                entries.append(.item(
                    title: item.key(for: action).map { "\(action.title)\t\($0)" } ?? action.title,
                    symbol: action.symbol,
                    action: { actions.smartAction(action) }
                ))
            }
            entries.append(.separator)
        }
        if !item.isSensitive, [.text, .url, .color].contains(item.kind) {
            entries.append(.item(title: "Edit Text…\t⇧⌘E", symbol: "pencil.line") { actions.run(.key(.edit)) })
        }
        if !item.isSensitive, item.kind == .text || item.kind == .url {
            entries.append(.item(title: "Save as Snippet…\t⇧⌘B", symbol: "text.badge.plus") { actions.run(.key(.saveSnippet)) })
        }
        if item.kind == .text {
            entries.append(.item(
                title: item.isSensitive ? "Not Sensitive\t⌘L" : "Mark as Sensitive\t⌘L",
                symbol: item.isSensitive ? "lock.open" : "lock",
                action: actions.toggleSensitive
            ))
        }
        entries.append(.submenu(title: item.folderID == nil ? "Add to Folder\t⌘S" : "Move to Folder\t⌘S", symbol: "folder", entries: folderMenuEntries()))
        entries.append(.separator)
        switch item.kind {
        case .group:
            if item.members.contains(where: { $0.kind != .text && $0.kind != .color }) {
                entries.append(.item(title: "Open All\t⌘O", symbol: "arrow.up.forward.app", action: actions.open))
                entries.append(.separator)
            }
        case .file, .video, .image:
            entries.append(.item(title: "Show in Finder\t⇧⌘R", symbol: "folder", action: actions.reveal))
            entries.append(.item(title: "Open\t⌘O", symbol: "arrow.up.forward.app", action: actions.open))
            entries.append(.item(title: "Copy Path\t⌥⌘C", symbol: "link", action: actions.copyPath))
            entries.append(.separator)
        case .url:
            entries.append(.item(title: "Open Link\t⌘O", symbol: "safari", action: actions.open))
            entries.append(.separator)
        default:
            break
        }
        if item.isSensitive {
            entries.append(.item(title: "Sensitive Content Settings…", symbol: "lock.shield", action: actions.openPrivacySettings))
            entries.append(.separator)
        }
        if item.source.bundleID != nil {
            entries.append(.item(title: "Ignore Copies from \(item.source.name)", symbol: "nosign") { actions.run(.ignoreApp(item.source)) })
        }
        entries.append(.item(title: "Delete\t⌫", symbol: "trash", isDestructive: true, action: actions.delete))
        return entries
    }
}
