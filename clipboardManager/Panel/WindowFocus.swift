//
//  WindowFocus.swift
//  clipboardManager
//
//  Mahmut's real windows (guide, settings, Pro) take the keyboard from whatever
//  app was in front. When the last one closes, that app gets it back: otherwise
//  the next paste would land in Mahmut itself.
//

import AppKit

@MainActor
enum WindowFocus {
    private static var previous: NSRunningApplication?

    static func take() {
        if let front = NSWorkspace.shared.frontmostApplication, front != .current { previous = front }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Shows a window as a regular app: a menu bar utility needs a Dock presence
    /// while a real window is open, or clicking away leaves no way back to it.
    static func present(_ window: NSWindow) {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        // The clipboard panel floats and may still be on screen for a frame or two.
        window.level = .normal
        take()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    /// Back to a menu bar utility once no window is left.
    static func windowWillClose(_ window: NSWindow?) {
        guard openWindows(except: window).isEmpty else { return }
        NSApp.setActivationPolicy(.accessory)
        returnFocus()
    }

    static func giveBack() {
        if openWindows().isEmpty { returnFocus() }
    }

    static func openWindows(except closing: NSWindow? = nil) -> [NSWindow] {
        NSApp.windows.filter { $0 !== closing && $0.styleMask.contains(.titled) && !($0 is NSPanel) && ($0.isVisible || $0.isMiniaturized) }
    }

    private static func returnFocus() {
        defer { previous = nil }
        // Already somewhere else: the person moved on by themselves.
        guard NSApp.isActive, let previous, !previous.isTerminated else { return }
        NSApp.yieldActivation(to: previous)
        previous.activate()
    }
}
