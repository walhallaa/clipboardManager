//
//  OnboardingFeature.swift
//  clipboardManager
//
//  The welcome guide: what Mahmut does, and the two permissions worth granting.
//  Shown once on first launch; replayable from Settings and the menu bar.
//

import ComposableArchitecture
import Foundation

@Reducer
struct OnboardingFeature {
    @ObservableState
    struct State: Equatable {
        enum Step: Int, CaseIterable, Equatable, Sendable {
            case welcome, autoPaste, files, startup, done
        }

        var step: Step = .welcome
        var isOpen = false
        /// Full Disk Access applies only after a restart; offer one once they've been there.
        var visitedFileAccess = false
        var isAccessibilityTrusted = false
        var hasFullDiskAccess = false
        var launchStatus: LaunchAtLoginClient.Status = .off
        var launchAtLogin: Bool { launchStatus != .off }
        @Shared(.toggleShortcut) var toggleShortcut
        @Shared(.hasCompletedOnboarding) var hasCompletedOnboarding
        @Shared(.onboardingStep) var savedStep

        var isFirstStep: Bool { step == .welcome }
        var isLastStep: Bool { step == .done }
    }

    enum Action {
        case windowVisibilityChanged(Bool)
        case refresh
        case statusLoaded(Status)
        case next
        case back
        case requestAccessibility
        case openAccessibilitySettings
        case openFullDiskAccessSettings
        case openLoginItemsSettings
        case reopenApp
        case seeProTapped
        case launchAtLoginToggled(Bool)
        case finish(openPanel: Bool)
        case delegate(Delegate)

        struct Status: Equatable, Sendable {
            var accessibility: Bool
            var fullDiskAccess: Bool
            var launch: LaunchAtLoginClient.Status
        }

        enum Delegate: Equatable {
            case finished(openPanel: Bool)
            case showPaywall
        }
    }

    private enum CancelID { case statusPolling }

    @Dependency(\.paste) var paste
    @Dependency(\.launchAtLogin) var launchAtLogin
    @Dependency(\.workspace) var workspace
    @Dependency(\.continuousClock) var clock

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case let .windowVisibilityChanged(visible):
                guard visible else {
                    // Closed by hand (quitting doesn't come through here): that's a "no
                    // thanks", so it won't open by itself again. The menu still has it.
                    state.isOpen = false
                    state.$hasCompletedOnboarding.withLock { $0 = true }
                    state.$savedStep.withLock { $0 = 0 }
                    return .cancel(id: CancelID.statusPolling)
                }
                if !state.isOpen {
                    state.isOpen = true
                    state.visitedFileAccess = false
                    // Pick up where the guide was if the app was reopened midway.
                    state.step = State.Step(rawValue: state.savedStep) ?? .welcome
                }
                // Permissions are granted in System Settings while this is open,
                // so keep checking; each step flips to a checkmark on its own.
                return .run { send in
                    await send(.refresh)
                    for await _ in clock.timer(interval: .seconds(1)) { await send(.refresh) }
                }
                .cancellable(id: CancelID.statusPolling, cancelInFlight: true)

            case .refresh:
                let status = Action.Status(
                    accessibility: paste.isAccessibilityTrusted(),
                    fullDiskAccess: workspace.hasFullDiskAccess(),
                    launch: launchAtLogin.status()
                )
                return .send(.statusLoaded(status))

            case let .statusLoaded(status):
                guard status.accessibility != state.isAccessibilityTrusted
                    || status.fullDiskAccess != state.hasFullDiskAccess
                    || status.launch != state.launchStatus
                else { return .none }
                state.isAccessibilityTrusted = status.accessibility
                state.hasFullDiskAccess = status.fullDiskAccess
                state.launchStatus = status.launch
                return .none

            case .next:
                guard let next = State.Step(rawValue: state.step.rawValue + 1) else { return .none }
                state.step = next
                state.$savedStep.withLock { $0 = next == .done ? 0 : next.rawValue }
                if next == .done { state.$hasCompletedOnboarding.withLock { $0 = true } }
                return .none

            case .back:
                guard let previous = State.Step(rawValue: state.step.rawValue - 1) else { return .none }
                state.step = previous
                state.$savedStep.withLock { $0 = previous.rawValue }
                return .none

            case .requestAccessibility:
                // No system prompt: it shows only once and can't fix a stale entry.
                // The guide's drag in works in every case.
                return .run { _ in await workspace.openAccessibilitySettings() }

            case .openAccessibilitySettings:
                return .run { _ in await workspace.openAccessibilitySettings() }

            case .reopenApp:
                return .run { _ in await workspace.relaunch() }

            case .seeProTapped:
                return .send(.delegate(.showPaywall))

            case .openFullDiskAccessSettings:
                state.visitedFileAccess = true
                return .run { _ in await workspace.openFullDiskAccessSettings() }

            case .openLoginItemsSettings:
                return .run { _ in launchAtLogin.openLoginItemsSettings() }

            case let .launchAtLoginToggled(enabled):
                state.launchStatus = enabled ? .on : .off
                return .run { send in
                    try? launchAtLogin.setEnabled(enabled)
                    await send(.refresh)
                }

            case let .finish(openPanel):
                state.$hasCompletedOnboarding.withLock { $0 = true }
                state.$savedStep.withLock { $0 = 0 }
                return .send(.delegate(.finished(openPanel: openPanel)))

            case .delegate:
                return .none
            }
        }
    }
}
