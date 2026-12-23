import Foundation

/// Rules for operating other apps, applied in code before anything reaches the permission gate.
enum AppPolicy {
    enum Access: Equatable {
        case full
        /// Bimo may look but not click or type.
        case readOnly(String)
        case blocked(String)
    }

    enum Verdict: Equatable {
        case ordinary
        /// Asked every time (always a hard-gate category).
        case ask(PermissionCategory, String)
        case blocked(String)
    }

    // MARK: Which apps

    static let browsers = ["com.apple.safari", "com.google.chrome", "org.chromium.chromium", "org.mozilla.", "com.microsoft.edgemac",
                           "com.brave.browser", "company.thebrowser.", "com.operasoftware.", "com.vivaldi.", "com.kagi.kagimacos",
                           "com.duckduckgo.", "ai.perplexity.comet", "com.openai.atlas", "app.zen-browser."]
    static let secrets = ["com.apple.keychainaccess", "com.apple.passwords", "com.1password.", "com.agilebits.", "com.bitwarden.",
                          "com.lastpass.", "com.dashlane.", "org.keepassxc.", "com.authy.", "me.proton.pass", "in.sinew.enpass"]
    static let commandRunners = ["com.apple.terminal", "com.googlecode.iterm2", "dev.warp.", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
                                 "org.alacritty", "io.alacritty", "co.zeit.hyper", "com.github.wez.wezterm", "org.tabby",
                                 "com.apple.scripteditor", "com.apple.automator", "com.apple.shortcuts",
                                 "com.raycast.macos", "com.runningwithcrayons.alfred",
                                 // AI agents can run commands too, so telling one what to do is no different.
                                 "com.anthropic.", "com.openai."]
    static let codeEditors = ["com.microsoft.vscode", "com.vscodium", "com.todesktop.", "com.exafunction.windsurf", "com.jetbrains.",
                              "com.apple.dt.xcode", "dev.zed.zed", "com.sublimetext.", "com.google.android.studio"]
    static let system = ["com.apple.diskutility", "com.apple.installer", "com.apple.migrateassistant", "com.apple.securityagent",
                         "com.apple.loginwindow", "com.apple.screensharing", "com.microsoft.rdc.", "com.teamviewer.", "com.philandro.anydesk"]
    static let communication = ["com.apple.mobilesms", "com.apple.mail", "com.apple.facetime", "com.tinyspeck.slackmacgap",
                                "net.whatsapp.", "desktop.whatsapp", "ru.keepcoder.telegram", "org.telegram.", "com.hnc.discord",
                                "com.microsoft.teams", "us.zoom.", "com.microsoft.outlook", "org.whispersystems.", "com.readdle.smartemail",
                                "com.facebook.archon", "jp.naver.line", "com.viber.", "com.skype.", "com.linkedin."]
    static let systemSettings = "com.apple.systempreferences"

    private static func matches(_ bundleID: String, _ rules: [String]) -> Bool {
        let id = bundleID.lowercased()
        return rules.contains { id.hasPrefix($0) }
    }

    static func isCommunication(_ bundleID: String) -> Bool { matches(bundleID, communication) }

    static func access(_ bundleID: String) -> Access {
        let id = bundleID.lowercased()
        if id.isEmpty { return .blocked("Bimo cannot tell which app this is, so it does not operate it.") }
        if id.hasPrefix("dev.desktopbuddy") || id == Bundle.main.bundleIdentifier?.lowercased() {
            return .blocked("Bimo never operates its own app: approvals and settings are for the user only.")
        }
        if id == "com.apple.finder" {
            return .blocked("Bimo does not operate Finder. Use the file tools (list_folder, move_items, open_item and so on), which check their work.")
        }
        if matches(id, browsers) {
            return .blocked("Bimo never looks at or operates the user's own browsers. Use the browser tools, which have their own separate profile.")
        }
        if matches(id, secrets) { return .blocked("Bimo never opens or reads password and security-code apps.") }
        if matches(id, commandRunners) {
            return .blocked("Bimo does not operate apps that run commands or scripts. Explain this part in next_steps.")
        }
        if matches(id, system) { return .blocked("Bimo does not operate this system tool. Explain in next_steps what the user can do there.") }
        if matches(id, codeEditors) {
            return .readOnly("Bimo may look at code editors but not click or type in them (they can run commands). Use the file tools for text files.")
        }
        if id == "com.apple.activitymonitor" { return .readOnly("Bimo may look at Activity Monitor but not stop other programs.") }
        return .full
    }

    // MARK: Which actions

    static let sendingWords = [
        "send", "submit", "post", "publish", "share", "reply", "reply all", "forward", "comment", "buy", "purchase", "pay", "order",
        "checkout", "subscribe", "donate", "book", "reserve", "rent", "get", "install", "update", "update all", "call", "video", "audio", "facetime",
        "join", "start meeting", "answer", "invite", "accept", "decline", "agree", "sign in", "log in", "login", "sign up", "register",
        "sign out", "log out", "authorize", "allow", "always allow", "ok to send", "upload", "connect", "follow", "message", "fax", "print",
        "transfer", "confirm", "apply",
    ]
    static let destructiveWords = [
        "delete", "remove", "erase", "trash", "bin", "empty", "discard", "don t save", "dont save", "replace", "replace all", "overwrite", "reset",
        "revert", "revert to", "clear", "quit", "force quit", "restart", "shut down", "eject", "uninstall", "unlock", "format", "merge",
        "junk", "block", "archive", "move to",
    ]
    /// Labels that would match a word above but are harmless.
    private static let harmlessLabels: Set<String> = ["get info", "clear search", "clear formatting", "page setup", "message list", "call history",
                                                      "video", "audio", "archive folder", "print preview"]

    /// The hard-gate category a label calls for, if any.
    static func consequence(of label: String, bundleID: String) -> PermissionCategory? {
        let plain = label.lowercased().replacingOccurrences(of: "[^a-z ]", with: " ", options: .regularExpression)
            .split(separator: " ").joined(separator: " ")
        if bundleID.lowercased() == "com.apple.calculator" && plain.hasSuffix("clear") { return nil }
        if harmlessLabels.contains(plain) && !isCommunication(bundleID) { return nil }
        if WebPolicy.isConsequential(label, words: destructiveWords) { return .sensitiveAppAction }
        if WebPolicy.isConsequential(label, words: sendingWords) { return .externalCommunication }
        return nil
    }

    /// The word lists are English. When apps are likely shown in another language, buttons cannot be judged by name.
    static func labelsAreEnglish(_ languages: [String] = Locale.preferredLanguages) -> Bool {
        languages.first?.lowercased().hasPrefix("en") ?? true
    }

    /// Pressing, selecting or opening a control.
    static func judgePress(_ element: AppElement, app: AppTarget, english: Bool = labelsAreEnglish()) -> Verdict {
        if let stop = gateForApp(app, action: "Click “\(element.label.prefix(60))”") { return stop }
        let quoted = element.label.isEmpty ? "an unnamed \(element.kind)" : "“\(element.label.prefix(60))”"
        if let panel = element.filePanel, element.role == "AXButton" || element.role == "AXMenuItem", !isCancel(element.label),
           !["new document", "show options", "hide options"].contains(element.label.lowercased()) {
            if consequence(of: element.label, bundleID: app.bundleID) == .sensitiveAppAction {
                return .ask(.sensitiveAppAction, "Click \(quoted) in \(app.name), which may delete or replace"
                    + (element.fileName.map { " “\($0.prefix(80))” for good" } ?? " a file or document"))
            }
            return .ask(.sensitiveAppAction, panel == "save"
                ? "Click \(quoted) in \(app.name)'s save window" + (element.fileName.map { ", saving “\($0.prefix(80))”" } ?? "")
                : "Click \(quoted) in \(app.name)'s open window")
        }
        switch element.role {
        case "AXRow", "AXCell", "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXDisclosureTriangle", "AXSlider", "AXIncrementor":
            // These select, focus or expand; their labels are often other people's words (mail subjects, messages).
            return .ordinary
        case "AXLink":
            if let url = element.url, url.lowercased().hasPrefix("http") {
                return .ask(.externalCommunication, "Click the link \(quoted) in \(app.name), which opens \(url.prefix(120)) in your own browser")
            }
        default: break
        }
        if isCancel(element.label) { return .ordinary }
        if element.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Pop-ups only open a list; its items are judged when chosen.
            if element.role == "AXPopUpButton" || element.role == "AXMenuButton" { return .ordinary }
            return .ask(.sensitiveAppAction, "Click \(quoted) in \(app.name) (it has no name, so Bimo cannot tell what it does)")
        }
        if let category = consequence(of: element.label, bundleID: app.bundleID) {
            return .ask(category, category == .externalCommunication
                ? "Click \(quoted) in \(app.name), which may send, share, buy or sign in"
                : "Click \(quoted) in \(app.name), which may delete, replace or close something")
        }
        if !english && ["AXButton", "AXMenuItem", "AXLink"].contains(element.role) {
            return .ask(.sensitiveAppAction, "Click \(quoted) in \(app.name)")
        }
        return .ordinary
    }

    static func judgeMenu(_ path: [String], app: AppTarget, english: Bool = labelsAreEnglish()) -> Verdict {
        let shown = path.joined(separator: " > ")
        if path.first == "Apple" { return .blocked("Bimo does not use the Apple menu (restart, shut down, system settings).") }
        if path.dropFirst().first == "Services" { return .blocked("Bimo does not use the Services menu, which can run other programs.") }
        if let stop = gateForApp(app, action: "Choose \(shown)") { return stop }
        for title in path.dropFirst() {
            if let category = consequence(of: title, bundleID: app.bundleID) { return .ask(category, "Choose \(shown) in \(app.name)") }
        }
        return english ? .ordinary : .ask(.sensitiveAppAction, "Choose \(shown) in \(app.name)")
    }

    /// `replacing` is true when existing text in a document-like field would be overwritten.
    static func judgeType(_ element: AppElement, app: AppTarget, replacing: Bool) -> Verdict {
        if let reason = secretReason(element) { return .blocked(reason) }
        if let stop = gateForApp(app, action: "Type into “\(element.label.prefix(60))”") { return stop }
        if replacing && element.isMultiline && !element.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .ask(.sensitiveAppAction, "Replace all \(element.value.count) characters of existing text in \(app.name)")
        }
        return .ordinary
    }

    private static let ordinaryShortcuts: Set<String> = ["n", "t", "f", "s", "a", "z", "b", "i", "u", "o"]

    static func judgeKeys(_ keys: KeyCombo, focused: AppElement?, defaultButton: AppElement?, app: AppTarget,
                          english: Bool = labelsAreEnglish()) -> Verdict {
        if let stop = gateForApp(app, action: "Press \(keys.display)") { return stop }
        if !keys.hasModifier {
            if KeyCombo.navigationKeys.contains(keys.key) { return .ordinary }
            switch keys.key {
            case "delete":
                return focused?.isEditable == true ? .ordinary
                    : .ask(.sensitiveAppAction, "Press Delete in \(app.name), which may delete the selected item")
            case "space":
                guard let focused else { return .ask(.sensitiveAppAction, "Press Space in \(app.name)") }
                return focused.isEditable ? .ordinary : judgePress(focused, app: app, english: english)
            default: // return
                if focused?.isSearchField == true && focused?.filePanel == nil { return .ordinary }
            }
        }
        if keys.key == "return" {
            if isCommunication(app.bundleID) {
                return .ask(.externalCommunication, "Press \(keys.display) in \(app.name), which may send a message")
            }
            let button = defaultButton.map { " (this presses “\($0.label.prefix(40))”)" } ?? ""
            let category = defaultButton.flatMap { consequence(of: $0.label, bundleID: app.bundleID) } ?? .sensitiveAppAction
            return .ask(category, "Press \(keys.display) in \(app.name)\(button)")
        }
        if keys.command && !keys.option && !keys.control {
            if keys.shift ? keys.key == "z" : ordinaryShortcuts.contains(keys.key) { return .ordinary }
        }
        return .ask(.sensitiveAppAction, "Press the shortcut \(keys.display) in \(app.name)")
    }

    private static func gateForApp(_ app: AppTarget, action: String) -> Verdict? {
        switch access(app.bundleID) {
        case .blocked(let why), .readOnly(let why): return .blocked(why)
        case .full: break
        }
        if app.bundleID.lowercased() == systemSettings { return .ask(.systemSettings, "\(action) in System Settings") }
        return nil
    }

    private static func isCancel(_ label: String) -> Bool { ["cancel", "back", "not now"].contains(label.lowercased()) }

    /// Never typed by Bimo: passwords, payment card details and one-time codes.
    static func secretReason(_ element: AppElement) -> String? {
        if element.isSecure { return "This is a password field. Bimo never types passwords; the user does this themselves." }
        return WebPolicy.secretFieldReason(ElementInfo(tag: "input", label: element.label, name: element.identifier))
    }
}
