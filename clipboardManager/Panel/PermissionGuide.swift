//
//  PermissionGuide.swift
//  clipboardManager
//
//  Opens a privacy pane in System Settings with a small card pinned under its
//  window: Mahmut's icon to drag into the list. Dragging works whether Mahmut
//  is missing, listed but off, or listed from an older copy, so it's one
//  instruction for every case. The card follows the window and closes itself
//  as soon as the access is on.
//

import AppKit
import SwiftUI

enum PermissionKind: Sendable {
    case accessibility, fullDiskAccess

    var settingsURL: URL {
        switch self {
        case .accessibility: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        case .fullDiskAccess: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
        }
    }

    var title: String {
        switch self {
        case .accessibility: "Paste in one step"
        case .fullDiskAccess: "Copy files without prompts"
        }
    }
}

@MainActor
final class PermissionGuide {
    static let shared = PermissionGuide()

    private var panel: NSPanel?
    private var timer: Timer?
    private var model = GuideModel()
    private var kind: PermissionKind = .accessibility
    private var isGranted: () -> Bool = { false }
    private var sawSettingsWindow = false
    private var missingTicks = 0

    private static let settingsBundleID = "com.apple.systempreferences"
    static let size = CGSize(width: 460, height: 124)

    func show(_ kind: PermissionKind, isGranted: @escaping () -> Bool) {
        self.kind = kind
        self.isGranted = isGranted
        NSWorkspace.shared.open(kind.settingsURL)
        guard !isGranted() else { return }

        model.kind = kind
        model.granted = false
        sawSettingsWindow = false
        missingTicks = 0
        let panel = panel ?? makePanel()
        self.panel = panel
        panel.alphaValue = 0
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func close() {
        timer?.invalidate()
        timer = nil
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            panel.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated { panel.orderOut(nil) }
        }
    }

    private func tick() {
        guard let panel else { return }
        if !model.granted, isGranted() {
            withAnimation(.smooth(duration: 0.3)) { model.granted = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in self?.close() }
        }
        guard let frame = Self.settingsWindowFrame() else {
            // Settings closed (or never came up): give up quietly.
            missingTicks += 1
            if missingTicks > (sawSettingsWindow ? 4 : 40) { close() }
            return
        }
        missingTicks = 0
        sawSettingsWindow = true
        // Only alongside System Settings: switch to another app and the card steps
        // aside. Dragging from the card doesn't activate Mahmut, so Settings stays in front.
        let showing = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.settingsBundleID
        guard showing else {
            if panel.isVisible { panel.orderOut(nil); panel.alphaValue = 0 }
            return
        }
        let (rect, pointer) = Self.placement(below: frame)
        if model.pointer != pointer { model.pointer = pointer }
        panel.setFrame(rect, display: true)
        if panel.alphaValue == 0 || !panel.isVisible {
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                panel.animator().alphaValue = 1
            }
        }
    }

    /// Under the Settings window, centred; beside it, or over its bottom edge, when there's no room.
    /// Where the card goes, and which way the list is from there.
    private static func placement(below window: CGRect) -> (CGRect, GuidePointer) {
        let screen = NSScreen.screens.first { $0.frame.intersects(window) }?.visibleFrame
            ?? NSScreen.main?.visibleFrame ?? .zero
        var origin = CGPoint(x: window.midX - size.width / 2, y: window.minY - size.height - 10)
        var pointer = GuidePointer.up
        if origin.y < screen.minY {
            if window.maxX + 10 + size.width <= screen.maxX {
                // Beside the window, level with the list's lower half.
                origin = CGPoint(x: window.maxX + 10, y: max(window.minY + window.height * 0.25, screen.minY + 8))
                pointer = .left
            } else if window.minX - 10 - size.width >= screen.minX {
                origin = CGPoint(x: window.minX - 10 - size.width, y: max(window.minY + window.height * 0.25, screen.minY + 8))
                pointer = .right
            } else {
                origin.y = window.minY + 16
            }
        }
        origin.x = min(max(origin.x, screen.minX + 8), screen.maxX - size.width - 8)
        return (CGRect(origin: origin, size: size), pointer)
    }

    /// The frontmost System Settings window, in AppKit screen coordinates.
    /// Window bounds are readable without any permission.
    private static func settingsWindowFrame() -> CGRect? {
        let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: settingsBundleID).map(\.processIdentifier))
        guard !pids.isEmpty,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        for info in list {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let width = bounds["Width"], let height = bounds["Height"], width > 200, height > 200
            else { continue }
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            return CGRect(x: bounds["X"] ?? 0, y: primaryHeight - (bounds["Y"] ?? 0) - height, width: width, height: height)
        }
        return nil
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: CGRect(origin: .zero, size: Self.size),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered, defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        // The panel's size is ours to set; letting SwiftUI size the window made it
        // grow off screen with the content out of view.
        let host = NSHostingView(rootView: GuideCard(model: model, onClose: { [weak self] in self?.close() }))
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: Self.size)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        return panel
    }
}

@Observable
@MainActor
private final class GuideModel {
    var kind: PermissionKind = .accessibility
    var granted = false
    var pointer: GuidePointer = .up
}

/// Which way the list in System Settings is, seen from the card.
enum GuidePointer: Equatable {
    case up, left, right

    var symbol: String {
        switch self {
        case .up: "arrow.up"
        case .left: "arrow.left"
        case .right: "arrow.right"
        }
    }
}

private struct GuideCard: View {
    let model: GuideModel
    let onClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 14) {
            if model.pointer == .right {
                textColumn
                Spacer(minLength: 0)
                iconWithHint
            } else {
                iconWithHint
                textColumn
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(width: PermissionGuide.size.width, height: PermissionGuide.size.height, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .overlay(alignment: model.pointer == .right ? .topLeading : .topTrailing) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .padding(8)
            .accessibilityLabel("Close")
        }
        .animation(.smooth(duration: 0.3), value: model.granted)
        .animation(.smooth(duration: 0.3), value: model.pointer)
    }

    /// The icon as a token to pick up (dashed outline, ghost copy demonstrating
    /// the drag) with an arrow and a label pointing the way to the list.
    private var iconWithHint: some View {
        let arrow = VStack(spacing: 2) {
            Image(systemName: model.pointer.symbol)
                .font(.title3.weight(.bold))
                .symbolEffect(.wiggle.byLayer, options: reduceMotion ? .nonRepeating : .repeat(.periodic(delay: 1.0)), isActive: !model.granted)
            Text("Drag to\nthe list")
                .font(.caption2.weight(.semibold))
                .multilineTextAlignment(.center)
                .fixedSize()
        }
        .foregroundStyle(.tint)
        .opacity(model.granted ? 0 : 1)
        .accessibilityHidden(true)
        let token = DragToken(pointer: model.pointer, animate: !model.granted && !reduceMotion)
        return Group {
            switch model.pointer {
            case .up:
                HStack(spacing: 6) { token; arrow }
            case .left:
                HStack(spacing: 6) { arrow; token }
            case .right:
                HStack(spacing: 6) { token; arrow }
            }
        }
        .opacity(model.granted ? 0.5 : 1)
    }

    private var textColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.granted {
                Label("All set", systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
                Text(model.kind.title + " is on.")
                    .foregroundStyle(.secondary)
            } else {
                Text("Drag Mahmut into the list")
                    .font(.headline)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    MiniSwitchDemo(animate: !reduceMotion)
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                    Text("Or press + and choose it. Already listed? Turn it on, or drag it in again.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// The draggable icon inside a dashed, slowly moving outline, with a faded
/// copy that keeps sliding off toward the list to show what to do.
private struct DragToken: View {
    let pointer: GuidePointer
    let animate: Bool
    @State private var dashPhase: CGFloat = 0

    private var travel: CGSize {
        switch pointer {
        case .up: CGSize(width: 0, height: -34)
        case .left: CGSize(width: -34, height: 0)
        case .right: CGSize(width: 34, height: 0)
        }
    }

    var body: some View {
        ZStack {
            if animate {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 52, height: 52)
                    .keyframeAnimator(initialValue: Ghost(), repeating: true) { content, ghost in
                        content
                            .scaleEffect(ghost.scale)
                            .offset(x: travel.width * ghost.progress, y: travel.height * ghost.progress)
                            .opacity(ghost.opacity)
                    } keyframes: { _ in
                        KeyframeTrack(\.progress) {
                            LinearKeyframe(0, duration: 0.6)
                            CubicKeyframe(1, duration: 0.9)
                            LinearKeyframe(1, duration: 0.5)
                        }
                        KeyframeTrack(\.opacity) {
                            LinearKeyframe(0, duration: 0.5)
                            LinearKeyframe(0.55, duration: 0.2)
                            LinearKeyframe(0.45, duration: 0.6)
                            LinearKeyframe(0, duration: 0.3)
                            LinearKeyframe(0, duration: 0.4)
                        }
                        KeyframeTrack(\.scale) {
                            LinearKeyframe(1, duration: 0.5)
                            SpringKeyframe(1.08, duration: 0.2)
                            LinearKeyframe(1.08, duration: 1.3)
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            DraggableAppIcon()
                .frame(width: 52, height: 52)
                .padding(6)
                .overlay {
                    RoundedRectangle(cornerRadius: 16)
                        .strokeBorder(.tint, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [5, 4], dashPhase: dashPhase))
                        .allowsHitTesting(false)
                }
                .pointerStyle(.grabIdle)
        }
        .onAppear {
            guard animate else { return }
            withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) { dashPhase = -18 }
        }
    }

    private struct Ghost {
        var progress: CGFloat = 0
        var opacity: Double = 0
        var scale: CGFloat = 1
    }
}

/// A tiny switch that keeps flipping on, showing what "turn it on" means.
private struct MiniSwitchDemo: View {
    let animate: Bool

    var body: some View {
        if animate {
            Switch(isOn: false)
                .keyframeAnimator(initialValue: 0.0, repeating: true) { _, value in
                    Switch(isOn: value > 0.5)
                } keyframes: { _ in
                    // Off for a second, flips on, holds, then starts over.
                    KeyframeTrack(\.self) {
                        MoveKeyframe(0.0)
                        LinearKeyframe(0.0, duration: 1.0)
                        MoveKeyframe(1.0)
                        LinearKeyframe(1.0, duration: 1.6)
                    }
                }
        } else {
            Switch(isOn: true)
        }
    }

    private struct Switch: View {
        let isOn: Bool

        var body: some View {
            Capsule()
                .fill(isOn ? Color.accentColor : Color.primary.opacity(0.22))
                .frame(width: 22, height: 13)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle()
                        .fill(.white)
                        .shadow(color: .black.opacity(0.2), radius: 0.5, y: 0.5)
                        .padding(1.5)
                }
                .animation(.spring(duration: 0.3, bounce: 0.25), value: isOn)
                .accessibilityHidden(true)
        }
    }
}

/// Mahmut's icon, dragged as the app itself (a file URL), which is what the
/// privacy lists in System Settings accept.
struct DraggableAppIcon: View {
    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .onDrag { NSItemProvider(contentsOf: Bundle.main.bundleURL) ?? NSItemProvider() }
            .help("Drag into the list in System Settings")
            .accessibilityLabel("Mahmut app icon. Drag into the list in System Settings.")
    }
}
