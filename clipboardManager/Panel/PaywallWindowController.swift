//
//  PaywallWindowController.swift
//  clipboardManager
//

import AppKit
import SwiftUI

@MainActor
final class PaywallWindowController: NSWindowController, NSWindowDelegate {
    var onVisibilityChange: ((Bool) -> Void)?

    init() {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: PaywallView.size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Mahmut Pro"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func install(_ view: some View) {
        window?.contentViewController = NSHostingController(rootView: AnyView(view))
    }

    func present() {
        guard let window else { return }
        if !window.isVisible, !window.isMiniaturized { window.center() }
        WindowFocus.present(window)
        onVisibilityChange?(true)
    }

    func dismiss() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        onVisibilityChange?(false)
        WindowFocus.windowWillClose(window)
    }
}
