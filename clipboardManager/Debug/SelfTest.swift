//
//  SelfTest.swift
//  clipboardManager
//
//  Debug builds only: MAHMUT_SELF_TEST=1 checks the logic against temporary
//  stores, never the real history or clipboard, prints the results and quits.
//

#if DEBUG
import AppKit
import ComposableArchitecture
import Foundation

@MainActor
enum SelfTest {
    private static var failures = 0, checks = 0

    private static func expect(_ condition: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
        checks += 1
        if !condition { failures += 1 }
        print(condition ? "ok   \(name)" : "FAIL \(name) \(detail())")
    }

    private static func equal<T: Equatable>(_ actual: T, _ expected: T, _ name: String) {
        expect(actual == expected, name, "got \(actual), expected \(expected)")
    }

    private static func wait(_ name: String, _ condition: () -> Bool) async {
        for _ in 0..<150 {
            if condition() { return expect(true, name) }
            try? await Task.sleep(for: .milliseconds(20))
        }
        expect(false, name, "timed out")
    }

    static func run() async -> Bool {
        let root = FileManager.default.temporaryDirectory.appending(path: "mahmut-self-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        calculator()
        secrets()
        snippets()
        transforms()
        search()
        do {
            try await store(root.appending(path: "store"))
            try await sync(root.appending(path: "sync"))
            try await recovery(root.appending(path: "recovery"))
        } catch { expect(false, "store tests threw", "\(error)") }
        await queue()
        await onboarding()
        await history()
        print("\(checks) checks, \(failures) failed")
        return failures == 0
    }

    // MARK: - Pure logic

    private static func calculator() {
        let cases: [(String, String, String?)] = [
            ("555-123-4567", ".", nil), ("1-800-555-0199", ".", nil), ("978-3-16-148410-0", ".", nil), ("+1 (800) 555-0199", ".", nil),
            ("555 123-4567", ".", nil), ("3-4", ".", nil), ("2026-12-26", ".", nil), ("-5", ".", nil), ("42", ".", nil),
            ("1,000 + 500", ".", "1500"), ("1,200*2", ".", "2400"), ("1,000 + 500", ",", nil), ("1.000 + 500", ",", nil),
            ("7,5 * 2", ".", "15"), ("1,000.5 + 1", ".", "1001.5"), ("1.000,5 + 1", ",", "1001.5"), ("1,234,567 + 1", ",", "1234568"),
            ("10 - 3", ".", "7"), ("2+3*4", ".", "14"), ("(2+3)*4", ".", "20"), ("2^10", ".", "1024"), ("12.5*4", ".", "50"), ("0,125*8", ".", "1"),
        ]
        for (text, separator, expected) in cases {
            equal(Calculator.evaluate(text, decimalSeparator: separator), expected, "sum “\(text)” (\(separator))")
        }
    }

    private static func secrets() {
        let env = "AWS_A=AKIAIOSFODNN7EXAMPLE\nAWS_B=AKIAI44QH8DHBEXAMPLE\npassword=hunter2hunter2"
        let masked = SensitiveContent.detect(in: env)
        equal(masked?.kind, .apiKey, "env file is a key")
        expect(["FODNN7", "4QH8DH", "hunter2"].allSatisfy { masked?.masked.contains($0) == false }, "every secret in a file is masked", masked?.masked ?? "nil")
        let cards = SensitiveContent.detect(in: "4242 4242 4242 4242 and 5555 5555 5555 4444")
        expect(cards?.masked.contains("4242 4242") == false && cards?.masked.contains("5555") == false, "both cards are masked", cards?.masked ?? "nil")
        equal(cards?.detail, "Visa", "first card names the item")
        equal(SensitiveContent.detect(in: "Lunch at 12:30 with the team")?.kind, nil, "plain text isn't sensitive")
        equal(SensitiveContent.detect(in: "DE89 3704 0044 0532 0130 00")?.kind, .iban, "IBAN")
    }

    private static func snippets() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        equal(SnippetTemplate.questions(in: "Hi {ask:Name}, {ask:City} {ask:Name}"), ["Name", "City"], "blanks once, in order")
        equal(SnippetTemplate.render("Hi {ask:Name}: {clipboard}", answers: ["Name": "{date}"], clipboard: "{time}", now: now), "Hi {date}: {time}", "values aren't read as placeholders")
        equal(SnippetTemplate.render("{nope} { } {}", answers: [:], clipboard: nil, now: now), "{nope} { } {}", "other braces are left alone")
        expect(SnippetTemplate.render("{date+7}", answers: [:], clipboard: nil, now: now) != SnippetTemplate.render("{date}", answers: [:], clipboard: nil, now: now), "date offset")
    }

    private static func transforms() {
        for transform in TextTransform.allCases {
            let result = transform.apply(to: "b line\na line\na line")
            print("     \(transform.rawValue): \(result.map { String($0.prefix(60)).debugDescription } ?? "nil")")
        }
        expect(TextTransform.basic.allSatisfy { !$0.isPro } && TextTransform.pro.allSatisfy(\.isPro), "transform tiers")
        equal(Set(TextTransform.basic + TextTransform.pro).count, TextTransform.allCases.count, "every transform is listed once")
    }

    private static func search() {
        let query = SearchQuery("from:Safari type:link is:pinned invoice 2026")
        equal(query.app, "Safari", "from:")
        equal(query.kinds, [.url], "type:")
        expect(query.pinnedOnly, "is:pinned")
        equal(query.terms, ["invoice", "2026"], "words")
        expect(SearchQuery("from:").isEmpty, "unfinished filter is ignored")
        equal(SearchQuery("https://example.com 12:30").terms, ["https://example.com", "12:30"], "colons in words")
    }

    // MARK: - Store

    private static func makeStore(_ directory: URL) -> ClipboardStore {
        ClipboardStore(persistence: PersistenceController(directory: directory), blobs: BlobStore(root: directory.appending(path: "ClipboardData")))
    }

    private static func add(_ text: String, to store: ClipboardStore, app: String = "Notes") async throws -> ClipboardItem {
        let snapshot = PasteboardSnapshot.test(text, source: SourceApp(name: app, bundleID: "com.example.\(app)"))
        guard case let .inserted(item) = try await store.ingest(snapshot, options: IngestOptions()) else { throw CancellationError() }
        return item
    }

    private static func store(_ directory: URL) async throws {
        let store = makeStore(directory)
        _ = try await store.prepare()
        let note = try await add("Meeting notes for the launch", to: store)
        let link = try await add("https://example.com/page", to: store, app: "Safari")
        equal(try await store.load(ItemQuery(search: "from:safari")).map(\.id), [link.id], "search by app")
        equal(try await store.load(ItemQuery(search: "type:text launch")).map(\.id), [note.id], "search by type and word")
        try await store.setPinned(id: note.id, true)
        equal(try await store.load(ItemQuery(search: "is:pinned")).map(\.id), [note.id], "search pinned")

        equal(try await store.updateText(id: note.id, "https://example.org")?.kind, .url, "an edited note can become a link")
        equal(try await store.updateText(id: note.id, "card 4242 4242 4242 4242")?.isSensitive, true, "an edit is checked for secrets")
        equal(try await store.payload(for: note.id)?.text, "card 4242 4242 4242 4242", "an edit keeps the real text")

        // Old items don't vanish the moment they're unpinned or marked.
        try await store.setPinned(id: note.id, false)
        let removed = try await store.prune(RetentionPolicy(retainCount: 50, maxAgeHours: 48, sensitiveMaxAgeMinutes: 60))
        equal(removed, [], "unpinning restarts the clock")
    }

    private static func sync(_ directory: URL) async throws {
        let a = makeStore(directory.appending(path: "a")), b = makeStore(directory.appending(path: "b"))
        _ = try await a.prepare(); _ = try await b.prepare()
        let plain = try await add("Shared note", to: a)
        let secret = try await add("password: correct-horse", to: a)
        let folder = try await a.createFolder(named: "Work")
        try await a.moveItem(id: plain.id, toFolder: folder.id)
        expect(try await a.syncClip(id: secret.id, history: true, known: true) == nil, "sensitive items never sync")
        let loose = try await add("Only history", to: a)
        expect(try await a.syncClip(id: loose.id, history: false, known: false) == nil, "history stays unless asked for")

        guard let clip = try await a.syncClip(id: plain.id, history: false, known: false), let sent = try await a.syncFolder(id: folder.id) else {
            return expect(false, "clip exports")
        }
        expect(try await b.applySync(clips: [clip], folders: [sent]).changed, "clip arrives")
        equal(try await b.load(ItemQuery(scope: .folder(folder.id))).map(\.preview), ["Shared note"], "in its folder")
        _ = try await b.applySync(clips: [clip], folders: [sent])
        equal(try await b.load(ItemQuery(scope: .folder(folder.id))).count, 1, "arriving twice makes one")

        _ = try await b.setSensitive(id: plain.id, true)
        _ = try await b.applySync(clips: [clip], folders: [])
        equal(try await b.item(id: plain.id)?.isSensitive, true, "a mask made here stays")

        _ = try await b.applySyncDeletions(clips: [], folders: [folder.id])
        expect(try await b.rehomeOrphans(), "items outlive their folder")
        equal(try await b.load(ItemQuery()).map(\.id), [plain.id], "and show in History")
        _ = try await b.applySyncDeletions(clips: [plain.id], folders: [])
        equal(try await b.load(ItemQuery()).count, 0, "a deletion travels")

        let same = try await add("Copied on both", to: a), twin = try await add("Copied on both", to: b)
        if let clip = try await a.syncClip(id: same.id, history: true, known: false) {
            _ = try await b.applySync(clips: [clip], folders: [])
            equal(try await b.load(ItemQuery()).map(\.id), [twin.id], "the same copy on both Macs is one item")
        }
    }

    /// MAHMUT_SYNC_TEST=1 on a signed build: two "Macs" with their own stores, one
    /// throwaway zone in the real iCloud account, removed at the end.
    static func runSync() async -> Bool {
        let root = FileManager.default.temporaryDirectory.appending(path: "mahmut-sync-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let zone = "MahmutTest-\(UUID().uuidString)"
        let a = makeStore(root.appending(path: "a")), b = makeStore(root.appending(path: "b"))
        let aSnippets = Shared(value: IdentifiedArrayOf<Snippet>()), bSnippets = Shared(value: IdentifiedArrayOf<Snippet>())
        let macA = CloudSync(store: a, snippets: aSnippets, stateURL: root.appending(path: "a.json"), zoneName: zone, automatic: false)
        let macB = CloudSync(store: b, snippets: bSnippets, stateURL: root.appending(path: "b.json"), zoneName: zone, automatic: false)
        let turnedOff = LockIsolated(false)
        let events = Task {
            for await event in await macB.events() {
                if case .turnedOff = event { turnedOff.setValue(true) }
                if case let .status(.failed(message)) = event { print("     B: \(message)") }
            }
        }
        let aEvents = Task {
            for await event in await macA.events() { if case let .status(status) = event, status != .syncing { print("     A: \(status)") } }
        }
        defer { events.cancel(); aEvents.cancel() }
        do {
            _ = try await a.prepare(); _ = try await b.prepare()
            let folder = try await a.createFolder(named: "Work")
            let note = try await add("Pinned note", to: a)
            try await a.setPinned(id: note.id, true)
            let filed = try await add("Filed note", to: a)
            try await a.moveItem(id: filed.id, toFolder: folder.id)
            let secret = try await add("password: correct-horse", to: a)
            try await a.setPinned(id: secret.id, true)
            _ = try await add("Only history", to: a)
            aSnippets.withLock { _ = $0.append(Snippet(title: "Hello", body: "Hi {ask:Name}")) }

            await macA.start(history: false); await macA.syncNow()
            await macB.start(history: false); await macB.syncNow()
            equal(Set(try await b.load(ItemQuery()).map(\.preview)), ["Pinned note"], "pins arrive; secrets and history don't")
            equal(try await b.load(ItemQuery(scope: .folder(folder.id))).map(\.preview), ["Filed note"], "folders arrive")
            equal(bSnippets.wrappedValue.map(\.title), ["Hello"], "snippets arrive")

            _ = try await b.updateText(id: note.id, "Pinned note, edited on B")
            try await Task.sleep(for: .milliseconds(300))
            await macB.syncNow(); await macA.syncNow()
            equal(try await a.payload(for: note.id)?.text, "Pinned note, edited on B", "an edit travels back")

            // Pictures, groups, formatting and link titles. Also writes every field once,
            // so the development schema is complete before it's deployed to production.
            var pictures: [UUID] = []
            for color in [NSColor.systemRed, .systemBlue] {
                guard case let .inserted(item) = try await a.ingest(.test(color), options: IngestOptions()) else { throw CancellationError() }
                pictures.append(item.id)
            }
            guard case let .inserted(group) = try await a.merge(ids: pictures, folderID: folder.id) else { throw CancellationError() }
            var rich = PasteboardSnapshot.test("Bold words", source: SourceApp(name: "Notes", bundleID: "com.example.Notes"))
            rich.rtf = NSAttributedString(string: "Bold words", attributes: [.font: NSFont.boldSystemFont(ofSize: 14)]).rtf(from: NSRange(location: 0, length: 10))
            guard case let .inserted(bold) = try await a.ingest(rich, options: IngestOptions()) else { throw CancellationError() }
            try await a.setPinned(id: bold.id, true)
            let link = try await add("https://example.com/titled", to: a)
            _ = try await a.setLinkMetadata(LinkMetadata(title: "A title"), for: link.id)
            try await a.setPinned(id: link.id, true)
            let scrap = try await a.createFolder(named: "Scrap")
            try await Task.sleep(for: .milliseconds(300))
            await macA.syncNow(); await macB.syncNow()
            let arrived = try await b.item(id: group.id)
            equal(arrived?.members.count, 2, "a group arrives with its pieces")
            expect(arrived?.members.allSatisfy { $0.imagePath != nil && $0.thumbnailPath != nil } == true, "pictures arrive with thumbnails")
            expect(try await b.payload(for: bold.id)?.richText != nil, "formatting arrives")
            equal(try await b.item(id: link.id)?.linkTitle, "A title", "link titles arrive")

            try await a.deleteFolder(id: scrap.id, strategy: .moveItemsToHistory)
            aSnippets.withLock { $0.removeAll() }
            await macA.snippetsChanged()
            for id in [group.id, bold.id, link.id] { try await a.delete(ids: [id]) }
            try await Task.sleep(for: .milliseconds(300))
            await macA.syncNow(); await macB.syncNow()
            equal(try await b.folders().map(\.name), ["Work"], "a deleted folder goes everywhere")
            equal(bSnippets.wrappedValue.count, 0, "a deleted snippet too")
            let goneGroup = try await b.item(id: group.id), gonePiece = try await b.item(id: pictures[0])
            expect(goneGroup == nil && gonePiece == nil, "a deleted group takes its pieces")

            // Both change the same item before either syncs.
            try await a.setPinned(id: note.id, false)
            _ = try await b.updateText(id: note.id, "Edited again")
            try await Task.sleep(for: .milliseconds(300))
            await macA.syncNow(); await macB.syncNow(); await macB.syncNow(); await macA.syncNow()
            let onA = try await a.payload(for: note.id)?.text, onB = try await b.payload(for: note.id)?.text
            expect(onA == onB && onA != nil, "a conflict ends the same on both", "\(onA ?? "nil") / \(onB ?? "nil")")

            try await a.delete(ids: [filed.id])
            try await Task.sleep(for: .milliseconds(300))
            await macA.syncNow(); await macB.syncNow()
            expect(try await b.item(id: filed.id) == nil, "a deletion travels")

            // Marked sensitive after syncing: leaves iCloud, stays on both Macs.
            _ = try await a.setSensitive(id: note.id, true)
            try await Task.sleep(for: .milliseconds(300))
            await macA.syncNow(); await macA.syncNow(); await macB.syncNow()
            expect(try await b.item(id: note.id) != nil, "a record that disappears deletes nothing")

            // A fresh Mac sees only what should be there.
            let c = makeStore(root.appending(path: "c")); _ = try await c.prepare()
            let macC = CloudSync(store: c, snippets: Shared(value: []), stateURL: root.appending(path: "c.json"), zoneName: zone, automatic: false)
            await macC.start(history: false); await macC.syncNow()
            equal(try await c.load(ItemQuery()).count, 0, "nothing deleted or sensitive reaches a new Mac")
            equal(try await c.folders().map(\.name), ["Work"], "the folder does")

            let before = try await b.load(ItemQuery()).count
            try await macA.eraseCloud()
            await macB.syncNow()
            await wait("the other Mac stops syncing after an erase") { turnedOff.value }
            equal(try await b.load(ItemQuery()).count, before, "and keeps its items")
        } catch { expect(false, "sync test threw", "\(error)") }
        try? await macA.eraseCloud()
        print("\(checks) checks, \(failures) failed")
        return failures == 0
    }

    private static func recovery(_ directory: URL) async throws {
        try FileManager.default.createDirectory(at: directory.appending(path: "ClipboardData/Images"), withIntermediateDirectories: true)
        try Data("not a database, just some text that is long enough to be read".utf8).write(to: directory.appending(path: "ClipboardModel.sqlite"))
        try Data("picture".utf8).write(to: directory.appending(path: "ClipboardData/Images/one.png"))
        let store = makeStore(directory)
        let backup = try await store.prepare()
        expect(backup != nil, "a damaged store is moved aside")
        if let backup {
            expect(FileManager.default.fileExists(atPath: backup.appending(path: "ClipboardModel.sqlite").path), "the old file is kept")
            expect(FileManager.default.fileExists(atPath: backup.appending(path: "ClipboardData/Images/one.png").path), "with its pictures")
        }
        _ = try await add("Works again", to: store)
        let full = NSError(domain: NSCocoaErrorDomain, code: 134_110, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSSQLiteErrorDomain, code: 13)])
        expect(!PersistenceController.isDamaged(full), "a full disk isn't damage")
    }

    // MARK: - Reducers

    private static func queue() async {
        let count = LockIsolated(0), written = LockIsolated<[String]>([])
        let ids = (0..<5).map { _ in UUID() }
        let store = Store(initialState: PasteQueueFeature.State()) { PasteQueueFeature() } withDependencies: {
            $0.queueHUD = .previewValue
            $0.workspace = .previewValue
            $0.continuousClock = ContinuousClock()
            $0.pasteObserver = .previewValue
            $0.paste = PasteClient(
                write: { payload, _, _ in count.withValue { $0 += 1 }; written.withValue { $0.append(payload.text ?? "") } },
                simulatePaste: { true }, isAccessibilityTrusted: { true }, requestAccessibility: {},
                changeCount: { count.value }, currentText: { nil }
            )
            $0.clipboardStore.item = { id in ClipboardItem.test(id: id, text: "clip \(ids.firstIndex(of: id) ?? 9)") }
            $0.clipboardStore.payload = { id in ClipboardPayload(kind: .text, text: "clip \(ids.firstIndex(of: id) ?? 9)") }
        }
        store.send(.enqueue(ids))
        await wait("queue loads the first clip") { store.loadedChangeCount != nil }
        equal(store.entries.count, ProLimits.queueItems, "queue limit without Pro")
        equal(store.leftOut, 2, "the rest is counted")
        store.send(.pasteObserved)
        store.send(.pasteObserved)
        await wait("⌘V moves on once") { store.index == 1 && store.loadedChangeCount != nil }
        equal(written.value, ["clip 0", "clip 1"], "clips are written in order")

        count.withValue { $0 += 1 } // Something else was copied.
        store.send(.pasteObserved)
        await wait("a foreign copy doesn't move the queue") { written.value.count == 3 }
        equal(store.index, 1, "still on the second")
        equal(written.value.last, "clip 1", "which is put back")
        await wait("reloaded") { store.loadedChangeCount == count.value }
        store.send(.nextTapped)
        await wait("skip") { store.index == 2 && store.loadedChangeCount != nil }
        store.send(.pasteObserved)
        await wait("queue finishes") { store.isFinished }
        await wait("and closes") { !store.isActive }
    }

    private static func onboarding() async {
        let store = withDependencies {
            $0.defaultAppStorage = UserDefaults(suiteName: "mahmut-self-test-\(UUID().uuidString)")!
        } operation: {
            Store(initialState: OnboardingFeature.State()) { OnboardingFeature() } withDependencies: {
                $0.workspace = .previewValue
                $0.paste = .previewValue
                $0.launchAtLogin = .previewValue
                $0.continuousClock = ContinuousClock()
            }
        }
        store.send(.windowVisibilityChanged(true))
        store.send(.next); store.send(.next)
        equal(store.step, .files, "guide moves on")
        equal(store.savedStep, OnboardingFeature.State.Step.files.rawValue, "and remembers where")
        store.send(.windowVisibilityChanged(true))
        equal(store.step, .files, "opening it again doesn't start over")
        store.send(.windowVisibilityChanged(false))
        expect(store.hasCompletedOnboarding && store.savedStep == 0, "closing it by hand is an answer")
        store.send(.windowVisibilityChanged(true))
        equal(store.step, .welcome, "a replay starts at the beginning")
        store.send(.next); store.send(.next)
        equal(store.savedStep, 2, "a replay also survives a restart")
        store.send(.next); store.send(.next)
        expect(store.step == .done && store.savedStep == 0, "reaching the end is finishing")
        store.send(.windowVisibilityChanged(false))
    }

    private static func history() async {
        let old = ClipboardItem.test(id: UUID(), text: "old"), new = ClipboardItem.test(id: UUID(), text: "new")
        let store = Store(initialState: HistoryFeature.State()) { HistoryFeature() } withDependencies: {
            $0.panel = .previewValue
            $0.workspace = .previewValue
            $0.paste = .previewValue
            $0.continuousClock = ContinuousClock()
            $0.clipboardStore.folders = { [] }
            $0.clipboardStore.load = { query in query.search.isEmpty ? [new, old] : [old] }
        }
        store.send(.present)
        await wait("panel opens") { store.isPresented && store.items.count == 2 }
        store.send(.binding(.set(\.searchText, "old")))
        await wait("search narrows") { store.items.map(\.id) == [old.id] }
        store.send(.dismiss(.userDismissed))
        store.send(.present)
        expect(store.selectedID != old.id, "an old match isn't offered on reopening")
        await wait("the newest item is selected") { store.selectedID == new.id }
        // ⌘-click a card, then again: one mark is left, on the other card.
        store.send(.toggleMark(old.id)); store.send(.toggleMark(old.id))
        store.send(.keyCommand(.deleteSelected))
        await wait("delete removes the selected card, not a lone mark") { store.items.map(\.id) == [new.id] }
    }
}

private extension PasteboardSnapshot {
    /// Read from a pasteboard of its own, not the one in use.
    @MainActor
    static func test(_ text: String, source: SourceApp) -> PasteboardSnapshot {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        var snapshot = PasteboardSnapshot(pasteboard: pasteboard)!
        snapshot.source = source
        return snapshot
    }
}

private extension PasteboardSnapshot {
    @MainActor
    static func test(_ color: NSColor) -> PasteboardSnapshot {
        var snapshot = test("", source: SourceApp(name: "Preview", bundleID: "com.example.Preview"))
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 48, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        color.setFill()
        NSRect(x: 0, y: 0, width: 64, height: 48).fill()
        NSGraphicsContext.restoreGraphicsState()
        snapshot.string = nil
        snapshot.images = [bitmap.representation(using: .png, properties: [:])!]
        return snapshot
    }
}

private extension ClipboardItem {
    static func test(id: UUID, text: String) -> ClipboardItem {
        ClipboardItem(
            id: id, kind: .text, timestamp: Date(), isPinned: false, preview: text, source: SourceApp(name: "Notes", bundleID: "com.example.Notes"),
            byteCount: Int64(text.utf8.count), contentHash: text, isFileAvailable: true
        )
    }
}
#endif
