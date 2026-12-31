import SwiftUI

struct HomeView: View {
    let client: BimoClient
    @State private var draft = ""
    @State private var showMac = false
    @State private var confirmTasks = false
    @State private var confirmCopies = false
    /// Tasks still open when the user was asked: their results are not deleted unseen.
    @State private var open: [UUID] = []
    @State private var copies: Int64 = 0
    @FocusState private var typing: Bool

    var body: some View {
        NavigationStack {
            List {
                if case .offline(let why) = client.status { offline(why) }
                ForEach(client.prompts) { prompt in
                    PromptCard(prompt: prompt, client: client).listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                if !client.waiting.isEmpty { waiting }
                if !client.activeTasks.isEmpty {
                    Section("Now and next") { ForEach(client.activeTasks) { row($0) } }
                }
                if !client.finishedTasks.isEmpty {
                    Section {
                        ForEach(client.finishedTasks) { task in
                            row(task).swipeActions(allowsFullSwipe: false) {
                                // Not the destructive role: the row goes when the Mac has deleted the task.
                                Button { client.delete(task.id) } label: { Label("Delete", systemImage: "trash") }.tint(.red).disabled(!isConnected)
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
            .safeAreaInset(edge: .bottom) { composer }
            .navigationTitle("Bimo")
            .navigationDestination(for: UUID.self) { TaskView(id: $0, client: client) }
            .confirmationDialog("Delete all finished tasks?", isPresented: $confirmTasks, titleVisibility: .visible) {
                Button("Delete All", role: .destructive) { client.deleteFinished(keep: open) }
            } message: { Text("They are deleted on this iPhone and on your Mac, and can't be brought back. Files Bimo made stay on your Mac.") }
            .alert("Delete file copies?", isPresented: $confirmCopies) {
                Button("Delete Copies", role: .destructive) { client.files.removeAll() }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Files you opened from your Mac use \(copies.formatted(.byteCount(style: .file))) on this iPhone. The originals stay on your Mac, and you can open them again.") }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button("Delete Finished Tasks…", systemImage: "trash", action: askTasks).disabled(!isConnected || client.finishedTasks.isEmpty)
                        Button("Delete File Copies…", systemImage: "internaldrive", action: askCopies)
                    } label: { Label("Free up space", systemImage: "ellipsis") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showMac = true } label: { ConnectionBadge(client: client) }
                }
            }
            .sheet(isPresented: $showMac) { MacView(client: client) }
            .sensoryFeedback(.warning, trigger: client.prompts.count) { $1 > $0 }
        }
    }

    private var isConnected: Bool { client.status == .connected }

    private func askTasks() {
        open = client.activeTasks.map(\.id)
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

    private func row(_ task: RemoteTask) -> some View {
        NavigationLink(value: task.id) {
            HStack(alignment: .top, spacing: 10) {
                StatusIcon(status: task.status).padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(task.title).fontWeight(.medium).lineLimit(2)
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

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Give Bimo a task", text: $draft, axis: .vertical).lineLimit(1...6).focused($typing).padding(.vertical, 9)
            Button {
                client.give(draft)
                draft = ""
                typing = false
            } label: { Image(systemName: "arrow.up.circle.fill").font(.system(size: 34)).foregroundStyle(Look.accent) }
                .disabled(isEmpty).opacity(isEmpty ? 0.4 : 1).accessibilityLabel("Give to Bimo")
        }
        .padding(.leading, 18).padding(.trailing, 6).padding(.vertical, 4)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Look.accent.opacity(0.5)))
        .padding(.horizontal, 14).padding(.bottom, 8)
    }

    private var isEmpty: Bool { draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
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

    private var throughTailscale: Bool { client.host.map { $0.hasPrefix("100.") } ?? false }
    private var hasTailscale: Bool { client.pairing?.hosts.contains { $0.hasPrefix("100.") } ?? false }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Mac", value: client.pairing?.mac ?? "")
                    LabeledContent("Status") { ConnectionBadge(client: client) }
                    if client.status == .connected { LabeledContent("Through", value: throughTailscale ? "Tailscale" : "Local network") }
                }
                Section("Away from home") {
                    if hasTailscale { Label("Works from anywhere while Tailscale is on, on both devices.", systemImage: "globe") }
                    else { Label("Works on your Mac's Wi-Fi only. Install Tailscale on both devices to reach it from anywhere, then open this app once on that Wi-Fi.", systemImage: "wifi") }
                    Text("Your Mac must be awake, online and logged in, with Bimo running.").foregroundStyle(.secondary)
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
