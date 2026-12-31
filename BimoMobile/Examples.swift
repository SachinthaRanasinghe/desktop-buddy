#if DEBUG
import SwiftUI

/// Development aid: `BIMO_EXAMPLE=home|task|result|pair|offline` shows one screen with sample content,
/// and `BIMO_SHOT=/file.png` saves a picture of it and quits.
enum Examples {
    static var requested: AnyView? {
        let env = ProcessInfo.processInfo.environment
        guard let name = env["BIMO_EXAMPLE"] else { return nil }
        return AnyView(view(name).task {
            guard let file = env["BIMO_SHOT"] else { return }
            // The size of an iPhone 11 Pro Max, when run on the Mac.
            for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
                scene.sizeRestrictions?.minimumSize = CGSize(width: 414, height: 896)
                scene.sizeRestrictions?.maximumSize = CGSize(width: 414, height: 896)
            }
            try? await Task.sleep(for: .seconds(2))
            guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow ?? ($0 as? UIWindowScene)?.windows.first }).first else { exit(1) }
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
            try? image.pngData()?.write(to: URL(fileURLWithPath: file))
            exit(0)
        })
    }

    static var isChecking: Bool { ProcessInfo.processInfo.environment["BIMO_FETCH"] != nil }

    /// `BIMO_FETCH=/path` fetches a file from the paired Mac several times and prints how it went, to check a real network.
    static func fetchIfRequested(_ client: BimoClient) async {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["BIMO_FETCH"] else { return }
        for _ in 0..<100 where client.status != .connected { try? await Task.sleep(for: .milliseconds(100)) }
        print("BIMO", client.status, "through", (client.host ?? "-").hasPrefix("100.") ? "Tailscale" : "local network")
        for round in 1...(Int(env["BIMO_ROUNDS"] ?? "") ?? 6) {
            if client.status != .connected { print("BIMO main connection: \(client.status)") }
            for _ in 0..<150 where client.status != .connected { try? await Task.sleep(for: .milliseconds(100)) }
            let keep = env["BIMO_KEEP"] != nil   // go on with what an earlier run left
            if !keep { client.files.removeAll() }
            let start = Date.now
            var first: Double?, last = 0.0
            client.fetch(path)
            while case .loading(let done)? = client.files.states[path] { if done > 0, first == nil { first = done }; last = done; try? await Task.sleep(for: .milliseconds(10)) }
            let time = Date.now.timeIntervalSince(start)
            switch client.files.states[path] {
            case .ready(let url)?:
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                print("BIMO round \(round): ok, \(size) bytes in \(String(format: "%.2f", time)) s, \(String(format: "%.1f", Double(size) / time / 1_000_000)) MB/s")
            case .failed(let why)?: print("BIMO round \(round): FAILED after \(String(format: "%.2f", time)) s at \(Int(last * 100))%: \(why)")
            default: print("BIMO round \(round): nothing")
            }
            if keep { print("BIMO first progress seen: \(Int((first ?? 0) * 100))%") }
        }
        print("BIMO done")
        exit(0)
    }

    @ViewBuilder private static func view(_ name: String) -> some View {
        switch name {
        case "pair": PairView(client: BimoClient(deviceName: "", pairing: nil, savePairing: { _ in true }, cacheURL: nil))
        case "task": NavigationStack { TaskView(id: working, client: client(.connected)) }
        case "result": NavigationStack { TaskView(id: finished, client: client(.connected)) }
        case "offline": HomeView(client: client(.offline("Can't reach MacBook Air. It may be asleep, offline, or Bimo may not be running.")))
        case "files": NavigationStack { FolderContents(folder: folder, client: client(.connected)) }
        case "mac": MacView(client: client(.connected))
        default: MainView(client: client(.connected))
        }
    }

    private static let folder = RemoteFolder(name: "Downloads", place: "~/Downloads", items: [("Invoices", 0), ("IMG_1611.heic", 2_400_000), ("Contract.pdf", 380_000), ("Holiday video.mov", 1_250_000_000), ("Budget 2027.xlsx", 48_000), ("notes.txt", 900), ("site.zip", 8_000_000)].enumerated().map {
        RemoteFile(path: "/x/\($1.0)", name: $1.0, isFolder: $1.1 == 0, size: $1.1, modified: .now.addingTimeInterval(-Double($0) * 90_000)) })
    private static let working = UUID(), finished = UUID()

    private static func client(_ status: BimoClient.Status) -> BimoClient {
        let client = BimoClient(deviceName: "", pairing: RemotePairing(device: UUID(), key: Data(), mac: "MacBook Air", hosts: ["Mac.local"], port: 1), savePairing: { _ in true }, cacheURL: nil)
        func task(_ id: UUID, _ title: String, _ status: TaskStatus, _ line: String, _ ago: Double) -> RemoteTask {
            RemoteTask(id: id, title: title, status: status, line: line, createdAt: .now.addingTimeInterval(-ago), updatedAt: .now.addingTimeInterval(-ago / 2), scheduled: false)
        }
        let prompt = RemotePrompt(id: UUID(), task: working, taskTitle: "Clean up my desktop and organize my files", items: [
            .init(symbol: "square.and.pencil", action: "Move 14 item(s) into ~/Desktop/Screenshots, ~/Desktop/Documents", kind: "Create, edit and move files", place: "~/Desktop", why: "Bimo needs to create or change files here to do the task.")], risky: false)
        client.showExample(RemoteState(full: true, prompts: status == .connected ? [prompt] : [], tasks: [
            task(working, "Clean up my desktop and organize my files", .waitingForPermission, "Needs your OK", 60),
            task(finished, "Find the PDF invoices in Downloads", .completed, "Found **6 PDF invoices**, moved them into a new Invoices folder and listed them in Invoices.xlsx.", 5_000),
            task(UUID(), "Find software engineering jobs in Dubai", .partial, "Found 12 jobs. Two pages could not be opened.", 90_000),
        ], removed: []), details: [
            RemoteDetail(id: working, request: "Clean up my desktop and organize my files.", understanding: nil, plan: [
                .init(id: UUID(), text: "Look at what is on the Desktop", state: .done), .init(id: UUID(), text: "Move files into folders", state: .active), .init(id: UUID(), text: "Check and report", state: .waiting)],
                steps: [.init(id: UUID(), text: "List ~/Desktop", note: "14 items", state: .done)], stepCount: 1, result: nil, warnings: [], nextSteps: [], outputs: [], duration: nil),
            RemoteDetail(id: finished, request: "Find the PDF invoices in Downloads, put them in an Invoices folder and list them in a spreadsheet.", understanding: nil, plan: [], steps: [
                .init(id: UUID(), text: "Search ~/Downloads for .pdf files", state: .done), .init(id: UUID(), text: "Move 6 items", note: "6/6 moves confirmed on disk", state: .done)], stepCount: 2,
                result: "Found **6 PDF invoices** in Downloads, moved them into a new Invoices folder and listed them with their dates in Invoices.xlsx. Two other PDFs were not invoices and were left in place.",
                warnings: [], nextSteps: [], outputs: [.init(id: UUID(), name: "Invoices.xlsx", place: "~/Documents/Bimo/Tasks/Invoices", symbol: "tablecells", verified: true, path: "/x/Invoices.xlsx", isFolder: false, size: 48_200)], duration: "42s"),
        ], status: status)
        return client
    }
}
#endif
