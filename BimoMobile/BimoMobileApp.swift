import SwiftUI

@main
struct BimoMobileApp: App {
    @State private var client = BimoClient(
        deviceName: PhoneInfo.name, pairing: PhoneKeychain.read(), savePairing: { PhoneKeychain.save($0) },
        cacheURL: URL.applicationSupportDirectory.appendingPathComponent("bimo.json"))
    @Environment(\.scenePhase) private var phase

    init() {
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
    }

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if let example = Examples.requested { example } else { root }
                #else
                root
                #endif
            }
            .tint(Look.blue)
        }
        .onChange(of: phase) { _, new in
            switch new {
            case .active: client.start()
            case .background: client.stop()
            default: break
            }
        }
    }

    private var root: some View { RootView(client: client) }
}

struct RootView: View {
    @Bindable var client: BimoClient

    var body: some View {
        Group {
            // Also while the first connection is being made, so the pairing screen can show its progress.
            if client.isUsable { HomeView(client: client) } else { PairView(client: client) }
        }
        .animation(.default, value: client.isUsable)
        .alert("Bimo", isPresented: Binding(get: { client.problem != nil }, set: { if !$0 { client.problem = nil } })) {
            Button("OK") {}
        } message: { Text(client.problem ?? "") }
    }
}

enum PhoneInfo {
    /// iOS gives apps only "iPhone" as the name; the model tells two of them apart.
    static var name: String {
        var info = utsname()
        uname(&info)
        let model = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return "\(UIDevice.current.name) (\(model))"
    }
}
