//
//  PanelController.swift
//  clipboardManager
//
//  A non-activating floating panel: it can become key (so search and keyboard
//  navigation work) without activating the app, which means the app the user
//  was working in keeps focus and receives the simulated ⌘V directly.
//

import AppKit
import SwiftUI
import Synchronization

@MainActor
final class PanelController: NSObject, NSWindowDelegate {
    private let panel: FloatingPanel
    private var localKeyMonitor: Any?
    private var globalMouseMonitor: Any?
    private var heldModifiers = HeldModifiers.none
    private let subscribers = Mutex<[UUID: AsyncStream<PanelEvent>.Continuation]>([:])

    override init() {
        panel = FloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: PanelMetrics.height),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()
        panel.delegate = self
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.acceptsMouseMovedEvents = true
        panel.animationBehavior = .none
        panel.becomesKeyOnlyIfNeeded = false
    }

    func install(_ view: some View) {
        let hosting = NSHostingView(rootView: AnyView(view))
        hosting.sizingOptions = []
        hosting.frame = panel.contentRect(forFrameRect: panel.frame)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
    }

    // MARK: - Presentation

    func show() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }
        let visible = screen.visibleFrame
        PanelMetrics.fit(screenHeight: visible.height)
        let width = min(visible.width - 2 * PanelMetrics.horizontalScreenInset, PanelMetrics.maxWidth)
        let frame = NSRect(
            x: (visible.midX - width / 2).rounded(),
            y: (visible.minY + PanelMetrics.bottomScreenInset).rounded(),
            width: width,
            height: PanelMetrics.height
        )
        panel.setFrame(frame, display: false)
        panel.orderFrontRegardless()
        panel.makeKeyAndOrderFront(nil)
        if let contentView = panel.contentView { panel.makeFirstResponder(contentView) }
        installMonitors()
        // Key status can be refused while the app is still finishing a launch; retry once.
        DispatchQueue.main.async { [panel] in
            if panel.isVisible, !panel.isKeyWindow { panel.makeKeyAndOrderFront(nil) }
        }
    }

    func hide() {
        removeMonitors()
        panel.orderOut(nil)
    }

    /// Grows or shrinks the panel upward from its anchored bottom edge.
    func resize(to height: CGFloat) {
        guard panel.isVisible, abs(panel.frame.height - height) > 0.5 else { return }
        var frame = panel.frame
        frame.size.height = height
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.32
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(frame, display: true)
        }
    }

    // MARK: - Events

    nonisolated func makeEventStream() -> AsyncStream<PanelEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: PanelEvent.self, bufferingPolicy: .bufferingNewest(16))
        subscribers.withLock { $0[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            self?.subscribers.withLock { _ = $0.removeValue(forKey: id) }
        }
        return stream
    }

    private func emit(_ event: PanelEvent) {
        subscribers.withLock { continuations in
            for continuation in continuations.values { continuation.yield(event) }
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard panel.isVisible else { return }
        emit(.didResignKey)
    }

    private func installMonitors() {
        removeMonitors()
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, panel.isKeyWindow else { return event }
            if event.type == .flagsChanged {
                updateHeldModifiers(event.modifierFlags)
                return event
            }
            return handle(event) ? nil : event
        }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            self?.emit(.clickedOutside)
        }
    }

    /// Sends copy: down the responder chain when something there has a selection.
    private func copySelectionIfAny() -> Bool {
        let copy = #selector(NSText.copy(_:))
        guard let target = NSApp.target(forAction: copy, to: nil, from: panel) as? NSResponder else { return false }
        let probe = NSMenuItem(title: "Copy", action: copy, keyEquivalent: "c")
        let enabled: Bool
        if let textView = target as? NSTextView {
            enabled = textView.selectedRange().length > 0
        } else if let validator = target as? NSMenuItemValidation {
            enabled = validator.validateMenuItem(probe)
        } else if let validator = target as? NSUserInterfaceValidations {
            enabled = validator.validateUserInterfaceItem(probe)
        } else {
            enabled = false
        }
        guard enabled else { return false }
        return NSApp.sendAction(copy, to: target, from: panel)
    }

    private func updateHeldModifiers(_ flags: NSEvent.ModifierFlags) {
        let flags = flags.intersection(.deviceIndependentFlagsMask)
        let held: HeldModifiers = switch (flags.contains(.command), flags.contains(.option)) {
        case (true, true): .commandOption
        case (true, false): .command
        case (false, true): .option
        default: .none
        }
        guard held != heldModifiers else { return }
        heldModifiers = held
        emit(.modifiers(held))
    }

    private func removeMonitors() {
        if heldModifiers != .none {
            heldModifiers = .none
            emit(.modifiers(.none))
        }
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        localKeyMonitor = nil
        globalMouseMonitor = nil
    }

    /// Maps a key event to a `KeyCommand`. Returns `true` when the event was consumed.
    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let command = flags.contains(.command)
        let shift = flags.contains(.shift)
        let option = flags.contains(.option)
        let editingText = panel.firstResponder is NSTextView

        // Choosing a candidate in Japanese, Chinese or Korean: every key is the input method's.
        if (panel.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }

        // The multi-line editor keeps every key but these: Return is a new line.
        if let editor = panel.firstResponder as? PanelEditorTextView {
            switch event.keyCode {
            case KeyboardLayout.escape: emit(.key(.escape)); return true
            case KeyboardLayout.returnKey where command, KeyboardLayout.keypadEnter where command:
                emit(.key(.confirm(plainText: false))); return true
            default: return editor.performEditingShortcut(event)
            }
        }

        switch event.keyCode {
        case KeyboardLayout.escape:
            emit(.key(.escape)); return true
        case KeyboardLayout.returnKey, KeyboardLayout.keypadEnter:
            emit(.key(.confirm(plainText: shift))); return true
        case KeyboardLayout.space:
            if editingText { return false }
            emit(.key(.togglePreview)); return true
        case KeyboardLayout.leftArrow:
            if editingText && !command { return false }
            emit(.key(command ? .first : shift ? .extendSelection(.previous) : .previous)); return true
        case KeyboardLayout.rightArrow:
            if editingText && !command { return false }
            emit(.key(command ? .last : shift ? .extendSelection(.next) : .next)); return true
        case KeyboardLayout.upArrow:
            emit(.key(.vertical(option ? .pageUp : command ? .top : .lineUp))); return true
        case KeyboardLayout.downArrow:
            emit(.key(.vertical(option ? .pageDown : command ? .bottom : .lineDown))); return true
        case KeyboardLayout.home:
            emit(.key(.first)); return true
        case KeyboardLayout.end:
            emit(.key(.last)); return true
        case KeyboardLayout.tab where flags.contains(.control):
            // ⌃⇥ / ⌃⇧⇥: tab-style folder switching that works on every layout.
            emit(.key(shift ? .previousScope : .nextScope)); return true
        case KeyboardLayout.tab:
            emit(.key(.toggleFocus)); return true
        case KeyboardLayout.ansiComma where command:
            emit(.key(.openSettings)); return true
        case KeyboardLayout.leftBracket where command:
            emit(.key(.previousScope)); return true
        case KeyboardLayout.rightBracket where command:
            emit(.key(.nextScope)); return true
        case KeyboardLayout.delete, KeyboardLayout.forwardDelete:
            if editingText { return false }
            emit(.key(command ? .deleteFolder : .deleteSelected)); return true
        default:
            break
        }

        if command {
            guard let key = event.shortcutKey else { return false }
            switch (key, shift, option) {
            case ("f", false, false): emit(.key(.focusSearch))
            case ("k", false, false): emit(.key(.commandPalette))
            case ("l", false, false): emit(.key(.toggleSensitive))
            case ("d", false, false): emit(.key(.joker(0)))
            case ("d", true, false): emit(.key(.joker(1)))
            case (",", _, _): emit(.key(.openSettings))
            case ("q", _, _): emit(.key(.quit))
            case ("c", false, false):
                // Text selected in the preview: ⌘C copies that, like everywhere else on the Mac.
                if copySelectionIfAny() { return true }
                emit(.key(.copyOnly))
            case ("c", true, false): emit(.key(.secondaryCopy))
            case ("c", false, true): emit(.key(.copyPath))
            case ("p", false, false): emit(.key(.togglePin))
            case ("p", true, false): emit(.key(.togglePause))
            case ("n", false, false): emit(.key(.newFolder))
            case ("r", false, false): emit(.key(.renameFolder))
            case ("r", true, false): emit(.key(.revealInFinder))
            case ("s", false, false): emit(.key(.saveToFolder))
            case ("t", false, false): emit(.key(.pasteAs))
            case ("e", false, false): emit(.key(.reveal))
            case ("o", false, false): emit(.key(.open))
            case ("u", false, false): emit(.key(.openUpdate))
            case ("a", false, false):
                // In the search field ⌘A selects its text, as everywhere else.
                if editingText { return false }
                emit(.key(.selectAll))
            case ("j", false, false): emit(.key(.queue))
            case ("b", false, false): emit(.key(.snippets))
            case ("b", true, false): emit(.key(.saveSnippet))
            case ("i", false, false): emit(.key(.writingTools))
            case ("e", true, false): emit(.key(.edit))
            case ("m", false, false): emit(.key(.merge))
            case ("m", true, false): emit(.key(.split))
            // Layouts that print the brackets on some other key still work.
            case ("[", _, _): emit(.key(.previousScope))
            case ("]", _, _): emit(.key(.nextScope))
            case ("1"..."9", false, false): emit(.key(.pasteIndex(Int(key)! - 1)))
            case ("1"..."9", false, true): emit(.key(.selectScope(Int(key)! - 1)))
            default: return false
            }
            return true
        }

        if option, !editingText, let key = event.shortcutKey, let number = Int(key), (1...6).contains(number) {
            emit(.key(.setFilter(number - 1)))
            return true
        }

        // Type-to-search: any printable character while the list has focus.
        guard !editingText, !flags.contains(.control), !option,
              let chars = event.characters, !chars.isEmpty,
              chars.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
        else { return false }
        emit(.key(.typeToSearch(chars)))
        return true
    }
}

private final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
