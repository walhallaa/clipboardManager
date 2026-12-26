//
//  AppDelegate.swift
//  clipboardManager
//
//  Builds the store with live AppKit-backed dependencies and hosts the two
//  windows (floating panel, settings). No business logic lives here.
//

import AppKit
import ComposableArchitecture
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store: StoreOf<AppFeature>
    private let panelController: PanelController
    private let settingsWindowController: SettingsWindowController
    private let onboardingWindowController: OnboardingWindowController
    private let paywallWindowController: PaywallWindowController
    private let queueHUDController: QueueHUDController

    override init() {
        let panelController = PanelController()
        let settingsWindowController = SettingsWindowController()
        let onboardingWindowController = OnboardingWindowController()
        let paywallWindowController = PaywallWindowController()
        let queueHUDController = QueueHUDController()
        self.panelController = panelController
        self.settingsWindowController = settingsWindowController
        self.onboardingWindowController = onboardingWindowController
        self.paywallWindowController = paywallWindowController
        self.queueHUDController = queueHUDController

        #if DEBUG
        // Samples and tests must not end up in the real snippet and ignored-app files.
        let environment = ProcessInfo.processInfo.environment
        if ["MAHMUT_SELF_TEST", "MAHMUT_SYNC_TEST", "MAHMUT_STORE_TEST", "MAHMUT_RENDER_DESIGN", "MAHMUT_RENDER_MARKETING"].contains(where: { environment[$0] == "1" }) {
            prepareDependencies {
                $0.defaultFileStorage = .inMemory
                $0.defaultAppStorage = UserDefaults(suiteName: "mahmut-debug-\(UUID().uuidString)")!
            }
        }
        #endif
        store = Store(initialState: AppFeature.State()) {
            AppFeature()
        } withDependencies: { dependencies in
            dependencies.panel = PanelClient(
                show: { await panelController.show() },
                hide: { await panelController.hide() },
                resize: { await panelController.resize(to: $0) },
                events: { panelController.makeEventStream() }
            )
            dependencies.settingsWindow = SettingsWindowClient(
                open: { await settingsWindowController.present() }
            )
            dependencies.onboardingWindow = OnboardingWindowClient(
                open: { await onboardingWindowController.present() },
                close: { await onboardingWindowController.dismiss() }
            )
            dependencies.paywallWindow = PaywallWindowClient(
                open: { await paywallWindowController.present() },
                close: { await paywallWindowController.dismiss() }
            )
            dependencies.queueHUD = QueueHUDClient(
                show: { await queueHUDController.show() },
                hide: { await queueHUDController.hide() }
            )
        }
        super.init()

        panelController.install(
            HistoryView(store: store.scope(state: \.history, action: \.history))
        )
        settingsWindowController.install(
            SettingsView(store: store.scope(state: \.settings, action: \.settings))
        )
        settingsWindowController.onVisibilityChange = { [store] visible in
            store.send(.settings(.windowVisibilityChanged(visible)))
        }
        onboardingWindowController.install(
            OnboardingView(store: store.scope(state: \.onboarding, action: \.onboarding))
        )
        onboardingWindowController.onVisibilityChange = { [store] visible in
            store.send(.onboarding(.windowVisibilityChanged(visible)))
        }
        paywallWindowController.install(
            PaywallView(store: store.scope(state: \.paywall, action: \.paywall))
        )
        paywallWindowController.onVisibilityChange = { [store] visible in
            store.send(.paywall(.windowVisibilityChanged(visible)))
        }
        queueHUDController.install(
            QueueHUDView(store: store.scope(state: \.queue, action: \.queue))
        )
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        // Rendering stills must not touch the real history, clipboard or hotkey.
        let syncTest = ProcessInfo.processInfo.environment["MAHMUT_SYNC_TEST"] == "1"
        if syncTest || ProcessInfo.processInfo.environment["MAHMUT_SELF_TEST"] == "1" {
            Task { @MainActor in
                let passed = syncTest ? await SelfTest.runSync() : await SelfTest.run()
                fflush(stdout)
                exit(passed ? 0 : 1)
            }
            return
        }
        if ProcessInfo.processInfo.environment["MAHMUT_STORE_TEST"] == "1" {
            Task { @MainActor in
                let passed = await MarketingRenderer.renderStorePaywall(to: FileManager.default.temporaryDirectory.appending(path: "store-test", directoryHint: .isDirectory))
                fflush(stdout)
                exit(passed ? 0 : 1)
            }
            return
        }
        let rendering = ProcessInfo.processInfo.environment["MAHMUT_RENDER_DESIGN"] == "1"
        if !rendering { store.send(.appLaunched) }
        #else
        store.send(.appLaunched)
        #endif
        #if DEBUG
        // Developer conveniences: preview the panel or settings without the hotkey.
        let environment = ProcessInfo.processInfo.environment
        if environment["MAHMUT_SHOW_PANEL"] == "1" {
            Task { @MainActor [store] in
                try? await Task.sleep(for: .seconds(1))
                store.send(.menuShowPanel)
            }
        }
        if environment["MAHMUT_SHOW_SETTINGS"] == "1" { store.send(.menuOpenSettings) }
        if environment["MAHMUT_RENDER_DESIGN"] == "1" {
            Task { @MainActor in
                let directory = environment["MAHMUT_RENDER_DIR"].map { URL(fileURLWithPath: $0) }
                    ?? FileManager.default.temporaryDirectory.appending(path: "design-review", directoryHint: .isDirectory)
                MarketingRenderer.renderDesignReview(to: directory)
                NSApp.terminate(nil)
            }
        }
        if environment["MAHMUT_RENDER_MARKETING"] == "1" {
            Task { @MainActor in
                let directory = FileManager.default.temporaryDirectory.appending(path: "marketing", directoryHint: .isDirectory)
                await MarketingRenderer.renderAll(to: directory)
                NSApp.terminate(nil)
            }
        }
        #endif
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // The Dock icon is there because one of these is open: go back to it.
        if let window = WindowFocus.openWindows().first {
            if window.isMiniaturized { window.deminiaturize(nil) }
            WindowFocus.present(window)
        } else {
            store.send(.dockIconClicked)
        }
        return false
    }
}
