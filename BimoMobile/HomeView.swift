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
    /// A suggestion that was tapped, put in the text field.
    @State private var idea: String?

    var body: some View {
        NavigationStack(path: $path) {
            List {
                overview.plainRow()
                if case .offline(let why) = client.status { offline(why).plainRow() }
                if let date = AppExpiry.date, AppExpiry.isSoon(date) {
                    Label("This app stops working \(date.formatted(.relative(presentation: .named))). Install it again from your Mac before then.", systemImage: "clock.badge.exclamationmark")
                        .font(.subheadline).foregroundStyle(Look.amber).padding(14).frame(maxWidth: .infinity, alignment: .leading).card().plainRow()
                }
                ForEach(client.prompts) { prompt in
                    PromptCard(prompt: prompt, client: client).plainRow()
                }
                if !client.waiting.isEmpty { waiting }
                if !client.activeThreads.isEmpty {
                    Section { ForEach(client.activeThreads) { row($0).plainRow() } } header: { header("Now and next") }
                }
                if !client.finishedThreads.isEmpty {
                    Section {
                        ForEach(client.finishedThreads) { thread in
                            row(thread).plainRow().swipeActions(allowsFullSwipe: false) {
                                // Not the destructive role: the row goes when the Mac has deleted the task.
                                Button { client.delete(thread) } label: { Label("Delete", systemImage: "trash") }.tint(.red).disabled(!isConnected)
                            }
                        }
                    } header: {
                        HStack {
                            header("Finished")
                            Spacer()
                            Button("Delete All", action: askTasks).buttonStyle(.plain).font(.subheadline).foregroundStyle(Look.tint).textCase(nil).disabled(!isConnected).opacity(isConnected ? 1 : 0.4)
                        }
                    }
                }
                if client.tasks.isEmpty, client.waiting.isEmpty, client.status == .connected { ideas }
            }
            .listStyle(.insetGrouped).listSectionSpacing(12).contentMargins(.top, 8, for: .scrollContent)
            .onBackdrop()
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) { Composer(placeholder: "Give Bimo a task", idea: $idea) { client.give($0) } }
            .navigationTitle("Tasks")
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

    private func header(_ text: String) -> some View {
        Text(text).font(.system(.headline, design: .rounded)).foregroundStyle(Color.primary).textCase(nil)
    }

    // MARK: Bimo at the top

    private var isOffline: Bool { if case .offline = client.status { true } else { false } }
    private var isWorking: Bool { client.activeTasks.contains { $0.status == .running } }
    /// From the tasks, which are also known while the Mac can't be reached.
    private var toApprove: Int { client.activeThreads.filter { $0.last.status == .waitingForPermission }.count }

    private var mood: BimoMood {
        if isOffline { return .sleeping }
        return !client.prompts.isEmpty ? .asking : isWorking ? .working : client.tasks.isEmpty ? .hello : .ready
    }

    private var words: (title: String, more: String) {
        switch client.status {
        case .offline: return ("I'm offline", "Tasks you write now are sent when your Mac is back.")
        case .connecting, .notPaired: return ("One moment…", "Connecting to your Mac.")
        case .connected: break
        }
        if !client.prompts.isEmpty { return ("Can I go on?", "I need your approval first.") }
        if isWorking { return ("I'm on it", "You can close the app. I'll keep working.") }
        if client.tasks.isEmpty { return ("Hi, I'm Bimo", "Give me a task and I'll do it on your Mac.") }
        return (greeting, "What can I do for you?")
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: .now) {
        case 5..<12: "Good morning"
        case 12..<18: "Good afternoon"
        default: "Good evening"
        }
    }

    private var overview: some View {
        BimoScene(mood: mood) {
            VStack(alignment: .leading, spacing: 5) {
                Text(words.title).font(.system(.title2, design: .rounded).weight(.bold))
                Text(words.more).font(.subheadline).foregroundStyle(.primary.opacity(0.75))
                let active = client.activeThreads.count - toApprove
                if active + toApprove > 0 {
                    HStack(spacing: 6) {
                        if active > 0 { count("\(active) active") }
                        if toApprove > 0 { count("\(toApprove) to approve") }
                    }
                    .padding(.top, 5)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
        }
    }

    private func count(_ text: String) -> some View {
        Text(text).font(.caption.weight(.semibold)).lineLimit(1).padding(.horizontal, 9).padding(.vertical, 4).background(Look.card.opacity(0.75), in: Capsule())
    }

    private func offline(_ why: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Tile(symbol: "wifi.slash", color: Look.amber)
                Text(client.isRefused ? "Not connected" : "Your Mac can't be reached").font(.headline)
            }
            Text(why).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button(client.isRefused ? "Pair Again" : "Try Now") { client.isRefused ? client.forget() : client.tryAgain() }.buttonStyle(SoftButtonStyle())
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).card()
    }

    private var waiting: some View {
        Section {
            ForEach(client.waiting) { item in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "paperplane").foregroundStyle(item.problem == nil ? Color.secondary : Look.red).frame(width: 24)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.text).fontWeight(.medium).lineLimit(3)
                        Text(item.problem ?? "Sent when your Mac can be reached and this app is open").font(.caption).foregroundStyle(item.problem == nil ? Color.secondary : Look.red)
                    }
                    Spacer(minLength: 0)
                }
                .padding(14).card().plainRow()
                .swipeActions { Button("Delete", role: .destructive) { client.removeWaiting(item.id) } }
            }
        } header: { header("Waiting for your Mac") }
    }

    private func row(_ thread: RemoteThread) -> some View {
        let task = thread.last
        return Button { path.append(thread.id) } label: {
            HStack(alignment: .top, spacing: 12) {
                StatusIcon(status: task.status)
                VStack(alignment: .leading, spacing: 4) {
                    Text(thread.first.title).fontWeight(.semibold).lineLimit(2)
                    if thread.tasks.count > 1 { Text("Reply: \(task.title)").font(.subheadline).lineLimit(1) }
                    // While it waits for an answer, the label says it all.
                    if task.status != .waitingForPermission { Text(ResultText.formatted(task.line)).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
                    HStack(spacing: 8) {
                        StatusLabel(status: task.status)
                        Text((task.scheduled ? "Scheduled · " : "") + task.updatedAt.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.top, 3)
                }
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading).padding(14).card().contentShape(Look.rounded())
        }
        .buttonStyle(CardButtonStyle())
    }

    /// For the first task. A tap only fills in the text, so it can still be changed.
    private var ideas: some View {
        Section {
            ForEach([("folder", Look.tint, "Organize my Downloads folder"), ("doc.text.magnifyingglass", Look.red, "Find my newest PDF and give it to me"), ("globe", Look.green, "Research electric bikes and make a PDF comparing them")], id: \.2) { symbol, color, text in
                Button { idea = text } label: {
                    HStack(spacing: 12) {
                        Tile(symbol: symbol, color: color, size: 40)
                        Text(text).fontWeight(.medium).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.down.left").font(.footnote.weight(.medium)).foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                    .padding(14).card().contentShape(Look.rounded())
                }
                .buttonStyle(CardButtonStyle()).plainRow()
            }
        } header: { header("Start with an example") }
    }
}

private extension View {
    /// A row that brings its own card.
    func plainRow() -> some View { listRowInsets(EdgeInsets(top: 5, leading: 4, bottom: 7, trailing: 4)).listRowBackground(Color.clear).listRowSeparator(.hidden) }
}

struct ConnectionBadge: View {
    let client: BimoClient
    var body: some View {
        HStack(spacing: 6) {
            switch client.status {
            case .connected: dot(Look.green); Text("Connected")
            case .connecting: ProgressView().controlSize(.mini); Text("Connecting")
            default: dot(Look.red); Text("Offline")
            }
        }
        .font(.subheadline.weight(.medium)).foregroundStyle(.primary).padding(.horizontal, 4)
    }

    private func dot(_ color: Color) -> some View { Circle().fill(color).frame(width: 8, height: 8) }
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
        } icon: { Image(systemName: good ? "checkmark.circle.fill" : "exclamationmark.circle").foregroundStyle(good ? Look.green : Look.amber) }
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
                BimoScene(mood: client.status == .connected ? .done : client.status == .connecting ? .ready : .sleeping, size: 124) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(client.pairing?.mac ?? "").font(.system(.title3, design: .rounded).weight(.bold))
                        ConnectionBadge(client: client).padding(.leading, -4)
                        if client.status == .connected { Text("Through \(throughTailscale ? "Tailscale" : "your local network")").font(.footnote).foregroundStyle(.primary.opacity(0.75)) }
                    }
                }
                .plainRow()
                Group {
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
                .listRowBackground(Look.card)
            }
            .onBackdrop()
            .navigationTitle("Connection").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Forget this Mac?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Forget", role: .destructive) { dismiss(); client.forget() }
            } message: { Text("You need a new code to connect again. Tasks on the Mac are not changed.") }
        }
    }
}
