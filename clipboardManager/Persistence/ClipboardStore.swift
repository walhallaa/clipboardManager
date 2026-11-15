//
//  ClipboardStore.swift
//  clipboardManager
//
//  All reads and writes to clipboard history and folders. List queries use
//  dictionary fetches restricted to light columns, so the panel never loads a blob.
//

import AppKit
import CoreData
import CryptoKit
import Foundation
import OSLog
import UniformTypeIdentifiers

struct ItemQuery: Sendable, Equatable {
    var search: String = ""
    var kinds: [ClipboardKind]?
    var scope: HistoryScope = .history
    var limit: Int?
}

enum IngestResult: Sendable, Equatable {
    case inserted(ClipboardItem)
    case touched(UUID)
    case ignored
}

struct IngestOptions: Sendable, Equatable {
    var ignoreConcealed = true
    var recordSensitive = true
}

enum FolderDeletion: Sendable, Equatable {
    case moveItemsToHistory
    case deleteItems
}

final class ClipboardStore: @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.walhallaa.clipboardManager", category: "ClipboardStore")

    private let persistence: PersistenceController
    let blobs: BlobStore
    private var context: NSManagedObjectContext { persistence.context }

    init(persistence: PersistenceController, blobs: BlobStore) {
        self.persistence = persistence
        self.blobs = blobs
    }

    // MARK: - Lifecycle

    /// Opens the store, upgrades v2.x rows and sweeps orphaned files.
    func prepare() async throws {
        try await persistence.ready()
        try await context.perform { [self] in
            try migrateLegacyRows()
        }
        await sweepOrphans()
    }

    // MARK: - Queries

    private static let listProperties = [
        "id", "type", "timestamp", "isPinned", "previewText", "contentDescriptionString",
        "sourceAppName", "sourceBundleID", "byteCount", "fileName", "fileURL", "bookmark",
        "imagePath", "thumbnailPath", "pixelWidth", "pixelHeight", "contentHash",
        "folderID", "sensitivity", "linkTitle", "linkIconPath",
        "memberKind", "parentID",
    ]

    static func searchTerms(_ search: String) -> [String] {
        search.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    func load(_ query: ItemQuery) async throws -> [ClipboardItem] {
        try await persistence.ready()
        return try await context.perform { [self] in
            let request = NSFetchRequest<NSDictionary>(entityName: "ClipboardEntity")
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = Self.listProperties
            request.sortDescriptors = [
                NSSortDescriptor(key: "isPinned", ascending: false),
                NSSortDescriptor(key: "timestamp", ascending: false),
            ]
            // Group members only ever appear inside their group.
            var predicates: [NSPredicate] = [NSPredicate(format: "parentID == nil")]
            let terms = Self.searchTerms(query.search)
            switch query.scope {
            case .history:
                // Searching from History looks inside folders too; browsing doesn't.
                if terms.isEmpty { predicates.append(NSPredicate(format: "folderID == nil")) }
            case let .folder(id):
                predicates.append(NSPredicate(format: "folderID == %@", id as CVarArg))
            }
            // Every word must appear somewhere, in any order: "phd karolinska"
            // finds an email that mentions both.
            for term in terms {
                predicates.append(NSPredicate(
                    format: "previewText CONTAINS[cd] %@ OR text CONTAINS[cd] %@ OR fileName CONTAINS[cd] %@ OR sourceAppName CONTAINS[cd] %@ OR linkTitle CONTAINS[cd] %@",
                    term, term, term, term, term
                ))
            }
            if let kinds = query.kinds {
                let raw = kinds.map(\.rawValue)
                // A group counts as its members' kind when they all share one.
                predicates.append(NSPredicate(format: "type IN %@ OR memberKind IN %@", raw, raw))
            }
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
            if let limit = query.limit { request.fetchLimit = limit }
            var items = try context.fetch(request).compactMap { ClipboardItem(row: $0) }
            let groupIDs = items.filter(\.isGroup).map(\.id)
            if !groupIDs.isEmpty {
                let members = try fetchMemberItems(of: groupIDs)
                for index in items.indices where items[index].isGroup {
                    items[index].members = members[items[index].id] ?? []
                }
            }
            return items
        }
    }

    /// Light member items for the given groups, in copy order.
    private func fetchMemberItems(of groupIDs: [UUID]) throws -> [UUID: [ClipboardItem]] {
        let request = NSFetchRequest<NSDictionary>(entityName: "ClipboardEntity")
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = Self.listProperties
        request.predicate = NSPredicate(format: "parentID IN %@", groupIDs)
        request.sortDescriptors = [NSSortDescriptor(key: "memberIndex", ascending: true)]
        var members: [UUID: [ClipboardItem]] = [:]
        for row in try context.fetch(request) {
            guard let item = ClipboardItem(row: row), let parent = item.groupID else { continue }
            members[parent, default: []].append(item)
        }
        return members
    }

    /// A group's member rows, in copy order.
    private func fetchMembers(of groupID: UUID) throws -> [ClipboardEntity] {
        let request: NSFetchRequest<ClipboardEntity> = ClipboardEntity.fetchRequest()
        request.predicate = NSPredicate(format: "parentID == %@", groupID as CVarArg)
        request.sortDescriptors = [NSSortDescriptor(key: "memberIndex", ascending: true)]
        return try context.fetch(request)
    }

    /// The given rows plus the members of any groups among them.
    private func withMembers(_ entities: [ClipboardEntity]) throws -> [ClipboardEntity] {
        let groupIDs = entities.filter { $0.type == ClipboardKind.group.rawValue }.compactMap(\.id)
        guard !groupIDs.isEmpty else { return entities }
        let request: NSFetchRequest<ClipboardEntity> = ClipboardEntity.fetchRequest()
        request.predicate = NSPredicate(format: "parentID IN %@", groupIDs)
        return entities + (try context.fetch(request))
    }

    private static func blobNames(_ entities: [ClipboardEntity]) -> [(String?, String?, String?)] {
        entities.map { ($0.imagePath, $0.thumbnailPath, $0.linkIconPath) }
    }

    private func removeBlobs(_ files: [(String?, String?, String?)]) {
        for (image, thumb, icon) in files {
            blobs.remove(imageName: image, thumbnailName: thumb)
            blobs.remove(imageName: nil, thumbnailName: icon)
        }
    }

    func payload(for id: UUID) async throws -> ClipboardPayload? {
        try await persistence.ready()
        return try await context.perform { [self] in
            guard let entity = try fetchEntity(id: id) else { return nil }
            guard entity.type == ClipboardKind.group.rawValue else { return payload(from: entity) }
            var payload = ClipboardPayload(kind: .group)
            payload.members = try fetchMembers(of: id).map(payload(from:))
            let texts = payload.members.compactMap(\.textForm)
            payload.text = texts.isEmpty ? nil : texts.joined(separator: "\n")
            return payload
        }
    }

    func storageFootprint() async -> Int64 {
        blobs.footprint + persistence.storeFileSize
    }

    // MARK: - Folders

    func folders() async throws -> [ClipboardFolder] {
        try await persistence.ready()
        return try await context.perform { [self] in
            let request: NSFetchRequest<FolderEntity> = FolderEntity.fetchRequest()
            request.sortDescriptors = [
                NSSortDescriptor(key: "sortIndex", ascending: true),
                NSSortDescriptor(key: "createdAt", ascending: true),
            ]
            return try context.fetch(request).compactMap { entity -> ClipboardFolder? in
                guard let id = entity.id else { return nil }
                let count = try? context.count(for: Self.itemsRequest(inFolder: id))
                return ClipboardFolder(
                    id: id,
                    name: entity.name ?? "Untitled",
                    symbol: entity.symbol ?? "folder",
                    createdAt: entity.createdAt ?? .distantPast,
                    itemCount: count ?? 0
                )
            }
        }
    }

    func createFolder(named name: String) async throws -> ClipboardFolder {
        try await persistence.ready()
        return try await context.perform { [self] in
            let existing = try context.count(for: FolderEntity.fetchRequest())
            let entity = FolderEntity(context: context)
            let id = UUID()
            entity.id = id
            entity.name = name
            entity.symbol = "folder"
            entity.createdAt = Date()
            entity.sortIndex = Int32(existing)
            try context.save()
            return ClipboardFolder(id: id, name: name, symbol: "folder", createdAt: entity.createdAt ?? Date(), itemCount: 0)
        }
    }

    func renameFolder(id: UUID, to name: String) async throws {
        try await persistence.ready()
        try await context.perform { [self] in
            guard let entity = try fetchFolder(id: id) else { return }
            entity.name = name
            try context.save()
        }
    }

    func deleteFolder(id: UUID, strategy: FolderDeletion) async throws {
        try await persistence.ready()
        let files: [(String?, String?, String?)] = try await context.perform { [self] in
            let items = try context.fetch(Self.itemsRequest(inFolder: id))
            var files: [(String?, String?, String?)] = []
            switch strategy {
            case .moveItemsToHistory:
                for item in items {
                    item.folderID = nil
                    item.timestamp = Date()
                }
            case .deleteItems:
                let doomed = try withMembers(items)
                files = Self.blobNames(doomed)
                doomed.forEach(context.delete)
            }
            if let folder = try fetchFolder(id: id) { context.delete(folder) }
            try context.save()
            return files
        }
        removeBlobs(files)
    }

    func moveItem(id: UUID, toFolder folderID: UUID?) async throws {
        try await persistence.ready()
        try await context.perform { [self] in
            guard let entity = try fetchEntity(id: id) else { return }
            entity.folderID = folderID
            entity.timestamp = Date()
            try context.save()
        }
    }

    // MARK: - Ingest

    func ingest(_ snapshot: PasteboardSnapshot, options: IngestOptions) async throws -> IngestResult {
        try await persistence.ready()

        if let markerID = snapshot.ownMarkerID {
            let touched = try await touch(id: markerID)
            return touched ? .touched(markerID) : .ignored
        }
        if options.ignoreConcealed, snapshot.isConcealed || snapshot.isTransient {
            return .ignored
        }
        if snapshot.members.count > 1 {
            // One group for the whole copy. Pieces that can't be recorded drop out;
            // repeats inside one copy are kept once.
            var seen: Set<String> = []
            let drafts = snapshot.members.compactMap(Draft.init(snapshot:)).filter {
                ($0.sensitive == nil || options.recordSensitive) && seen.insert($0.hash).inserted
            }
            switch drafts.count {
            case 0: return .ignored
            case 1: return try await insert(drafts[0])
            default: return try await insertGroup(drafts)
            }
        }
        guard let draft = Draft(snapshot: snapshot) else { return .ignored }
        if draft.sensitive != nil, !options.recordSensitive { return .ignored }
        return try await insert(draft)
    }

    private func insert(_ draft: Draft) async throws -> IngestResult {
        if let existing = try await existingID(hash: draft.hash) {
            _ = try await touch(id: existing)
            return .touched(existing)
        }

        let id = UUID()
        let stored: BlobStore.StoredImage?
        if draft.kind == .image {
            stored = try await storeImage(of: draft, id: id)
            guard stored != nil else { return .ignored }
        } else {
            stored = nil
        }

        let item = try await context.perform { [self] in
            let entity = ClipboardEntity(context: context)
            fill(entity, id: id, draft: draft, stored: stored)
            try context.save()
            return ClipboardItem(entity: entity)
        }
        return .inserted(item)
    }

    private func insertGroup(_ drafts: [Draft]) async throws -> IngestResult {
        let hash = Self.groupHash(drafts.map(\.hash))
        if let existing = try await existingID(hash: hash) {
            _ = try await touch(id: existing)
            return .touched(existing)
        }

        var members: [(id: UUID, draft: Draft, stored: BlobStore.StoredImage?)] = []
        for draft in drafts {
            let id = UUID()
            if draft.kind == .image {
                guard let stored = try await storeImage(of: draft, id: id) else { continue }
                members.append((id, draft, stored))
            } else {
                members.append((id, draft, nil))
            }
        }
        if members.count < 2 {
            guard let only = members.first else { return .ignored }
            // Every other piece failed to store: record the survivor on its own.
            if let stored = only.stored { blobs.remove(imageName: stored.imageName, thumbnailName: stored.thumbnailName) }
            return try await insert(only.draft)
        }

        let item = try await context.perform { [self] in
            let groupID = UUID()
            let children = members.enumerated().map { index, member in
                let entity = ClipboardEntity(context: context)
                fill(entity, id: member.id, draft: member.draft, stored: member.stored)
                entity.parentID = groupID
                entity.memberIndex = Int32(index)
                return entity
            }
            let parent = makeGroup(id: groupID, members: children, hash: hash)
            try context.save()
            var item = ClipboardItem(entity: parent)
            item.members = children.map(ClipboardItem.init(entity:))
            return item
        }
        return .inserted(item)
    }

    private func storeImage(of draft: Draft, id: UUID) async throws -> BlobStore.StoredImage? {
        guard let data = draft.imageData else { return nil }
        return try await Task.detached(priority: .userInitiated) { [blobs] in
            try blobs.storeImage(data, id: id)
        }.value
    }

    private func fill(_ entity: ClipboardEntity, id: UUID, draft: Draft, stored: BlobStore.StoredImage?) {
        entity.id = id
        entity.timestamp = Date()
        entity.type = draft.kind.rawValue
        entity.isPinned = false
        entity.contentHash = draft.hash
        entity.sourceAppName = draft.source.name
        entity.sourceBundleID = draft.source.bundleID
        entity.previewText = draft.preview
        entity.contentDescriptionString = draft.preview
        entity.text = draft.text
        entity.richTextData = draft.richText
        entity.byteCount = draft.byteCount
        if let sensitive = draft.sensitive {
            entity.sensitivity = Self.encodeSensitivity(sensitive.kind, detail: sensitive.detail)
        }
        if let stored {
            entity.imagePath = stored.imageName
            entity.thumbnailPath = stored.thumbnailName
            entity.pixelWidth = Int32(stored.pixelSize.width)
            entity.pixelHeight = Int32(stored.pixelSize.height)
            entity.byteCount = stored.byteCount
        }
        if let fileURL = draft.fileURL {
            entity.fileURL = fileURL
            entity.fileName = fileURL.lastPathComponent
            entity.bookmark = FileBookmark.make(for: fileURL)
            entity.byteCount = Int64((try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    /// Creates the parent row for `members` (already inserted, in copy order).
    /// Its preview and search text summarise the members; a sensitive member
    /// masks the whole group and gives it the sensitive-item lifetime.
    private func makeGroup(id: UUID, members: [ClipboardEntity], hash: String) -> ClipboardEntity {
        let parent = ClipboardEntity(context: context)
        parent.id = id
        parent.timestamp = Date()
        parent.type = ClipboardKind.group.rawValue
        parent.isPinned = false
        parent.contentHash = hash
        parent.sourceAppName = members.first?.sourceAppName
        parent.sourceBundleID = members.first?.sourceBundleID
        parent.byteCount = members.reduce(0) { $0 + $1.byteCount }
        let kinds = members.map { ClipboardKind(rawValue: $0.type ?? "") ?? .text }
        if let first = kinds.first, kinds.allSatisfy({ $0 == first }) {
            parent.memberKind = first.rawValue
        } else if kinds.allSatisfy(\.isFileBacked) {
            parent.memberKind = ClipboardKind.file.rawValue
        }
        parent.sensitivity = members.lazy.compactMap(\.sensitivity).first

        let titles = members.map { member -> String in
            if let name = member.fileName { return name }
            let preview = (member.previewText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if member.type == ClipboardKind.image.rawValue, preview.isEmpty { return "Image" }
            return preview
        }
        let summary = titles.map { $0.replacingOccurrences(of: "\n", with: " ") }.joined(separator: " · ")
        parent.previewText = String(summary.prefix(400))
        parent.contentDescriptionString = parent.previewText
        // Searchable text: full member text, never the raw value of a sensitive member.
        let searchable = zip(members, titles).map { member, title in
            member.sensitivity == nil ? (member.text ?? title) : title
        }
        parent.text = String(searchable.joined(separator: "\n").prefix(20_000))
        return parent
    }

    static func groupHash(_ memberHashes: [String]) -> String {
        Draft.hash(of: Data(memberHashes.joined(separator: "|").utf8), kind: .group)
    }

    // MARK: - Merge & split

    /// Saves a new group holding copies of `ids` in the given order (a group
    /// among them contributes its members) into `folderID`, or History when nil.
    /// The originals stay as they are. An identical group already in History is
    /// bumped instead.
    func merge(ids: [UUID], folderID: UUID?) async throws -> IngestResult {
        try await persistence.ready()
        return try await context.perform { [self] in
            var sources: [ClipboardEntity] = []
            for id in ids {
                guard let entity = try fetchEntity(id: id) else { continue }
                if entity.type == ClipboardKind.group.rawValue {
                    sources += try fetchMembers(of: id)
                } else {
                    sources.append(entity)
                }
            }
            // Overlapping groups share members: keep each piece once, first place wins.
            var seen: Set<String> = []
            sources = sources.filter { seen.insert($0.contentHash ?? UUID().uuidString).inserted }
            guard sources.count >= 2 else { return .ignored }
            let hash = Self.groupHash(sources.map { $0.contentHash ?? "" })
            if folderID == nil, let existing = try existingIDNow(hash: hash), let entity = try fetchEntity(id: existing) {
                entity.timestamp = Date()
                try context.save()
                return .touched(existing)
            }
            let groupID = UUID()
            let children = sources.enumerated().map { index, source in
                duplicate(source, parentID: groupID, index: index)
            }
            let parent = makeGroup(id: groupID, members: children, hash: hash)
            parent.folderID = folderID
            try context.save()
            var item = ClipboardItem(entity: parent)
            item.members = children.map(ClipboardItem.init(entity:))
            return .inserted(item)
        }
    }

    /// Saves each member of group `id` as an item of its own, in copy order,
    /// next to the group (same folder). The group stays. In History, a member
    /// that is already there is bumped rather than saved twice.
    func split(id: UUID) async throws -> [IngestResult] {
        try await persistence.ready()
        return try await context.perform { [self] in
            guard let group = try fetchEntity(id: id), group.type == ClipboardKind.group.rawValue else { return [] }
            var results: [IngestResult] = []
            // Dictionary fetches don't see unsaved rows, so repeats inside this
            // group are caught here rather than by `existingIDNow`.
            var made: Set<String> = []
            for member in try fetchMembers(of: id) {
                let hash = member.contentHash ?? ""
                guard made.insert(hash).inserted else { continue }
                if group.folderID == nil, let existing = try existingIDNow(hash: hash),
                   let entity = try fetchEntity(id: existing) {
                    entity.timestamp = Date()
                    results.append(.touched(existing))
                    continue
                }
                let copy = duplicate(member, parentID: nil, index: 0)
                copy.folderID = group.folderID
                results.append(.inserted(ClipboardItem(entity: copy)))
            }
            try context.save()
            return results
        }
    }

    /// A new row with `source`'s content and its own copies of the stored files.
    private func duplicate(_ source: ClipboardEntity, parentID: UUID?, index: Int) -> ClipboardEntity {
        let id = UUID()
        let copy = ClipboardEntity(context: context)
        copy.id = id
        copy.timestamp = Date()
        copy.type = source.type
        copy.isPinned = false
        copy.contentHash = source.contentHash
        copy.sourceAppName = source.sourceAppName
        copy.sourceBundleID = source.sourceBundleID
        copy.previewText = source.previewText
        copy.contentDescriptionString = source.contentDescriptionString
        copy.text = source.text
        copy.content = source.content
        copy.richTextData = source.richTextData
        copy.byteCount = source.byteCount
        copy.fileName = source.fileName
        copy.fileURL = source.fileURL
        copy.bookmark = source.bookmark
        copy.pixelWidth = source.pixelWidth
        copy.pixelHeight = source.pixelHeight
        copy.sensitivity = source.sensitivity
        copy.linkTitle = source.linkTitle
        copy.imagePath = source.imagePath.flatMap { blobs.copyImage(named: $0, to: "\(id.uuidString).png") }
        copy.thumbnailPath = source.thumbnailPath.flatMap { blobs.copyThumbnail(named: $0, to: "\(id.uuidString).png") }
        copy.linkIconPath = source.linkIconPath.flatMap { blobs.copyThumbnail(named: $0, to: "\(id.uuidString)-icon.png") }
        copy.parentID = parentID
        copy.memberIndex = Int32(index)
        return copy
    }

    /// Generates a Quick Look thumbnail for a file-backed item. Returns the updated item.
    func generateFileThumbnail(for id: UUID) async throws -> ClipboardItem? {
        try await persistence.ready()
        let source: (bookmark: Data?, url: URL?)? = try await context.perform { [self] in
            guard let entity = try fetchEntity(id: id), entity.thumbnailPath == nil else { return nil }
            return (entity.bookmark, entity.fileURL)
        }
        guard let source else { return nil }

        let resolved = FileBookmark.resolve(source.bookmark ?? Data())
        let url = resolved?.url ?? source.url
        guard let url else { return nil }
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        guard let name = await blobs.storeFileThumbnail(for: url, id: id) else { return nil }

        return try await context.perform { [self] in
            guard let entity = try fetchEntity(id: id) else { return nil }
            entity.thumbnailPath = name
            try context.save()
            return ClipboardItem(entity: entity)
        }
    }

    /// Stores a fetched title plus optional hero image and favicon for a link.
    func setLinkMetadata(_ metadata: LinkMetadata, for id: UUID) async throws -> ClipboardItem? {
        try await persistence.ready()
        let heroName = metadata.imagePNG.flatMap { blobs.writeThumbnail($0, name: "\(id.uuidString).png") }
        let iconName = metadata.iconPNG.flatMap { blobs.writeThumbnail($0, name: "\(id.uuidString)-icon.png") }
        return try await context.perform { [self] in
            guard let entity = try fetchEntity(id: id) else { return nil }
            if let title = metadata.title, !title.isEmpty { entity.linkTitle = title }
            if let heroName { entity.thumbnailPath = heroName }
            if let iconName { entity.linkIconPath = iconName }
            try context.save()
            return ClipboardItem(entity: entity)
        }
    }

    /// Stores text recognised in an image so it becomes searchable and previewable.
    func setRecognizedText(_ text: String, for id: UUID) async throws -> ClipboardItem? {
        try await persistence.ready()
        return try await context.perform { [self] in
            guard let entity = try fetchEntity(id: id) else { return nil }
            entity.text = text
            let excerpt = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.joined(separator: " ")
            entity.previewText = String(excerpt.prefix(160))
            try context.save()
            return ClipboardItem(entity: entity)
        }
    }

    // MARK: - Mutations

    @discardableResult
    func touch(id: UUID) async throws -> Bool {
        try await persistence.ready()
        return try await context.perform { [self] in
            guard let entity = try fetchEntity(id: id) else { return false }
            entity.timestamp = Date()
            try context.save()
            return true
        }
    }

    func setPinned(id: UUID, _ pinned: Bool) async throws {
        try await persistence.ready()
        try await context.perform { [self] in
            guard let entity = try fetchEntity(id: id) else { return }
            entity.isPinned = pinned
            try context.save()
        }
    }

    /// Masks a text item by hand, or clears any sensitivity (detected or marked).
    /// Returns the updated item so the list can re-render it masked or plain.
    func setSensitive(id: UUID, _ sensitive: Bool) async throws -> ClipboardItem? {
        try await persistence.ready()
        return try await context.perform { [self] in
            guard let entity = try fetchEntity(id: id), let text = entity.text else { return nil }
            if sensitive {
                let match = SensitiveContent.markedByUser(text)
                entity.sensitivity = Self.encodeSensitivity(match.kind, detail: nil)
                entity.previewText = match.masked
            } else {
                entity.sensitivity = nil
                entity.previewText = TextClassifier.preview(for: text)
            }
            try context.save()
            return ClipboardItem(entity: entity)
        }
    }

    func delete(ids: [UUID]) async throws {
        try await persistence.ready()
        let files = try await context.perform { [self] in
            let request: NSFetchRequest<ClipboardEntity> = ClipboardEntity.fetchRequest()
            request.predicate = NSPredicate(format: "id IN %@", ids)
            let entities = try withMembers(context.fetch(request))
            let files = Self.blobNames(entities)
            entities.forEach(context.delete)
            try context.save()
            return files
        }
        removeBlobs(files)
    }

    func deleteAll() async throws {
        try await persistence.ready()
        try await context.perform { [self] in
            for entityName in ["ClipboardEntity", "FolderEntity"] {
                let request = NSFetchRequest<NSFetchRequestResult>(entityName: entityName)
                let batch = NSBatchDeleteRequest(fetchRequest: request)
                batch.resultType = .resultTypeObjectIDs
                let result = try context.execute(batch) as? NSBatchDeleteResult
                let ids = (result?.result as? [NSManagedObjectID]) ?? []
                NSManagedObjectContext.mergeChanges(fromRemoteContextSave: [NSDeletedObjectsKey: ids], into: [context])
            }
        }
        blobs.removeAll()
    }

    /// Applies retention to unpinned history items (folders are exempt) and returns the removed ids.
    func prune(_ policy: RetentionPolicy) async throws -> [UUID] {
        try await persistence.ready()
        let victims: (ids: [UUID], files: [(String?, String?, String?)]) = try await context.perform { [self] in
            let request: NSFetchRequest<ClipboardEntity> = ClipboardEntity.fetchRequest()
            request.predicate = NSPredicate(format: "isPinned == NO AND folderID == nil AND parentID == nil")
            request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]
            let unpinned = try context.fetch(request)
            var doomed: Set<ClipboardEntity> = []
            if let maxCount = policy.maxCount, unpinned.count > maxCount {
                doomed.formUnion(unpinned[maxCount...])
            }
            if let maxAge = policy.maxAge {
                let cutoff = Date().addingTimeInterval(-maxAge)
                doomed.formUnion(unpinned.filter { ($0.timestamp ?? .distantPast) < cutoff })
            }
            if let sensitiveMaxAge = policy.sensitiveMaxAge {
                let cutoff = Date().addingTimeInterval(-sensitiveMaxAge)
                doomed.formUnion(unpinned.filter { $0.sensitivity != nil && ($0.timestamp ?? .distantPast) < cutoff })
            }
            guard !doomed.isEmpty else { return ([], []) }
            let ids = doomed.compactMap(\.id)
            let entities = try withMembers(Array(doomed))
            let files = Self.blobNames(entities)
            entities.forEach(context.delete)
            try context.save()
            return (ids, files)
        }
        removeBlobs(victims.files)
        return victims.ids
    }

    // MARK: - Private helpers

    private static func itemsRequest(inFolder id: UUID) -> NSFetchRequest<ClipboardEntity> {
        let request: NSFetchRequest<ClipboardEntity> = ClipboardEntity.fetchRequest()
        request.predicate = NSPredicate(format: "folderID == %@", id as CVarArg)
        return request
    }

    private func fetchEntity(id: UUID) throws -> ClipboardEntity? {
        let request: NSFetchRequest<ClipboardEntity> = ClipboardEntity.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    private func fetchFolder(id: UUID) throws -> FolderEntity? {
        let request: NSFetchRequest<FolderEntity> = FolderEntity.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    /// Duplicate detection only considers the history timeline; folders keep their own copies.
    private func existingID(hash: String) async throws -> UUID? {
        try await context.perform { [self] in try existingIDNow(hash: hash) }
    }

    /// `existingID` for callers already on the context's queue.
    private func existingIDNow(hash: String) throws -> UUID? {
        let request = NSFetchRequest<NSDictionary>(entityName: "ClipboardEntity")
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["id"]
        request.predicate = NSPredicate(format: "contentHash == %@ AND folderID == nil AND parentID == nil", hash)
        request.fetchLimit = 1
        return try context.fetch(request).first?["id"] as? UUID
    }

    private func payload(from entity: ClipboardEntity) -> ClipboardPayload {
        let kind = ClipboardKind(rawValue: entity.type ?? "") ?? .text
        var payload = ClipboardPayload(kind: kind)
        payload.text = entity.text ?? entity.content.flatMap { String(data: $0, encoding: .utf8) }
        payload.richText = entity.richTextData
        payload.fileName = entity.fileName
        if let imagePath = entity.imagePath {
            payload.imageFileURL = blobs.imageURL(for: imagePath)
        } else if kind == .image, let legacy = entity.fileURL {
            payload.imageFileURL = legacy
        }
        if kind.isFileBacked {
            payload.bookmark = entity.bookmark
            payload.fileURL = entity.bookmark.flatMap { FileBookmark.resolve($0)?.url } ?? entity.fileURL
        }
        return payload
    }

    static func encodeSensitivity(_ kind: SensitiveKind, detail: String?) -> String {
        detail.map { "\(kind.rawValue)|\($0)" } ?? kind.rawValue
    }

    static func decodeSensitivity(_ raw: String?) -> (SensitiveKind, String?)? {
        guard let raw else { return nil }
        let parts = raw.split(separator: "|", maxSplits: 1).map(String.init)
        guard let first = parts.first, let kind = SensitiveKind(rawValue: first) else { return nil }
        return (kind, parts.count > 1 ? parts[1] : nil)
    }

    /// Fills in v2 columns for rows written by older versions, removing rows whose
    /// temporary files were lost (v2.x wrote images to the tmp directory).
    private func migrateLegacyRows() throws {
        let request: NSFetchRequest<ClipboardEntity> = ClipboardEntity.fetchRequest()
        request.predicate = NSPredicate(format: "contentHash == nil")
        let legacy = try context.fetch(request)
        guard !legacy.isEmpty else { return }
        Self.logger.notice("Upgrading \(legacy.count) legacy rows")

        for entity in legacy {
            let kind = ClipboardKind(rawValue: entity.type ?? "") ?? .text
            switch kind {
            case .text, .url, .color:
                let text = entity.content.flatMap { String(data: $0, encoding: .utf8) } ?? entity.contentDescriptionString ?? ""
                let detected = TextClassifier.kind(for: text)
                entity.type = detected.rawValue
                entity.text = text
                if detected == .text, let sensitive = SensitiveContent.detect(in: text) {
                    entity.previewText = sensitive.masked
                    entity.sensitivity = Self.encodeSensitivity(sensitive.kind, detail: sensitive.detail)
                } else {
                    entity.previewText = detected == .color ? (ParsedColor.parse(text)?.hexString ?? text) : TextClassifier.preview(for: text)
                }
                entity.contentHash = Draft.hash(of: Data(text.utf8), kind: detected)
                entity.byteCount = Int64(text.utf8.count)
            case .group:
                continue
            case .image, .file, .video:
                let reachable = entity.fileURL.map { (try? $0.checkResourceIsReachable()) ?? false } ?? false
                guard reachable, let url = entity.fileURL else {
                    context.delete(entity)
                    continue
                }
                entity.fileName = url.lastPathComponent
                entity.previewText = url.lastPathComponent
                entity.contentHash = Draft.hash(of: Data(url.path.utf8), kind: kind)
                entity.bookmark = FileBookmark.make(for: url)
            }
            if let legacyApp = entity.copiedFromApplication,
               let decoded = try? JSONDecoder().decode(LegacySourceApp.self, from: legacyApp) {
                entity.sourceAppName = decoded.applicationTitle ?? "Unknown"
            }
            entity.content = nil
            entity.pasteboardItemsData = nil
            entity.copiedFromApplication = nil
        }
        try context.save()
    }

    private func sweepOrphans() async {
        let referenced: (Set<String>, Set<String>)? = try? await context.perform { [self] in
            let request = NSFetchRequest<NSDictionary>(entityName: "ClipboardEntity")
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["imagePath", "thumbnailPath", "linkIconPath"]
            let rows = try context.fetch(request)
            return (
                Set(rows.compactMap { $0["imagePath"] as? String }),
                Set(rows.compactMap { $0["thumbnailPath"] as? String } + rows.compactMap { $0["linkIconPath"] as? String })
            )
        }
        guard let referenced else { return }
        blobs.removeOrphans(keepingImages: referenced.0, thumbnails: referenced.1)
    }
}

private struct LegacySourceApp: Decodable {
    var applicationTitle: String?
}

// MARK: - Draft (classification of a snapshot)

private struct Draft {
    var kind: ClipboardKind
    var text: String?
    var richText: Data?
    var preview: String
    var imageData: Data?
    var fileURL: URL?
    var source: SourceApp
    var hash: String
    var byteCount: Int64
    var sensitive: SensitiveMatch?

    init?(snapshot: PasteboardSnapshot) {
        source = snapshot.source

        if let url = snapshot.fileURLs.first {
            let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? .data
            kind = type.conforms(to: .movie) ? .video : .file
            fileURL = url
            preview = url.lastPathComponent
            hash = Self.hash(of: Data(url.path.utf8), kind: kind)
            byteCount = 0
            return
        }

        let string = snapshot.string ?? ""
        let hasText = !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        if hasText {
            let detected = TextClassifier.kind(for: string)
            kind = detected
            text = string
            richText = snapshot.rtf
            switch detected {
            case .color:
                let parsed = ParsedColor.parse(string)
                preview = parsed?.hexString ?? string
            case .url:
                preview = string.trimmingCharacters(in: .whitespacesAndNewlines)
            default:
                if let match = SensitiveContent.detect(in: string) {
                    sensitive = match
                    preview = match.masked
                    richText = nil
                } else {
                    preview = TextClassifier.preview(for: string)
                }
            }
            hash = Self.hash(of: Data(string.utf8), kind: detected)
            byteCount = Int64(string.utf8.count)
            return
        }

        if let data = snapshot.images.first {
            kind = .image
            imageData = data
            preview = ""
            hash = Self.hash(of: data, kind: .image)
            byteCount = Int64(data.count)
            return
        }

        if let hex = snapshot.colorHex {
            kind = .color
            text = hex
            preview = hex
            hash = Self.hash(of: Data(hex.utf8), kind: .color)
            byteCount = Int64(hex.utf8.count)
            return
        }

        return nil
    }

    static func hash(of data: Data, kind: ClipboardKind) -> String {
        var hasher = SHA256()
        hasher.update(data: Data(kind.rawValue.utf8))
        hasher.update(data: data)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Mapping

extension ClipboardItem {
    init?(row: NSDictionary) {
        guard let id = row["id"] as? UUID else { return nil }
        let kind = ClipboardKind(rawValue: row["type"] as? String ?? "") ?? .text
        let bookmark = row["bookmark"] as? Data
        let fileURL = row["fileURL"] as? URL
        let width = row["pixelWidth"] as? Int ?? 0
        let height = row["pixelHeight"] as? Int ?? 0
        let sensitivity = ClipboardStore.decodeSensitivity(row["sensitivity"] as? String)
        self.init(
            id: id,
            kind: kind,
            timestamp: row["timestamp"] as? Date ?? .distantPast,
            isPinned: row["isPinned"] as? Bool ?? false,
            preview: (row["previewText"] as? String) ?? (row["contentDescriptionString"] as? String) ?? "",
            source: SourceApp(name: row["sourceAppName"] as? String ?? "Unknown", bundleID: row["sourceBundleID"] as? String),
            byteCount: Int64(row["byteCount"] as? Int ?? 0),
            fileName: row["fileName"] as? String,
            filePath: fileURL?.path,
            imagePath: row["imagePath"] as? String,
            thumbnailPath: row["thumbnailPath"] as? String,
            pixelSize: width > 0 && height > 0 ? PixelSize(width: width, height: height) : nil,
            contentHash: row["contentHash"] as? String ?? "",
            isFileAvailable: kind.isFileBacked ? FileBookmark.isReachable(bookmark: bookmark, fallbackURL: fileURL) : true,
            folderID: row["folderID"] as? UUID,
            sensitivity: sensitivity?.0,
            sensitivityDetail: sensitivity?.1,
            linkTitle: row["linkTitle"] as? String,
            linkIconPath: row["linkIconPath"] as? String,
            codeLanguage: nil
        )
        memberKind = (row["memberKind"] as? String).flatMap(ClipboardKind.init(rawValue:))
        groupID = row["parentID"] as? UUID
        // Members are only shown as tiles: no need to detect what their text is.
        if kind == .text, sensitivity == nil, groupID == nil {
            codeLanguage = CodeLanguage.detect(preview)
            if codeLanguage == nil { smartActions = SmartDetector.actions(for: preview) }
        }
    }

    init(entity: ClipboardEntity) {
        let kind = ClipboardKind(rawValue: entity.type ?? "") ?? .text
        let sensitivity = ClipboardStore.decodeSensitivity(entity.sensitivity)
        self.init(
            id: entity.id ?? UUID(),
            kind: kind,
            timestamp: entity.timestamp ?? .distantPast,
            isPinned: entity.isPinned,
            preview: entity.previewText ?? entity.contentDescriptionString ?? "",
            source: SourceApp(name: entity.sourceAppName ?? "Unknown", bundleID: entity.sourceBundleID),
            byteCount: entity.byteCount,
            fileName: entity.fileName,
            filePath: entity.fileURL?.path,
            imagePath: entity.imagePath,
            thumbnailPath: entity.thumbnailPath,
            pixelSize: entity.pixelWidth > 0 && entity.pixelHeight > 0
                ? PixelSize(width: Int(entity.pixelWidth), height: Int(entity.pixelHeight)) : nil,
            contentHash: entity.contentHash ?? "",
            isFileAvailable: kind.isFileBacked ? FileBookmark.isReachable(bookmark: entity.bookmark, fallbackURL: entity.fileURL) : true,
            folderID: entity.folderID,
            sensitivity: sensitivity?.0,
            sensitivityDetail: sensitivity?.1,
            linkTitle: entity.linkTitle,
            linkIconPath: entity.linkIconPath,
            codeLanguage: nil
        )
        memberKind = entity.memberKind.flatMap(ClipboardKind.init(rawValue:))
        groupID = entity.parentID
        if kind == .text, sensitivity == nil, groupID == nil {
            codeLanguage = CodeLanguage.detect(preview)
            if codeLanguage == nil { smartActions = SmartDetector.actions(for: preview) }
        }
    }
}

extension ClipboardPayload {
    /// What this member contributes to a group's text: its text, or a file's path.
    var textForm: String? {
        switch kind {
        case .text, .url, .color: text
        case .file, .video: fileURL?.path
        case .image, .group: nil
        }
    }
}
