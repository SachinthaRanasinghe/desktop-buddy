import AppKit

/// Starts (or finds) Google Chrome running with Bimo's own profile and a local DevTools port.
///
/// The profile lives in Bimo's support folder, never in the user's Chrome profile. Chrome writes the
/// randomly chosen port to `DevToolsActivePort` inside the profile, which only this user can read.
struct ChromeLauncher {
    enum Mode: String {
        /// A normal Chrome window that does not take focus.
        case window
        /// Normal Chrome, launched hidden (like ⌘H); the user can show it from the Dock at any time.
        case hidden
        /// No window at all. Many sites treat headless Chrome as a bot, so this is for tests with local pages.
        case headless
    }

    let profileFolder: URL
    var mode: Mode

    static let bundleID = "com.google.Chrome"

    static var chromeAppURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            ?? ["/Applications/Google Chrome.app", NSHomeDirectory() + "/Applications/Google Chrome.app"]
            .map { URL(fileURLWithPath: $0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static var isChromeInstalled: Bool { chromeAppURL != nil }

    static func defaultProfileFolder() -> URL {
        AgentController.supportFolder.appendingPathComponent("Browser Profile", isDirectory: true)
    }

    /// The browser's DevTools WebSocket URL, launching Chrome if it is not already running with this profile.
    func webSocketURL(extraArguments: [String] = [], startURL: String = "about:blank") async throws -> URL {
        if let running = await runningEndpoint() { return running }
        guard let app = Self.chromeAppURL else { throw BrowserError.chromeNotFound }
        let portFile = profileFolder.appendingPathComponent("DevToolsActivePort")
        try? FileManager.default.removeItem(at: portFile)
        try prepareProfile()

        var arguments = ["--user-data-dir=\(profileFolder.path)", "--remote-debugging-port=0",
                         "--no-first-run", "--no-default-browser-check", "--disable-features=ChromeWhatsNewUI",
                         // Keep background and hidden tabs running at full speed while Bimo works in them.
                         "--disable-background-timer-throttling", "--disable-backgrounding-occluded-windows",
                         "--disable-renderer-backgrounding"]
        if mode == .headless { arguments += ["--headless=new", "--window-size=1280,900"] }
        arguments += extraArguments + [startURL]

        var stopLaunched: () -> Void = {}
        if mode == .headless {
            // A plain child process: no Dock icon, no window.
            let process = Process()
            process.executableURL = app.appendingPathComponent("Contents/MacOS/Google Chrome")
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { throw BrowserError.launchFailed(error.localizedDescription) }
            stopLaunched = { process.terminate() }
        } else {
            // A separate Chrome instance with its own window that does not take focus from the user.
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.arguments = arguments
            configuration.activates = false
            configuration.hides = mode == .hidden
            configuration.createsNewApplicationInstance = true
            configuration.addsToRecentItems = false
            do {
                let running = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
                stopLaunched = { running.terminate() }
            } catch {
                throw BrowserError.launchFailed(error.localizedDescription)
            }
        }

        // Generous: on a Mac short of memory (for example while a local AI model is loaded) Chrome can start slowly.
        let deadline = Date().addingTimeInterval(45)
        do {
            while Date() < deadline {
                try await Task.sleep(for: .milliseconds(250))
                if let url = await runningEndpoint() { return url }
            }
        } catch {
            stopLaunched()
            throw error
        }
        // Never leave a half-started Bimo Chrome behind.
        stopLaunched()
        throw BrowserError.launchFailed("Chrome started but did not get ready within 45 seconds. Your Mac may be low on memory; close some apps and try again.")
    }

    /// The local DevTools port Chrome last used with this profile.
    var savedPort: Int? {
        (try? String(contentsOf: profileFolder.appendingPathComponent("DevToolsActivePort"), encoding: .utf8))?
            .split(whereSeparator: \.isNewline).first.flatMap { Int($0) }
    }

    /// The endpoint of a Chrome already running with this profile, if it answers.
    func runningEndpoint() async -> URL? {
        let portFile = profileFolder.appendingPathComponent("DevToolsActivePort")
        guard let text = try? String(contentsOf: portFile, encoding: .utf8) else { return nil }
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        guard lines.count >= 2, let port = Int(lines[0]), port > 0,
              let version = URL(string: "http://127.0.0.1:\(port)/json/version") else { return nil }
        var request = URLRequest(url: version)
        request.timeoutInterval = 2
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let info = try? JSONValue.parse(data),
              let ws = info["webSocketDebuggerUrl"]?.stringValue, ws.hasPrefix("ws://127.0.0.1:") else { return nil }
        return URL(string: ws)
    }

    /// First-run preferences for a new profile: PDFs download instead of opening in the viewer (so Bimo
    /// can read them), no download prompts, and a recognisable profile name.
    private func prepareProfile() throws {
        let fm = FileManager.default
        let defaultFolder = profileFolder.appendingPathComponent("Default", isDirectory: true)
        let preferences = defaultFolder.appendingPathComponent("Preferences")
        guard !fm.fileExists(atPath: preferences.path) else { return }
        try fm.createDirectory(at: defaultFolder, withIntermediateDirectories: true)
        let prefs: JSONValue = [
            "plugins": ["always_open_pdf_externally": true],
            "download": ["prompt_for_download": false, "directory_upgrade": true],
            "profile": ["name": "Bimo", "exit_type": "Normal"],
            "browser": ["has_seen_welcome_page": true],
        ]
        try JSONEncoder().encode(prefs).write(to: preferences)
    }
}
