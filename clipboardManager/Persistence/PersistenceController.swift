//
//  PersistenceController.swift
//  clipboardManager
//
//  Owns the Core Data stack. The store is opened once, migrated automatically
//  (v1 → v2 is purely additive, so lightweight migration applies). A store that is
//  damaged is moved aside with its pictures, never deleted, and a new one started.
//

import CoreData
import Foundation
import OSLog
import Synchronization

final class PersistenceController: @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.walhallaa.clipboardManager", category: "Persistence")

    let container: NSPersistentContainer
    private let loadTask: Task<(NSManagedObjectContext, URL?), any Error>
    /// One long-lived background context; every operation is serialized through `perform`.
    /// Only valid after `ready()` has returned, which every caller awaits first.
    nonisolated(unsafe) private var loadedContext: NSManagedObjectContext?
    var context: NSManagedObjectContext { loadedContext! }
    /// Where a damaged history was moved on this launch.
    private let backup = Mutex<URL?>(nil)
    var recoveredBackup: URL? { backup.withLock { $0 } }

    /// `directory` holds a separate store, for tests; nil is the app's own.
    init(inMemory: Bool = false, directory: URL? = nil) {
        let container = NSPersistentContainer(name: "ClipboardModel")
        if inMemory {
            container.persistentStoreDescriptions.first?.url = URL(fileURLWithPath: "/dev/null")
        }
        if let directory {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            container.persistentStoreDescriptions.first?.url = directory.appending(path: "ClipboardModel.sqlite")
        }
        for description in container.persistentStoreDescriptions {
            description.shouldMigrateStoreAutomatically = true
            description.shouldInferMappingModelAutomatically = true
            description.shouldAddStoreAsynchronously = false
        }
        self.container = container
        loadTask = Task.detached(priority: .userInitiated) {
            let moved = try await Self.load(container)
            let context = container.newBackgroundContext()
            context.mergePolicy = NSMergePolicy.mergeByPropertyObjectTrump
            context.undoManager = nil
            return (context, moved)
        }
    }

    /// Suspends until the persistent store is available.
    func ready() async throws {
        let (context, moved) = try await loadTask.value
        if loadedContext == nil {
            loadedContext = context
            backup.withLock { $0 = moved }
        }
    }

    /// Opens the store. Returns where the old one went if it had to be moved aside.
    private static func load(_ container: NSPersistentContainer) async throws -> URL? {
        do {
            try await loadStores(container)
            return nil
        } catch {
            // A full disk or a permission problem passes; the history is fine. Only a
            // file that can't ever be opened makes way, and it is kept.
            guard isDamaged(error), let url = container.persistentStoreDescriptions.first?.url else {
                logger.error("Store failed to load: \(error.localizedDescription)")
                throw error
            }
            logger.error("Store is damaged (\(error.localizedDescription)); moving it aside.")
            let moved = try moveAside(url)
            try await loadStores(container)
            return moved
        }
    }

    static func isDamaged(_ error: any Error) -> Bool {
        var chain: [NSError] = []
        var next: NSError? = error as NSError
        while let current = next, chain.count < 8 {
            chain.append(current)
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        let sqlite = chain.compactMap { error -> Int? in
            error.domain == NSSQLiteErrorDomain ? error.code : error.userInfo[NSSQLiteErrorDomain] as? Int
        }.map { $0 & 0xFF }
        // Busy, no permission, read-only, I/O error, disk full, can't open.
        if sqlite.contains(where: { [3, 5, 6, 8, 10, 13, 14, 23].contains($0) }) { return false }
        if chain.contains(where: { $0.domain == NSPOSIXErrorDomain }) { return false }
        if chain.contains(where: { $0.code == NSFileWriteOutOfSpaceError || $0.code == NSFileReadNoPermissionError }) { return false }
        // 11: malformed, 26: not a database.
        if sqlite.contains(where: { $0 == 11 || $0 == 26 }) { return true }
        return chain.contains { error in
            error.domain == NSCocoaErrorDomain
                && (error.code == NSFileReadCorruptFileError || (134_100...134_190).contains(error.code))
        }
    }

    private static func moveAside(_ store: URL) throws -> URL {
        let files = FileManager.default
        let folder = store.deletingLastPathComponent()
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted))
        let backup = folder.appending(path: "History Backup \(stamp)", directoryHint: .isDirectory)
        try files.createDirectory(at: backup, withIntermediateDirectories: true)
        let base = store.lastPathComponent
        for name in [base, base + "-wal", base + "-shm"] {
            let source = folder.appending(path: name)
            if files.fileExists(atPath: source.path) { try files.moveItem(at: source, to: backup.appending(path: name)) }
        }
        // The pictures too: the clean-up at launch removes any the new store doesn't know.
        let blobs = folder.appending(path: "ClipboardData", directoryHint: .isDirectory)
        if files.fileExists(atPath: blobs.path) {
            try files.moveItem(at: blobs, to: backup.appending(path: "ClipboardData"))
            for name in ["Images", "Thumbnails"] {
                try files.createDirectory(at: blobs.appending(path: name), withIntermediateDirectories: true)
            }
        }
        return backup
    }

    private static func loadStores(_ container: NSPersistentContainer) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            container.loadPersistentStores { _, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    var storeFileSize: Int64 {
        guard let url = container.persistentStoreDescriptions.first?.url else { return 0 }
        // Core Data names the sidecars "ClipboardModel.sqlite-wal" / "-shm".
        let candidates = [url.path, url.path + "-wal", url.path + "-shm"]
        return candidates.reduce(into: Int64(0)) { total, path in
            let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0
            total += size
        }
    }
}
