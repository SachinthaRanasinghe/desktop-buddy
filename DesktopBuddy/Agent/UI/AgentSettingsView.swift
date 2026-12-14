import SwiftUI

/// The Agent tab in Settings.
struct AgentSettingsView: View {
    let controller: AgentController
    @Bindable var settings: AgentSettings
    @State private var keyDraft = ""
    @State private var keyStatus = ""
    @State private var testStatus = ""
    @State private var testing = false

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
                Off by default. When on, Bimo sends your task requests (and the file names and text Bimo reads for them) \
                to the AI provider below, and works on files only after you approve. Turning it off stops all agent work; \
                the companion itself never needs it.
                """).font(.caption).foregroundStyle(.secondary)
                if settings.enabled {
                    Button("Open Bimo's Tasks…") { controller.showWindow() }
                }
            } header: { Text("Agent mode") }

            Section {
                Picker("Provider", selection: Binding(get: { settings.providerKind }, set: { settings.selectProvider($0); refreshKeyStatus() })) {
                    ForEach(AIProviderKind.allCases) { Text($0.title).tag($0) }
                }
                TextField("Model", text: $settings.model, prompt: Text(settings.providerKind == .anthropic ? "claude-opus-5-5" : "e.g. anthropic/claude-opus-5.5 or llama3.1"))
                TextField("Base URL", text: $settings.baseURL)
                if settings.providerKind == .anthropic {
                    Picker("Reasoning effort", selection: $settings.effort) {
                        ForEach(["low", "medium", "high", "xhigh", "max"], id: \.self) { Text($0).tag($0) }
                    }
                }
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
                HStack {
                    Button(testing ? "Testing…" : "Test Connection") { test() }.disabled(testing)
                    Text(testStatus).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                }
            } header: { Text("AI provider") } footer: {
                Text("Any provider works through the same interface. Keys are stored only in your macOS Keychain. Local servers such as Ollama (http://localhost:11434/v1) need no key. Claude Code, used later for building software, has its own separate sign-in and billing.")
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
