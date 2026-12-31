import CoreImage.CIFilterBuiltins
import SwiftUI

/// The iPhone tab in Settings: turn it on, pair, see and remove iPhones.
struct RemoteSettingsView: View {
    let controller: AgentController
    @Bindable var settings: AgentSettings
    @State private var hosts: [String] = []
    @State private var showCode = false
    @State private var copied = false
    @State private var removing: RemoteDevices.Device?

    /// For layout snapshots, where Agent mode is not running.
    private let preview: RemoteHost?
    private var remote: RemoteHost? { controller.remote ?? preview }

    init(controller: AgentController, preview: RemoteHost? = nil) {
        self.controller = controller
        self.preview = preview
        self.settings = controller.settings
    }

    var body: some View {
        Form {
            Section {
                Toggle("Let my iPhone reach Bimo", isOn: Binding(get: { settings.remoteEnabled && settings.enabled },
                                                                set: { settings.remoteEnabled = $0; controller.remoteSettingsChanged() }))
                    .disabled(!settings.enabled)
                if !settings.enabled {
                    Text("Turn on Agent mode first, in the Agent tab.").font(.caption).foregroundStyle(.secondary)
                } else if settings.remoteEnabled || preview != nil, let remote {
                    status(remote)
                    Toggle("Let it open files on this Mac", isOn: $settings.remoteFiles)
                }
            } footer: {
                Text("From a paired iPhone you can give tasks, follow them, answer Bimo's questions and open files from your home folder (never passwords, keys or hidden files). Everything still runs on this Mac, with the same permissions. “Always Allow” can only be given here. Anyone who can unlock a paired iPhone can use Bimo, so remove it here if you lose it.")
            }

            if settings.enabled, settings.remoteEnabled || preview != nil, let remote {
                Section("iPhones") {
                    ForEach(remote.devices.all) { device in
                        HStack {
                            Image(systemName: "iphone").foregroundStyle(remote.connected.contains(device.id) ? Color.green : .secondary)
                            VStack(alignment: .leading) {
                                Text(device.name)
                                Text(remote.connected.contains(device.id) ? "Connected" : "Last seen \(device.lastSeen.formatted(.relative(presentation: .named)))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Remove", role: .destructive) { removing = device }
                        }
                    }
                    Button("Pair an iPhone…") { remote.startPairing(); showCode = true }
                }
                Section {
                    Toggle("Alerts when the app is closed", isOn: Binding(get: { settings.alertTopic != nil }, set: { controller.setPhoneAlerts($0) }))
                    if let topic = settings.alertTopic {
                        LabeledContent("Channel") { Text(topic).font(.callout.monospaced()).textSelection(.enabled) }
                    }
                } footer: {
                    Text("Through the free app ntfy. In Bimo on the iPhone, open the menu and choose Alerts to set it up. The messages pass ntfy's server, so they only say that a task is finished or needs you, never what it is about.")
                }
                Section {
                    if let address = MacAddresses.tailscale(in: hosts) {
                        check(true, "Tailscale is on (\(address))", "Also turn it on on the iPhone. Then it works from anywhere.")
                    } else {
                        check(false, "Works on this Wi-Fi only", "Install Tailscale on this Mac and on the iPhone and sign in to both with the same account. It is free for personal use. Then open Bimo on the iPhone once while you are on this Wi-Fi.")
                        Link("Get Tailscale", destination: URL(string: "https://tailscale.com/download")!)
                    }
                    Toggle(isOn: Binding(get: { settings.remoteAwake }, set: { controller.setStayAwake($0) })) {
                        Text("Keep this Mac awake while it is plugged in")
                        Text("A sleeping Mac cannot be reached. The screen still turns off. Leave the lid open: closing it puts the Mac to sleep.")
                    }
                    LoginToggle()
                } header: { Text("Away from home") } footer: {
                    Text("Your Mac must be online and logged in, with Bimo running.")
                }
            }
        }
        .formStyle(.grouped)
        .task { hosts = MacAddresses.hosts() }
        .sheet(isPresented: $showCode, onDismiss: { remote?.stopPairing(); copied = false }) { pairingSheet }
        .onChange(of: remote?.pairing == nil) { _, over in if over { showCode = false } }
        .confirmationDialog("Remove \(removing?.name ?? "this iPhone")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) { if let removing { remote?.remove(removing.id) } }
        } message: { Text("It can no longer reach Bimo. You can pair it again later.") }
    }

    private func check(_ good: Bool, _ title: String, _ more: String?) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let more { Text(more).font(.caption).foregroundStyle(.secondary) }
            }
        } icon: { Image(systemName: good ? "checkmark.circle.fill" : "exclamationmark.circle").foregroundStyle(good ? Color.green : .orange) }
    }

    @ViewBuilder private func status(_ remote: RemoteHost) -> some View {
        switch remote.status {
        case .failed(let why): Label("Not reachable: \(why)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .ready where remote.devices.all.isEmpty: Text("No iPhone is paired yet.").font(.caption).foregroundStyle(.secondary)
        case .ready: Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .starting, .off: Text("Starting…").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder var pairingSheet: some View {
        VStack(spacing: 14) {
            Text("Pair your iPhone").font(.system(.title2, design: .rounded).weight(.semibold))
            Text("Open Bimo on the iPhone, tap Scan Code and point it here. Both must be on the same Wi-Fi or in the same Tailscale network.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let code = remote?.pairing?.code, let image = Self.qr(code) {
                Image(nsImage: image).interpolation(.none).resizable().frame(width: 260, height: 260)
                    .padding(10).background(.white, in: RoundedRectangle(cornerRadius: 12))
                Text("Works once, for 5 minutes. Don't share it: it gives access to Bimo.").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(copied ? "Copied" : "Copy Code Instead") {
                        // Marked so clipboard managers do not keep it.
                        let item = NSPasteboardItem()
                        item.setString(code, forType: .string)
                        item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.writeObjects([item])
                        copied = true
                    }
                    Button("Cancel") { showCode = false }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(22).frame(width: 380)
    }

    static func qr(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "L"
        guard let output = filter.outputImage, let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: output.extent.size)
    }
}
