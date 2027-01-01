import ApplicationServices
import SwiftUI

/// The Agent tab in Settings.
struct AgentSettingsView: View {
    let controller: AgentController
    @Bindable var settings: AgentSettings
    @State private var keyDraft = ""
    @State private var keyStatus = ""
    @State private var testStatus = ""
    @State private var testing = false
    @State private var browserStatus = ""
    @State private var appsTrusted = false
    @State private var localModels: [String]?
    @State private var pullProgress: Double?
    @State private var pullStatus = ""
    @State private var notificationsRefused = false

    init(controller: AgentController) {
        self.controller = controller
        self.settings = controller.settings
    }

    var body: some View {
        Form {
            Section {
                Toggle("Let Bimo do tasks on this Mac", isOn: Binding(get: { settings.enabled },
                                                                    set: { controller.setEnabled($0) }))
                Text("""
                Off by default. When on, Bimo works on files, websites and apps only after you approve. With the free local \
                model, your requests and files never leave this Mac; with an online provider they are sent to it. \
                Turning it off stops all agent work; the companion itself never needs it.
                """).font(.caption).foregroundStyle(.secondary)
                if settings.enabled {
                    Button("Open Bimo's Tasks…") { controller.showWindow() }
                }
            } header: { Text("Agent mode") }

            Section {
                Picker("Provider", selection: Binding(get: { settings.providerKind }, set: { settings.selectProvider($0); refreshKeyStatus() })) {
                    ForEach(AIProviderKind.allCases) { Text($0.title).tag($0) }
                }
                if settings.providerKind == .ollama {
                    localModelRows
                } else {
                    TextField("Model", text: $settings.model, prompt: Text(settings.providerKind == .anthropic ? "claude-opus-5-5" : "e.g. anthropic/claude-opus-5.5"))
                }
                TextField("Base URL", text: $settings.baseURL)
                if settings.providerKind == .anthropic {
                    Picker("Reasoning effort", selection: $settings.effort) {
                        ForEach(["low", "medium", "high", "xhigh", "max"], id: \.self) { Text($0).tag($0) }
                    }
                }
                if settings.providerKind.needsKey {
                HStack {
                    SecureField("API key", text: $keyDraft, prompt: Text(settings.apiKey == nil ? "Paste your key" : "Saved — paste to replace"))
                    Button("Save") {
                        keyStatus = settings.saveAPIKey(keyDraft) ? "Saved in your Keychain." : "Could not save to the Keychain."
                        keyDraft = ""
                    }.disabled(keyDraft.isEmpty)
                    if settings.apiKey != nil {
                        Button("Remove", role: .destructive) { _ = settings.saveAPIKey(""); refreshKeyStatus() }
                    }
                }
                if !keyStatus.isEmpty { Text(keyStatus).font(.caption).foregroundStyle(.secondary) }
                }
                HStack {
                    Button(testing ? "Testing…" : "Test Connection") { test() }.disabled(testing)
                    Text(testStatus).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                }
            } header: { Text("AI provider") } footer: {
                Text("The free local model costs nothing and needs no account; it is slower and less capable than large online models, so check its reports carefully. Online providers work through the same interface; their keys are stored only in your macOS Keychain. Claude Code, used later for building software, has its own separate sign-in and billing.")
            }

            Section {
                if ChromeLauncher.isChromeInstalled {
                    Toggle("Let Bimo use the web", isOn: Binding(get: { settings.webEnabled },
                                                                 set: { settings.webEnabled = $0; controller.browserSettingsChanged() }))
                    Toggle("Show Bimo's browser window while it works", isOn: Binding(get: { settings.browserShowsWindow },
                                                                                      set: { settings.browserShowsWindow = $0; controller.browserSettingsChanged() }))
                    HStack {
                        Button("Open Bimo's Browser to Sign In…") {
                            browserStatus = "Opening…"
                            Task { browserStatus = await controller.openBrowserForSignIn() ?? "Opened. Sign in to the sites you want Bimo to use, then close the tab." }
                        }.disabled(!settings.enabled)
                        Button("Show Profile Folder") {
                            let folder = ChromeLauncher.defaultProfileFolder()
                            NSWorkspace.shared.open(FileManager.default.fileExists(atPath: folder.path) ? folder : folder.deletingLastPathComponent())
                        }
                    }
                    if !browserStatus.isEmpty { Text(browserStatus).font(.caption).foregroundStyle(.secondary) }
                } else {
                    Text("Bimo's browser needs Google Chrome. Install it from google.com/chrome to let Bimo research on the web.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } header: { Text("Browser") } footer: {
                Text("""
                Bimo uses its own Chrome profile, separate from yours: it cannot see your personal Chrome's tabs, history, \
                passwords or sign-ins. Sign in there only to sites you want Bimo to use. Bimo never types passwords or \
                payment details, asks you before anything that sends, submits or buys, and only reads on LinkedIn. \
                With the window off, Chrome still runs normally but hidden; show it from the Dock any time. The setting applies the next time Bimo's browser starts.
                """)
            }

            Section {
                Toggle("Let Bimo use other apps", isOn: Binding(get: { settings.appsEnabled },
                                                                set: { settings.appsEnabled = $0; controller.appSettingsChanged() }))
                LabeledContent("macOS Accessibility") {
                    if appsTrusted {
                        Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button("Allow…") { MacAppDriver().requestTrust() }.disabled(!settings.appsEnabled)
                    }
                }
            } header: { Text("Apps") } footer: {
                Text("""
                Bimo can look at and operate apps such as Notes, Calendar or TextEdit. It asks for each app, and asks every time \
                before anything that sends, deletes, replaces, saves a new file or changes system settings. It never types passwords and \
                never touches your browsers, Finder, terminals, password managers or its own window. While it works in an app, that \
                app may come to the front.
                """)
            }
            .task {
                // macOS does not announce the change, so look while this tab is open.
                while !Task.isCancelled {
                    appsTrusted = AXIsProcessTrusted()
                    try? await Task.sleep(for: .seconds(2))
                }
            }

            Section {
                Toggle("Let Bimo use Claude Code for software and skills", isOn: Binding(get: { settings.codingEnabled },
                                                                                 set: { settings.codingEnabled = $0; controller.codingSettingsChanged() }))
                LabeledContent("Claude Code") {
                    if ClaudeCode.find() != nil {
                        Label("Installed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Link("Get Claude Code…", destination: URL(string: "https://claude.com/claude-code")!)
                    }
                }
            } header: { Text("Software") } footer: {
                Text("""
                Claude Code has its own sign-in and uses your Claude plan, even when Bimo itself runs on the free local model. The \
                instructions and project files are sent to Anthropic. It works in ~/Documents/Bimo/Projects, or in a Git project of \
                yours that you name, after you approve each one. Bimo asks before every command it runs to test the result, and walls \
                commands off from the rest of your Mac.

                Bimo can also have Claude use the skills you installed for it, for example to make a video. Claude then runs commands \
                by itself, behind the same kind of wall. Bimo asks every time, and closes his own browser meanwhile.
                """)
            }

            Section {
                Toggle("Also show macOS notifications", isOn: Binding(get: { settings.notifications }, set: { on in
                    settings.notifications = on
                    guard on else { return }
                    Task {
                        notificationsRefused = await !Notifier.shared.allow()
                        if notificationsRefused { settings.notifications = false }
                    }
                }))
                if notificationsRefused {
                    Text("macOS does not allow notifications from Desktop Buddy. Turn them on in System Settings, Notifications.").font(.caption).foregroundStyle(.orange)
                }
            } header: { Text("Schedule") } footer: {
                Text("""
                Scheduled tasks, watched pages and folders, and summaries are set up in Bimo's Tasks, Schedule tab. News from them is \
                always listed there; Bimo also says it, except in quiet hours.
                """)
            }

            Section("Limits per task") {
                Stepper(value: $settings.maxToolCalls, in: 20...400, step: 20) {
                    LabeledContent("Actions before pausing", value: "\(settings.maxToolCalls)")
                }
                Picker("AI tokens before pausing", selection: $settings.maxTokens) {
                    ForEach([500_000, 1_000_000, 1_500_000, 3_000_000, 5_000_000], id: \.self) { Text($0.formatted()).tag($0) }
                }
                Text("When a task reaches a limit it pauses (it does not fail); press Resume to let it continue.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("While Bimo works") {
                Toggle("Short progress updates in the speech bubble", isOn: $settings.speakProgress)
                LabeledContent("Open tasks", value: "⌃⌥B")
                LabeledContent("Stop everything", value: "⌃⌥.")
                LabeledContent("Outputs") {
                    Button("~/Documents/Bimo") {
                        let root = AgentWorkspace.defaultRoot()
                        NSWorkspace.shared.open(FileManager.default.fileExists(atPath: root.path) ? root : root.deletingLastPathComponent())
                    }.buttonStyle(.link)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refreshKeyStatus)
        .task(id: settings.providerKind) { await refreshLocalModels() }
    }

    /// Model choice and download for the free local option.
    @ViewBuilder private var localModelRows: some View {
        if !OllamaClient.isInstalled && localModels == nil {
            LabeledContent("Ollama") {
                Link("Get Ollama (free)…", destination: URL(string: "https://ollama.com/download")!)
            }
            Text("Ollama runs AI models on your Mac. Install it, open it once, then come back here.")
                .font(.caption).foregroundStyle(.secondary)
        } else if localModels == nil {
            LabeledContent("Ollama") {
                HStack {
                    Text("Not running").foregroundStyle(.secondary)
                    Button("Open Ollama") {
                        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/Applications/Ollama.app"),
                                                           configuration: NSWorkspace.OpenConfiguration())
                        Task { try? await Task.sleep(for: .seconds(3)); await refreshLocalModels() }
                    }
                    Button("Check Again") { Task { await refreshLocalModels() } }
                }
            }
        } else if let models = localModels {
            if models.isEmpty {
                LabeledContent("Model", value: "None downloaded yet")
            } else {
                Picker("Model", selection: $settings.model) {
                    ForEach(models.contains(settings.model) ? models : models + [settings.model], id: \.self) { Text($0).tag($0) }
                }
            }
            if !models.contains(OllamaClient.recommendedModel) {
                HStack {
                    Button(pullProgress == nil ? "Download \(OllamaClient.recommendedModel) (\(OllamaClient.recommendedSize))" : "Downloading…") {
                        download(OllamaClient.recommendedModel)
                    }.disabled(pullProgress != nil)
                    if let pullProgress { ProgressView(value: pullProgress).frame(width: 140) }
                }
                Text(pullStatus.isEmpty ? "Recommended: small enough for 8 GB Macs and able to use Bimo's tools." : pullStatus)
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func refreshLocalModels() async {
        guard settings.providerKind == .ollama else { return }
        localModels = await OllamaClient.installedModels(baseURL: settings.baseURL)
        if let models = localModels, !models.isEmpty, !models.contains(settings.model) {
            settings.model = models.contains(OllamaClient.recommendedModel) ? OllamaClient.recommendedModel : models[0]
        }
    }

    private func download(_ model: String) {
        pullProgress = 0
        pullStatus = "Starting the download…"
        Task {
            do {
                try await OllamaClient.pull(model, baseURL: settings.baseURL) { fraction, status in
                    pullProgress = fraction
                    pullStatus = "\(status) \(Int(fraction * 100))%"
                }
                pullStatus = "Downloaded."
                settings.model = model
            } catch {
                pullStatus = error.localizedDescription
            }
            pullProgress = nil
            await refreshLocalModels()
        }
    }

    private func refreshKeyStatus() {
        keyStatus = settings.apiKey == nil ? "No key saved for \(settings.providerKind.title)." : "A key is saved in your Keychain."
    }

    private func test() {
        testing = true
        testStatus = ""
        Task {
            defer { testing = false }
            do {
                let provider = try settings.makeProvider()
                let response = try await provider.complete(AIRequest(system: "Reply with the single word OK.",
                                                                     messages: [.user("Connection test")], tools: [], maxOutputTokens: 400))
                testStatus = "Connected to \(provider.displayName). Reply: \((response.message.text ?? "(empty)").prefix(60))"
            } catch {
                testStatus = error.localizedDescription
            }
        }
    }
}
