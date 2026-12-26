//
//  CloudSync.swift
//  clipboardManager
//
//  Keeps pins, folders, snippets and (optionally) history the same on every Mac,
//  through the user's own private iCloud database.
//
//  Losing data is the one thing sync must never do, so:
//  - Only an explicit deletion travels, as a marker on the record ("deletedAt").
//    A record that simply disappears from iCloud never removes anything here.
//  - Signing out, switching accounts or erasing the iCloud copy leaves this Mac alone.
//  - A change made here that isn't sent yet wins over an incoming one.
//  Sensitive items and files never leave the Mac (see `syncClip`).
//

import CloudKit
import ComposableArchitecture
import Foundation
import OSLog
import Security

enum SyncStatus: Equatable, Sendable {
    case off
    case syncing
    case upToDate(Date)
    case needsAccount
    case failed(String)
}

enum SyncEvent: Sendable {
    case status(SyncStatus)
    /// Rows changed underneath the panel; `inserted` may still want a title or thumbnail.
    case applied(inserted: [ClipboardItem])
    /// Sync can't go on as it is (another account, or erased from another Mac).
    case turnedOff
}

actor CloudSync: CKSyncEngineDelegate {
    private static let logger = Logger(subsystem: "com.walhallaa.clipboardManager", category: "Sync")
    static let containerID = "iCloud.com.walhallaa.clipboardManager"
    private static let tombstoneLifetime: TimeInterval = 30 * 24 * 3600

    private enum Kind: String { case clip = "Clip", folder = "Folder", snippet = "Snippet" }

    private struct Saved: Codable {
        var engine: CKSyncEngine.State.Serialization?
        /// Record names known to be in iCloud.
        var synced: Set<String> = []
        /// Deletions made on this Mac, and when.
        var tombstones: [String: Date] = [:]
        var snippetStamps: [UUID: Date] = [:]
        /// What the first upload covered: "pins" or "history".
        var uploaded: String?
    }

    private let store: ClipboardStore
    private let snippets: Shared<IdentifiedArrayOf<Snippet>>
    private let stateURL: URL
    private let zoneID: CKRecordZone.ID
    private let automatic: Bool

    private var saved = Saved()
    private var engine: CKSyncEngine?
    private var history = false
    private var changeTask: Task<Void, Never>?
    private var serverRecords: [CKRecord.ID: CKRecord] = [:]
    private var continuation: AsyncStream<SyncEvent>.Continuation?

    init(
        store: ClipboardStore, snippets: Shared<IdentifiedArrayOf<Snippet>>, stateURL: URL,
        zoneName: String = "Mahmut", automatic: Bool = true
    ) {
        self.store = store
        self.snippets = snippets
        self.stateURL = stateURL
        self.automatic = automatic
        zoneID = CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
    }

    /// Builds without the iCloud entitlement (unsigned CLI builds) would crash
    /// just by naming the container.
    static let isEntitled: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let value = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-container-identifiers" as CFString, nil)
        return (value as? [String])?.contains(containerID) == true
    }()

    // MARK: - Lifecycle

    func events() -> AsyncStream<SyncEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: SyncEvent.self)
        self.continuation = continuation
        return stream
    }

    func start(history: Bool) async {
        guard Self.isEntitled else {
            emit(.status(.failed("This copy of Mahmut can't use iCloud. Install it from the App Store.")))
            return
        }
        self.history = history
        let container = CKContainer(identifier: Self.containerID)
        do {
            guard try await container.accountStatus() == .available else {
                emit(.status(.needsAccount))
                return
            }
        } catch {
            emit(.status(.failed(Self.message(for: error))))
            return
        }
        emit(.status(.syncing))
        if engine == nil {
            if let data = try? Data(contentsOf: stateURL), let loaded = try? JSONDecoder().decode(Saved.self, from: data) { saved = loaded }
            var configuration = CKSyncEngine.Configuration(
                database: container.privateCloudDatabase, stateSerialization: saved.engine, delegate: self
            )
            configuration.automaticallySync = automatic
            let engine = CKSyncEngine(configuration)
            self.engine = engine
            // Only the first time: later, a missing zone means another Mac erased it.
            if saved.engine == nil { engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))]) }
            retireTombstones()
            let changes = store.changes.listen()
            changeTask = Task { [weak self] in
                for await change in changes { await self?.localChange(change) }
            }
        }
        let scope = history ? "history" : "pins"
        if saved.uploaded != scope {
            await enqueueEverything()
            saved.uploaded = scope
            persist()
        }
        snippetsChanged()
        guard automatic else { return }
        await syncNow()
    }

    /// Stops talking to iCloud. `forget` makes the next start look at everything again.
    func stop(forget: Bool) {
        changeTask?.cancel()
        changeTask = nil
        engine = nil
        serverRecords = [:]
        if forget {
            if let data = try? Data(contentsOf: stateURL), let loaded = try? JSONDecoder().decode(Saved.self, from: data) { saved = loaded }
            saved.uploaded = nil
            persist()
        }
        emit(.status(.off))
    }

    func syncNow() async {
        guard let engine else { return }
        do {
            try await engine.fetchChanges()
            try await engine.sendChanges()
            emit(.status(.upToDate(Date())))
        } catch {
            Self.logger.error("Sync failed: \(error.localizedDescription)")
            emit(.status(.failed(Self.message(for: error))))
        }
    }

    /// Deletes the iCloud copy. Every Mac keeps what it has and stops syncing.
    func eraseCloud() async throws {
        guard Self.isEntitled else { return }
        stop(forget: false)
        do {
            _ = try await CKContainer(identifier: Self.containerID).privateCloudDatabase.deleteRecordZone(withID: zoneID)
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {}
        saved = Saved()
        persist()
    }

    // MARK: - Local changes

    private func recordID(_ kind: Kind, _ id: UUID) -> CKRecord.ID {
        CKRecord.ID(recordName: "\(kind.rawValue)-\(id.uuidString)", zoneID: zoneID)
    }

    private func parse(_ id: CKRecord.ID) -> (Kind, UUID)? {
        guard id.zoneID.zoneName == zoneID.zoneName else { return nil }
        let parts = id.recordName.split(separator: "-", maxSplits: 1).map(String.init)
        guard parts.count == 2, let kind = Kind(rawValue: parts[0]), let uuid = UUID(uuidString: parts[1]) else { return nil }
        return (kind, uuid)
    }

    func localChange(_ change: StoreChange) {
        switch change {
        case let .saved(ids): enqueue(.clip, ids)
        case let .folderSaved(id): enqueue(.folder, [id])
        case let .deleted(ids): bury(.clip, ids)
        case let .folderDeleted(id): bury(.folder, [id])
        case let .expired(ids):
            // Tidy iCloud up too. Other Macs ignore records that just disappear.
            guard let engine else { return }
            for id in ids.map({ recordID(.clip, $0) }) {
                engine.state.remove(pendingRecordZoneChanges: [.saveRecord(id)])
                if saved.synced.remove(id.recordName) != nil {
                    engine.state.add(pendingRecordZoneChanges: [.deleteRecord(id)])
                }
            }
            persist()
        }
    }

    /// Compares the snippets with what was last synced.
    func snippetsChanged() {
        guard engine != nil else { return }
        let current = snippets.wrappedValue
        let edited = current.filter { saved.snippetStamps[$0.id] != $0.updatedAt }.map(\.id)
        let removed = saved.snippetStamps.keys.filter { current[id: $0] == nil }
        guard !edited.isEmpty || !removed.isEmpty else { return }
        for id in edited { saved.snippetStamps[id] = current[id: id]?.updatedAt }
        for id in removed { saved.snippetStamps[id] = nil }
        enqueue(.snippet, edited)
        bury(.snippet, Array(removed))
        persist()
    }

    private func enqueue(_ kind: Kind, _ ids: [UUID]) {
        guard let engine, !ids.isEmpty else { return }
        engine.state.add(pendingRecordZoneChanges: ids.map { .saveRecord(recordID(kind, $0)) })
    }

    private func bury(_ kind: Kind, _ ids: [UUID]) {
        guard let engine else { return }
        for id in ids.map({ recordID(kind, $0) }) {
            let isWaiting = engine.state.pendingRecordZoneChanges.contains(.saveRecord(id))
            guard saved.synced.contains(id.recordName) || isWaiting else { continue }
            saved.tombstones[id.recordName] = Date()
            engine.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
        }
        persist()
    }

    private func enqueueEverything() async {
        guard let candidates = try? await store.syncCandidates(history: history) else { return }
        enqueue(.folder, candidates.folders)
        enqueue(.clip, candidates.clips)
        enqueue(.snippet, snippets.wrappedValue.map(\.id))
    }

    /// Deletion markers have done their job after a month.
    private func retireTombstones() {
        let cutoff = Date().addingTimeInterval(-Self.tombstoneLifetime)
        let old = saved.tombstones.filter { $0.value < cutoff }.keys
        guard !old.isEmpty else { return }
        engine?.state.add(pendingRecordZoneChanges: old.map { .deleteRecord(CKRecord.ID(recordName: $0, zoneID: zoneID)) })
        for name in old { saved.tombstones[name] = nil }
        persist()
    }

    // MARK: - Sending

    func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let changes = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes) { id in
            if let record = await self.record(for: id) { return record }
            // Nothing to send (gone, sensitive or a file).
            syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(id)])
            return nil
        }
    }

    private func record(for id: CKRecord.ID) async -> CKRecord? {
        guard let (kind, uuid) = parse(id) else { return nil }
        let record = serverRecords[id] ?? CKRecord(recordType: kind.rawValue, recordID: id)
        if let deletedAt = saved.tombstones[id.recordName] {
            // Empty it: a deleted clip shouldn't leave its content behind.
            for key in record.encryptedValues.allKeys() { record.encryptedValues[key] = nil }
            for key in record.allKeys() { record[key] = nil }
            record["deletedAt"] = deletedAt
            return record
        }
        record["deletedAt"] = nil
        switch kind {
        case .clip:
            let known = saved.synced.contains(id.recordName)
            guard let clip = try? await store.syncClip(id: uuid, history: history, known: known) else {
                // Became sensitive after it was synced: take it out of iCloud.
                if known, let item = try? await store.item(id: uuid), item.isSensitive {
                    saved.synced.remove(id.recordName)
                    engine?.state.add(pendingRecordZoneChanges: [.deleteRecord(id)])
                    persist()
                }
                return nil
            }
            record["kind"] = clip.kind.rawValue
            record["timestamp"] = clip.timestamp
            record["isPinned"] = clip.isPinned ? 1 : 0
            record["folderID"] = clip.folderID?.uuidString
            record["parentID"] = clip.parentID?.uuidString
            record["memberIndex"] = clip.memberIndex
            record["memberKind"] = clip.memberKind
            record.encryptedValues["text"] = clip.text
            record.encryptedValues["richText"] = clip.richText
            record.encryptedValues["preview"] = clip.preview
            record.encryptedValues["linkTitle"] = clip.linkTitle
            record.encryptedValues["sourceName"] = clip.sourceName
            record.encryptedValues["sourceBundleID"] = clip.sourceBundleID
            record.encryptedValues["contentHash"] = clip.contentHash
            // A picture never changes, so it's uploaded once.
            if let file = clip.imageFile, record["image"] == nil { record["image"] = CKAsset(fileURL: file) }
        case .folder:
            guard let folder = try? await store.syncFolder(id: uuid) else { return nil }
            record["symbol"] = folder.symbol
            record["createdAt"] = folder.createdAt
            record["sortIndex"] = folder.sortIndex
            record.encryptedValues["name"] = folder.name
        case .snippet:
            guard let snippet = snippets.wrappedValue[id: uuid] else { return nil }
            record["updatedAt"] = snippet.updatedAt
            record.encryptedValues["title"] = snippet.title
            record.encryptedValues["body"] = snippet.body
        }
        return record
    }

    // MARK: - Engine events

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        // A late event from an engine that was already stopped.
        guard syncEngine === engine else { return }
        switch event {
        case let .stateUpdate(update):
            saved.engine = update.stateSerialization
            persist()

        case let .accountChange(change):
            switch change.changeType {
            case .signIn: break
            case .signOut, .switchAccounts:
                turnOff()
            @unknown default: break
            }

        case let .fetchedDatabaseChanges(changes):
            guard changes.deletions.contains(where: { $0.zoneID.zoneName == zoneID.zoneName }) else { return }
            turnOff()

        case let .fetchedRecordZoneChanges(changes):
            await apply(changes.modifications.map(\.record))
            for deletion in changes.deletions {
                saved.synced.remove(deletion.recordID.recordName)
                serverRecords[deletion.recordID] = nil
            }
            persist()

        case let .sentRecordZoneChanges(sent):
            handleSent(sent, engine: syncEngine)

        case .willFetchChanges, .willSendChanges:
            emit(.status(.syncing))

        case .didFetchChanges:
            if (try? await store.rehomeOrphans()) == true { emit(.applied(inserted: [])) }
            emit(.status(.upToDate(Date())))

        case .didSendChanges:
            emit(.status(lastSendProblem.map(SyncStatus.failed) ?? .upToDate(Date())))

        case .sentDatabaseChanges, .willFetchRecordZoneChanges, .didFetchRecordZoneChanges:
            break
        @unknown default:
            break
        }
    }

    private var lastSendProblem: String?

    private func handleSent(_ sent: CKSyncEngine.Event.SentRecordZoneChanges, engine: CKSyncEngine) {
        lastSendProblem = nil
        for record in sent.savedRecords {
            remember(record)
            if record["deletedAt"] == nil {
                saved.synced.insert(record.recordID.recordName)
            } else {
                saved.synced.remove(record.recordID.recordName)
            }
        }
        for failure in sent.failedRecordSaves {
            let id = failure.record.recordID
            switch failure.error.code {
            case .serverRecordChanged:
                // Already there: write this Mac's change on top of the current record.
                if let server = failure.error.serverRecord { remember(server) }
                engine.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
            case .zoneNotFound where !saved.synced.isEmpty, .userDeletedZone:
                // Erased from another Mac: don't quietly upload everything again.
                return turnOff()
            case .zoneNotFound:
                engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
                engine.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
            case .unknownItem:
                serverRecords[id] = nil
                engine.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
            case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable, .notAuthenticated, .operationCancelled, .requestRateLimited:
                break // The engine tries these again by itself.
            case .quotaExceeded:
                lastSendProblem = Self.message(for: failure.error)
            default:
                Self.logger.error("Record not saved: \(failure.error.localizedDescription)")
                lastSendProblem = Self.message(for: failure.error)
            }
        }
        persist()
    }

    private func apply(_ records: [CKRecord]) async {
        let waiting = Set(engine?.state.pendingRecordZoneChanges.compactMap { change -> CKRecord.ID? in
            if case let .saveRecord(id) = change { id } else { nil }
        } ?? [])
        var clips: [SyncClip] = [], folders: [SyncFolder] = [], incoming: [Snippet] = []
        var deletedClips: [UUID] = [], deletedFolders: [UUID] = [], deletedSnippets: [UUID] = []
        for record in records {
            guard let (kind, id) = parse(record.recordID) else { continue }
            remember(record)
            let isDeleted = record["deletedAt"] != nil
            if isDeleted { saved.synced.remove(record.recordID.recordName) } else { saved.synced.insert(record.recordID.recordName) }
            // This Mac changed it too and hasn't sent that yet: ours goes on top.
            if waiting.contains(record.recordID) { continue }
            // Deleted here; an older copy coming in must not bring it back.
            if saved.tombstones[record.recordID.recordName] != nil { continue }
            let hidden = record.encryptedValues
            switch kind {
            case .clip where isDeleted: deletedClips.append(id)
            case .folder where isDeleted: deletedFolders.append(id)
            case .snippet where isDeleted: deletedSnippets.append(id)
            case .clip:
                guard let kind = (record["kind"] as? String).flatMap(ClipboardKind.init(rawValue:)) else { continue }
                clips.append(SyncClip(
                    id: id, kind: kind, timestamp: record["timestamp"] as? Date ?? Date(),
                    isPinned: (record["isPinned"] as? Int) == 1,
                    folderID: (record["folderID"] as? String).flatMap(UUID.init(uuidString:)),
                    parentID: (record["parentID"] as? String).flatMap(UUID.init(uuidString:)),
                    memberIndex: record["memberIndex"] as? Int ?? 0, memberKind: record["memberKind"] as? String,
                    text: hidden["text"], richText: hidden["richText"], preview: hidden["preview"] ?? "",
                    linkTitle: hidden["linkTitle"], sourceName: hidden["sourceName"], sourceBundleID: hidden["sourceBundleID"],
                    contentHash: hidden["contentHash"] ?? "", imageFile: (record["image"] as? CKAsset)?.fileURL
                ))
            case .folder:
                folders.append(SyncFolder(
                    id: id, name: hidden["name"] ?? "Untitled", symbol: record["symbol"] as? String ?? "folder",
                    createdAt: record["createdAt"] as? Date ?? Date(), sortIndex: record["sortIndex"] as? Int ?? 0
                ))
            case .snippet:
                incoming.append(Snippet(id: id, title: hidden["title"] ?? "", body: hidden["body"] ?? "", updatedAt: record["updatedAt"] as? Date ?? Date()))
            }
        }
        do {
            let applied = try await store.applySync(clips: clips, folders: folders)
            let removed = try await store.applySyncDeletions(clips: deletedClips, folders: deletedFolders)
            if applied.changed || removed { emit(.applied(inserted: applied.inserted)) }
        } catch {
            Self.logger.error("Applying iCloud changes failed: \(error.localizedDescription)")
            emit(.status(.failed("Some changes from iCloud couldn't be saved on this Mac.")))
        }
        guard !incoming.isEmpty || !deletedSnippets.isEmpty else { return }
        // Stamped first, so writing them doesn't look like an edit made here.
        for snippet in incoming { saved.snippetStamps[snippet.id] = snippet.updatedAt }
        for id in deletedSnippets { saved.snippetStamps[id] = nil }
        let arrived = incoming, gone = deletedSnippets
        snippets.withLock { list in
            for snippet in arrived { list.updateOrAppend(snippet) }
            for id in gone { list.remove(id: id) }
        }
    }

    // MARK: - Helpers

    /// iCloud has nothing of ours any more. This Mac keeps everything it has.
    private func turnOff() {
        stop(forget: false)
        saved = Saved()
        persist()
        emit(.turnedOff)
    }

    private func remember(_ record: CKRecord) {
        if serverRecords.count > 500 { serverRecords.removeAll(keepingCapacity: true) }
        serverRecords[record.recordID] = record
    }

    private func persist() {
        do {
            try FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(saved).write(to: stateURL, options: .atomic)
        } catch {
            Self.logger.error("Sync state not saved: \(error.localizedDescription)")
        }
    }

    private func emit(_ event: SyncEvent) { continuation?.yield(event) }

    private static func message(for error: any Error) -> String {
        switch (error as? CKError)?.code {
        case .quotaExceeded: "Your iCloud storage is full."
        case .networkFailure, .networkUnavailable: "No connection. Syncing continues when you're back online."
        case .notAuthenticated: "Sign in to iCloud in System Settings."
        default: "iCloud isn't answering right now. Mahmut keeps trying."
        }
    }
}
