//
//  PasteQueueFeature.swift
//  clipboardManager
//
//  A line of clips that ⌘V works through: each paste moves the next clip onto
//  the clipboard. Filled from the panel (⌘J), or by copying while collecting.
//

import ComposableArchitecture
import Foundation
import OSLog

private let logger = Logger(subsystem: "com.walhallaa.clipboardManager", category: "Queue")

@Reducer
struct PasteQueueFeature {
    @ObservableState
    struct State: Equatable {
        struct Entry: Equatable, Identifiable, Sendable {
            let id: UUID
            var itemID: UUID
            var title: String
            var symbol: String
        }

        var entries: IdentifiedArrayOf<Entry> = []
        /// The entry the next ⌘V pastes. Equal to `entries.count` once all are pasted.
        var index = 0
        /// New copies join the end of the line.
        var isCollecting = false
        var isActive = false
        var isFinished = false
        /// ⌘V is noticed only with Accessibility access; without it, Next moves on.
        var followsPastes = true
        /// Clips that didn't fit without Pro.
        var leftOut = 0
        /// The pasteboard's change count right after the current entry was written.
        /// If it moved on, someone copied or pasted something else in between.
        var loadedChangeCount: Int?
        var isSettling = false
        @Shared(.isPro) var isPro

        var current: Entry? { entries.indices.contains(index) ? entries[index] : nil }
        var next: Entry? { entries.indices.contains(index + 1) ? entries[index + 1] : nil }
    }

    enum Action {
        /// Adds clips to the line, starting it if needed. Groups add their pieces.
        case enqueue([UUID])
        case startCollecting
        /// Something was copied outside Mahmut.
        case captured(UUID)
        case resolved([State.Entry])
        case loaded(changeCount: Int)
        case loadFailed
        case pasteObserved
        case settled(changeCount: Int)
        case nextTapped
        case stop
        case unlockTapped
        case allowTapped
        case trustChanged(Bool)
        case finished
        case delegate(Delegate)

        enum Delegate: Equatable {
            case showPaywall
        }
    }

    private enum CancelID { case observe, load, settle, finish, trust }

    @Dependency(\.clipboardStore) var clipboardStore
    @Dependency(\.paste) var paste
    @Dependency(\.pasteObserver) var pasteObserver
    @Dependency(\.queueHUD) var hud
    @Dependency(\.workspace) var workspace
    @Dependency(\.continuousClock) var clock

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case let .enqueue(ids):
                guard !ids.isEmpty else { return .none }
                let begin = beginIfNeeded(&state)
                return .merge(begin, resolve(ids))

            case .startCollecting:
                let begin = beginIfNeeded(&state)
                state.isCollecting = true
                return begin

            case let .captured(id):
                guard state.isActive, state.isCollecting else { return .none }
                return resolve([id])

            case let .resolved(entries):
                guard state.isActive else { return .none }
                var added = entries
                if !state.isPro {
                    let room = max(0, ProLimits.queueItems - state.entries.count)
                    state.leftOut += max(0, added.count - room)
                    added = Array(added.prefix(room))
                }
                state.entries.append(contentsOf: added)
                if state.entries.isEmpty, !state.isCollecting { return .send(.stop) }
                // A copy replaced what was on the clipboard, so put the current clip back.
                return state.current == nil ? .none : load(state)

            case let .loaded(changeCount):
                state.loadedChangeCount = changeCount
                return .none

            case .loadFailed:
                // The clip is gone (deleted or expired): skip it.
                guard state.current != nil else { return .none }
                state.entries.remove(at: state.index)
                return arrive(&state)

            case .pasteObserved:
                // A second ⌘V before the next clip is in place pasted the same one again.
                guard state.isActive, state.current != nil, state.loadedChangeCount != nil, !state.isSettling else { return .none }
                state.isSettling = true
                return .run { send in
                    let count = await paste.changeCount()
                    // Give the app time to read the clipboard before it changes.
                    try await clock.sleep(for: .milliseconds(300))
                    await send(.settled(changeCount: count), animation: .smooth(duration: 0.28))
                }
                .cancellable(id: CancelID.settle, cancelInFlight: true)

            case let .settled(changeCount):
                state.isSettling = false
                guard state.isActive, state.current != nil else { return .none }
                // Something else was pasted in between: the line hasn't moved.
                guard changeCount == state.loadedChangeCount else { return load(state) }
                state.index += 1
                return arrive(&state)

            case .nextTapped:
                guard state.current != nil else { return .none }
                state.isSettling = false
                state.index += 1
                return .merge(.cancel(id: CancelID.settle), arrive(&state))

            case .unlockTapped:
                return .send(.delegate(.showPaywall))

            case .allowTapped:
                return .run { _ in await workspace.openAccessibilitySettings() }

            case let .trustChanged(trusted):
                guard state.isActive, trusted != state.followsPastes else { return .none }
                state.followsPastes = trusted
                return trusted ? observe() : .cancel(id: CancelID.observe)

            case .finished, .stop:
                let isPro = state.$isPro
                state = State()
                state.$isPro = isPro
                return .merge(
                    .cancel(id: CancelID.observe), .cancel(id: CancelID.load), .cancel(id: CancelID.settle),
                    .cancel(id: CancelID.finish), .cancel(id: CancelID.trust),
                    .run { _ in await hud.hide() }
                )

            case .delegate:
                return .none
            }
        }
    }

    // MARK: - Helpers

    private func beginIfNeeded(_ state: inout State) -> Effect<Action> {
        if state.isActive, !state.isFinished { return .none }
        let isPro = state.$isPro
        state = State()
        state.$isPro = isPro
        state.isActive = true
        state.followsPastes = paste.isAccessibilityTrusted()
        return .merge(
            .cancel(id: CancelID.finish),
            .run { _ in await hud.show() },
            state.followsPastes ? observe() : .none,
            // Access can be allowed (or taken away) while the line is waiting.
            .run { send in
                for await _ in clock.timer(interval: .seconds(1)) {
                    await send(.trustChanged(paste.isAccessibilityTrusted()))
                }
            }
            .cancellable(id: CancelID.trust, cancelInFlight: true)
        )
    }

    private func observe() -> Effect<Action> {
        .run { send in
            for await _ in pasteObserver.pastes() { await send(.pasteObserved) }
        }
        .cancellable(id: CancelID.observe, cancelInFlight: true)
    }

    /// Looks the clips up, replacing each group with its pieces.
    private func resolve(_ ids: [UUID]) -> Effect<Action> {
        .run { send in
            var entries: [State.Entry] = []
            for id in ids {
                guard let item = try await clipboardStore.item(id) else { continue }
                for piece in item.isGroup ? item.members : [item] {
                    entries.append(.init(id: UUID(), itemID: piece.id, title: piece.displayTitle, symbol: piece.kind.symbolName))
                }
            }
            await send(.resolved(entries), animation: .smooth(duration: 0.28))
        } catch: { error, _ in
            logger.error("Queue lookup failed: \(error.localizedDescription)")
        }
    }

    /// Puts the current clip on the clipboard. A fresh marker matches no row, so
    /// the monitor neither records this write nor moves the clip in History.
    private func load(_ state: State) -> Effect<Action> {
        guard let entry = state.current else { return .none }
        return .run { send in
            guard let payload = try await clipboardStore.payload(entry.itemID) else {
                await send(.loadFailed)
                return
            }
            await paste.write(payload, UUID(), false)
            await send(.loaded(changeCount: paste.changeCount()))
        } catch: { error, send in
            logger.error("Queue load failed: \(error.localizedDescription)")
            await send(.loadFailed)
        }
        .cancellable(id: CancelID.load, cancelInFlight: true)
    }

    /// After the line moved: load the next clip, wait for more copies, or finish.
    private func arrive(_ state: inout State) -> Effect<Action> {
        state.loadedChangeCount = nil
        if state.current != nil { return load(state) }
        if state.isCollecting { return .none }
        state.isFinished = true
        return .run { send in
            await workspace.haptic(.levelChange)
            try await clock.sleep(for: .milliseconds(1400))
            await send(.finished)
        }
        .cancellable(id: CancelID.finish, cancelInFlight: true)
    }
}
