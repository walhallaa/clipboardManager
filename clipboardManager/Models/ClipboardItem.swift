//
//  ClipboardItem.swift
//  clipboardManager
//
//  Lightweight, list-safe value model. It deliberately never carries blobs:
//  full content is loaded on demand through `ClipboardPayload`.
//

import Foundation

enum ClipboardKind: String, Codable, Sendable, CaseIterable, Hashable {
    // Raw values intentionally match the legacy `type` column so v1 rows map 1:1.
    case text
    case url
    case color
    case image
    case file
    case video
    /// Several items copied (or merged) together. Members are rows of their own
    /// with `parentID` set; they never show up in lists on their own.
    case group

    var isFileBacked: Bool { self == .file || self == .video }

    var symbolName: String {
        switch self {
        case .text: "text.alignleft"
        case .url: "link"
        case .color: "paintpalette"
        case .image: "photo"
        case .file: "doc"
        case .video: "film"
        case .group: "square.stack"
        }
    }

    var title: String {
        switch self {
        case .text: "Text"
        case .url: "Link"
        case .color: "Color"
        case .image: "Image"
        case .file: "File"
        case .video: "Video"
        case .group: "Group"
        }
    }

    /// "3 Images": used to name groups by what they hold.
    var pluralTitle: String {
        switch self {
        case .text: "Texts"
        case .url: "Links"
        case .color: "Colors"
        case .image: "Images"
        case .file: "Files"
        case .video: "Videos"
        case .group: "Groups"
        }
    }
}

struct SourceApp: Equatable, Hashable, Sendable, Codable {
    var name: String
    var bundleID: String?

    static let unknown = SourceApp(name: "Unknown", bundleID: nil)
}

struct PixelSize: Equatable, Hashable, Sendable {
    var width: Int
    var height: Int

    var label: String { "\(width) × \(height)" }
}

struct ClipboardItem: Identifiable, Equatable, Hashable, Sendable {
    let id: UUID
    var kind: ClipboardKind
    var timestamp: Date
    var isPinned: Bool
    /// First few hundred characters of text (masked for sensitive content), the file
    /// name, the normalized hex for colors, the URL, or recognised text for images.
    var preview: String
    var source: SourceApp
    var byteCount: Int64
    var fileName: String?
    /// Absolute path of the original file (path tracking for file-backed items).
    var filePath: String?
    /// File name inside the blob store's `Images` directory.
    var imagePath: String?
    /// File name inside the blob store's `Thumbnails` directory.
    var thumbnailPath: String?
    var pixelSize: PixelSize?
    var contentHash: String
    /// `false` when a file-backed item's original file can no longer be reached.
    var isFileAvailable: Bool
    var folderID: UUID?
    var sensitivity: SensitiveKind?
    /// e.g. the card brand or the token issuer.
    var sensitivityDetail: String?
    var linkTitle: String?
    /// Favicon file name inside the thumbnails directory (link items).
    var linkIconPath: String?
    /// Detected once when the item is loaded, never in view bodies.
    var codeLanguage: CodeLanguage?
    /// What the text is and what to do with it (email, phone, sum…). Detected
    /// once on load, like `codeLanguage`; primary action first.
    var smartActions: [SmartAction] = []
    /// Group items only: the members in copy order (light items, thumbnails only).
    var members: [ClipboardItem] = []
    /// Group items only: the kind every member shares, nil when they're mixed.
    var memberKind: ClipboardKind? = nil
    /// Set on members: the group they belong to.
    var groupID: UUID? = nil

    var isGroup: Bool { kind == .group }
    /// Text, or an image whose text was recognised.
    var canUseWritingTools: Bool { !isSensitive && (kind == .text || (kind == .image && !preview.isEmpty)) }

    /// "3 Images", "2 Files", or "4 Items" when the kinds are mixed.
    var groupTitle: String {
        let count = members.count
        guard let memberKind else { return "\(count) Items" }
        return count == 1 ? "1 \(memberKind.title)" : "\(count) \(memberKind.pluralTitle)"
    }

    var isSensitive: Bool { sensitivity != nil }
    var primarySmartAction: SmartAction? { smartActions.first(where: \.isPrimary) }
    /// The actions ⌘D and ⇧⌘D run: the first two without an app-wide key of their own.
    var jokerActions: [SmartAction] {
        guard !isSensitive else { return [] }
        return Array(smartActions.filter { $0.fixedKey == nil }.prefix(SmartAction.jokerKeys.count))
    }

    /// The key that runs `action` on this item, wherever it's shown.
    func key(for action: SmartAction) -> String? {
        // One action per key: with "Open All", ⌘O opens all; single links use their row digit.
        if case .openLink = action.kind, smartActions.contains(where: { if case .openLinks = $0.kind { true } else { false } }) {
            return nil
        }
        if let fixed = action.fixedKey { return fixed }
        return jokerActions.firstIndex(of: action).map { SmartAction.jokerKeys[$0] }
    }

    /// The action ⌘O runs, when this item's Open is a smart one (a link or a path in text).
    var openSmartAction: SmartAction? {
        smartActions.first { $0.fixedKey == "⌘O" }
    }

    /// Every web link found in the text, in order.
    var webLinks: [URL] {
        for action in smartActions { if case let .openLinks(urls) = action.kind { return urls } }
        return smartActions.compactMap { if case let .openLink(url) = $0.kind { url } else { nil } }
    }

    /// A copied path answers ⇧⌘R like a copied file does.
    var showInFinderAction: SmartAction? {
        smartActions.first { if case .showPath = $0.kind { true } else { false } }
    }
    /// The answer, when the text is a sum: shown on the card, pasted on request.
    var calculatedResult: String? {
        if case let .pasteResult(result)? = primarySmartAction?.kind { return result }
        return nil
    }

    /// Pinning or filing an item takes it out of every retention rule — count,
    /// age and the sensitive-content timer alike. `ClipboardStore.prune` fetches
    /// with exactly this predicate, so anything reading it stays in step with
    /// what actually gets deleted.
    var isRetentionExempt: Bool { isPinned || folderID != nil }

    var displayTitle: String {
        switch kind {
        case .group: groupTitle
        case .file, .video: fileName ?? preview
        case .url: linkTitle ?? URL(string: preview)?.host() ?? preview
        default: preview
        }
    }

    /// Header label: a sensitive kind, a detected code language, or the plain kind.
    var headerTitle: String {
        if let sensitivity { return sensitivityDetail.map { "\(sensitivity.title) · \($0)" } ?? sensitivity.title }
        if isGroup { return groupTitle }
        if let codeLanguage { return codeLanguage.displayName }
        // Say what the text *is*: "Phone", not "Text" next to a tiny glyph.
        if let primarySmartAction { return primarySmartAction.shortSubject }
        if kind == .url, MapsLink.isMaps(URL(string: preview)) { return "Place" }
        return kind.title
    }

    var headerSymbol: String {
        if let sensitivity { return sensitivity.symbol }
        if isGroup { return ClipboardKind.group.symbolName }
        if codeLanguage != nil { return "chevron.left.forwardslash.chevron.right" }
        if let primarySmartAction { return primarySmartAction.subjectSymbol }
        if kind == .url, MapsLink.isMaps(URL(string: preview)) { return "mappin.and.ellipse" }
        return kind.symbolName
    }

    var parentFolderPath: String? {
        guard let filePath else { return nil }
        return (filePath as NSString).deletingLastPathComponent
            .replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }
}

/// Full content of an item, loaded only when pasting, previewing or dragging.
struct ClipboardPayload: Sendable, Equatable {
    var kind: ClipboardKind
    var text: String?
    var richText: Data?
    /// Absolute URL of the stored PNG for image items.
    var imageFileURL: URL?
    /// Resolved URL for file-backed items (may need security scope; see `bookmark`).
    var fileURL: URL?
    var bookmark: Data?
    var fileName: String?
    /// Group payloads: one per member, in copy order. `text` then holds the
    /// members' text forms joined by newlines (for ⇧⌘C and text-only pastes).
    var members: [ClipboardPayload] = []
}

/// A user-created collection. Items in a folder leave the history timeline and
/// are never removed by retention.
struct ClipboardFolder: Identifiable, Equatable, Hashable, Sendable {
    let id: UUID
    var name: String
    var symbol: String
    var createdAt: Date
    var itemCount: Int
}

enum HistoryScope: Equatable, Hashable, Sendable {
    case history
    case folder(UUID)

    var folderID: UUID? {
        if case let .folder(id) = self { return id }
        return nil
    }
}

/// Toolbar filter for the card strip.
enum KindFilter: String, CaseIterable, Sendable, Equatable, Identifiable {
    case all
    case text
    case links
    case images
    case files
    case colors

    var id: String { rawValue }

    var kinds: [ClipboardKind]? {
        switch self {
        case .all: nil
        case .text: [.text]
        case .links: [.url]
        case .images: [.image]
        case .files: [.file, .video]
        case .colors: [.color]
        }
    }

    var title: String {
        switch self {
        case .all: "Everything"
        case .text: "Text"
        case .links: "Links"
        case .images: "Images"
        case .files: "Files"
        case .colors: "Colors"
        }
    }

    var symbol: String {
        switch self {
        case .all: "square.grid.2x2"
        case .text: "text.alignleft"
        case .links: "link"
        case .images: "photo"
        case .files: "doc"
        case .colors: "paintpalette"
        }
    }

    func matches(_ kind: ClipboardKind) -> Bool {
        kinds?.contains(kind) ?? true
    }

    /// A group shows under a filter when all its members are of that kind.
    func matches(_ item: ClipboardItem) -> Bool {
        if matches(item.kind) { return true }
        guard let memberKind = item.memberKind else { return false }
        return matches(memberKind)
    }
}

extension Date {
    /// The formatter calls the current second "in 0s".
    var isFresh: Bool { timeIntervalSinceNow > -2 }
    var shortAge: String { isFresh ? "now" : formatted(.relative(presentation: .numeric, unitsStyle: .narrow)) }
}
