//
//  IgnoredApp.swift
//  clipboardManager
//
//  Apps whose copies are never recorded.
//

import ComposableArchitecture
import Foundation

struct IgnoredApp: Codable, Equatable, Identifiable, Sendable {
    var bundleID: String
    var name: String
    var id: String { bundleID }
}

extension SharedReaderKey where Self == FileStorageKey<IdentifiedArrayOf<IgnoredApp>>.Default {
    static var ignoredApps: Self { Self[.fileStorage(.appData("ignored-apps.json")), default: []] }
}
