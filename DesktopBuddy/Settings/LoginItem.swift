import ServiceManagement

/// Launch at login via the modern ServiceManagement API (no helper app needed).
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static var statusText: String {
        switch SMAppService.mainApp.status {
        case .enabled: "Desktop Buddy will open when you log in."
        case .requiresApproval: "Approve Desktop Buddy in System Settings › General › Login Items."
        case .notRegistered: "Off"
        case .notFound: "Unavailable for this copy of the app. Move it to Applications and try again."
        @unknown default: "Unknown"
        }
    }

    /// Returns an error message on failure.
    static func set(_ enabled: Bool) -> String? {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
