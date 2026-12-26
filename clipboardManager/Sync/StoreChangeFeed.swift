//
//  StoreChangeFeed.swift
//  clipboardManager
//

import Foundation
import Synchronization

enum StoreChange: Equatable, Sendable {
    case saved([UUID])
    /// Deleted by the user: goes away on every Mac.
    case deleted([UUID])
    /// Removed by this Mac's history limits: other Macs keep their copy.
    case expired([UUID])
    case folderSaved(UUID)
    case folderDeleted(UUID)
}

final class StoreChangeFeed: Sendable {
    private let listener = Mutex<AsyncStream<StoreChange>.Continuation?>(nil)

    func send(_ change: StoreChange) {
        _ = listener.withLock { $0?.yield(change) }
    }

    /// One listener at a time: a new one replaces the last.
    func listen() -> AsyncStream<StoreChange> {
        let (stream, continuation) = AsyncStream.makeStream(of: StoreChange.self)
        listener.withLock { old in
            old?.finish()
            old = continuation
        }
        return stream
    }
}
