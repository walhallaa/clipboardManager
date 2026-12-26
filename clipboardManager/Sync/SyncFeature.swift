//
//  SyncFeature.swift
//  clipboardManager
//
//  Starts and stops iCloud sync as the settings and Pro change.
//

import ComposableArchitecture
import Foundation

extension SharedReaderKey where Self == AppStorageKey<Bool>.Default {
    static var syncEnabled: Self { Self[.appStorage("iCloudSyncEnabled"), default: false] }
    /// Also sync unpinned history, not only pins, folders and snippets.
    static var syncHistory: Self { Self[.appStorage("iCloudSyncHistory"), default: false] }
}

extension SharedReaderKey where Self == InMemoryKey<SyncStatus>.Default {
    static var syncStatus: Self { Self[.inMemory("syncStatus"), default: .off] }
}

struct SyncClient: Sendable {
    var events: @Sendable () async -> AsyncStream<SyncEvent>
    var start: @Sendable (_ history: Bool) async -> Void
    var stop: @Sendable (_ forget: Bool) async -> Void
    var syncNow: @Sendable () async -> Void
    var snippetsChanged: @Sendable () async -> Void
    var eraseCloud: @Sendable () async throws -> Void
}

extension SyncClient: DependencyKey {
    private static let engine = CloudSync(store: .shared, snippets: Shared(.snippets), stateURL: .appData("Sync/state.json"))

    static let liveValue = SyncClient(
        events: { await engine.events() },
        start: { await engine.start(history: $0) },
        stop: { await engine.stop(forget: $0) },
        syncNow: { await engine.syncNow() },
        snippetsChanged: { await engine.snippetsChanged() },
        eraseCloud: { try await engine.eraseCloud() }
    )

    static let previewValue = SyncClient(
        events: { AsyncStream { _ in } }, start: { _ in }, stop: { _ in }, syncNow: {}, snippetsChanged: {}, eraseCloud: {}
    )
    static let testValue: SyncClient = previewValue
}

extension DependencyValues {
    var sync: SyncClient {
        get { self[SyncClient.self] }
        set { self[SyncClient.self] = newValue }
    }
}

@Reducer
struct SyncFeature {
    @ObservableState
    struct State: Equatable {
        var isRunning = false
        var runsWithHistory = false
        @Shared(.isPro) var isPro
        @Shared(.syncEnabled) var isEnabled
        @Shared(.syncHistory) var includesHistory
        @Shared(.syncStatus) var status
    }

    enum Action {
        case task
        /// A setting or Pro changed.
        case evaluate
        case event(SyncEvent)
        case retry
    }

    private enum CancelID { case start }

    @Dependency(\.sync) var sync
    @Dependency(\.continuousClock) var clock

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                let isPro = state.$isPro, isEnabled = state.$isEnabled, history = state.$includesHistory
                @Shared(.snippets) var snippets
                let allSnippets = $snippets
                return .merge(
                    .run { send in for await event in await sync.events() { await send(.event(event)) } },
                    .run { send in for await _ in isPro.publisher.values { await send(.evaluate) } },
                    .run { send in for await _ in isEnabled.publisher.values.dropFirst() { await send(.evaluate) } },
                    .run { send in for await _ in history.publisher.values.dropFirst() { await send(.evaluate) } },
                    .run { _ in for await _ in allSnippets.publisher.values.dropFirst() { await sync.snippetsChanged() } },
                    // Signed out or offline at launch: look again now and then.
                    .run { send in for await _ in clock.timer(interval: .seconds(300)) { await send(.retry) } }
                )

            case .evaluate:
                let shouldRun = state.isPro && state.isEnabled
                if shouldRun {
                    guard !state.isRunning || state.runsWithHistory != state.includesHistory else { return .none }
                    state.isRunning = true
                    state.runsWithHistory = state.includesHistory
                    let history = state.includesHistory
                    return .run { _ in await sync.start(history) }.cancellable(id: CancelID.start, cancelInFlight: true)
                }
                guard state.isRunning else { return .none }
                state.isRunning = false
                // Switched off by hand: the next start compares everything again.
                let forget = !state.isEnabled
                return .merge(.cancel(id: CancelID.start), .run { _ in await sync.stop(forget) })

            case let .event(.status(status)):
                state.$status.withLock { $0 = status }
                return .none

            case .event(.turnedOff):
                state.isRunning = false
                state.$isEnabled.withLock { $0 = false }
                state.$status.withLock { $0 = .off }
                return .none

            case .event(.applied):
                return .none // The panel reloads; see AppFeature.

            case .retry:
                guard state.isRunning else { return .none }
                let history = state.includesHistory
                switch state.status {
                case .needsAccount, .failed: return .run { _ in await sync.start(history) }
                default: return .none
                }
            }
        }
    }
}
