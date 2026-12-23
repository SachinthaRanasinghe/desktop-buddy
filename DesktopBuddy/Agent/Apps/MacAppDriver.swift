import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Runs blocking work away from the main thread, so a slow app never freezes Bimo.
@concurrent nonisolated func offMain<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T { try body() }

/// Operates apps through the macOS Accessibility API: the same names and controls VoiceOver uses.
/// It presses controls directly, so the user's mouse pointer never moves.
final class MacAppDriver: AppDriver {
    /// Controls from the last read, per process.
    private var refs: [Int32: [AXNode]] = [:]
    /// Apps already asked to expose their web content (Electron apps do so only on request).
    private var prepared: Set<Int32> = []

    /// For tests that drive a window of this very process: AppKit then answers on the calling thread, so it must be the main one.
    private let ownProcess: Bool

    init(ownProcess: Bool = false) { self.ownProcess = ownProcess }

    private func ax<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        ownProcess ? try body() : try await offMain(body)
    }

    var isTrusted: Bool { AXIsProcessTrusted() }

    var isScreenLocked: Bool { Self.screenIsLocked() }

    nonisolated static func screenIsLocked() -> Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    func requestTrust() {
        // The constant kAXTrustedCheckOptionPrompt is a global variable Swift 6 will not let us read; this is its value.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    // MARK: Apps

    func runningApps() -> [AppTarget] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated }.compactMap { app in
            guard let id = app.bundleIdentifier, let url = app.bundleURL else { return nil }
            return AppTarget(name: app.localizedName ?? url.deletingPathExtension().lastPathComponent, bundleID: id, path: url.path,
                             pid: app.processIdentifier)
        }
    }

    /// Apps in the standard places only: a program lying in Downloads is never started.
    func installedApps() -> [AppTarget] {
        let fm = FileManager.default
        let folders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                       fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path]
        return folders.flatMap { folder in
            ((try? fm.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".app") }.compactMap { item in
                let path = folder + "/" + item
                guard let id = Bundle(path: path)?.bundleIdentifier else { return nil }
                var name = fm.displayName(atPath: path)
                if name.hasSuffix(".app") { name.removeLast(4) }
                return AppTarget(name: name, bundleID: id, path: path, pid: nil)
            }
        }
    }

    func launch(_ app: AppTarget) async throws -> AppTarget {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let running: NSRunningApplication
        do {
            running = try await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app.path), configuration: configuration)
        } catch {
            throw ToolError.failed("macOS could not open \(app.name): \(error.localizedDescription)")
        }
        guard running.bundleIdentifier == app.bundleID else { throw ToolError.failed("Opening \(app.name) started a different app.") }
        var target = app
        target.pid = running.processIdentifier
        let root = AXNode.app(running.processIdentifier)
        for _ in 0..<32 {
            try Task.checkCancellation()
            if running.isTerminated { throw ToolError.failed("\(app.name) quit right after opening.") }
            if running.isFinishedLaunching, try await ax({ root.frontWindow() != nil }) { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        return target
    }

    func isRunning(_ app: AppTarget) -> Bool {
        guard let pid = app.pid, let running = NSRunningApplication(processIdentifier: pid) else { return false }
        return !running.isTerminated && running.bundleIdentifier == app.bundleID
    }

    private func pid(_ app: AppTarget) throws -> Int32 {
        guard let pid = app.pid, isRunning(app) else { throw ToolError.failed("\(app.name) is not running.") }
        return pid
    }

    private func node(_ ref: Int, _ app: AppTarget) throws -> AXNode {
        guard let nodes = refs[try pid(app)], nodes.indices.contains(ref - 1) else {
            throw ToolError.failed("There is no control [\(ref)]. Call read_app to get fresh numbers.")
        }
        return nodes[ref - 1]
    }

    // MARK: Reading

    func read(_ app: AppTarget, everything: Bool, renumber: Bool) async throws -> AppSnapshot {
        let pid = try pid(app)
        let root = AXNode.app(pid)
        if prepared.insert(pid).inserted {
            let woke = try await ax { root.set("AXManualAccessibility", true as CFBoolean) }
            if woke { try await Task.sleep(for: .milliseconds(800)) }
        }
        let (snapshot, nodes) = try await ax { () throws -> (AppSnapshot, [AXNode]) in
            guard let window = root.frontWindow() else { return (AppSnapshot(), []) }
            var walk = AXWalk(everything: everything)
            try walk.visitChildren(of: window, depth: 0)
            var snapshot = AppSnapshot(window: window.text("AXTitle"), items: walk.items, hiddenRows: walk.hiddenRows, truncated: walk.truncated)
            snapshot.otherWindows = root.windows.filter { $0 != window }.map { $0.text("AXTitle") }.filter { !$0.isEmpty }
            return (snapshot, walk.refs)
        }
        if renumber { refs[pid] = nodes }
        return snapshot
    }

    func element(_ ref: Int, in app: AppTarget) async -> AppElement? {
        guard let node = try? node(ref, app) else { return nil }
        return try? await ax { node.exists ? node.describe(withContext: true) : nil }
    }

    func focusedElement(in app: AppTarget) async -> AppElement? {
        guard let pid = app.pid else { return nil }
        let root = AXNode.app(pid)
        return try? await ax { root.node("AXFocusedUIElement")?.describe(withContext: true) }
    }

    func defaultButton(in app: AppTarget) async -> AppElement? {
        guard let pid = app.pid else { return nil }
        let root = AXNode.app(pid)
        return try? await ax {
            let container = root.node("AXFocusedUIElement")?.ancestors().first { ["AXSheet", "AXWindow"].contains($0.text("AXRole")) }
            return (container ?? root.frontWindow())?.node("AXDefaultButton")?.describe(withContext: true)
        }
    }

    // MARK: Acting

    func press(_ ref: Int, in app: AppTarget) async throws {
        let node = try node(ref, app)
        try await ax {
            let role = node.text("AXRole")
            // Rows are selected rather than pressed.
            if role == "AXRow" || role == "AXCell" {
                if node.set("AXSelected", true as CFBoolean) { return }
                if let list = node.ancestors().dropFirst().first(where: { ["AXTable", "AXOutline", "AXList"].contains($0.text("AXRole")) }),
                   list.set("AXSelectedRows", [node.element] as CFArray) { return }
            }
            if node.actions.contains("AXPress") {
                // Menus and dialogs often keep the app from answering in time although the press worked;
                // the window is read again afterwards to see what really happened.
                let result = AXUIElementPerformAction(node.element, "AXPress" as CFString)
                guard result == .success || result == .cannotComplete else {
                    throw ToolError.failed("The app did not accept the click (Accessibility error \(result.rawValue)).")
                }
                return
            }
            if node.set("AXFocused", true as CFBoolean) { return }
            throw ToolError.failed("This control cannot be clicked through Accessibility.")
        }
    }

    func type(_ text: String, into ref: Int, replace: Bool, in app: AppTarget) async throws -> String {
        let node = try node(ref, app)
        let pid = try pid(app)
        let before = try await ax { () throws -> String in
            guard node.text("AXSubrole") != "AXSecureTextField" else { throw ToolError.notAllowed("This is a password field. Bimo never types passwords.") }
            _ = node.set("AXFocused", true as CFBoolean)
            return node.text("AXValue")
        }
        let wanted = replace ? text : before + text

        // 1. Insert like typing would (keeps formatting and undo). 2. Set the whole value. 3. Real key presses.
        let length = before.utf16.count
        let inserted = try await ax { () -> Bool in
            var range = replace ? CFRange(location: 0, length: length) : CFRange(location: length, length: 0)
            guard node.isSettable("AXSelectedText"), let value = AXValueCreate(.cfRange, &range) else { return false }
            guard node.set("AXSelectedTextRange", value) else { return false }
            return node.set("AXSelectedText", text as CFString)
        }
        if inserted, let value = try await waitForValue(of: node, differentFrom: before, or: wanted) { return value }

        let assigned = try await ax { node.isSettable("AXValue") && node.set("AXValue", wanted as CFString) }
        if assigned, let value = try await waitForValue(of: node, differentFrom: before, or: wanted) { return value }

        guard !text.contains(where: \.isNewline) else {
            throw ToolError.failed("This field only takes key presses, and line breaks could send or submit the text, so nothing was typed. Type one line at a time.")
        }
        guard !replace || before.isEmpty else {
            throw ToolError.failed("Bimo could not replace the text in this field, so nothing was typed.")
        }
        try await bringToFront(app)
        for character in text {
            try Task.checkCancellation()
            let units = Array(String(character).utf16)
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { continue }
                event.flags = []
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                event.postToPid(pid)
            }
            try await Task.sleep(for: .milliseconds(8))
        }
        return try await waitForValue(of: node, differentFrom: before, or: wanted) ?? before
    }

    /// The field's value once it changed (or already was what we want), or nil if nothing happened.
    private func waitForValue(of node: AXNode, differentFrom before: String, or wanted: String) async throws -> String? {
        var last = before
        let quietUntil = Date().addingTimeInterval(0.5)
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(80))
            let now = try await ax { node.text("AXValue") }
            // Typed characters arrive one by one: wait until the text is complete or stops changing.
            if now == wanted || (now != before && now == last) { return now }
            last = now
            if now == before && Date() > quietUntil { return nil }
        }
        return last == before ? nil : last
    }

    /// Key presses go to whatever has the focus, so the app must really be in front.
    private func bringToFront(_ app: AppTarget) async throws {
        guard let running = NSRunningApplication(processIdentifier: try pid(app)) else { throw ToolError.failed("\(app.name) is not running.") }
        for attempt in 0..<20 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == running.processIdentifier { return }
            if attempt % 5 == 0 {
                running.activate()
                _ = AXNode.app(running.processIdentifier).set("AXFrontmost", true as CFBoolean)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw ToolError.failed("\(app.name) could not be brought to the front, so no keys were pressed.")
    }

    func press(_ keys: KeyCombo, in app: AppTarget) async throws {
        guard let code = KeyCombo.namedKeys[keys.key] ?? Self.keyCode(for: keys.key) else {
            throw ToolError.failed("The current keyboard layout has no key for “\(keys.key)”.")
        }
        try await bringToFront(app)
        var flags: CGEventFlags = []
        if keys.command { flags.insert(.maskCommand) }
        if keys.shift { flags.insert(.maskShift) }
        if keys.option { flags.insert(.maskAlternate) }
        if keys.control { flags.insert(.maskControl) }
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else {
                throw ToolError.failed("macOS did not let Bimo press keys.")
            }
            event.flags = flags
            event.postToPid(try pid(app))
        }
    }

    /// Key for a character in the user's own keyboard layout: ⌘A on a US keyboard is ⌘Q on a French one.
    static func keyCode(for character: String) -> UInt16? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        return data.withUnsafeBytes { raw -> UInt16? in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            for code in UInt16(0)..<51 {
                var dead: UInt32 = 0, length = 0
                var characters = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &length, &characters)
                if status == noErr, length > 0, String(utf16CodeUnits: characters, count: length).lowercased() == character { return code }
            }
            return nil
        }
    }

    // MARK: Menus

    func lookUpMenu(_ path: [String], in app: AppTarget) async throws -> AppMenuLookup {
        let root = AXNode.app(try pid(app))
        return try await ax { try Self.findMenu(path, root).lookup }
    }

    func pressMenu(_ path: [String], in app: AppTarget) async throws {
        let root = AXNode.app(try pid(app))
        try await bringToFront(app)
        try await ax {
            guard case (.item, let node?) = try Self.findMenu(path, root) else { throw ToolError.failed("The menu changed. Try again.") }
            let result = AXUIElementPerformAction(node.element, "AXPress" as CFString)
            guard result == .success || result == .cannotComplete else {
                throw ToolError.failed("The app did not accept the menu command (Accessibility error \(result.rawValue)).")
            }
        }
    }

    nonisolated private static func findMenu(_ path: [String], _ root: AXNode) throws -> (lookup: AppMenuLookup, node: AXNode?) {
        func plain(_ s: String) -> String {
            s.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").trimmingCharacters(in: .whitespaces)
        }
        guard let bar = root.node("AXMenuBar") else { throw ToolError.failed("This app has no menu bar.") }
        var items = bar.nodes("AXChildren")
        var found: [String] = [], current: AXNode?
        for wanted in path {
            let titled = items.map { ($0, $0.text("AXTitle")) }.filter { !$0.1.isEmpty }
            guard let match = titled.first(where: { $0.1 == wanted }) ?? titled.first(where: { plain($0.1) == plain(wanted) }) else {
                return (.notFound(missing: wanted, options: titled.map(\.1)), nil)
            }
            found.append(match.1)
            current = match.0
            // A menu item holds its submenu as a single AXMenu child.
            items = match.0.nodes("AXChildren").first?.nodes("AXChildren") ?? []
        }
        guard items.isEmpty else {
            return (.submenu(path: found, items: items.compactMap { item in
                let title = item.text("AXTitle")
                guard !title.isEmpty else { return nil }
                return title + (item.flag("AXEnabled") == false ? " (not available now)" : "") + (item.nodes("AXChildren").isEmpty ? "" : " >")
            }), current)
        }
        return (.item(path: found, enabled: current?.flag("AXEnabled") ?? false), current)
    }
}

// MARK: Accessibility elements

/// An element of another app. The underlying object only refers to it; every call is a message to that app,
/// which macOS allows from any thread.
nonisolated struct AXNode: @unchecked Sendable, Equatable {
    let element: AXUIElement

    static func == (a: AXNode, b: AXNode) -> Bool { CFEqual(a.element, b.element) }

    static func app(_ pid: Int32) -> AXNode {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 2)
        return AXNode(element: element)
    }

    private init(element: AXUIElement) { self.element = element }

    private init?(_ value: CFTypeRef?) {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        element = value as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 2)
    }

    private func copy(_ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }

    func node(_ attribute: String) -> AXNode? { AXNode(copy(attribute)) }
    func nodes(_ attribute: String) -> [AXNode] { Self.list(copy(attribute)) }
    func text(_ attribute: String) -> String { Self.string(copy(attribute)) }
    func flag(_ attribute: String) -> Bool? { (copy(attribute) as? NSNumber)?.boolValue }

    func count(_ attribute: String) -> Int {
        var n: CFIndex = 0
        return AXUIElementGetAttributeValueCount(element, attribute as CFString, &n) == .success ? n : 0
    }

    func isSettable(_ attribute: String) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success && settable.boolValue
    }

    func set(_ attribute: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(element, attribute as CFString, value) == .success
    }

    var actions: [String] {
        var names: CFArray?
        return AXUIElementCopyActionNames(element, &names) == .success ? (names as? [String]) ?? [] : []
    }

    var exists: Bool {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, "AXRole" as CFString, &value)
        return result == .success || result == .cannotComplete
    }

    /// Several attributes in one message; missing ones are nil.
    func values(_ attributes: [String]) -> [CFTypeRef?] {
        var out: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, attributes as CFArray, AXCopyMultipleAttributeOptions(), &out) == .success,
              let values = out as [AnyObject]?, values.count == attributes.count else { return attributes.map { _ in nil } }
        return values.map { value in
            if CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError { return nil }
            return value is NSNull ? nil : value
        }
    }

    static func list(_ value: CFTypeRef?) -> [AXNode] { ((value as? [AnyObject]) ?? []).compactMap { AXNode($0) } }

    static func string(_ value: CFTypeRef?) -> String {
        switch value {
        case let s as String: s
        case let s as NSAttributedString: s.string
        case let n as NSNumber: n.stringValue
        case let u as URL: u.absoluteString
        default: ""
        }
    }

    /// This element, then its parents.
    func ancestors() -> [AXNode] {
        var out = [self]
        while out.count < 40, let parent = out.last?.node("AXParent") { out.append(parent) }
        return out
    }

    /// macOS sometimes answers with the app itself instead of a window (always while the screen is locked).
    private var isWindow: Bool { ["AXWindow", "AXSheet", "AXDrawer"].contains(text("AXRole")) }
    var windows: [AXNode] { nodes("AXWindows").filter(\.isWindow) }

    func frontWindow() -> AXNode? {
        for name in ["AXFocusedWindow", "AXMainWindow"] { if let window = node(name), window.isWindow { return window } }
        return windows.first
    }

    // MARK: Describing

    static let attributes = ["AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXValue", "AXEnabled", "AXPlaceholderValue", "AXHelp",
                             "AXIdentifier", "AXFocused", "AXSelected", "AXChildren"]

    /// The element plus its children, focus and selection, from one message.
    func inspect() -> (element: AppElement, focused: Bool, selected: Bool, children: [AXNode]) {
        let v = values(Self.attributes)
        var info = AppElement(role: Self.string(v[0]), subrole: Self.string(v[1]), identifier: Self.string(v[8]),
                              enabled: (v[5] as? NSNumber)?.boolValue ?? true)
        if !info.isSecure { info.value = Self.string(v[4]) }
        let children = Self.list(v[11])
        info.label = [v[2], v[3]].map(Self.string).first { !$0.isEmpty } ?? ""
        if info.label.isEmpty { info.label = node("AXTitleUIElement").map { t in [t.text("AXValue"), t.text("AXTitle")].first { !$0.isEmpty } ?? "" } ?? "" }
        if info.label.isEmpty { info.label = [v[6], v[7]].map(Self.string).first { !$0.isEmpty } ?? "" }
        if info.label.isEmpty, info.role == "AXPopUpButton" { info.label = info.value }
        if info.label.isEmpty, ["AXRow", "AXCell", "AXButton", "AXLink", "AXMenuItem"].contains(info.role) {
            // Pictures only name a control that has no words of its own.
            var texts: [String] = [], pictures: [String] = []
            Self.collectText(children, into: &texts, pictures: &pictures, depth: 0)
            if texts.isEmpty { texts = pictures }
            info.label = texts.joined(separator: " · ")
        }
        info.label = String(info.label.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces).prefix(240))
        return (info, (v[9] as? NSNumber)?.boolValue ?? false, (v[10] as? NSNumber)?.boolValue ?? false, children)
    }

    private static func collectText(_ nodes: [AXNode], into texts: inout [String], pictures: inout [String], depth: Int) {
        guard depth < 7 else { return }
        for node in nodes.prefix(30) where texts.count < 12 {
            let v = node.values(["AXRole", "AXValue", "AXTitle", "AXDescription", "AXChildren", "AXSubrole"])
            let role = string(v[0])
            if role == "AXStaticText" || (role == "AXTextField" && string(v[5]) != "AXSecureTextField") {
                let text = [v[1], v[2]].map(string).first { !$0.isEmpty } ?? ""
                if !text.isEmpty { texts.append(String(text.prefix(160))) }
            } else if role == "AXImage", case let text = string(v[3]), !text.isEmpty {
                pictures.append(text)
            } else {
                collectText(list(v[4]), into: &texts, pictures: &pictures, depth: depth + 1)
            }
        }
    }

    /// `withContext` also finds link addresses and whether the control sits in an open or save panel.
    func describe(withContext: Bool) -> AppElement {
        var info = inspect().element
        guard withContext else { return info }
        if info.role == "AXLink" { info.url = text("AXURL") }
        for parent in ancestors() {
            let identifier = parent.text("AXIdentifier").lowercased()
            if identifier.contains("save-panel") || identifier.contains("savepanel") {
                info.filePanel = "save"
                info.fileName = parent.firstDescendant(identifier: "saveAsNameTextField")?.text("AXValue")
                break
            }
            if identifier.contains("open-panel") || identifier.contains("openpanel") { info.filePanel = "open"; break }
        }
        return info
    }

    private func firstDescendant(identifier: String) -> AXNode? {
        var queue = nodes("AXChildren"), seen = 0
        while !queue.isEmpty, seen < 200 {
            let node = queue.removeFirst()
            seen += 1
            if node.text("AXIdentifier") == identifier { return node }
            queue += node.nodes("AXChildren")
        }
        return nil
    }
}

/// Walks a window in reading order and numbers its controls.
nonisolated struct AXWalk {
    let everything: Bool
    var items: [AppItem] = []
    var refs: [AXNode] = []
    var hiddenRows = 0
    var truncated = false
    private var visited = 0
    private let deadline: Date

    init(everything: Bool) {
        self.everything = everything
        deadline = Date().addingTimeInterval(everything ? 15 : 6)
    }

    private static let skipped: Set<String> = ["AXScrollBar", "AXGrowArea", "AXSplitter", "AXRuler", "AXValueIndicator", "AXColumn", "AXMenuBar"]
    private static let windowButtons: Set<String> = ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"]
    private static let lists: Set<String> = ["AXTable", "AXOutline", "AXList"]

    mutating func visitChildren(of node: AXNode, depth: Int) throws {
        // A sheet covers its window, so it comes first.
        let children = node.nodes("AXChildren")
        let sheets = children.filter { $0.text("AXRole") == "AXSheet" }
        for child in sheets + children.filter({ !sheets.contains($0) }) { try visit(child, depth: depth, inRow: false) }
    }

    private mutating func visit(_ node: AXNode, depth: Int, inRow: Bool) throws {
        try Task.checkCancellation()
        visited += 1
        guard depth < 45, visited < (everything ? 12_000 : 3000), Date() < deadline else { truncated = true; return }
        var (info, focused, selected, children) = node.inspect()
        guard !Self.skipped.contains(info.role), !Self.windowButtons.contains(info.subrole) else { return }

        if Self.lists.contains(info.role) && !everything {
            let visible = info.role == "AXList" ? node.nodes("AXVisibleChildren") : node.nodes("AXVisibleRows")
            if !visible.isEmpty {
                hiddenRows += max(0, node.count(info.role == "AXList" ? "AXChildren" : "AXRows") - visible.count)
                children = visible
            }
        }
        var insideRow = inRow
        if info.role == "AXStaticText" || info.role == "AXHeading" {
            let text = info.value.isEmpty ? info.label : info.value
            if !inRow && !text.isEmpty { items.append(AppItem(ref: nil, element: AppElement(role: info.role, value: text))) }
            if info.role == "AXStaticText" || !text.isEmpty { return }
        } else if AppElement.kinds[info.role] != nil && !(info.role == "AXCell" && inRow) {
            refs.append(node)
            items.append(AppItem(ref: refs.count, element: info, focused: focused, selected: selected))
            // A row's texts are already in its label; only its own buttons and fields are listed below it.
            if ["AXRow", "AXCell", "AXButton", "AXLink"].contains(info.role) { insideRow = true }
            if info.isEditable { return }
        }
        for child in children { try visit(child, depth: depth + 1, inRow: insideRow) }
    }
}
