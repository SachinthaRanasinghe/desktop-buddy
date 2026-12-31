import SwiftUI

struct SettingsView: View {
    let coordinator: BuddyCoordinator
    let agent: AgentController?
    @Bindable var settings: SettingsStore
    @State private var launchAtLogin = LoginItem.isEnabled
    @State private var loginMessage = LoginItem.statusText
    @State private var confirmClear = false
    @State private var section: SettingsSection = .companion

    enum SettingsSection: String, CaseIterable, Identifiable {
        case companion = "Companion", behavior = "Behavior", focus = "Focus", privacy = "Privacy", agent = "Agent", iPhone = "iPhone"
        var id: String { rawValue }
    }

    init(coordinator: BuddyCoordinator, agent: AgentController? = nil, section: SettingsSection = .companion) {
        self.coordinator = coordinator
        self.agent = agent
        self.settings = coordinator.settings
        _section = State(initialValue: section)
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $section) {
                ForEach(SettingsSection.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 490)
            .padding(.top, 14)
            .padding(.bottom, 4)

            switch section {
            case .companion: companion
            case .behavior: behaviour
            case .focus: focus
            case .privacy: privacy
            case .agent:
                if let agent { AgentSettingsView(controller: agent) } else { privacy }
            case .iPhone:
                if let agent { RemoteSettingsView(controller: agent) } else { privacy }
            }
        }
        .frame(width: 520, height: 600)
    }

    // MARK: Tabs

    private var companion: some View {
        Form {
            Section("Character") {
                CharacterPicker(settings: settings)
                Picker("Wearing", selection: $settings.accessory) {
                    ForEach(Accessory.allCases) { item in
                        Label(item.title, systemImage: item.symbol).tag(item)
                    }
                }
                Picker("Color", selection: $settings.bimoColor) {
                    ForEach(BimoColor.allCases) { Text($0.title).tag($0) }
                }
            }
            Section("In the menu bar") {
                Toggle("Show \(settings.character.name) in the menu bar", isOn: Binding(
                    get: { coordinator.buddyVisible },
                    set: { coordinator.setBuddyVisible($0) }))
                LabeledContent("Size") {
                    HStack {
                        Image(systemName: "person.fill").font(.caption2)
                        Slider(value: $settings.characterScale, in: 0.7...1.2, step: 0.05)
                        Image(systemName: "person.fill").font(.title3)
                    }
                }
                Toggle("Show on every desktop space", isOn: $settings.showOnAllSpaces)
            }
            Section("Animation") {
                Toggle("Walking, play and effects", isOn: $settings.animationsEnabled)
                if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    Text("Reduce Motion is on in System Settings, so body animations stay off.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Sound") {
                Toggle("Play sounds", isOn: $settings.soundEnabled)
                LabeledContent("Volume") {
                    HStack {
                        Slider(value: $settings.soundVolume, in: 0...1)
                        Button("Test") { coordinator.previewSound() }
                    }
                }
                .disabled(!settings.soundEnabled)
            }
            Section("System") {
                Toggle("Open at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        if let error = LoginItem.set(enabled) {
                            loginMessage = error
                            launchAtLogin = LoginItem.isEnabled
                        } else {
                            loginMessage = LoginItem.statusText
                        }
                    }
                Text(loginMessage).font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var behaviour: some View {
        Form {
            Section("Messages") {
                Picker("How often Bimo talks", selection: $settings.chattiness) {
                    ForEach(ChattinessLevel.allCases) { Text($0.title).tag($0) }
                }
                Toggle("React when I switch apps", isOn: $settings.reactToAppSwitches)
            }
            Section {
                Toggle("Quiet hours", isOn: $settings.quietHours.enabled)
                Picker("From", selection: $settings.quietHours.startHour) {
                    ForEach(0..<24, id: \.self) { Text(hourText($0)).tag($0) }
                }
                .disabled(!settings.quietHours.enabled)
                Picker("Until", selection: $settings.quietHours.endHour) {
                    ForEach(0..<24, id: \.self) { Text(hourText($0)).tag($0) }
                }
                .disabled(!settings.quietHours.enabled)
            } header: {
                Text("Quiet hours")
            } footer: {
                Text("No sounds and no automatic messages. Bimo still reacts when you poke him or finish a task.")
            }
            Section {
                minuteStepper("Notice I'm away after", value: $settings.inactiveMinutes, range: 1...30)
                minuteStepper("Nap after", value: $settings.sleepMinutes, range: 2...60)
                minuteStepper("Suggest a break after working", value: $settings.longWorkMinutes, range: 20...180, step: 10)
            } header: {
                Text("Sensitivity")
            } footer: {
                Text("Based only on time since your last keyboard or mouse input.")
            }
        }
        .formStyle(.grouped)
    }

    private var focus: some View {
        Form {
            Section("Focus timer") {
                minuteStepper("Focus length", value: $settings.focusMinutes, range: 5...120, step: 5)
                minuteStepper("Break length", value: $settings.breakMinutes, range: 1...30)
                Toggle("Start breaks automatically", isOn: $settings.autoStartBreaks)
            }
            Section {
                Button("Clear focus history and completed tasks…", role: .destructive) { confirmClear = true }
                Button("Reset all settings") { settings.resetToDefaults() }
            } header: {
                Text("Data")
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Clear all focus history and completed tasks?", isPresented: $confirmClear) {
            Button("Clear", role: .destructive) { coordinator.store.clearHistory() }
        } message: {
            Text("This cannot be undone. Open tasks are kept.")
        }
    }

    private var privacy: some View {
        Form {
            Section("What Bimo knows") {
                ForEach(PrivacyPolicy.points, id: \.self) { point in
                    Label(point, systemImage: "checkmark.shield")
                }
            }
            Section("Where your data lives") {
                Text(DataStore.defaultFileURL().path(percentEncoded: false))
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([DataStore.defaultFileURL()])
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Helpers

    private func minuteStepper(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                               step: Double = 1) -> some View {
        Stepper(value: value, in: range, step: step) {
            LabeledContent(title, value: "\(Int(value.wrappedValue)) min")
        }
    }

    private func hourText(_ hour: Int) -> String {
        var components = DateComponents()
        components.hour = hour
        let date = Calendar.current.date(from: components) ?? .now
        return date.formatted(date: .omitted, time: .shortened)
    }
}

/// Hosts the settings in a normal window (the app has no Dock icon or main menu bar presence).
final class SettingsWindowController {
    private var window: NSWindow?
    private let coordinator: BuddyCoordinator
    private let agent: AgentController?
    private var pendingSection: SettingsView.SettingsSection?

    init(coordinator: BuddyCoordinator, agent: AgentController? = nil) {
        self.coordinator = coordinator
        self.agent = agent
    }

    func show(section: SettingsView.SettingsSection? = nil) {
        if let section {
            window?.close()
            window = nil
            pendingSection = section
        }
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsView(coordinator: coordinator, agent: agent,
                                                                     section: pendingSection ?? .companion))
            pendingSection = nil
            let window = NSWindow(contentViewController: hosting)
            window.title = "Desktop Buddy Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
