//
//  OverlayViews.swift
//  clipboardManager
//
//  The two larger cards that float over the strip: editing an item's text, and
//  the result of a writing tool.
//

import SwiftUI

private struct OverlayCard<Content: View, Buttons: View>: View {
    let symbol: String
    let title: String
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: symbol).foregroundStyle(.tint)
                Text(title).font(.headline)
                Spacer(minLength: 8)
                buttons
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(.primary.opacity(0.06), in: .rect(cornerRadius: 12))
        }
        .padding(14)
        .frame(width: 640, height: PanelMetrics.cardHeight)
        .panelGlass(prominent: true, in: .rect(cornerRadius: PanelMetrics.cardCornerRadius))
        .shadow(color: .black.opacity(0.22), radius: 24, y: 12)
    }
}

private struct KeyedButton: View {
    let title: String
    let key: String
    var prominent = false
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                KeyCap(key: key, onProminent: prominent)
            }
        }
        .panelButtonStyle(prominent: prominent)
    }
}

struct ItemEditorView: View {
    @Binding var text: String
    let onSave: @MainActor () -> Void
    let onCancel: @MainActor () -> Void
    @Environment(\.marketingRender) private var marketingRender

    var body: some View {
        OverlayCard(symbol: "pencil.line", title: "Edit Text") {
            if marketingRender {
                Text(text).font(.system(size: 14)).padding(12)
            } else {
                PanelTextEditor(text: $text)
            }
        } buttons: {
            KeyedButton(title: "Cancel", key: "esc", action: onCancel)
            KeyedButton(title: "Save", key: "⌘↩", prominent: true, action: onSave)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
}

struct WritingResultView: View {
    let writing: HistoryFeature.Writing
    /// How many tries are left without Pro; nil with Pro.
    let triesLeft: Int?
    let onPaste: @MainActor () -> Void
    let onCopy: @MainActor () -> Void
    let onClose: @MainActor () -> Void
    @Environment(\.resolvedAppearance) private var appearance

    var body: some View {
        OverlayCard(symbol: writing.tool.symbol, title: writing.tool.title) {
            result
        } buttons: {
            if let triesLeft, writing.phase == .done {
                Text(triesLeft == 1 ? "1 try left" : "\(triesLeft) tries left")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if writing.phase == .done {
                KeyedButton(title: "Copy", key: "⌘C", action: onCopy)
                KeyedButton(title: "Paste", key: "↩", prominent: true, action: onPaste)
            }
            KeyedButton(title: writing.phase == .working ? "Stop" : "Close", key: "esc", action: onClose)
        }
    }

    @ViewBuilder
    private var result: some View {
        if case let .failed(message) = writing.phase {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if writing.text.isEmpty {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .symbolEffect(.pulse, isActive: !appearance.reduceMotion)
                Text("Working on your Mac…")
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                Text(writing.text)
                    .font(.system(size: 14))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .defaultScrollAnchor(writing.phase == .working ? .bottom : .top)
        }
    }
}
