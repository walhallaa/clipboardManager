//
//  PasteClient.swift
//  clipboardManager
//
//  Writes payloads back to the pasteboard (tagged with the app's own marker) and
//  simulates ⌘V in the frontmost app when Accessibility access is granted.
//

import AppKit
import ApplicationServices
import Carbon
import ComposableArchitecture

struct PasteClient: Sendable {
    var write: @Sendable (ClipboardPayload, _ markerID: UUID, _ plainText: Bool) async -> Void
    var simulatePaste: @Sendable () async -> Bool
    var isAccessibilityTrusted: @Sendable () -> Bool
    var requestAccessibility: @Sendable () -> Void
    /// The pasteboard's change count, to tell whether it still holds our last write.
    var changeCount: @Sendable () async -> Int
    /// Plain text on the clipboard right now (for a snippet's {clipboard}).
    var currentText: @Sendable () async -> String?
}

extension PasteClient: DependencyKey {
    static let liveValue = PasteClient(
        write: { payload, markerID, plainText in
            await MainActor.run {
                HeldFiles.shared.hold(payload)
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                let items = PasteboardWriter.items(for: payload, plainText: plainText)
                // The marker rides on the first item: that's the one the monitor reads.
                items.first?.setString(markerID.uuidString, forType: .ownMarker)
                pasteboard.writeObjects(items)
            }
        },
        simulatePaste: {
            await MainActor.run {
                guard AXIsProcessTrusted() else { return false }
                guard let keyCode = PasteKeyCode.shared.value else { return false }
                let source = CGEventSource(stateID: .combinedSessionState)
                guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
                      let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
                else { return false }
                down.flags = .maskCommand
                up.flags = .maskCommand
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
                return true
            }
        },
        isAccessibilityTrusted: { AXIsProcessTrusted() },
        requestAccessibility: {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        },
        changeCount: { await MainActor.run { NSPasteboard.general.changeCount } },
        currentText: { await MainActor.run { NSPasteboard.general.string(forType: .string) } }
    )

    static let previewValue = PasteClient(
        write: { _, _, _ in },
        simulatePaste: { true },
        isAccessibilityTrusted: { true },
        requestAccessibility: {},
        changeCount: { 0 },
        currentText: { nil }
    )
}

/// Turns payloads into pasteboard items, shared by paste and copy.
@MainActor
enum PasteboardWriter {
    /// One item for a single payload. A group becomes one item per member, the
    /// way Finder copies several files, so apps that take many (Finder, Mail,
    /// Notes, chat apps) get them all. A group of only text pastes as one text,
    /// a line per member, since text fields read just the first item.
    static func items(for payload: ClipboardPayload, plainText: Bool) -> [NSPasteboardItem] {
        guard payload.kind == .group else { return [item(for: payload, plainText: plainText)] }
        let textOnly = payload.members.allSatisfy { [.text, .url, .color].contains($0.kind) }
        if textOnly {
            return [item(for: ClipboardPayload(kind: .text, text: payload.text ?? ""), plainText: true)]
        }
        return payload.members.map { item(for: $0, plainText: plainText) }
    }

    static func item(for payload: ClipboardPayload, plainText: Bool) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        switch payload.kind {
        case .text, .url, .color:
            if let text = payload.text {
                item.setString(text, forType: .string)
                if payload.kind == .url, let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    item.setString(url.absoluteString, forType: .URL)
                }
            }
            if !plainText, let rtf = payload.richText {
                item.setData(rtf, forType: .rtf)
            }
        case .image:
            if let url = payload.imageFileURL, let png = try? Data(contentsOf: url) {
                item.setData(png, forType: .png)
                if let tiff = NSImage(data: png)?.tiffRepresentation {
                    item.setData(tiff, forType: .tiff)
                }
                item.setString(url.absoluteString, forType: .fileURL)
            }
        case .file, .video:
            if let url = payload.fileURL {
                item.setString(url.absoluteString, forType: .fileURL)
                item.setString(url.path, forType: .string)
            }
        case .group:
            // Nested groups are flattened when they're made; never stored.
            if let text = payload.text { item.setString(text, forType: .string) }
        }
        return item
    }
}

/// Resolves and caches the key code for "V" on the current keyboard layout.
@MainActor
private final class PasteKeyCode {
    static let shared = PasteKeyCode()
    private var cached: UInt16?
    private var layoutObserver: (any NSObjectProtocol)?

    private init() {
        layoutObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.cached = nil }
        }
    }

    var value: UInt16? {
        if let cached { return cached }
        let resolved = KeyboardLayout.keyCode(for: "v") ?? 0x09
        cached = resolved
        return resolved
    }
}

extension DependencyValues {
    var paste: PasteClient {
        get { self[PasteClient.self] }
        set { self[PasteClient.self] = newValue }
    }
}
