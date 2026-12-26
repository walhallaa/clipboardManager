//
//  PasteObserverClient.swift
//  clipboardManager
//
//  Notices ⌘V in other apps while a paste queue is running, and only then.
//  Needs the same Accessibility access as automatic pasting.
//

import AppKit
import ComposableArchitecture

struct PasteObserverClient: Sendable {
    var pastes: @Sendable () -> AsyncStream<Void>
}

extension PasteObserverClient: DependencyKey {
    static let liveValue = PasteObserverClient {
        AsyncStream { continuation in
            let holder = MonitorHolder()
            Task { @MainActor in
                @Shared(.toggleShortcut) var toggleShortcut
                let shortcut = $toggleShortcut
                holder.start { event in
                    let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
                    guard flags.contains(.command), !flags.contains(.control), !event.isARepeat,
                          event.keyCode == (KeyboardLayout.keyCode(for: "v") ?? 0x09)
                    else { return }
                    // The shortcut that opens the panel (⇧⌘V by default) isn't a paste.
                    let spec = shortcut.wrappedValue
                    if event.keyCode == spec.keyCode, flags == spec.modifierFlags { return }
                    continuation.yield(())
                }
            }
            continuation.onTermination = { _ in Task { @MainActor in holder.stop() } }
        }
    }

    static let previewValue = PasteObserverClient { AsyncStream { _ in } }
    static let testValue: PasteObserverClient = previewValue
}

@MainActor
private final class MonitorHolder {
    private var monitor: Any?
    private var stopped = false

    nonisolated init() {}

    func start(_ handler: @escaping @MainActor (NSEvent) -> Void) {
        guard !stopped else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            handler(event)
        }
    }

    func stop() {
        stopped = true
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

extension DependencyValues {
    var pasteObserver: PasteObserverClient {
        get { self[PasteObserverClient.self] }
        set { self[PasteObserverClient.self] = newValue }
    }
}
