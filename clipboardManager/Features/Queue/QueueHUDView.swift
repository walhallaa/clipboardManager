//
//  QueueHUDView.swift
//  clipboardManager
//
//  The small glass card under the menu bar while a paste queue is running.
//

import ComposableArchitecture
import SwiftUI

struct QueueHUDView: View {
    let store: StoreOf<PasteQueueFeature>
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    static let size = CGSize(width: 400, height: 132)

    private var animation: Animation { reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.34, bounce: 0.16) }

    var body: some View {
        VStack(spacing: 0) {
            if store.isActive {
                card.transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -14)))
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(width: Self.size.width, height: Self.size.height)
        .environment(\.resolvedAppearance, ResolvedAppearance(solidSurface: reduceTransparency, reduceMotion: reduceMotion))
        .animation(animation, value: store.isActive)
        .animation(animation, value: store.index)
        .animation(animation, value: store.entries)
        .animation(animation, value: store.isFinished)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 12) {
                progress
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .contentTransition(.opacity)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .contentTransition(.opacity)
                }
                Spacer(minLength: 4)
                if store.current != nil {
                    iconButton("forward.end.fill", label: "Skip to the next clip") { store.send(.nextTapped, animation: animation) }
                }
                iconButton("xmark", label: "Stop the queue") { store.send(.stop, animation: animation) }
            }
            if let footnote {
                HStack(spacing: 8) {
                    Text(footnote.text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 4)
                    Button(footnote.button) { store.send(footnote.action) }
                        .panelButtonStyle(prominent: true)
                        .controlSize(.mini)
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .panelGlass(prominent: true, in: .rect(cornerRadius: 20))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Paste queue")
    }

    /// A ring that fills as the line empties, with the count inside.
    private var progress: some View {
        let total = max(store.entries.count, 1)
        let done = min(store.index, store.entries.count)
        return ZStack {
            Circle().stroke(.primary.opacity(0.12), lineWidth: 3.5)
            Circle()
                .trim(from: 0, to: store.entries.isEmpty ? 0 : CGFloat(done) / CGFloat(total))
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if store.isFinished {
                Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.tint)
                    .transition(.scale.combined(with: .opacity))
            } else {
                Text("\(store.entries.count - done)")
                    .font(.system(size: 13, weight: .bold).monospacedDigit())
                    .contentTransition(.numericText())
            }
        }
        .frame(width: 34, height: 34)
        .accessibilityElement()
        .accessibilityLabel("\(store.entries.count - done) left to paste")
    }

    private var title: String {
        if store.isFinished { return "All pasted" }
        if let current = store.current { return current.title }
        return store.entries.isEmpty ? "Copy the first thing" : "Copy something else"
    }

    private var subtitle: String {
        if store.isFinished { return "The queue is empty" }
        guard store.current != nil else { return "Everything you copy lines up here" }
        if !store.followsPastes { return "Paste it, then press the skip button" }
        if let next = store.next { return "⌘V pastes this, then \(next.title)" }
        return store.isCollecting ? "⌘V pastes this. Keep copying to add more" : "⌘V pastes this, the last one"
    }

    private var footnote: (text: String, button: String, action: PasteQueueFeature.Action)? {
        if store.isFinished { return nil }
        if !store.followsPastes {
            return ("Allow Accessibility to move on with ⌘V", "Allow…", .allowTapped)
        }
        if store.leftOut > 0 {
            return ("\(store.leftOut) more didn't fit. Pro queues them all", "See Pro", .unlockTapped)
        }
        return nil
    }

    private func iconButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .frame(width: 26, height: 26)
                .background(.primary.opacity(0.08), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}
