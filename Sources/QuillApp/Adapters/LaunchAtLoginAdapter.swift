import Foundation
import QuillCore
import ServiceManagement

@MainActor
enum LaunchAtLoginAdapter {
    static func status(isTestMode: Bool) -> LaunchAtLoginStatus {
        guard !isTestMode else { return .disabled }
        return mapStatus(SMAppService.mainApp.status)
    }

    static func setEnabled(_ enabled: Bool, isTestMode: Bool) throws -> LaunchAtLoginStatus {
        guard !isTestMode else { return .disabled }
        if enabled {
            if SMAppService.mainApp.status != .enabled {
                try SMAppService.mainApp.register()
            }
        } else {
            if SMAppService.mainApp.status != .notRegistered {
                try SMAppService.mainApp.unregister()
            }
        }
        return mapStatus(SMAppService.mainApp.status)
    }

    static func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private static func mapStatus(_ raw: SMAppService.Status) -> LaunchAtLoginStatus {
        switch raw {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notRegistered: .disabled
        case .notFound: .unavailable
        @unknown default: .disabled
        }
    }
}
