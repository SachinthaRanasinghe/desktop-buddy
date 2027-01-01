import Foundation
import Observation

/// A file the browser downloaded.
struct BrowserDownload: Equatable {
    var guid: String
    var url: String
    var suggestedName: String
    var state: String
    var receivedBytes: Int
    var blockedReason: String?
}

/// Bimo's browser: one Chrome instance with Bimo's own profile, one tab per task.
///
/// Tasks never share a tab, so a task's page, history and half-filled forms cannot leak into another
/// task. Tabs are closed when their task finishes (they stay open while a task is paused).
@Observable
final class BrowserService {
    enum Status: Equatable { case notStarted, connecting, connected, failed(String) }

    private(set) var status: Status = .notStarted
    @ObservationIgnored var launcher: ChromeLauncher
    /// Off when the user turned web access off in Settings: every browser tool then fails plainly.
    @ObservationIgnored var allowed = true
    @ObservationIgnored let downloadStaging: URL
    @ObservationIgnored private var connection: CDPConnection?
    @ObservationIgnored private var tabs: [UUID: BrowserTab] = [:]
    @ObservationIgnored private(set) var downloads: [String: BrowserDownload] = [:]
    @ObservationIgnored private(set) var downloadOrder: [String] = []
    /// Minimum seconds between page loads on read-only sites, so Bimo browses there at a human pace.
    @ObservationIgnored var readOnlySiteDelay: Double = 4

    init(launcher: ChromeLauncher, downloadStaging: URL? = nil) {
        self.launcher = launcher
        self.downloadStaging = downloadStaging
            ?? launcher.profileFolder.deletingLastPathComponent().appendingPathComponent("Browser Downloads (in progress)", isDirectory: true)
    }

    // MARK: Connection

    func connect() async throws -> CDPConnection {
        guard allowed else { throw ToolError.notAllowed("Web access is turned off in Settings (Agent, Browser). Do the task without the web, or tell the user it needs web access.") }
        // Looks at watched pages just wait.
        while isHeldClosed { try await Task.sleep(for: .seconds(1)) }
        if let connection, connection.isOpen { return connection }
        status = .connecting
        do {
            let url = try await launcher.webSocketURL()
            let connection = CDPConnection(url: url)
            connection.onClose = { [weak self] in self?.connectionClosed() }
            connection.addListener { [weak self] method, session, params in self?.handle(method, session, params) }
            self.connection = connection
            _ = try await connection.send("Target.setDiscoverTargets", ["discover": true])
            try FileManager.default.createDirectory(at: downloadStaging, withIntermediateDirectories: true)
            _ = try await connection.send("Browser.setDownloadBehavior", ["behavior": "allowAndName",
                                                                          "downloadPath": .string(downloadStaging.path),
                                                                          "eventsEnabled": true])
            status = .connected
            return connection
        } catch {
            connection?.close()
            connection = nil
            status = .failed(error.localizedDescription)
            throw error
        }
    }

    private func connectionClosed() {
        connection = nil
        for tab in tabs.values { tab.isAlive = false }
        if status == .connected { status = .notStarted }
    }

    /// Closes Bimo's tabs and the connection. Chrome itself keeps running (the user may be signed in there).
    func shutdown() async {
        for id in Array(tabs.keys) { await closeTab(for: id) }
        connection?.close()
        connection = nil
        status = .notStarted
    }

    /// Quits this Chrome instance entirely (tests and throwaway profiles only).
    func quitBrowser() async {
        if let connection = try? await connect() { _ = try? await connection.send("Browser.close", timeout: 5) }
        connection?.close()
        connection = nil
        tabs = [:]
        status = .notStarted
    }

    /// While a Claude skill runs commands, this browser stays closed: they can reach this Mac's own ports, and through the
    /// browser's port they could use the sites the user is signed in to.
    private(set) var isHeldClosed = false

    func holdClosed() async throws {
        isHeldClosed = true
        for _ in 0..<40 {
            guard let url = await launcher.runningEndpoint() else { break }
            let chrome = CDPConnection(url: url)
            _ = try? await chrome.send("Browser.close", timeout: 5)
            chrome.close()
            try await Task.sleep(for: .milliseconds(250))
        }
        connection?.close()
        connection = nil
        tabs = [:]
        status = .notStarted
        guard await launcher.runningEndpoint() == nil else {
            isHeldClosed = false
            throw ToolError.failed("Bimo's browser could not be closed, and the skill must not run next to it. Quit Bimo's Chrome window and try again.")
        }
    }

    func release() { isHeldClosed = false }

    /// Opens Bimo's browser in a visible window so the user can sign in to sites themselves.
    func openForSignIn() async throws {
        guard !isHeldClosed else { throw ToolError.failed("Bimo's browser stays closed while a Claude skill is running. Try again when the task is done.") }
        let connection = try await connect()
        _ = try await connection.send("Target.createTarget", ["url": "https://www.google.com/", "background": false])
    }

    // MARK: Tabs

    /// The task's tab, created on first use. A tab the user closed is reopened at its last address.
    func tab(for taskID: UUID) async throws -> BrowserTab {
        if let tab = tabs[taskID], tab.isAlive, connection?.isOpen == true { return tab }
        let previous = tabs[taskID]
        let connection = try await connect()
        let created = try await connection.send("Target.createTarget", ["url": "about:blank", "background": true])
        guard let targetID = created["targetId"]?.stringValue else { throw BrowserError.protocolError("no tab was created") }
        let attached = try await connection.send("Target.attachToTarget", ["targetId": .string(targetID), "flatten": true])
        guard let sessionID = attached["sessionId"]?.stringValue else { throw BrowserError.protocolError("could not attach to the tab") }
        let tab = BrowserTab(service: self, connection: connection, targetID: targetID, sessionID: sessionID)
        try await tab.setUp()
        tabs[taskID] = tab
        if let lastURL = previous?.currentURL, let url = URL(string: lastURL), lastURL != "about:blank" {
            tab.reopenNote = "Bimo's tab for this task had been closed, so it was reopened at \(lastURL)."
            tab.localSites = previous?.localSites ?? []
            _ = try? await tab.navigate(to: url, approved: false)
        }
        return tab
    }

    /// The task's tab if it already exists (no browser start).
    func existingTab(for taskID: UUID) -> BrowserTab? {
        guard let tab = tabs[taskID], tab.isAlive, connection?.isOpen == true else { return nil }
        return tab
    }

    func closeTab(for taskID: UUID) async {
        guard let tab = tabs.removeValue(forKey: taskID) else { return }
        guard tab.isAlive, let connection, connection.isOpen else { return }
        _ = try? await connection.send("Target.closeTarget", ["targetId": .string(tab.targetID)], timeout: 5)
    }

    var openTabCount: Int { tabs.values.filter(\.isAlive).count }

    // MARK: Events

    private func handle(_ method: String, _ sessionID: String?, _ params: JSONValue) {
        if let sessionID {
            tabs.values.first { $0.sessionID == sessionID }?.handle(method, params)
            return
        }
        switch method {
        case "Target.targetDestroyed", "Target.detachedFromTarget":
            let target = params["targetId"]?.stringValue
            let session = params["sessionId"]?.stringValue
            for tab in tabs.values where tab.targetID == target || tab.sessionID == session { tab.isAlive = false }
        case "Target.targetCreated", "Target.targetInfoChanged":
            guard let info = params["targetInfo"], info["type"]?.stringValue == "page",
                  let opener = info["openerId"]?.stringValue, let id = info["targetId"]?.stringValue,
                  let tab = tabs.values.first(where: { $0.targetID == opener }) else { return }
            tab.popups[id] = info["url"]?.stringValue ?? ""
        case "Browser.downloadWillBegin":
            guard let guid = params["guid"]?.stringValue else { return }
            let name = params["suggestedFilename"]?.stringValue ?? "download"
            var download = BrowserDownload(guid: guid, url: params["url"]?.stringValue ?? "", suggestedName: name,
                                           state: "inProgress", receivedBytes: 0)
            let ext = (name as NSString).pathExtension.lowercased()
            if WebPolicy.blockedDownloadExtensions.contains(ext) {
                download.state = "canceled"
                download.blockedReason = "Bimo does not download apps, installers or scripts (.\(ext)). Download it yourself if you trust it."
                Task { [weak self] in _ = try? await self?.connection?.send("Browser.cancelDownload", ["guid": .string(guid)]) }
            }
            downloads[guid] = download
            downloadOrder.append(guid)
        case "Browser.downloadProgress":
            guard let guid = params["guid"]?.stringValue, var download = downloads[guid] else { return }
            if download.blockedReason == nil { download.state = params["state"]?.stringValue ?? download.state }
            download.receivedBytes = params["receivedBytes"]?.intValue ?? download.receivedBytes
            downloads[guid] = download
        default:
            break
        }
    }

    // MARK: Downloads

    var downloadCount: Int { downloadOrder.count }

    /// Waits for a download that starts after `count` downloads were known.
    func waitForNewDownload(after count: Int, timeout: Double) async throws -> BrowserDownload? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if downloadOrder.count > count { return downloads[downloadOrder[count]] }
            try await Task.sleep(for: .milliseconds(150))
        }
        return nil
    }

    /// Waits for a download to finish and moves it into `folder` under its own name (never overwriting).
    func finishDownload(_ guid: String, into folder: URL, timeout: Double = 180) async throws -> URL {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            guard let download = downloads[guid] else { throw ToolError.failed("The download disappeared.") }
            if let reason = download.blockedReason { throw ToolError.notAllowed(reason) }
            if download.state == "canceled" { throw ToolError.failed("The download was cancelled.") }
            if download.state == "completed" { break }
            if Date() > deadline { throw ToolError.failed("The download did not finish within \(Int(timeout)) seconds.") }
            try await Task.sleep(for: .milliseconds(200))
        }
        let download = downloads[guid]!
        let staged = downloadStaging.appendingPathComponent(guid)
        guard FileManager.default.fileExists(atPath: staged.path) else { throw ToolError.failed("The downloaded file was not found.") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var name = AgentWorkspace.safeName(download.suggestedName)
        if name == "Task" { name = "download" }
        let destination = uniqueFileURL(folder.appendingPathComponent(name))
        try FileManager.default.moveItem(at: staged, to: destination)
        return destination
    }

    // MARK: Pacing

    @ObservationIgnored private var lastLoad: [String: Date] = [:]

    /// Waits so that read-only sites are not loaded faster than a person would.
    func pace(for site: String) async throws {
        guard WebPolicy.isReadOnly(site) else { return }
        let key = WebPolicy.readOnlySites.first { WebPolicy.matches(site, $0) } ?? site
        if let last = lastLoad[key] {
            let wait = readOnlySiteDelay - Date().timeIntervalSince(last)
            if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
        }
        lastLoad[key] = .now
    }
}

/// One Chrome tab driven over a flattened DevTools session.
final class BrowserTab {
    private weak var service: BrowserService?
    private func browser() throws -> BrowserService {
        guard let service else { throw BrowserError.disconnected }
        return service
    }
    /// Local network sites the user approved for this tab. Pages from the internet must not lead Bimo to others.
    var localSites: Set<String> = []
    let connection: CDPConnection
    let targetID: String
    let sessionID: String
    var isAlive = true
    var currentURL: String?
    var reopenNote: String?
    /// Pages this tab tried to open in new windows (target id → address).
    var popups: [String: String] = [:]
    /// Messages the page showed in a pop-up dialog since the last read.
    var dialogs: [String] = []
    /// Script errors and files that did not load since the last read.
    private(set) var problems: [String] = []
    /// Set while showing one of Bimo's own projects: page errors are then reported with every read.
    var reportsProblems = false
    /// The local address of a page Bimo built itself. Its buttons and forms reach nobody, so they need no extra question.
    var ownPages: String?
    var showsOwnPage: Bool { ownPages.map { currentURL?.hasPrefix($0) == true } ?? false }

    func takeProblems() -> [String] { defer { problems = [] }; return problems }
    private func addProblem(_ text: String) {
        let text = String(text.prefix(300))
        if problems.count < 20, !problems.contains(text) { problems.append(text) }
    }

    /// What each element looked like when its permission was decided, to catch pages that changed since.
    var judged: [Int: ElementInfo] = [:]

    private var mainFrameID: String?
    private var loadingFrames = 0
    /// Set when the page starts any navigation (link, form, script); used to notice actions that load a page.
    private var navigationStarted = false
    private var documentStatus: (url: String, status: Int, mime: String)?

    init(service: BrowserService, connection: CDPConnection, targetID: String, sessionID: String) {
        self.service = service
        self.connection = connection
        self.targetID = targetID
        self.sessionID = sessionID
    }

    func send(_ method: String, _ params: JSONValue = [:], timeout: Double = 30) async throws -> JSONValue {
        guard isAlive else { throw BrowserError.disconnected }
        return try await connection.send(method, params, session: sessionID, timeout: timeout)
    }

    func setUp() async throws {
        _ = try await send("Page.enable")
        _ = try await send("Network.enable")
        _ = try await send("Runtime.enable")
        // Bimo's tab is usually a background tab; let it behave as focused so keyboard input works normally.
        _ = try? await send("Emulation.setFocusEmulationEnabled", ["enabled": true])
        let tree = try await send("Page.getFrameTree")
        mainFrameID = tree["frameTree"]?["frame"]?["id"]?.stringValue
    }

    func handle(_ method: String, _ params: JSONValue) {
        switch method {
        case "Page.frameStartedLoading":
            if params["frameId"]?.stringValue == mainFrameID { loadingFrames += 1; navigationStarted = true }
        case "Page.frameRequestedNavigation", "Page.frameScheduledNavigation":
            if params["frameId"]?.stringValue == mainFrameID { navigationStarted = true }
        case "Page.frameStoppedLoading":
            if params["frameId"]?.stringValue == mainFrameID { loadingFrames = max(0, loadingFrames - 1) }
        case "Page.javascriptDialogOpening":
            // An open dialog blocks the page. Close it: messages with OK, questions with Cancel.
            let type = params["type"]?.stringValue ?? "alert"
            if type != "beforeunload", dialogs.count < 10 {
                dialogs.append("\(params["message"]?.stringValue?.prefix(300) ?? "")" + (type == "alert" ? "" : " (a question; answered Cancel)"))
            }
            Task { [weak self] in _ = try? await self?.send("Page.handleJavaScriptDialog", ["accept": .bool(type == "alert" || type == "beforeunload")], timeout: 5) }
        case "Runtime.exceptionThrown":
            let details = params["exceptionDetails"]
            addProblem("Script error: " + (details?["exception"]?["description"]?.stringValue ?? details?["text"]?.stringValue ?? "unknown"))
        case "Runtime.consoleAPICalled":
            guard params["type"]?.stringValue == "error" else { return }
            addProblem("Console error: " + (params["args"]?.arrayValue ?? []).compactMap { $0["value"]?.stringValue ?? $0["description"]?.stringValue }.joined(separator: " "))
        case "Network.responseReceived":
            if let response = params["response"], let status = response["status"]?.intValue, status >= 400,
               let url = response["url"]?.stringValue, !url.hasSuffix("/favicon.ico") { addProblem("Not loaded (HTTP \(status)): \(url)") }
            guard params["type"]?.stringValue == "Document", params["frameId"]?.stringValue == mainFrameID,
                  let response = params["response"] else { return }
            documentStatus = (response["url"]?.stringValue ?? "", response["status"]?.intValue ?? 0, response["mimeType"]?.stringValue ?? "")
        case "Page.frameNavigated":
            if params["frame"]?["parentId"] == nil, let url = params["frame"]?["url"]?.stringValue {
                mainFrameID = params["frame"]?["id"]?.stringValue ?? mainFrameID
                currentURL = url
            }
        default:
            break
        }
    }

    /// Runs JavaScript in the page and returns its JSON result.
    func evaluate(_ expression: String, timeout: Double = 20) async throws -> JSONValue {
        let result = try await send("Runtime.evaluate", ["expression": .string(expression), "returnByValue": true,
                                                          "awaitPromise": true], timeout: timeout)
        if let details = result["exceptionDetails"] {
            let text = details["exception"]?["description"]?.stringValue ?? details["text"]?.stringValue ?? "script error"
            throw BrowserError.protocolError(String(text.prefix(300)))
        }
        return result["result"]?["value"] ?? .null
    }

    struct PageState {
        var url: String
        var title: String
        var httpStatus: Int?
    }

    enum Navigation {
        case page(PageState)
        case download(BrowserDownload)
        case failed(String)
    }

    /// Opens an address and waits for the page to load (or for a download to start).
    /// `approved` is false for addresses a page chose itself.
    func navigate(to url: URL, timeout: Double = 30, approved: Bool = true) async throws -> Navigation {
        let service = try browser()
        if approved, WebPolicy.isLocal(url.host ?? "") { localSites.insert(WebPolicy.site(of: url)) }
        try await service.pace(for: WebPolicy.site(of: url))
        documentStatus = nil
        judged = [:]
        problems = []
        dialogs = []
        reportsProblems = false
        ownPages = nil
        let downloadsBefore = service.downloadCount
        let result = try await send("Page.navigate", ["url": .string(url.absoluteString)], timeout: timeout + 15)
        if let error = result["errorText"]?.stringValue, !error.isEmpty {
            if let download = try await service.waitForNewDownload(after: downloadsBefore, timeout: 3) { return .download(download) }
            return .failed(Self.explain(error))
        }
        await waitForLoad(timeout: timeout)
        if let download = try await service.waitForNewDownload(after: downloadsBefore, timeout: 0.3) { return .download(download) }
        return .page(try await state())
    }

    /// Stops Bimo from reading a local page that the user was not asked about.
    func checkPlace(_ address: String) throws {
        let site = WebPolicy.site(address)
        guard WebPolicy.isLocal(site), !localSites.contains(site) else { return }
        throw ToolError.notAllowed("The page led to \(site), a device or service on the local network. Bimo did not read it. Use open_page with that address if the task needs it; the user is asked first.")
    }

    func state() async throws -> PageState {
        let info = try await evaluate("({ url: location.href, title: document.title })")
        let url = info["url"]?.stringValue ?? ""
        currentURL = url
        let status = documentStatus.flatMap { $0.url == url || $0.url.hasPrefix(url) || url.hasPrefix($0.url) ? $0.status : nil }
            ?? documentStatus?.status
        return PageState(url: url, title: info["title"]?.stringValue ?? "", httpStatus: status)
    }

    /// Waits until the document has loaded and its text has stopped changing (for pages built by scripts).
    func waitForLoad(timeout: Double) async {
        let deadline = Date().addingTimeInterval(timeout)
        try? await Task.sleep(for: .milliseconds(150))
        while Date() < deadline, !Task.isCancelled {
            let ready = (try? await evaluate("document.readyState", timeout: 5))?.stringValue
            if ready == "complete" && loadingFrames == 0 { break }
            try? await Task.sleep(for: .milliseconds(250))
        }
        var last = -1
        for _ in 0..<8 where Date() < deadline.addingTimeInterval(4) && !Task.isCancelled {
            let length = (try? await evaluate("document.body ? document.body.innerText.length : 0", timeout: 5))?.intValue ?? 0
            if length == last && length > 0 { break }
            last = length
            try? await Task.sleep(for: .milliseconds(400))
        }
    }

    /// After a click or keypress: waits for any navigation it caused and follows pages it opened in new windows.
    func settleAfterAction(urlBefore: String?, navigationWindow: Double = 2) async {
        navigationStarted = false
        // Give the page a moment to start loading whatever the action triggered.
        let watchUntil = Date().addingTimeInterval(navigationWindow)
        var urlNow = urlBefore
        while Date() < watchUntil, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(200))
            urlNow = (try? await evaluate("location.href", timeout: 5))?.stringValue
            if navigationStarted || loadingFrames > 0 || urlNow != urlBefore { break }
        }
        if navigationStarted || loadingFrames > 0 || urlNow != urlBefore {
            judged = [:]
            await waitForLoad(timeout: 25)
        } else {
            await waitForLoad(timeout: 4)
        }
        if let (id, url) = popups.first {
            popups.removeAll()
            _ = try? await browser().connect().send("Target.closeTarget", ["targetId": .string(id)], timeout: 5)
            if let target = URL(string: url), target.scheme?.hasPrefix("http") == true {
                _ = try? await navigate(to: target, approved: false)
            }
        }
    }

    func elementInfo(ref: Int) async throws -> ElementInfo? {
        let value = try await evaluate(BrowserScripts.elementInfo(ref: ref))
        return value == .null ? nil : ElementInfo(value)
    }

    func activeElementInfo() async throws -> ElementInfo? {
        let value = try await evaluate(BrowserScripts.activeElementInfo)
        return value == .null ? nil : ElementInfo(value)
    }

    /// Clicks like a person would: at the element's centre, after scrolling it into view.
    func click(ref: Int) async throws {
        let place = try await evaluate(BrowserScripts.prepareClick(ref: ref))
        if place["error"] != nil { throw ToolError.failed("Element [\(ref)] is no longer on the page. Call read_page to get fresh element numbers.") }
        if let cover = place["cover"]?.stringValue {
            throw ToolError.failed("Element [\(ref)] is covered by “\(cover)” (for example a cookie banner or pop-up). Deal with that first, then try again.")
        }
        let urlBefore = currentURL
        if place["ok"]?.boolValue == true, let x = place["x"]?.doubleValue, let y = place["y"]?.doubleValue {
            for type in ["mouseMoved", "mousePressed", "mouseReleased"] {
                var params: [String: JSONValue] = ["type": .string(type), "x": .number(x), "y": .number(y)]
                if type != "mouseMoved" { params["button"] = "left"; params["clickCount"] = 1 }
                _ = try await send("Input.dispatchMouseEvent", .object(params))
            }
        } else {
            guard try await evaluate(BrowserScripts.jsClick(ref: ref)).boolValue == true else {
                throw ToolError.failed("Element [\(ref)] could not be clicked.")
            }
        }
        await settleAfterAction(urlBefore: urlBefore)
    }

    /// Types into a field and returns what the field contains afterwards.
    func type(ref: Int, text: String, clear: Bool) async throws -> String {
        let focused = try await evaluate(BrowserScripts.focus(ref: ref, clear: clear))
        if focused["error"] != nil { throw ToolError.failed("Element [\(ref)] is no longer on the page. Call read_page to get fresh element numbers.") }
        guard focused["ok"]?.boolValue == true else { throw ToolError.failed("Element [\(ref)] could not be focused for typing.") }
        if clear {
            // Removes a selection the page did not let `select()` replace (some custom fields).
            _ = try await send("Input.dispatchKeyEvent", ["type": "keyDown", "key": "Backspace", "code": "Backspace", "windowsVirtualKeyCode": 8])
            _ = try await send("Input.dispatchKeyEvent", ["type": "keyUp", "key": "Backspace", "code": "Backspace", "windowsVirtualKeyCode": 8])
        }
        _ = try await send("Input.insertText", ["text": .string(text)])
        try await Task.sleep(for: .milliseconds(150))
        return try await evaluate(BrowserScripts.value(ref: ref)).stringValue ?? ""
    }

    static let keys: [String: (key: String, code: String, keyCode: Int, text: String?)] = [
        "Enter": ("Enter", "Enter", 13, "\r"), "Tab": ("Tab", "Tab", 9, nil), "Escape": ("Escape", "Escape", 27, nil),
        "ArrowDown": ("ArrowDown", "ArrowDown", 40, nil), "ArrowUp": ("ArrowUp", "ArrowUp", 38, nil),
        "ArrowLeft": ("ArrowLeft", "ArrowLeft", 37, nil), "ArrowRight": ("ArrowRight", "ArrowRight", 39, nil),
        "PageDown": ("PageDown", "PageDown", 34, nil), "PageUp": ("PageUp", "PageUp", 33, nil),
        "Home": ("Home", "Home", 36, nil), "End": ("End", "End", 35, nil), "Space": (" ", "Space", 32, " "),
        "Backspace": ("Backspace", "Backspace", 8, nil),
    ]

    func press(_ name: String) async throws {
        navigationStarted = false
        guard let key = Self.keys[name] else { throw ToolError.invalidInput("Unknown key \(name)") }
        let urlBefore = currentURL
        var down: [String: JSONValue] = ["type": key.text == nil ? "rawKeyDown" : "keyDown", "key": .string(key.key),
                                         "code": .string(key.code), "windowsVirtualKeyCode": .number(Double(key.keyCode)),
                                         "nativeVirtualKeyCode": .number(Double(key.keyCode))]
        if let text = key.text { down["text"] = .string(text); down["unmodifiedText"] = .string(text) }
        _ = try await send("Input.dispatchKeyEvent", .object(down))
        _ = try await send("Input.dispatchKeyEvent", ["type": "keyUp", "key": .string(key.key), "code": .string(key.code),
                                                       "windowsVirtualKeyCode": .number(Double(key.keyCode))])
        await settleAfterAction(urlBefore: urlBefore)
    }

    func goBack() async throws -> Bool {
        let history = try await send("Page.getNavigationHistory")
        guard let index = history["currentIndex"]?.intValue, index > 0,
              let entries = history["entries"]?.arrayValue, let entry = entries[safe: index - 1]?["id"] else { return false }
        documentStatus = nil
        judged = [:]
        _ = try await send("Page.navigateToHistoryEntry", ["entryId": entry])
        await waitForLoad(timeout: 25)
        return true
    }

    func scroll(toBottom: Bool) async throws {
        _ = try await evaluate(toBottom ? "window.scrollTo(0, document.body.scrollHeight)" : "window.scrollBy(0, window.innerHeight * 0.9)")
        await waitForLoad(timeout: 4)
    }

    func screenshot() async throws -> Data {
        let result = try await send("Page.captureScreenshot", ["format": "png"], timeout: 30)
        guard let base64 = result["data"]?.stringValue, let data = Data(base64Encoded: base64) else {
            throw ToolError.failed("The browser returned no screenshot.")
        }
        return data
    }

    /// Plain words for Chrome's network error codes.
    static func explain(_ error: String) -> String {
        let known: [String: String] = [
            "ERR_NAME_NOT_RESOLVED": "the site's name could not be found (no such site, or no internet)",
            "ERR_INTERNET_DISCONNECTED": "the Mac is not connected to the internet",
            "ERR_CONNECTION_REFUSED": "the site refused the connection (it may be down)",
            "ERR_CONNECTION_TIMED_OUT": "the site did not respond in time",
            "ERR_TIMED_OUT": "the site did not respond in time",
            "ERR_CONNECTION_RESET": "the connection was reset",
            "ERR_CERT_": "the site's security certificate is not valid, so Chrome refused to open it",
            "ERR_SSL_": "a secure connection could not be made",
            "ERR_TOO_MANY_REDIRECTS": "the site redirects in a loop",
            "ERR_BLOCKED_BY_CLIENT": "the browser blocked the page",
            "ERR_ABORTED": "loading was cancelled",
            "ERR_UNSAFE_PORT": "Chrome does not allow connections to this port",
            "ERR_ADDRESS_UNREACHABLE": "the address cannot be reached from this network",
        ]
        let explanation = known.first { error.contains($0.key) }?.value ?? "a network error occurred"
        return "The page could not be opened: \(explanation) (\(error))."
    }
}
