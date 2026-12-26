//
//  SnippetEditorView.swift
//  clipboardManager
//
//  Writes one snippet, with buttons for the parts that are filled in on paste.
//

import AppKit
import SwiftUI

struct SnippetEditorView: View {
    @State var snippet: Snippet
    let isNew: Bool
    let onSave: @MainActor (Snippet) -> Void
    let onDelete: @MainActor () -> Void

    @State private var selection: TextSelection?
    @Environment(\.dismiss) private var dismiss

    private static let tokens: [(title: String, symbol: String, text: String)] = [
        ("Date", "calendar", "{date}"),
        ("In a Week", "calendar.badge.plus", "{date+7}"),
        ("Time", "clock", "{time}"),
        ("Clipboard", "clipboard", "{clipboard}"),
        ("Ask Me", "questionmark.bubble", "{ask:Name}"),
    ]

    private var isEmpty: Bool { snippet.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var preview: String {
        let answers = Dictionary(uniqueKeysWithValues: SnippetTemplate.questions(in: snippet.body).map { ($0, "‹\($0)›") })
        return SnippetTemplate.render(snippet.body, answers: answers, clipboard: "‹clipboard›")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "New Snippet" : "Edit Snippet").font(.title2.weight(.bold))
            TextField("Name", text: $snippet.title, prompt: Text("Name, like “Reply to a customer”"))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .accessibilityLabel("Name")
            TextEditor(text: $snippet.body, selection: $selection)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: 150)
                .background(.primary.opacity(0.05), in: .rect(cornerRadius: 10))
                .accessibilityLabel("Text")
            HStack(spacing: 8) {
                Text("Insert").foregroundStyle(.secondary)
                ForEach(Self.tokens, id: \.text) { token in
                    Button(token.title, systemImage: token.symbol) { insert(token.text) }
                }
            }
            .controlSize(.small)
            if !isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Pastes as").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ScrollView {
                        Text(preview).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 104)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                if !isNew { Button("Delete", role: .destructive) { onDelete() } }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { onSave(snippet) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(isEmpty)
            }
        }
        .padding(22)
        .frame(width: 540)
    }

    /// Puts the token where the cursor is, or at the end.
    private func insert(_ token: String) {
        if case let .selection(range)? = selection?.indices,
           range.lowerBound <= snippet.body.endIndex, range.upperBound <= snippet.body.endIndex {
            snippet.body.replaceSubrange(range, with: token)
        } else {
            snippet.body += token
        }
        selection = nil
    }
}

/// An app's icon by bundle identifier, or a plain one when it isn't installed.
struct AppIconImage: View {
    let bundleID: String

    var body: some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 20, height: 20)
        } else {
            Image(systemName: "app.dashed")
        }
    }
}
