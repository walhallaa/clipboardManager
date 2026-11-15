//
//  LaunchAtLoginClient.swift
//  clipboardManager
//

import ComposableArchitecture
import ServiceManagement

struct LaunchAtLoginClient: Sendable {
    enum Status: Equatable, Sendable {
        case off, on
        /// Registered, but waiting for the user to switch it on in Login Items.
        case needsApproval
    }

    var isEnabled: @Sendable () -> Bool
    var status: @Sendable () -> Status
    var openLoginItemsSettings: @Sendable () -> Void
    var setEnabled: @Sendable (Bool) throws -> Void
}

extension LaunchAtLoginClient: DependencyKey {
    static let liveValue = LaunchAtLoginClient(
        isEnabled: { SMAppService.mainApp.status == .enabled },
        status: {
            switch SMAppService.mainApp.status {
            case .enabled: .on
            case .requiresApproval: .needsApproval
            default: .off
            }
        },
        openLoginItemsSettings: { SMAppService.openSystemSettingsLoginItems() },
        setEnabled: { enabled in
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        }
    )

    static let previewValue = LaunchAtLoginClient(isEnabled: { false }, status: { .off }, openLoginItemsSettings: {}, setEnabled: { _ in })
}

extension DependencyValues {
    var launchAtLogin: LaunchAtLoginClient {
        get { self[LaunchAtLoginClient.self] }
        set { self[LaunchAtLoginClient.self] = newValue }
    }
}
