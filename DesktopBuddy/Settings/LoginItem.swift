import ServiceManagement
import SwiftUI

/// Launch at login via the modern ServiceManagement API (no helper app needed).
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static var needsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    static var statusText: String {
        switch SMAppService.mainApp.status {
        case .enabled: "Desktop Buddy will open when you log in."
        case .requiresApproval: "Approve Desktop Buddy in System Settings › General › Login Items."
        case .notRegistered, .notFound: "Off"   // "not found" is also said of an app that was never turned on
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

/// The switch, in Settings under Companion and iPhone.
struct LoginToggle: View {
    @State private var isOn = LoginItem.isEnabled
    @State private var message = LoginItem.statusText

    var body: some View {
        Toggle(isOn: Binding(get: { isOn }, set: { wanted in
            let problem = LoginItem.set(wanted)
            isOn = LoginItem.isEnabled
            message = problem ?? LoginItem.statusText
            if LoginItem.needsApproval { LoginItem.openSystemSettings() }
        })) {
            Text("Open at login")
            Text(message)
        }
        .onAppear { isOn = LoginItem.isEnabled; message = LoginItem.statusText }
    }
}

#if DEBUG
extension LoginItem {
    /// `BUDDY_LOGIN_ITEM=on|off|status` changes or prints the setting and quits.
    static func runIfRequested() -> Bool {
        guard let wanted = ProcessInfo.processInfo.environment["BUDDY_LOGIN_ITEM"] else { return false }
        if wanted != "status", let problem = set(wanted == "on") { print("LOGIN problem: \(problem)") }
        print("LOGIN \(isEnabled ? "on" : "off"): \(statusText) (\(SMAppService.mainApp.status.rawValue))")
        return true
    }
}
#endif
