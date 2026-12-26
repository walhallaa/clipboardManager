//
//  ClipboardStore+Sync.swift
//  clipboardManager
//
//  Reads rows for iCloud and applies what other Macs changed. Nothing here
//  reports to the change feed, so an applied change is never sent back.
//

import CoreData
import Foundation

/// A clip as it travels: everything needed to rebuild the row on another Mac.
struct SyncClip: Equatable, Sendable {
    var id: UUID
    var kind: ClipboardKind
    var timestamp: Date
    var isPinned: Bool
    var folderID: UUID?
    var parentID: UUID?
    var memberIndex: Int
    var memberKind: String?
    var text: String?
    var richText: Data?
    var preview: String
    var linkTitle: String?
    var sourceName: String?
    var sourceBundleID: String?
    var contentHash: String
    /// The stored PNG: read when sending, a downloaded file when receiving.
    var imageFile: URL?
}

struct SyncFolder: Equatable, Sendable {
    var id: UUID
    var name: String
    var symbol: String
    var createdAt: Date
    var sortIndex: Int
}

struct SyncApplied: Sendable {
    /// Links and images that arrived without their title or thumbnail.
    var inserted: [ClipboardItem] = []
    var changed = false
}

extension ClipboardStore {
    private static let maxTextBytes = 700_000
    private static let maxRichTextBytes = 200_000

    /// The clip to send, or nil when it must stay on this Mac: sensitive content,
    /// files (only a path is kept, useless elsewhere) and very long text.
    /// With `history` off only pinned items and folders go up. An item that was
    /// `known` to iCloud keeps updating, so unpinning reaches the other Macs.
    func syncClip(id: UUID, history: Bool, known: Bool) async throws -> SyncClip? {
        try await persistence.ready()
        return try await context.perform { [self] in
            guard let entity = try fetchEntity(id: id) else { return nil }
            let parent = try entity.parentID.flatMap { try fetchEntity(id: $0) }
            let owner = parent ?? entity
            guard history || known || owner.isPinned || owner.folderID != nil else { return nil }
            guard try withMembers([owner]).allSatisfy(Self.canLeaveThisMac) else { return nil }
            guard let kind = ClipboardKind(rawValue: entity.type ?? "") else { return nil }
            return SyncClip(
                id: id, kind: kind, timestamp: entity.timestamp ?? Date(), isPinned: entity.isPinned,
                folderID: entity.folderID, parentID: entity.parentID, memberIndex: Int(entity.memberIndex),
                memberKind: entity.memberKind, text: entity.text,
                richText: entity.richTextData.flatMap { $0.count <= Self.maxRichTextBytes ? $0 : nil },
                preview: entity.previewText ?? "", linkTitle: entity.linkTitle,
                sourceName: entity.sourceAppName, sourceBundleID: entity.sourceBundleID,
                contentHash: entity.contentHash ?? "", imageFile: entity.imagePath.map(blobs.imageURL(for:))
            )
        }
    }

    private static func canLeaveThisMac(_ entity: ClipboardEntity) -> Bool {
        guard entity.sensitivity == nil, let kind = ClipboardKind(rawValue: entity.type ?? "") else { return false }
        if kind.isFileBacked { return false }
        if kind == .image, entity.imagePath == nil { return false }
        return (entity.text?.utf8.count ?? 0) <= maxTextBytes
    }

    func syncFolder(id: UUID) async throws -> SyncFolder? {
        try await persistence.ready()
        return try await context.perform { [self] in
            guard let folder = try fetchFolder(id: id) else { return nil }
            return SyncFolder(id: id, name: folder.name ?? "Untitled", symbol: folder.symbol ?? "folder",
                              createdAt: folder.createdAt ?? Date(), sortIndex: Int(folder.sortIndex))
        }
    }

    /// Everything that could go up, for the first sync. `syncClip` has the last word.
    func syncCandidates(history: Bool) async throws -> (clips: [UUID], folders: [UUID]) {
        try await persistence.ready()
        return try await context.perform { [self] in
            let request: NSFetchRequest<ClipboardEntity> = ClipboardEntity.fetchRequest()
            request.predicate = history
                ? NSPredicate(format: "parentID == nil AND sensitivity == nil")
                : NSPredicate(format: "parentID == nil AND sensitivity == nil AND (isPinned == YES OR folderID != nil)")
            let clips = try withMembers(context.fetch(request)).compactMap(\.id)
            let folders = try context.fetch(FolderEntity.fetchRequest() as NSFetchRequest<FolderEntity>).compactMap(\.id)
            return (clips, folders)
        }
    }

    // MARK: - Applying changes from other Macs

    func applySync(clips: [SyncClip], folders: [SyncFolder]) async throws -> SyncApplied {
        try await persistence.ready()
        // Pictures are written before the row that points at them.
        var images: [UUID: BlobStore.StoredImage] = [:]
        let existing = try await existingImageIDs(among: clips.filter { $0.kind == .image }.map(\.id))
        for clip in clips where clip.kind == .image && !existing.contains(clip.id) {
            guard let file = clip.imageFile, let data = try? Data(contentsOf: file) else { continue }
            images[clip.id] = try? blobs.storeImage(data, id: clip.id)
        }
        let stored = images
        return try await context.perform { [self] in
            var applied = SyncApplied()
            for incoming in folders {
                let folder = try fetchFolder(id: incoming.id) ?? FolderEntity(context: context)
                folder.id = incoming.id
                folder.name = incoming.name
                folder.symbol = incoming.symbol
                folder.createdAt = incoming.createdAt
                folder.sortIndex = Int32(incoming.sortIndex)
                applied.changed = true
            }
            for clip in clips {
                if let entity = try fetchEntity(id: clip.id) {
                    // Marked sensitive here: keep it masked, whatever the other Mac says.
                    guard entity.sensitivity == nil else { continue }
                    update(entity, from: clip)
                    applied.changed = true
                    continue
                }
                // The same thing copied on both Macs (Universal Clipboard): one is enough.
                if clip.parentID == nil, clip.folderID == nil, !clip.isPinned, !clip.contentHash.isEmpty,
                   try existingIDNow(hash: clip.contentHash) != nil {
                    if let image = stored[clip.id] { blobs.remove(imageName: image.imageName, thumbnailName: image.thumbnailName) }
                    continue
                }
                if clip.kind == .image, stored[clip.id] == nil { continue }
                let entity = ClipboardEntity(context: context)
                entity.id = clip.id
                update(entity, from: clip)
                if let image = stored[clip.id] {
                    entity.imagePath = image.imageName
                    entity.thumbnailPath = image.thumbnailName
                    entity.pixelWidth = Int32(image.pixelSize.width)
                    entity.pixelHeight = Int32(image.pixelSize.height)
                    entity.byteCount = image.byteCount
                }
                applied.inserted.append(ClipboardItem(entity: entity))
                applied.changed = true
            }
            if context.hasChanges { try context.save() }
            return applied
        }
    }

    private func existingImageIDs(among ids: [UUID]) async throws -> Set<UUID> {
        guard !ids.isEmpty else { return [] }
        return try await context.perform { [self] in
            let request: NSFetchRequest<ClipboardEntity> = ClipboardEntity.fetchRequest()
            request.predicate = NSPredicate(format: "id IN %@", ids)
            return Set(try context.fetch(request).compactMap(\.id))
        }
    }

    private func update(_ entity: ClipboardEntity, from clip: SyncClip) {
        entity.type = clip.kind.rawValue
        entity.timestamp = clip.timestamp
        entity.isPinned = clip.isPinned
        entity.folderID = clip.folderID
        entity.parentID = clip.parentID
        entity.memberIndex = Int32(clip.memberIndex)
        entity.memberKind = clip.memberKind
        entity.text = clip.text
        entity.richTextData = clip.richText
        entity.previewText = clip.preview
        entity.contentDescriptionString = clip.preview
        entity.linkTitle = clip.linkTitle ?? entity.linkTitle
        entity.sourceAppName = clip.sourceName
        entity.sourceBundleID = clip.sourceBundleID
        entity.contentHash = clip.contentHash
        if clip.kind != .image { entity.byteCount = Int64(clip.text?.utf8.count ?? 0) }
    }

    /// Clips and folders the user deleted on another Mac. What was in a deleted
    /// folder and isn't deleted itself moves to History instead of vanishing.
    func applySyncDeletions(clips: [UUID], folders: [UUID]) async throws -> Bool {
        guard !clips.isEmpty || !folders.isEmpty else { return false }
        try await persistence.ready()
        let files: [(String?, String?, String?)] = try await context.perform { [self] in
            let request: NSFetchRequest<ClipboardEntity> = ClipboardEntity.fetchRequest()
            request.predicate = NSPredicate(format: "id IN %@", clips)
            let doomed = try withMembers(context.fetch(request))
            let files = Self.blobNames(doomed)
            doomed.forEach(context.delete)
            for id in folders { if let folder = try fetchFolder(id: id) { context.delete(folder) } }
            if context.hasChanges { try context.save() }
            return files
        }
        removeBlobs(files)
        return true
    }

    /// Items whose folder doesn't exist would be invisible: bring them to History,
    /// dated now so the history limits don't remove them straight away.
    func rehomeOrphans() async throws -> Bool {
        try await persistence.ready()
        return try await context.perform { [self] in
            let folders = try context.fetch(FolderEntity.fetchRequest() as NSFetchRequest<FolderEntity>).compactMap(\.id)
            let request: NSFetchRequest<ClipboardEntity> = ClipboardEntity.fetchRequest()
            request.predicate = NSPredicate(format: "folderID != nil AND NOT (folderID IN %@)", folders)
            let orphans = try context.fetch(request)
            for item in orphans {
                item.folderID = nil
                item.timestamp = Date()
            }
            if !orphans.isEmpty { try context.save() }
            return !orphans.isEmpty
        }
    }
}
