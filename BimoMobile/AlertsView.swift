import SwiftUI

/// Sets up alerts for when the app is closed, through the free app ntfy.
struct AlertsView: View {
    let client: BimoClient
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var copied = false
    @State private var testing = false
    @State private var sent = false

    private var isConnected: Bool { client.status == .connected }

    var body: some View {
        NavigationStack {
            List {
                Group {
                    Section {
                        Toggle("Alerts", isOn: Binding(get: { client.alertTopic != nil }, set: { sent = false; copied = false; client.setAlerts($0) })).disabled(!isConnected)
                    } footer: { Text("Get a message when a task is finished or Bimo needs your OK, also when this app is closed.") }
                    if let topic = client.alertTopic {
                        Section("Set up once") {
                            step(1, "Install the free app ntfy") { Button("App Store") { openURL(URL(string: "https://apps.apple.com/app/ntfy/id1625396347")!) } }
                            step(2, "Copy your private channel") {
                                Button(copied ? "Copied" : "Copy") {
                                    UIPasteboard.general.setItems([["public.utf8-plain-text": topic]], options: [.expirationDate: Date.now.addingTimeInterval(600), .localOnly: true])
                                    copied = true
                                }
                            }
                            step(3, "In ntfy, tap +, paste it as the topic name and tap Subscribe. Allow notifications.") { EmptyView() }
                            step(4, sent ? "Sent. It should arrive in a few seconds." : "Try it") {
                                if testing { ProgressView() } else {
                                    Button("Send a Test") {
                                        testing = true
                                        Task { sent = await client.testAlert(); testing = false }
                                    }
                                    .disabled(!isConnected)
                                }
                            }
                        }
                        Section { } footer: {
                            Text("Alerts pass ntfy's server, so they never say what a task is about. Keep the channel name to yourself: anyone who knows it can read them. Turning alerts off and on makes a new one.")
                        }
                    }
                }
                .listRowBackground(Look.card)
            }
            .onBackdrop()
            .navigationTitle("Alerts").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .alert("Alerts", isPresented: Binding(get: { client.problem != nil }, set: { if !$0 { client.problem = nil } })) { Button("OK") {} } message: { Text(client.problem ?? "") }
        }
    }

    private func step(_ number: Int, _ text: String, @ViewBuilder _ action: () -> some View) -> some View {
        HStack(spacing: 12) {
            Text("\(number)").font(.subheadline.weight(.semibold)).foregroundStyle(Look.tint).frame(width: 28, height: 28).background(Look.tint.opacity(0.13), in: Circle())
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            action().buttonStyle(SoftButtonStyle(wide: false))
        }
    }
}
