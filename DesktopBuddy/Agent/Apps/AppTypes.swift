import AppKit

/// An app on this Mac. `pid` is set while it runs.
nonisolated struct AppTarget: Equatable, Sendable {
    var name: String
    var bundleID: String
    var path: String
    var pid: Int32?
}

/// What macOS says about a control Bimo wants to use, read right before asking permission and again before acting.
nonisolated struct AppElement: Equatable, Sendable {
    var role: String
    var subrole = ""
    var label = ""
    var value = ""
    var identifier = ""
    var enabled = true
    /// Address the control opens, for links.
    var url: String?
    /// Set when the control is inside a file panel: "save" or "open".
    var filePanel: String?
    /// The file name typed in that save panel.
    var fileName: String?

    var isSecure: Bool { subrole == "AXSecureTextField" || role == "AXSecureTextField" }
    var isEditable: Bool { ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXSecureTextField"].contains(role) }
    var isMultiline: Bool { role == "AXTextArea" }
    var isSearchField: Bool { isEditable && (subrole == "AXSearchField" || role == "AXSearchField" || label.lowercased().contains("search")) }

    /// Role in words: "button", "text field".
    var kind: String {
        if isSecure { return "password field" }
        if isEditable && isSearchField { return "search field" }
        return Self.kinds[role] ?? String(role.dropFirst(role.hasPrefix("AX") ? 2 : 0)).lowercased()
    }

    static let kinds: [String: String] = [
        "AXButton": "button", "AXMenuButton": "menu button", "AXPopUpButton": "pop-up menu", "AXCheckBox": "checkbox",
        "AXRadioButton": "radio button", "AXTextField": "text field", "AXTextArea": "text area", "AXComboBox": "combo box",
        "AXSlider": "slider", "AXLink": "link", "AXDisclosureTriangle": "disclosure", "AXIncrementor": "stepper",
        "AXRow": "row", "AXMenuItem": "menu item", "AXCell": "cell", "AXSwitch": "switch",
    ]
}

/// One line of a window as the AI sees it: plain text (`ref == nil`) or a numbered control.
nonisolated struct AppItem: Equatable, Sendable {
    var ref: Int?
    var element: AppElement
    var focused = false
    var selected = false
}

/// The front window of an app, in reading order.
nonisolated struct AppSnapshot: Equatable, Sendable {
    var window: String?
    var otherWindows: [String] = []
    var items: [AppItem] = []
    /// Rows of long lists that are scrolled out of view.
    var hiddenRows = 0
    /// The window was too big (or too slow) to read completely.
    var truncated = false
}

/// What a menu path leads to.
nonisolated enum AppMenuLookup: Equatable, Sendable {
    case item(path: [String], enabled: Bool)
    case submenu(path: [String], items: [String])
    case notFound(missing: String, options: [String])
}

/// A key or shortcut such as "return" or "cmd+shift+n".
nonisolated struct KeyCombo: Equatable, Sendable {
    var command = false, shift = false, option = false, control = false
    /// A name from `namedKeys` or a single lowercase character.
    var key = ""

    static let namedKeys: [String: UInt16] = [
        "return": 36, "tab": 48, "space": 49, "delete": 51, "escape": 53, "left": 123, "right": 124, "down": 125, "up": 126,
        "pageup": 116, "pagedown": 121, "home": 115, "end": 119,
    ]
    static let navigationKeys: Set<String> = ["tab", "escape", "left", "right", "down", "up", "pageup", "pagedown", "home", "end"]

    var isNamed: Bool { Self.namedKeys[key] != nil }
    var hasModifier: Bool { command || option || control }

    var display: String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "")
            + (isNamed ? key.capitalized : key.uppercased())
    }

    init(_ text: String) throws {
        let parts = text.lowercased().replacingOccurrences(of: " ", with: "").split(separator: "+").map(String.init)
        for part in parts.dropLast() {
            switch part {
            case "cmd", "command", "⌘": command = true
            case "shift", "⇧": shift = true
            case "opt", "option", "alt", "⌥": option = true
            case "ctrl", "control", "⌃": control = true
            default: throw ToolError.invalidInput("unknown modifier '\(part)'; use cmd, shift, option or control")
            }
        }
        let aliases = ["enter": "return", "esc": "escape", "backspace": "delete", "arrowup": "up", "arrowdown": "down",
                       "arrowleft": "left", "arrowright": "right"]
        guard let last = parts.last else { throw ToolError.invalidInput("'keys' is empty") }
        key = aliases[last] ?? last
        guard isNamed || key.count == 1 else { throw ToolError.invalidInput("unknown key '\(last)'") }
        guard isNamed || hasModifier else { throw ToolError.invalidInput("to type text, use type_in_app; this tool is for keys and shortcuts") }
    }
}

/// Permission scopes for apps: "app:<bundle id>", or `runningList` for the names of running apps.
nonisolated enum AppScope {
    static let runningList = "app:*names"
    static func app(_ bundleID: String) -> String { "app:" + bundleID }
    static func isApp(_ scope: String) -> Bool { scope.hasPrefix("app:") }
}

extension AppScope {
    /// The app's name for people, e.g. "Notes".
    @MainActor static func display(_ scope: String) -> String {
        guard scope != runningList else { return "names of running apps" }
        let id = String(scope.dropFirst(4))
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return id }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
}
