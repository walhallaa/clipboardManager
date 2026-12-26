//
//  SettingsFeature.swift
//  clipboardManager
//

import ComposableArchitecture
import Foundation

@Reducer
struct SettingsFeature {
    @ObservableState
    struct State: Equatable {
        @Shared(.retainCount) var retainCount
        @Shared(.maxAgeHours) var maxAgeHours
        @Shared(.sensitiveMaxAgeMinutes) var sensitiveMaxAgeMinutes
        @Shared(.keyboardNavigation) var keyboardNavigation
        @Shared(.autoPaste) var autoPaste
        @Shared(.panelSurface) var panelSurface
        @Shared(.panelMotion) var panelMotion
        @Shared(.selectionStyle) var selectionStyle
        @Shared(.spokenAnnouncements) var spokenAnnouncements
        @Shared(.ignoreConcealed) var ignoreConcealed
        @Shared(.recordSensitive) var recordSensitive
        @Shared(.recognizeImageText) var recognizeImageText
        @Shared(.fetchLinkTitles) var fetchLinkTitles
        @Shared(.groupMultiCopies) var groupMultiCopies
        @Shared(.dragMode) var dragMode
        @Shared(.showShortcutHints) var showShortcutHints
        @Shared(.capturePaused) var capturePaused
        @Shared(.toggleShortcut) var toggleShortcut
        @Shared(.availableUpdate) var availableUpdate
        @Shared(.skippedUpdateVersion) var skippedUpdateVersion
        @Shared(.isPro) var isPro
        @Shared(.snippets) var snippets
        @Shared(.ignoredApps) var ignoredApps
        @Shared(.syncEnabled) var syncEnabled
        @Shared(.syncHistory) var syncHistory
        @Shared(.syncStatus) var syncStatus

        /// The snippet being written; new ones aren't in the list until saved.
        var editingSnippet: Snippet?
        var cloudMessage: String?
        var section: Section? = .general
        var launchAtLogin = false
        var launchAtLoginError: String?
        var isAccessibilityTrusted = false
        var hasFullDiskAccess = false
        var launchNeedsApproval = false
        var storageFootprint: Int64 = 0
        var isRecordingShortcut = false
        var updateCheck: UpdateCheckState = .idle

        enum UpdateCheckState: Equatable, Sendable {
            case idle
            case checking
            case upToDate
            case available(String)
            case notListed
            case failed(String)
        }

        enum Section: String, CaseIterable, Identifiable, Equatable, Sendable {
            case general = "General"
            case capture = "Capture"
            case privacy = "Privacy"
            case dragAndPaste = "Drag & Paste"
            case snippets = "Snippets"
            case sync = "iCloud Sync"
            case accessibility = "Accessibility"
            case shortcuts = "Shortcuts"
            case pro = "Mahmut Pro"
            case about = "About"

            var id: String { rawValue }
            var symbol: String {
                switch self {
                case .general: "gearshape"
                case .capture: "doc.on.clipboard"
                case .privacy: "lock.shield"
                case .dragAndPaste: "hand.draw"
                case .snippets: "text.quote"
                case .sync: "icloud"
                case .accessibility: "accessibility"
                case .shortcuts: "keyboard"
                case .pro: "sparkles"
                case .about: "info.circle"
                }
            }
        }
    }

    enum Action: BindableAction {
        case binding(BindingAction<State>)
        /// The settings window was shown or closed. The window outlives its
        /// content, so a view `.task` would keep polling after it closes.
        case windowVisibilityChanged(Bool)
        case refresh
        case statusLoaded(launch: LaunchAtLoginClient.Status, accessibility: Bool, fullDiskAccess: Bool, storage: Int64)
        case launchAtLoginToggled(Bool)
        case launchAtLoginFailed(String)
        case requestAccessibility
        case openAccessibilitySettings
        case openAccessibilityDisplaySettings
        case openFullDiskAccessSettings
        case openLoginItemsSettings
        case showOnboardingTapped
        case clearHistoryTapped
        case shortcutRecordingChanged(Bool)
        case shortcutRecorded(KeyboardShortcutSpec)
        case resetShortcut
        case checkForUpdates
        case updateCheckFinished(AppStoreListing?, failure: String?)
        case openUpdate
        case skipUpdate
        case newSnippetTapped
        case snippetTapped(Snippet)
        case snippetSaved(Snippet)
        case snippetDeleted(UUID)
        case ignoreAppTapped
        case appIgnored(IgnoredApp)
        case stopIgnoring(IgnoredApp)
        case syncToggled(Bool)
        case syncNowTapped
        case removeFromCloudTapped
        case removedFromCloud(failure: String?)
        case showPro(ProFeature?)
        case delegate(Delegate)

        enum Delegate: Equatable {
            case clearHistory
            case showOnboarding
            case shortcutRecording(Bool)
            case showPaywall(ProFeature?)
        }
    }

    private enum CancelID { case statusPolling }

    @Dependency(\.launchAtLogin) var launchAtLogin
    @Dependency(\.paste) var paste
    @Dependency(\.clipboardStore) var clipboardStore
    @Dependency(\.workspace) var workspace
    @Dependency(\.updates) var updates
    @Dependency(\.sync) var sync
    @Dependency(\.continuousClock) var clock

    var body: some ReducerOf<Self> {
        BindingReducer()
        Reduce { state, action in
            switch action {
            case .binding:
                return .none

            case let .windowVisibilityChanged(visible):
                guard visible else {
                    // The global shortcut is off while a new one is recorded: never leave it so.
                    return .merge(.cancel(id: CancelID.statusPolling), .send(.shortcutRecordingChanged(false)))
                }
                return .run { send in
                    await send(.refresh)
                    // Accessibility can be granted in System Settings while this window is open.
                    for await _ in clock.timer(interval: .seconds(2)) { await send(.refresh) }
                }
                .cancellable(id: CancelID.statusPolling, cancelInFlight: true)

            case .refresh:
                return .run { send in
                    let storage = await clipboardStore.storageFootprint()
                    await send(
                        .statusLoaded(
                            launch: launchAtLogin.status(),
                            accessibility: paste.isAccessibilityTrusted(),
                            fullDiskAccess: workspace.hasFullDiskAccess(),
                            storage: storage
                        ),
                        animation: .smooth
                    )
                }

            case let .statusLoaded(launch, accessibility, fullDiskAccess, storage):
                state.launchAtLogin = launch != .off
                state.launchNeedsApproval = launch == .needsApproval
                state.isAccessibilityTrusted = accessibility
                state.hasFullDiskAccess = fullDiskAccess
                state.storageFootprint = storage
                return .none

            case let .launchAtLoginToggled(enabled):
                state.launchAtLogin = enabled
                state.launchAtLoginError = nil
                return .run { send in
                    do {
                        try launchAtLogin.setEnabled(enabled)
                    } catch {
                        await send(.launchAtLoginFailed(error.localizedDescription))
                    }
                    await send(.refresh)
                }

            case let .launchAtLoginFailed(message):
                state.launchAtLoginError = message
                return .none

            case .requestAccessibility:
                // No system prompt: it shows only once and can't fix a stale entry.
                // The guide's drag in works in every case.
                return .run { send in
                    await workspace.openAccessibilitySettings()
                    await send(.refresh)
                }

            case .openAccessibilitySettings:
                return .run { _ in await workspace.openAccessibilitySettings() }

            case .openAccessibilityDisplaySettings:
                return .run { _ in await workspace.openAccessibilityDisplaySettings() }

            case .openFullDiskAccessSettings:
                return .run { _ in await workspace.openFullDiskAccessSettings() }

            case .openLoginItemsSettings:
                return .run { _ in launchAtLogin.openLoginItemsSettings() }

            case .showOnboardingTapped:
                return .send(.delegate(.showOnboarding))

            case .clearHistoryTapped:
                return .send(.delegate(.clearHistory))

            case let .shortcutRecordingChanged(recording):
                guard state.isRecordingShortcut != recording else { return .none }
                state.isRecordingShortcut = recording
                return .send(.delegate(.shortcutRecording(recording)))

            case let .shortcutRecorded(spec):
                state.$toggleShortcut.withLock { $0 = spec }
                state.isRecordingShortcut = false
                return .send(.delegate(.shortcutRecording(false)))

            case .resetShortcut:
                state.$toggleShortcut.withLock { $0 = .default }
                return .none

            // MARK: Updates

            case .checkForUpdates:
                guard state.updateCheck != .checking else { return .none }
                state.updateCheck = .checking
                return .run { send in
                    do {
                        let listing = try await updates.check()
                        await send(.updateCheckFinished(listing, failure: nil), animation: .smooth)
                    } catch {
                        await send(.updateCheckFinished(nil, failure: error.localizedDescription), animation: .smooth)
                    }
                }

            case let .updateCheckFinished(listing, failure):
                if let failure {
                    state.updateCheck = .failed(failure)
                    return .none
                }
                guard let listing else {
                    state.updateCheck = .notListed
                    return .none
                }
                if AppVersion.isNewer(listing.version, than: AppVersion.current) {
                    state.updateCheck = .available(listing.version)
                    state.$availableUpdate.withLock { $0 = AvailableUpdate(listing: listing, foundAt: Date()) }
                } else {
                    state.updateCheck = .upToDate
                    state.$availableUpdate.withLock { $0 = nil }
                }
                return .none

            case .openUpdate:
                guard let update = state.availableUpdate else { return .none }
                return .run { _ in await workspace.open(update.listing.storeURL) }

            case .skipUpdate:
                guard let update = state.availableUpdate else { return .none }
                state.$skippedUpdateVersion.withLock { $0 = update.listing.version }
                state.$availableUpdate.withLock { $0 = nil }
                state.updateCheck = .idle
                return .none

            // MARK: Snippets

            case .newSnippetTapped:
                guard state.isPro || state.snippets.count < ProLimits.snippets else { return .send(.showPro(.snippets)) }
                state.editingSnippet = Snippet(title: "", body: "")
                return .none

            case let .snippetTapped(snippet):
                state.editingSnippet = snippet
                return .none

            case var .snippetSaved(snippet):
                state.editingSnippet = nil
                snippet.updatedAt = Date()
                let saved = snippet
                state.$snippets.withLock { _ = $0.updateOrAppend(saved) }
                return .none

            case let .snippetDeleted(id):
                state.editingSnippet = nil
                state.$snippets.withLock { _ = $0.remove(id: id) }
                return .none

            // MARK: Ignored apps

            case .ignoreAppTapped:
                return .run { send in
                    if let app = await workspace.chooseApp() { await send(.appIgnored(app), animation: .smooth) }
                }

            case let .appIgnored(app):
                state.$ignoredApps.withLock { _ = $0.updateOrAppend(app) }
                return .none

            case let .stopIgnoring(app):
                state.$ignoredApps.withLock { _ = $0.remove(id: app.id) }
                return .none

            // MARK: iCloud

            case let .syncToggled(enabled):
                guard state.isPro || !enabled else { return .send(.showPro(.sync)) }
                state.cloudMessage = nil
                state.$syncEnabled.withLock { $0 = enabled }
                return .none

            case .syncNowTapped:
                return .run { _ in await sync.syncNow() }

            case .removeFromCloudTapped:
                return .run { send in
                    guard await workspace.confirm(
                        "Remove Mahmut's data from iCloud?",
                        "The copy in iCloud is deleted and syncing stops on all your Macs. Each Mac keeps what it has now.",
                        "Remove from iCloud"
                    ) else { return }
                    do {
                        try await sync.eraseCloud()
                        await send(.removedFromCloud(failure: nil), animation: .smooth)
                    } catch {
                        await send(.removedFromCloud(failure: error.localizedDescription), animation: .smooth)
                    }
                }

            case let .removedFromCloud(failure):
                state.$syncEnabled.withLock { $0 = false }
                state.cloudMessage = failure.map { "Couldn't remove it: \($0)" } ?? "Removed from iCloud. This Mac still has everything."
                return .none

            case let .showPro(feature):
                return .send(.delegate(.showPaywall(feature)))

            case .delegate:
                return .none
            }
        }
    }
}
