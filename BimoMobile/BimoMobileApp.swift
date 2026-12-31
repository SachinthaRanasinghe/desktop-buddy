import SwiftUI

@main
struct BimoMobileApp: App {
    @State private var client = BimoClient(
        deviceName: PhoneInfo.name, pairing: PhoneKeychain.read(), savePairing: { PhoneKeychain.save($0) },
        cacheURL: URL.applicationSupportDirectory.appendingPathComponent("bimo.json"),
        filesFolder: URL.cachesDirectory.appendingPathComponent("Mac files", isDirectory: true))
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
            #if DEBUG
            if Examples.isChecking { print("BIMO app is now \(new)") }
            #endif
            switch new {
            case .active: client.start()
            case .background:
                client.stop()
                finishDownloads()
            default: break
            }
        }
    }

    /// iOS gives a little time after leaving the app; enough for most files. Bigger ones go on later where they stopped.
    private func finishDownloads() {
        let files = client.files
        guard files.isBusy else { return }
        var id = UIBackgroundTaskIdentifier.invalid
        func done() {
            files.onIdle = {}
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
        id = UIApplication.shared.beginBackgroundTask { files.pauseAll(); if id != .invalid { done() } }
        files.onIdle = { if id != .invalid { done() } }
    }

    private var root: some View {
        RootView(client: client)
        #if DEBUG
            .task { await Examples.fetchIfRequested(client) }
        #endif
    }
}

struct RootView: View {
    @Bindable var client: BimoClient

    var body: some View {
        Group {
            // Also while the first connection is being made, so the pairing screen can show its progress.
            if client.isUsable { MainView(client: client) } else { PairView(client: client) }
        }
        .animation(.default, value: client.isUsable)
        .alert("Bimo", isPresented: Binding(get: { client.problem != nil }, set: { if !$0 { client.problem = nil } })) {
            Button("OK") {}
        } message: { Text(client.problem ?? "") }
    }
}

struct MainView: View {
    let client: BimoClient
    var body: some View {
        TabView {
            Tab("Tasks", systemImage: "checklist") { HomeView(client: client) }.badge(client.prompts.count)
            Tab("Files", systemImage: "folder") { FilesView(client: client) }
        }
        // A locked iPhone would stop the download.
        .onChange(of: client.files.isLoading) { _, loading in UIApplication.shared.isIdleTimerDisabled = loading }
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
