//
//  QueueHUDController.swift
//  clipboardManager
//
//  Hosts the paste queue card. It never becomes key, so the app being pasted
//  into keeps the keyboard.
//

import AppKit
import ComposableArchitecture
import SwiftUI

@MainActor
final class QueueHUDController {
    private let panel: HUDPanel
    private var hideTask: Task<Void, Never>?

    init() {
        panel = HUDPanel(
            contentRect: NSRect(origin: .zero, size: QueueHUDView.size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.animationBehavior = .none
    }

    func install(_ view: some View) {
        let hosting = FirstClickHostingView(rootView: AnyView(view))
        hosting.sizingOptions = []
        panel.contentView = hosting
    }

    func show() {
        hideTask?.cancel()
        guard !panel.isVisible else { return }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        panel.setFrame(
            NSRect(
                x: (visible.midX - QueueHUDView.size.width / 2).rounded(),
                y: visible.maxY - QueueHUDView.size.height,
                width: QueueHUDView.size.width,
                height: QueueHUDView.size.height
            ),
            display: true
        )
        panel.orderFrontRegardless()
    }

    func hide() {
        hideTask?.cancel()
        // Let the card's exit animation play before the window goes.
        hideTask = Task { [panel] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            panel.orderOut(nil)
        }
    }
}

private final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Buttons react to the first click even though the panel is never key.
private final class FirstClickHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct QueueHUDClient: Sendable {
    var show: @Sendable () async -> Void
    var hide: @Sendable () async -> Void
}

extension QueueHUDClient: TestDependencyKey {
    static let previewValue = QueueHUDClient(show: {}, hide: {})
    static let testValue: QueueHUDClient = previewValue
}

extension DependencyValues {
    var queueHUD: QueueHUDClient {
        get { self[QueueHUDClient.self] }
        set { self[QueueHUDClient.self] = newValue }
    }
}
