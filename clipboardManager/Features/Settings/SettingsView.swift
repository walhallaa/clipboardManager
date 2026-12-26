//
//  SettingsView.swift
//  clipboardManager
//
//  System Settings-style layout: a sidebar of sections and a grouped form.
//

import ComposableArchitecture
import SwiftUI

struct SettingsView: View {
    @Bindable var store: StoreOf<SettingsFeature>

    var body: some View {
        NavigationSplitView {
            List(selection: $store.section) {
                ForEach(SettingsFeature.State.Section.allCases) { section in
                    Label(section.rawValue, systemImage: section.symbol)
                        .tag(section)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 240)
        } detail: {
            Form {
                switch store.section ?? .general {
                case .general: generalSection
                case .capture: captureSection
                case .privacy: privacySection
                case .dragAndPaste: dragAndPasteSection
                case .snippets: snippetsSection
                case .sync: syncSection
                case .accessibility: accessibilitySection
                case .shortcuts: shortcutsSection
                case .pro: proSection
                case .about: aboutSection
                }
            }
            .formStyle(.grouped)
            .navigationTitle((store.section ?? .general).rawValue)
            .id(store.section)
            .transition(.opacity)
        }
        .navigationSplitViewStyle(.balanced)
        .animation(.smooth(duration: 0.22), value: store.section)
        .frame(minWidth: 720, minHeight: 480)
        .sheet(item: $store.editingSnippet) { snippet in
            SnippetEditorView(
                snippet: snippet,
                isNew: store.snippets[id: snippet.id] == nil,
                onSave: { store.send(.snippetSaved($0)) },
                onDelete: { store.send(.snippetDeleted(snippet.id)) }
            )
        }
    }

    // MARK: - General

    @ViewBuilder
    private var generalSection: some View {
        Section("Welcome guide") {
            LabeledContent {
                Button("Show Guide…") { store.send(.showOnboardingTapped) }
            } label: {
                Text("Walk through setup again")
                Text("Shortcuts, auto-paste and file access, in about 30 seconds.")
            }
        }
        Section("Startup") {
            Toggle("Launch Mahmut at login", isOn: Binding(
                get: { store.launchAtLogin },
                set: { store.send(.launchAtLoginToggled($0)) }
            ))
            if store.launchNeedsApproval {
                LabeledContent {
                    Button("Open Login Items") { store.send(.openLoginItemsSettings) }
                } label: {
                    Label("Almost there: turn Mahmut on in Login Items.", systemImage: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                }
                .transition(.opacity)
            }
            if let error = store.launchAtLoginError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .transition(.opacity)
            }
        }
        Section("History") {
            Picker("Keep", selection: Binding(store.$retainCount)) {
                ForEach(RetentionOption.allCases, id: \.rawValue) { option in
                    Text(option.title).tag(option.rawValue)
                }
            }
            Picker("Remove items older than", selection: Binding(store.$maxAgeHours)) {
                ForEach(MaxAgeOption.allCases, id: \.rawValue) { option in
                    Text(option.title).tag(option.rawValue)
                }
            }
            Text("Pinned items and items saved in folders are never removed automatically.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section("Navigation") {
            Toggle("Show keyboard hints in the panel", isOn: Binding(store.$keyboardNavigation))
            Toggle("Show ⌘1–⌘9 hints on cards", isOn: Binding(store.$showShortcutHints))
                .disabled(!store.keyboardNavigation)
        }
    }

    // MARK: - Capture

    @ViewBuilder
    private var captureSection: some View {
        Section("Recording") {
            Toggle("Pause capturing", isOn: Binding(store.$capturePaused))
            Text("While paused nothing new is recorded. You can also toggle this from the panel or the menu bar.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section("Enrichment") {
            Toggle("Recognize text in images", isOn: Binding(store.$recognizeImageText))
            Text("Runs on-device OCR on screenshots and copied images so you can search them and copy their text.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Fetch titles for links", isOn: Binding(store.$fetchLinkTitles))
            Text("Loads each copied page once to read its title and picture, so link cards look like bookmarks.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section("Several items at once") {
            Toggle("Keep multi-item copies together", isOn: Binding(store.$groupMultiCopies))
            Text(store.groupMultiCopies
                 ? "Copying several files, images or a mixed selection saves one group you can paste in one go. Split it any time with ⇧⌘M."
                 : "Every file, image or piece of a multi-item copy is saved as its own item. Select several with ⌘-click and press ⌘M to merge them.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .contentTransition(.opacity)
        }
        Section("What gets captured") {
            LabeledContent("Text") { Text("Plain and rich text, code (with language detection), links, colors").foregroundStyle(.secondary) }
            LabeledContent("Images") { Text("Stored once as PNG with a small thumbnail").foregroundStyle(.secondary) }
            LabeledContent("Files") { Text("A reference to the original file; the file itself is never copied").foregroundStyle(.secondary) }
        }
    }

    // MARK: - Privacy

    @ViewBuilder
    private var privacySection: some View {
        Section("Permissions") {
            LabeledContent {
                if store.isAccessibilityTrusted {
                    Label("Allowed", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Button("Allow…") { store.send(.requestAccessibility) }
                }
            } label: {
                Text("Accessibility · recommended")
                Text("Lets Mahmut press ⌘V for you after you pick an item. Without it, items are copied and you paste yourself.")
            }
            LabeledContent {
                if store.hasFullDiskAccess {
                    Label("Allowed", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Button("Open Settings…") { store.send(.openFullDiskAccessSettings) }
                }
            } label: {
                Text("Full Disk Access · optional")
                Text("Copy files from Desktop, Documents or Downloads without being asked once per folder.")
            }
        }
        Section("Sensitive content") {
            Toggle("Record card numbers, IBANs, keys and passwords", isOn: Binding(store.$recordSensitive))
            Text(store.recordSensitive
                 ? "They are stored masked (•••• 4242) and only revealed on request in Quick Look. Pasting always inserts the real value."
                 : "Anything that looks like a payment card, IBAN, API key, private key or password line is skipped entirely.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .contentTransition(.opacity)
            Picker("Forget sensitive items after", selection: Binding(store.$sensitiveMaxAgeMinutes)) {
                ForEach(SensitiveMaxAgeOption.allCases, id: \.rawValue) { option in
                    Text(option.title).tag(option.rawValue)
                }
            }
            .disabled(!store.recordSensitive)
        }
        Section("Password managers") {
            Toggle("Ignore concealed and transient content", isOn: Binding(store.$ignoreConcealed))
            Text("Password managers and some apps mark clipboard contents as concealed or transient. When enabled, those copies are never recorded.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section("Ignored apps") {
            ForEach(store.ignoredApps) { app in
                LabeledContent {
                    Button("Remove") { store.send(.stopIgnoring(app), animation: .smooth) }
                } label: {
                    Label { Text(app.name) } icon: { AppIconImage(bundleID: app.bundleID) }
                }
            }
            LabeledContent {
                Button("Add App…") { store.send(.ignoreAppTapped) }
            } label: {
                Text(store.ignoredApps.isEmpty ? "Never record copies from an app" : "Add another app")
                Text("You can also right-click a card to ignore the app it came from.")
            }
        }
        Section {
            LabeledContent("Network") { Text("The App Store update check, optional link titles, checking your Pro purchase, and iCloud if you turn on sync. Without sync, your history never leaves this Mac.").foregroundStyle(.secondary) }
        }
    }

    // MARK: - Drag & Paste

    @ViewBuilder
    private var dragAndPasteSection: some View {
        Section("Dragging files out") {
            Picker("Drag behaviour", selection: Binding(store.$dragMode)) {
                ForEach(DragMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            Text(store.dragMode.explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
                .contentTransition(.opacity)
            Text("Images and text are always copied. Drag any card straight into Finder, Mail, Slack or a document.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section("Pasting") {
            Toggle("Paste into the active app automatically", isOn: Binding(store.$autoPaste))
            Text("When off, choosing an item only copies it to the clipboard.")
                .font(.caption)
                .foregroundStyle(.secondary)
            LabeledContent("Accessibility access") {
                HStack(spacing: 8) {
                    accessibilityBadge
                    if !store.isAccessibilityTrusted {
                        Button("Grant…") { store.send(.requestAccessibility) }
                            .buttonStyle(.glassProminent)
                            .controlSize(.small)
                        Button("System Settings") { store.send(.openAccessibilitySettings) }
                            .buttonStyle(.glass)
                            .controlSize(.small)
                    }
                }
            }
            Text("Automatic paste presses ⌘V for you in the app you were using, which needs Accessibility access.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Mahmut asks for nothing else with this access. It never reads other apps' windows, text or screen contents — it posts one key event, to the app you were already typing in, at the moment you choose an item. Turn the toggle off and the permission is never used.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Snippets

    @ViewBuilder
    private var snippetsSection: some View {
        Section {
            ForEach(store.snippets) { snippet in
                Button { store.send(.snippetTapped(snippet)) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "text.quote").foregroundStyle(.tint).frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(snippet.displayTitle)
                            Text(snippet.body.split(whereSeparator: \.isNewline).first.map(String.init) ?? "Empty")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            LabeledContent {
                Button("New Snippet…") { store.send(.newSnippetTapped) }
            } label: {
                Text(store.snippets.isEmpty ? "Text you paste again and again" : "Add another")
                if !store.isPro { Text("\(store.snippets.count) of \(ProLimits.snippets) used. Mahmut Pro keeps as many as you like.") }
            }
        } footer: {
            Text("Press ⌘B in the panel to paste one, or ⇧⌘B to turn the selected card into one. A snippet can fill in today's date, what's on the clipboard, or ask you for a name first.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - iCloud

    @ViewBuilder
    private var syncSection: some View {
        Section {
            Toggle(isOn: Binding(get: { store.isPro && store.syncEnabled }, set: { store.send(.syncToggled($0)) })) {
                HStack(spacing: 6) {
                    Text("Sync with iCloud")
                    if !store.isPro { ProBadge() }
                }
                Text("Pins, folders and snippets, the same on every Mac you use.")
            }
            Toggle(isOn: Binding(store.$syncHistory)) {
                Text("Include history")
                Text("Everything you copy shows up on your other Macs too.")
            }
            .disabled(!store.isPro || !store.syncEnabled)
            if store.isPro, store.syncEnabled {
                LabeledContent {
                    Button("Sync Now") { store.send(.syncNowTapped) }
                        .disabled(store.syncStatus == .syncing)
                } label: {
                    Label(syncStatusText.text, systemImage: syncStatusText.symbol)
                        .foregroundStyle(syncStatusText.isProblem ? Color.orange : Color.secondary)
                }
            }
        }
        Section("What stays on this Mac") {
            LabeledContent("Sensitive items") { Text("Cards, keys, passwords and anything you mark with ⌘L").foregroundStyle(.secondary) }
            LabeledContent("Files and videos") { Text("Only their location is kept, which means nothing on another Mac").foregroundStyle(.secondary) }
            Text("Everything else is encrypted in your own private iCloud storage. We can't see it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section {
            LabeledContent {
                Button("Remove…", role: .destructive) { store.send(.removeFromCloudTapped) }
            } label: {
                Text("Remove Mahmut's data from iCloud")
                Text("Your Macs keep what they have.")
            }
            if let message = store.cloudMessage {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var syncStatusText: (text: String, symbol: String, isProblem: Bool) {
        switch store.syncStatus {
        case .off: ("Starting…", "icloud", false)
        case .syncing: ("Syncing…", "arrow.triangle.2.circlepath.icloud", false)
        case let .upToDate(date): ("Up to date, \(date.formatted(date: .omitted, time: .shortened))", "checkmark.icloud", false)
        case .needsAccount: ("Sign in to iCloud in System Settings", "exclamationmark.icloud", true)
        case let .failed(message): (message, "exclamationmark.icloud", true)
        }
    }

    // MARK: - Pro

    @ViewBuilder
    private var proSection: some View {
        Section {
            LabeledContent {
                Button(store.isPro ? "See What's Included" : "See Mahmut Pro…") { store.send(.showPro(nil)) }
            } label: {
                Text(store.isPro ? "Mahmut Pro is unlocked" : "One purchase, no subscription")
                Text(store.isPro ? "Thank you for supporting Mahmut." : "Pay once and use it on every Mac with your Apple Account.")
            }
        }
        Section("Included") {
            ForEach(ProFeature.allCases) { feature in
                Label {
                    Text(feature.title)
                    Text(feature.blurb).font(.caption).foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: feature.symbol).foregroundStyle(.tint)
                }
            }
        }
    }

    // MARK: - Accessibility

    @ViewBuilder
    private var accessibilitySection: some View {
        Section("Panel appearance") {
            Picker("Background", selection: Binding(store.$panelSurface)) {
                ForEach(PanelSurface.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker("Animation", selection: Binding(store.$panelMotion)) {
                ForEach(PanelMotion.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker("Selected card", selection: Binding(store.$selectionStyle)) {
                ForEach(SelectionStyle.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Text("“Follow System” tracks Reduce Transparency, Reduce Motion and Differentiate Without Color. The other options apply to Mahmut's panel only — useful if you want a readable panel over a busy wallpaper without flattening every other app on the Mac.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Open Accessibility Settings…") { store.send(.openAccessibilityDisplaySettings) }
                .buttonStyle(.glass)
                .controlSize(.small)
        }
        Section("VoiceOver") {
            Toggle("Speak what the panel is doing", isOn: Binding(store.$spokenAnnouncements))
            Text("Announces the item count when the panel opens, the result count as you search, and each action as it completes. Nothing is spoken unless VoiceOver is running.")
                .font(.caption)
                .foregroundStyle(.secondary)
            LabeledContent("Cards") {
                Text("Each card reads as one sentence — kind, content, source app and age — with rotor actions for paste, copy, Quick Look, pin, folders and delete")
                    .foregroundStyle(.secondary)
            }
            LabeledContent("Masked items") {
                Text("Spoken as “Masked Visa card, ending 4 2 4 2” rather than reading the bullets aloud")
                    .foregroundStyle(.secondary)
            }
            LabeledContent("Images") {
                Text("Speak the text found in them by on-device recognition")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var accessibilityBadge: some View {
        let trusted = store.isAccessibilityTrusted
        return HStack(spacing: 5) {
            Circle()
                .fill(trusted ? Color.green : Color.orange)
                .frame(width: 7, height: 7)
            Text(trusted ? "Granted" : "Not granted")
                .font(.caption.weight(.medium))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background((trusted ? Color.green : Color.orange).opacity(0.14), in: .capsule)
        .contentTransition(.interpolate)
        .animation(.smooth, value: trusted)
    }

    // MARK: - Shortcuts

    @ViewBuilder
    private var shortcutsSection: some View {
        Section("Global") {
            LabeledContent("Show or hide the clipboard") {
                ShortcutRecorderView(
                    shortcut: store.toggleShortcut,
                    isRecording: store.isRecordingShortcut,
                    onStart: { store.send(.shortcutRecordingChanged(true)) },
                    onCancel: { store.send(.shortcutRecordingChanged(false)) },
                    onRecord: { store.send(.shortcutRecorded($0)) },
                    onReset: { store.send(.resetShortcut) }
                )
            }
            Text("Use at least one of ⌘, ⌃ or ⌥. The default ⇧⌘V overlaps “Paste and Match Style” in some apps — pick something else if that bothers you.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section("Navigate") {
            shortcutRow("Move between items", "← →  or  ↑ ↓")
            shortcutRow("Jump to first / last", "⌘ ← / ⌘ →")
            shortcutRow("In Quick Look: scroll text · a page · to the ends", "↑ ↓  ·  ⌥ ↑ ↓  ·  ⌘ ↑ ↓")
            shortcutRow("In Quick Look: zoom an image to actual size", "Z")
            shortcutRow("In Quick Look: copy the selected text", "⌘ C")
            shortcutRow("Search", "⌘ F  or just type")
            shortcutRow("Switch focus between search and list", "⇥")
            shortcutRow("Filter: all · text · links · images · files · colors", "⌥ 1 … ⌥ 6")
            shortcutRow("Close", "esc")
        }
        Section("Act on the selected item") {
            shortcutRow("Paste", "↩")
            shortcutRow("Paste as plain text", "⇧ ↩")
            shortcutRow("Paste as… (case, trim, JSON)", "⌘ T")
            shortcutRow("Paste item 1–9", "⌘ 1 … ⌘ 9")
            shortcutRow("Copy without pasting", "⌘ C")
            shortcutRow("Copy as text (plain text, image text, color hex, file path)", "⇧ ⌘ C")
            shortcutRow("Quick Look", "space")
            shortcutRow("Reveal a masked value in Quick Look", "⌘ E")
            shortcutRow("Pin or unpin", "⌘ P")
            shortcutRow("Save to folder", "⌘ S")
            shortcutRow("Open file or link", "⌘ O")
            shortcutRow("Show in Finder", "⇧ ⌘ R")
            shortcutRow("Copy file path", "⌥ ⌘ C")
            shortcutRow("Edit text", "⇧ ⌘ E")
            shortcutRow("Writing Tools", "⌘ I")
            shortcutRow("Delete", "⌫")
        }
        Section("Queue & snippets") {
            shortcutRow("Add to the paste queue", "⌘ J")
            shortcutRow("Paste the next one in the queue", "⌘ V")
            shortcutRow("Paste a snippet", "⌘ B")
            shortcutRow("Save as snippet", "⇧ ⌘ B")
        }
        Section("Search filters") {
            shortcutRow("Copied from an app", "from:safari")
            shortcutRow("Of one kind: text, link, image, file, video, color, group", "type:image")
            shortcutRow("Pinned only", "is:pinned")
        }
        Section("Folders & capture") {
            shortcutRow("Previous / next folder", "\(KeyboardLayout.scopeKeysLabel)   or   ⌃ ⇧ ⇥ / ⌃ ⇥")
            shortcutRow("Jump to History / a folder", "⌥ ⌘ 1 … 9")
            shortcutRow("Command palette", "⌘ K")
            shortcutRow("The item's own action: call, email, maps, calendar, track, paste a sum", "⌘ D")
            shortcutRow("Its second action (e.g. message a phone number)", "⇧ ⌘ D")
            shortcutRow("Mark as sensitive / not sensitive", "⌘ L")
            shortcutRow("New folder", "⌘ N")
            shortcutRow("Rename current folder", "⌘ R")
            shortcutRow("Delete current folder", "⌘ ⌫")
            shortcutRow("Pause / resume capturing", "⇧ ⌘ P")
            shortcutRow("Open the App Store update", "⌘ U")
            shortcutRow("Settings", "⌘ \(String(KeyboardLayout.settingsKeyCharacter).uppercased())")
            shortcutRow("In choosers: pick option 1–9 / first option / secondary", "1 … 9  /  ↩  /  ⇧ ↩")
        }
    }

    private func shortcutRow(_ title: String, _ keys: String) -> some View {
        LabeledContent(title) {
            Text(keys)
                .font(.callout.monospaced())
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.primary.opacity(0.07), in: .rect(cornerRadius: 6))
        }
    }

    // MARK: - About

    @ViewBuilder
    private var aboutSection: some View {
        Section {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Mahmut Clipboard")
                        .font(.title3.weight(.semibold))
                    Text("Version \(AppVersion.current) (\(AppVersion.build))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("Your clipboard, kept private.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
        Section("Updates") {
            if let update = store.availableUpdate {
                LabeledContent("Version \(update.listing.version) is available") {
                    HStack(spacing: 8) {
                        Button("Skip This Version") { store.send(.skipUpdate) }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Open App Store", systemImage: "arrow.down.circle.fill") { store.send(.openUpdate) }
                            .buttonStyle(.glassProminent)
                            .controlSize(.small)
                    }
                }
                if let notes = update.listing.releaseNotes, !notes.isEmpty {
                    Text(notes)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(6)
                }
            } else {
                LabeledContent(updateStatusText) {
                    Button {
                        store.send(.checkForUpdates)
                    } label: {
                        if store.updateCheck == .checking {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Check for Updates")
                        }
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .disabled(store.updateCheck == .checking)
                }
            }
            Text("Updates are delivered through the Mac App Store. Automatic updates install them in the background; otherwise you'll see a badge here and in the panel.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section("Storage") {
            LabeledContent("History on disk") {
                Text(Formatting.bytes(store.storageFootprint))
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            Button(role: .destructive) {
                store.send(.clearHistoryTapped)
            } label: {
                Label("Clear History…", systemImage: "trash")
            }
        }
    }

    private var updateStatusText: String {
        switch store.updateCheck {
        case .idle: "Mac App Store"
        case .checking: "Checking…"
        case .upToDate: "You're on the latest version"
        case let .available(version): "Version \(version) is available"
        case .notListed: "This build isn't on the App Store yet"
        case let .failed(message): "Couldn't check: \(message)"
        }
    }
}
