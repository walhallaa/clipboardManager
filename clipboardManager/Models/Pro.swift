//
//  Pro.swift
//  clipboardManager
//
//  What Mahmut Pro adds. Everything that shipped before Pro stays available to
//  everyone; most Pro features can be tried a little before buying.
//

import ComposableArchitecture
import Foundation

enum ProFeature: String, CaseIterable, Sendable, Equatable, Identifiable {
    case queue
    case snippets
    case writing
    case transforms
    case sync

    var id: String { rawValue }

    var title: String {
        switch self {
        case .queue: "Paste Queue"
        case .snippets: "Snippets"
        case .writing: "Writing Tools"
        case .transforms: "Power Transforms"
        case .sync: "iCloud Sync"
        }
    }

    var symbol: String {
        switch self {
        case .queue: "list.number"
        case .snippets: "text.badge.plus"
        case .writing: "wand.and.sparkles"
        case .transforms: "arrow.triangle.2.circlepath"
        case .sync: "icloud"
        }
    }

    var blurb: String {
        switch self {
        case .queue: "Line up clips, then press ⌘V again and again"
        case .snippets: "Reusable text with dates and blanks to fill in"
        case .writing: "Fix, rewrite and summarize, all on your Mac"
        case .transforms: "Clean links, sorted lines, Base64 and more"
        case .sync: "Pins, folders and snippets on all your Macs"
        }
    }

    /// What the comparison shows without Pro. `nil` draws a dash.
    var basicAllowance: String? {
        switch self {
        case .queue: "\(ProLimits.queueItems) at a time"
        case .snippets: "\(ProLimits.snippets)"
        case .writing: "\(ProLimits.writingUses) tries"
        case .transforms, .sync: nil
        }
    }

    /// `nil` draws a checkmark.
    var proAllowance: String? {
        switch self {
        case .queue, .snippets, .writing: "Unlimited"
        case .transforms, .sync: nil
        }
    }
}

enum ProLimits {
    static let queueItems = 3
    static let snippets = 3
    static let writingUses = 5
}

extension SharedReaderKey where Self == InMemoryKey<Bool>.Default {
    /// Whether Mahmut Pro is unlocked. In memory only: RevenueCat keeps its own
    /// cache of the purchase, so Pro also works offline.
    static var isPro: Self { Self[.inMemory("isPro"), default: false] }
}

extension SharedReaderKey where Self == AppStorageKey<Int>.Default {
    /// Finished Writing Tools runs without Pro.
    static var writingUses: Self { Self[.appStorage("writingToolsUses"), default: 0] }
}
