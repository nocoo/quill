import Foundation
import QuillCore
import ServiceManagement

@MainActor
enum LaunchAtLoginAdapter {
    static var isInApplicationsFolder: Bool {
        let path = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        let homeApps = (NSHomeDirectory() as NSString).appendingPathComponent("Applications") + "/"
        return path.hasPrefix("/Applications/") || path.hasPrefix(homeApps)
    }

    static var abbreviatedBundlePath: String {
        (Bundle.main.bundleURL.resolvingSymlinksInPath().path as NSString).abbreviatingWithTildeInPath
    }

    static func status(isTestMode: Bool) -> LaunchAtLoginStatus {
        guard !isTestMode else { return .disabled }
        return mapStatus(SMAppService.mainApp.status, inApplications: isInApplicationsFolder)
    }

    static func setEnabled(_ enabled: Bool, isTestMode: Bool) throws -> LaunchAtLoginStatus {
        guard !isTestMode else { return .disabled }
        let current = SMAppService.mainApp.status
        if enabled {
            if current != .enabled {
                try SMAppService.mainApp.register()
            }
        } else if current == .enabled || current == .requiresApproval {
            try SMAppService.mainApp.unregister()
        }
        return mapStatus(SMAppService.mainApp.status, inApplications: isInApplicationsFolder)
    }

    static func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private static func mapStatus(_ raw: SMAppService.Status, inApplications: Bool) -> LaunchAtLoginStatus {
        switch raw {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notRegistered: .disabled
        case .notFound: inApplications ? .disabled : .unavailable
        @unknown default: .disabled
        }
    }
}

extension QuillVersion {
    static var isLocalDevLaunch: Bool {
        let path = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        return isLocalDevBundlePath(path, homeDirectory: NSHomeDirectory())
    }

    static var displayVersionText: String {
        let path = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        return displayLabel(bundlePath: path, homeDirectory: NSHomeDirectory())
    }
}
