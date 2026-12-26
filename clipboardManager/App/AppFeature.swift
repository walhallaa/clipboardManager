//
//  AppFeature.swift
//  clipboardManager
//
//  Root reducer: composes the panel and settings features and owns app-level
//  concerns (global hotkey, update checks, menu bar commands, settings window, quitting).
//

import ComposableArchitecture
import Foundation

@Reducer
struct AppFeature {
    @ObservableState
    struct State: Equatable {
        var history = HistoryFeature.State()
        var settings = SettingsFeature.State()
        var onboarding = OnboardingFeature.State()
        var queue = PasteQueueFeature.State()
        var paywall = PaywallFeature.State()
        var sync = SyncFeature.State()
        @Shared(.isPro) var isPro
        @Shared(.hasCompletedOnboarding) var hasCompletedOnboarding
        @Shared(.toggleShortcut) var toggleShortcut
        @Shared(.availableUpdate) var availableUpdate
        @Shared(.skippedUpdateVersion) var skippedUpdateVersion
    }

    enum Action {
        case appLaunched
        case hotKeyPressed
        case dockIconClicked
        case proChanged(Bool)
        case menuToggleCollecting
        case menuShowPro
        case showPaywall(ProFeature?)
        case shortcutChanged(KeyboardShortcutSpec)
        case updateChecked(AppStoreListing?)
        case menuShowPanel
        case menuOpenSettings
        case menuShowOnboarding
        case menuClearHistory
        case menuOpenUpdate
        case menuQuit
        case history(HistoryFeature.Action)
        case settings(SettingsFeature.Action)
        case onboarding(OnboardingFeature.Action)
        case queue(PasteQueueFeature.Action)
        case paywall(PaywallFeature.Action)
        case sync(SyncFeature.Action)
    }

    private enum CancelID { case hotKey, updates }

    @Dependency(\.hotKeys) var hotKeys
    @Dependency(\.settingsWindow) var settingsWindow
    @Dependency(\.onboardingWindow) var onboardingWindow
    @Dependency(\.paywallWindow) var paywallWindow
    @Dependency(\.purchases) var purchases
    @Dependency(\.workspace) var workspace
    @Dependency(\.updates) var updates
    @Dependency(\.continuousClock) var clock

    var body: some ReducerOf<Self> {
        Scope(state: \.history, action: \.history) { HistoryFeature() }
        Scope(state: \.settings, action: \.settings) { SettingsFeature() }
        Scope(state: \.onboarding, action: \.onboarding) { OnboardingFeature() }
        Scope(state: \.queue, action: \.queue) { PasteQueueFeature() }
        Scope(state: \.paywall, action: \.paywall) { PaywallFeature() }
        Scope(state: \.sync, action: \.sync) { SyncFeature() }

        Reduce { state, action in
            switch action {
            case .appLaunched:
                let shortcut = state.$toggleShortcut
                @Shared(.onboardingStep) var onboardingStep
                // A saved step means it was open when Mahmut had to restart for a permission.
                let showOnboarding = !state.hasCompletedOnboarding || onboardingStep != 0
                return .merge(
                    .send(.history(.task)),
                    .send(.sync(.task)),
                    .run { send in
                        for await unlocked in purchases.entitlement() { await send(.proChanged(unlocked)) }
                    },
                    .run { _ in
                        guard showOnboarding else { return }
                        try await clock.sleep(for: .seconds(1))
                        await onboardingWindow.open()
                    },
                    hotKeyEffect(state.toggleShortcut),
                    .run { send in
                        for await spec in shortcut.publisher.values.dropFirst() { await send(.shortcutChanged(spec)) }
                    },
                    .run { send in
                        try await clock.sleep(for: .seconds(15))
                        await send(.updateChecked(try? await updates.check()))
                        for await _ in clock.timer(interval: .seconds(24 * 3600)) {
                            await send(.updateChecked(try? await updates.check()))
                        }
                    }
                    .cancellable(id: CancelID.updates)
                )

            case .hotKeyPressed, .menuShowPanel:
                return .send(.history(.togglePresentation))

            case .dockIconClicked:
                return state.history.isPresented ? .none : .send(.history(.present))

            case let .proChanged(unlocked):
                guard state.isPro != unlocked else { return .none }
                state.$isPro.withLock { $0 = unlocked }
                return .none

            case let .showPaywall(feature), let .settings(.delegate(.showPaywall(feature))), let .history(.delegate(.showPaywall(feature))):
                state.paywall.highlighted = feature
                return .merge(
                    .send(.history(.dismiss(.lostFocus))),
                    .run { _ in await paywallWindow.open() }
                )

            case .menuShowPro, .onboarding(.delegate(.showPaywall)):
                return .send(.showPaywall(nil))

            case .queue(.delegate(.showPaywall)):
                return .send(.showPaywall(.queue))

            case let .history(.delegate(.queue(ids))):
                return .send(.queue(.enqueue(ids)))

            case .history(.delegate(.collect)):
                return .send(.queue(.startCollecting))

            case .menuToggleCollecting:
                return .send(.queue(state.queue.isActive ? .stop : .startCollecting))

            case let .history(.delegate(.captured(id))):
                return .send(.queue(.captured(id)))

            case let .sync(.event(.applied(inserted))):
                return .send(.history(.synced(inserted: inserted)))

            case let .shortcutChanged(spec):
                return hotKeyEffect(spec)

            case let .updateChecked(listing):
                guard let listing,
                      AppVersion.isNewer(listing.version, than: AppVersion.current),
                      listing.version != state.skippedUpdateVersion
                else { return .none }
                state.$availableUpdate.withLock { $0 = AvailableUpdate(listing: listing, foundAt: Date()) }
                return .none

            case let .settings(.delegate(.shortcutRecording(recording))):
                // Don't let the current shortcut fire while the user is recording a new one.
                return recording ? .cancel(id: CancelID.hotKey) : hotKeyEffect(state.toggleShortcut)

            case .menuOpenSettings:
                return .merge(
                    .send(.history(.dismiss(.lostFocus))),
                    .run { _ in await settingsWindow.open() }
                )

            case let .history(.delegate(.openSettings(section))):
                if let section { state.settings.section = section }
                return .merge(
                    .send(.history(.dismiss(.lostFocus))),
                    .run { _ in await settingsWindow.open() }
                )

            case .menuShowOnboarding, .settings(.delegate(.showOnboarding)):
                return .merge(
                    .send(.history(.dismiss(.lostFocus))),
                    .run { _ in await onboardingWindow.open() }
                )

            case let .onboarding(.delegate(.finished(openPanel))):
                return .run { send in
                    await onboardingWindow.close()
                    guard openPanel else { return }
                    try await clock.sleep(for: .milliseconds(300))
                    await send(.history(.present))
                }

            case .menuClearHistory, .settings(.delegate(.clearHistory)):
                return .send(.history(.clearAllTapped))

            case .menuOpenUpdate:
                guard let update = state.availableUpdate else { return .none }
                return .run { _ in await workspace.open(update.listing.storeURL) }

            case .menuQuit, .history(.delegate(.quit)):
                return .run { _ in await workspace.terminate() }

            case .history, .settings, .onboarding, .queue, .paywall, .sync:
                return .none
            }
        }
    }

    private func hotKeyEffect(_ spec: KeyboardShortcutSpec) -> Effect<Action> {
        .run { send in
            for await _ in hotKeys.presses(spec) { await send(.hotKeyPressed) }
        }
        .cancellable(id: CancelID.hotKey, cancelInFlight: true)
    }
}
