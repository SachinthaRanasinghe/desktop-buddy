import SwiftUI

struct HomeView: View {
    let client: BimoClient
    @State private var showMac = false
    @State private var confirmTasks = false
    @State private var confirmCopies = false
    /// Tasks still open when the user was asked: their results are not deleted unseen.
    @State private var stillOpen: [UUID] = []
    @State private var copies: Int64 = 0
    @State private var showAlerts = false
    @State private var path: [UUID] = []

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if case .offline(let why) = client.status { offline(why) }
                if let date = AppExpiry.date, AppExpiry.isSoon(date) {
                    Label("This app stops working \(date.formatted(.relative(presentation: .named))). Install it again from your Mac before then.", systemImage: "clock.badge.exclamationmark").foregroundStyle(.orange)
                }
                ForEach(client.prompts) { prompt in
                    PromptCard(prompt: prompt, client: client).listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                if !client.waiting.isEmpty { waiting }
                if !client.activeThreads.isEmpty {
                    Section("Now and next") { ForEach(client.activeThreads) { row($0) } }
                }
                if !client.finishedThreads.isEmpty {
                    Section {
                        ForEach(client.finishedThreads) { thread in
                            row(thread).swipeActions(allowsFullSwipe: false) {
                                // Not the destructive role: the row goes when the Mac has deleted the task.
                                Button { client.delete(thread) } label: { Label("Delete", systemImage: "trash") }.tint(.red).disabled(!isConnected)
                            }
                        }
                    } header: {
                        HStack {
                            Text("Finished")
                            Spacer()
                            Button("Delete All", action: askTasks).font(.subheadline).textCase(nil).disabled(!isConnected)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollDismissesKeyboard(.interactively)
            .overlay { if client.tasks.isEmpty, client.waiting.isEmpty, client.status == .connected { empty } }
            .safeAreaInset(edge: .bottom) { Composer(placeholder: "Give Bimo a task") { client.give($0) } }
            .navigationTitle("Bimo")
            .navigationDestination(for: UUID.self) { TaskView(id: $0, client: client) }
            .confirmationDialog("Delete all finished tasks?", isPresented: $confirmTasks, titleVisibility: .visible) {
                Button("Delete All", role: .destructive) { client.deleteFinished(keep: stillOpen) }
            } message: { Text("They are deleted on this iPhone and on your Mac, and can't be brought back. Files Bimo made stay on your Mac.") }
            .alert("Delete file copies?", isPresented: $confirmCopies) {
                Button("Delete Copies", role: .destructive) { client.files.removeAll() }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Files you opened from your Mac use \(copies.formatted(.byteCount(style: .file))) on this iPhone. The originals stay on your Mac, and you can open them again.") }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button("Alerts…", systemImage: client.alertTopic == nil ? "bell.slash" : "bell") { showAlerts = true }
                        Divider()
                        Button("Delete Finished Tasks…", systemImage: "trash", action: askTasks).disabled(!isConnected || client.finishedThreads.isEmpty)
                        Button("Delete File Copies…", systemImage: "internaldrive", action: askCopies)
                    } label: { Label("More", systemImage: "ellipsis") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showMac = true } label: { ConnectionBadge(client: client) }
                }
            }
            .sheet(isPresented: $showMac) { MacView(client: client) }
            .sheet(isPresented: $showAlerts) { AlertsView(client: client) }
            .onChange(of: client.wanted, initial: true) { open(client.wanted) }
            .sensoryFeedback(.warning, trigger: client.prompts.count) { $1 > $0 }
        }
    }

    private var isConnected: Bool { client.status == .connected }

    /// From a tapped alert.
    private func open(_ task: UUID?) {
        guard let task else { return }
        client.wanted = nil
        showMac = false
        showAlerts = false
        path = [client.thread(with: task)?.id ?? task]
    }

    private func askTasks() {
        stillOpen = client.activeTasks.map(\.id)
        confirmTasks = true
    }

    private func askCopies() {
        copies = client.files.storedSize()
        if copies == 0 { client.problem = "There are no copies of Mac files on this iPhone." } else { confirmCopies = true }
    }

    private func offline(_ why: String) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Label(client.isRefused ? "Not connected" : "Your Mac can't be reached", systemImage: "wifi.slash").font(.system(.headline, design: .rounded))
                Text(why).font(.subheadline).foregroundStyle(.secondary)
                Button(client.isRefused ? "Pair Again" : "Try Now") { client.isRefused ? client.forget() : client.tryAgain() }.buttonStyle(.bordered)
            }
            .padding(.vertical, 4)
        }
    }

    private var waiting: some View {
        Section("Waiting for your Mac") {
            ForEach(client.waiting) { item in
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.text).lineLimit(3)
                    Text(item.problem ?? "Sent when your Mac can be reached and this app is open").font(.caption).foregroundStyle(item.problem == nil ? Color.secondary : .red)
                }
                .swipeActions { Button("Delete", role: .destructive) { client.removeWaiting(item.id) } }
            }
        }
    }

    private func row(_ thread: RemoteThread) -> some View {
        let task = thread.last
        return NavigationLink(value: thread.id) {
            HStack(alignment: .top, spacing: 10) {
                StatusIcon(status: task.status).padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(thread.first.title).fontWeight(.medium).lineLimit(2)
                    if thread.tasks.count > 1 { Label(task.title, systemImage: "arrowshape.turn.up.left").font(.subheadline).lineLimit(1) }
                    Text(ResultText.formatted(task.line)).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    Text((task.scheduled ? "Scheduled · " : "") + task.updatedAt.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(.tertiary)
                }
            }
            .padding(.vertical, 3)
        }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label { Text("What should Bimo do?") } icon: { BimoFace(size: 72) }
        } description: { Text("Type a task below. Your Mac does the work and you see the result here.") }
    }
}

struct ConnectionBadge: View {
    let client: BimoClient
    var body: some View {
        HStack(spacing: 6) {
            switch client.status {
            case .connected: Circle().fill(.green).frame(width: 8, height: 8); Text("Connected")
            case .connecting: ProgressView().controlSize(.mini); Text("Connecting")
            default: Circle().fill(.red).frame(width: 8, height: 8); Text("Offline")
            }
        }
        .font(.subheadline).foregroundStyle(.primary).padding(.horizontal, 4)
    }
}

/// About the connection, and the way to end it.
struct MacView: View {
    let client: BimoClient
    @Environment(\.dismiss) private var dismiss
    @State private var confirm = false

    private var throughTailscale: Bool { client.host.map(NetworkAddresses.isTailscale) ?? false }
    private var macHasTailscale: Bool { client.pairing?.hosts.contains(where: NetworkAddresses.isTailscale) ?? false }
    /// Read again when the connection changes, so coming back from the Tailscale app updates it.
    private var phoneHasTailscale: Bool { _ = client.status; return NetworkAddresses.own().contains(where: NetworkAddresses.isTailscale) }

    private func check(_ good: Bool, _ title: String, _ more: String? = nil) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let more { Text(more).font(.footnote).foregroundStyle(.secondary) }
            }
        } icon: { Image(systemName: good ? "checkmark.circle.fill" : "exclamationmark.circle").foregroundStyle(good ? .green : .orange) }
    }

    @ViewBuilder private func macChecks(_ mac: RemoteMac) -> some View {
        Toggle(isOn: Binding(get: { mac.staysAwake }, set: { client.setAwake($0) })) {
            Text("Keep the Mac awake")
            Text("While it is plugged in. Its screen still turns off.")
        }
        .disabled(client.status != .connected)
        check(mac.isPluggedIn, mac.isPluggedIn ? "The Mac is plugged in" : "The Mac runs on battery\(mac.battery.map { " (\($0)%)" } ?? "")", mac.isPluggedIn ? "Leave its lid open: closing it puts it to sleep." : "It will fall asleep. Plug it in before you leave, with the lid open.")
        if !mac.opensAtLogin { check(false, "Bimo doesn't open by itself after a restart", "Turn on “Open at login” on the Mac, in Bimo's Settings, iPhone tab.") }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Mac", value: client.pairing?.mac ?? "")
                    LabeledContent("Status") { ConnectionBadge(client: client) }
                    if client.status == .connected { LabeledContent("Through", value: throughTailscale ? "Tailscale" : "Local network") }
                }
                Section {
                    check(macHasTailscale, macHasTailscale ? "Tailscale is on the Mac" : "Tailscale is not on the Mac yet", macHasTailscale ? nil : "Install it there, sign in, then open this app once on the Mac's Wi-Fi.")
                    check(phoneHasTailscale, phoneHasTailscale ? "Tailscale is on on this iPhone" : "Tailscale is off on this iPhone", phoneHasTailscale ? nil : "Get it from the App Store, sign in with the same account as on the Mac, and turn it on.")
                    if let mac = client.macState { macChecks(mac) }
                } header: { Text("Away from home") } footer: { Text("When everything here is green, Bimo works from anywhere.") }
                if let date = AppExpiry.date {
                    Section { check(!AppExpiry.isSoon(date), "This app works until \(date.formatted(date: .abbreviated, time: .shortened))", "With a free Apple account it has to be installed again every 7 days, from the Mac.") }
                }
                Section {
                    Button("Forget This Mac", role: .destructive) { confirm = true }
                } footer: { Text("Also remove this iPhone on the Mac, in Bimo's Settings, iPhone.") }
            }
            .navigationTitle("Connection").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Forget this Mac?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Forget", role: .destructive) { dismiss(); client.forget() }
            } message: { Text("You need a new code to connect again. Tasks on the Mac are not changed.") }
        }
    }
}
