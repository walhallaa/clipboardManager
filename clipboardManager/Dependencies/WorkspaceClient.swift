//
//  WorkspaceClient.swift
//  clipboardManager
//
//  Small system side effects: Finder, opening files/URLs, haptics, confirmations.
//

import AppKit
import ApplicationServices
import UniformTypeIdentifiers
import SQLite3
import ComposableArchitecture

struct WorkspaceClient: Sendable {
    var revealInFinder: @Sendable (URL) async -> Void
    var open: @Sendable (URL) async -> Void
    var openAccessibilitySettings: @Sendable () async -> Void
    var openAccessibilityDisplaySettings: @Sendable () async -> Void
    var openFullDiskAccessSettings: @Sendable () async -> Void
    /// Whether Full Disk Access is on: the system's own privacy database can
    /// only be opened with it, so a successful open is the answer.
    var hasFullDiskAccess: @Sendable () -> Bool
    var haptic: @Sendable (NSHapticFeedbackManager.FeedbackPattern) async -> Void
    var confirm: @Sendable (_ title: String, _ message: String, _ confirmTitle: String) async -> Bool
    /// Tells the person something, with only an OK button.
    var inform: @Sendable (_ title: String, _ message: String) async -> Void
    /// Lets the person choose an app in /Applications.
    var chooseApp: @Sendable () async -> IgnoredApp?
    /// Quits and opens again, for permissions that only apply to a fresh launch.
    var relaunch: @Sendable () async -> Void
    var terminate: @Sendable () async -> Void
}

/// Whether Full Disk Access is on. The system's privacy database opens only
/// with it, so a failed open means no. A successful one isn't the whole answer:
/// access lasts until the app quits even after the switch is turned off, so
/// read the switch itself from that database.
@Sendable private func fullDiskAccessGranted() -> Bool {
    let path = "/Library/Application Support/com.apple.TCC/TCC.db"
    let fd = Darwin.open(path, O_RDONLY)
    guard fd >= 0 else { return false }
    close(fd)
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return true }
    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement) }
    let query = "SELECT auth_value FROM access WHERE service = 'kTCCServiceSystemPolicyAllFiles' AND client = ?"
    guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK,
          let bundleID = Bundle.main.bundleIdentifier
    else { return true }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    sqlite3_bind_text(statement, 1, bundleID, -1, transient)
    // No row: never added, or removed from the list. 2 is "allowed".
    guard sqlite3_step(statement) == SQLITE_ROW else { return false }
    return sqlite3_column_int(statement, 0) == 2
}

extension WorkspaceClient: DependencyKey {
    static let liveValue = WorkspaceClient(
        revealInFinder: { url in
            await MainActor.run { url.withScopedAccess { NSWorkspace.shared.activateFileViewerSelecting([$0]) } }
        },
        open: { url in
            await MainActor.run { url.withScopedAccess { _ = NSWorkspace.shared.open($0) } }
        },
        openAccessibilitySettings: {
            // The pane plus a card under it with Mahmut's icon to drag in.
            await MainActor.run { PermissionGuide.shared.show(.accessibility, isGranted: { AXIsProcessTrusted() }) }
        },
        openAccessibilityDisplaySettings: {
            await MainActor.run {
                // The Accessibility pane itself, where Reduce Transparency,
                // Reduce Motion and Differentiate Without Color live.
                let url = URL(string: "x-apple.systempreferences:com.apple.preference.universalaccess")!
                _ = NSWorkspace.shared.open(url)
            }
        },
        openFullDiskAccessSettings: {
            await MainActor.run { PermissionGuide.shared.show(.fullDiskAccess, isGranted: fullDiskAccessGranted) }
        },
        hasFullDiskAccess: { fullDiskAccessGranted() },
        haptic: { pattern in
            await MainActor.run { NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now) }
        },
        confirm: { title, message, confirmTitle in
            await MainActor.run {
                WindowFocus.take()
                defer { WindowFocus.giveBack() }
                let alert = NSAlert()
                alert.messageText = title
                alert.informativeText = message
                alert.alertStyle = .warning
                alert.addButton(withTitle: confirmTitle)
                alert.addButton(withTitle: "Cancel")
                alert.buttons.first?.hasDestructiveAction = true
                return alert.runModal() == .alertFirstButtonReturn
            }
        },
        inform: { title, message in
            await MainActor.run {
                WindowFocus.take()
                defer { WindowFocus.giveBack() }
                let alert = NSAlert()
                alert.messageText = title
                alert.informativeText = message
                alert.runModal()
            }
        },
        chooseApp: {
            await MainActor.run {
                let picker = NSOpenPanel()
                picker.directoryURL = URL(filePath: "/Applications")
                picker.allowedContentTypes = [.application]
                picker.prompt = "Ignore"
                picker.message = "Choose an app whose copies Mahmut should never record."
                guard picker.runModal() == .OK, let url = picker.url, let id = Bundle(url: url)?.bundleIdentifier else { return nil }
                return IgnoredApp(bundleID: id, name: FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
            }
        },
        relaunch: {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            // Quit only once the new copy is on its way, or there'd be none.
            guard (try? await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)) != nil else { return }
            await MainActor.run { NSApp.terminate(nil) }
        },
        terminate: {
            await MainActor.run { NSApp.terminate(nil) }
        }
    )

    static let previewValue = WorkspaceClient(
        revealInFinder: { _ in }, open: { _ in }, openAccessibilitySettings: {}, openAccessibilityDisplaySettings: {}, openFullDiskAccessSettings: {},
        hasFullDiskAccess: { true }, haptic: { _ in }, confirm: { _, _, _ in true }, inform: { _, _ in }, chooseApp: { nil }, relaunch: {}, terminate: {}
    )
}

extension DependencyValues {
    var workspace: WorkspaceClient {
        get { self[WorkspaceClient.self] }
        set { self[WorkspaceClient.self] = newValue }
    }
}
