#if DEBUG
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Development aid: `BIMO_EXAMPLE=home|empty|task|result|pair|offline|places` shows one screen with sample content,
/// and `BIMO_SHOT=/file.png` saves a picture of it and quits.
enum Examples {
    static var requested: AnyView? {
        let env = ProcessInfo.processInfo.environment
        guard let name = env["BIMO_EXAMPLE"] else { return nil }
        return AnyView(view(name).preferredColorScheme(env["BIMO_LIGHT"] == nil ? .dark : .light).task {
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

    static var isChecking: Bool { ["BIMO_FETCH", "BIMO_SPEECH"].contains { ProcessInfo.processInfo.environment[$0] != nil } }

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
        case "working": NavigationStack { TaskView(id: running, client: client(.connected)) }
        case "picture": NavigationStack { TaskView(id: photo, client: client(.connected)) }
        case "reply": NavigationStack { TaskView(id: finished, client: client(.connected)) }
        case "alerts": AlertsView(client: client(.connected))
        case "push": NavigationStack { TaskView(id: working, client: client(.connected)) }
        case "lines": ScrollView { CodeChangesText(changes: changes).padding() }
        case "partly": NavigationStack { TaskView(id: partly, client: client(.connected)) }
        case "paused": NavigationStack { TaskView(id: paused, client: client(.connected)) }
        case "offline": HomeView(client: client(.offline("Can't reach MacBook Air. It may be asleep, offline, or Bimo may not be running.")))
        case "places": NavigationStack { FolderContents(folder: places, isStart: true, client: client(.connected)) }
        case "files": NavigationStack { FolderContents(folder: folder, client: client(.connected)) }
        case "mac": MacView(client: client(.connected))
        default: MainView(client: client(.connected))
        }
    }

    private static var example: String { ProcessInfo.processInfo.environment["BIMO_EXAMPLE"] ?? "" }
    private static let folder = RemoteFolder(name: "Downloads", place: "~/Downloads", items: [("Invoices", 0), ("IMG_1611.heic", 2_400_000), ("Contract.pdf", 380_000), ("Holiday video.mov", 1_250_000_000), ("Budget 2027.xlsx", 48_000), ("notes.txt", 900), ("site.zip", 8_000_000)].enumerated().map {
        RemoteFile(path: "/x/\($1.0)", name: $1.0, isFolder: $1.1 == 0, size: $1.1, modified: .now.addingTimeInterval(-Double($0) * 90_000)) })
    private static let places = RemoteFolder(name: "Files", place: "~", items: ["Made by Bimo", "Downloads", "Desktop", "Documents", "Pictures", "Movies", "Music"].map {
        RemoteFile(path: "/x/\($0)", name: $0, isFolder: true, size: 0, modified: .distantPast) })
    private static let answered = UUID()
    private static let reply = RemoteTask(id: answered, title: "Now add the total and sort them by date", status: .completed, line: "I added a total of $4,310.50 and sorted the invoices by date.",
                                          createdAt: .now.addingTimeInterval(-900), updatedAt: .now.addingTimeInterval(-880), scheduled: false, follows: finished)
    private static let working = UUID(), finished = UUID(), running = UUID(), photo = UUID(), partly = UUID(), paused = UUID()

    private static var made: BimoClient?
    /// Made once: a new one for every redraw would never settle.
    private static let changes = CodeChanges(files: [.init(path: "index.html", added: 5, removed: 1), .init(path: "clock.png", isNew: true), .init(path: "styles.css", added: 1, removed: 0)], diff: #"""
diff --git a/index.html b/index.html
index 1..2 100644
--- a/index.html
+++ b/index.html
@@ -12,6 +12,14 @@
       <h2>Projects</h2>
       <ul class="project-list">
-        <li><h3>Tip Calculator</h3></li>
+        <li class="card"><h3>Tip Calculator</h3></li>
+        <li class="card">
+          <h3>Weather Clock</h3>
+          <p>Shows the weather on a clock face.</p>
+        </li>
       </ul>
diff --git a/clock.png b/clock.png
new file mode 100644
index 0..3
Binary files /dev/null and b/clock.png differ
diff --git a/styles.css b/styles.css
index 4..5 100644
--- a/styles.css
+++ b/styles.css
@@ -1 +1,2 @@
 body { font-family: system-ui; }
+.card { padding: 1rem; border-radius: 12px; }
"""#)

    private static func client(_ status: BimoClient.Status) -> BimoClient {
        if let made { return made }
        let client = makeClient(status)
        made = client
        return client
    }

    private static func makeClient(_ status: BimoClient.Status) -> BimoClient {
        let client = BimoClient(deviceName: "", pairing: RemotePairing(device: UUID(), key: Data(), mac: "MacBook Air", hosts: ["Mac.local"], port: 1), savePairing: { _ in true }, cacheURL: nil)
        func task(_ id: UUID, _ title: String, _ status: TaskStatus, _ line: String, _ ago: Double) -> RemoteTask {
            RemoteTask(id: id, title: title, status: status, line: line, createdAt: .now.addingTimeInterval(-ago), updatedAt: .now.addingTimeInterval(-ago / 2), scheduled: false)
        }
        let prompt = RemotePrompt(id: UUID(), task: working, taskTitle: "Clean up my desktop and organize my files", items: [
            .init(symbol: "square.and.pencil", action: "Move 14 item(s) into ~/Desktop/Screenshots, ~/Desktop/Documents", kind: "Create, edit and move files", place: "~/Desktop", why: "Bimo needs to create or change files here to do the task.")], risky: false)
        let push = RemotePrompt(id: UUID(), task: working, taskTitle: "Update my portfolio and push it to GitHub", items: [
            .init(symbol: "arrow.up.circle", action: "Commit and push 3 changed files to sam-example/portfolio on GitHub, branch main. Message: “Add Weather Clock”", kind: "Commit and push code", place: "~/projects/portfolio", why: "Exactly these changes are committed. When they are pushed, everyone who can see the repository on GitHub can see them, and a website connected to it may update.", changes: changes)], risky: true)
        client.showExample(RemoteState(full: true, prompts: status == .connected && example != "empty" ? [example == "push" ? push : prompt] : [], tasks: example == "empty" ? [] : [
            task(working, "Clean up my desktop and organize my files", .waitingForPermission, "Needs your OK", 60),
            task(finished, "Find the PDF invoices in Downloads", .completed, "Found **6 PDF invoices**, moved them into a new Invoices folder and listed them in Invoices.xlsx.", 5_000),
            task(partly, "Find software engineering jobs in Dubai", .partial, "Found 12 jobs. Two pages could not be opened.", 90_000),
        ] + (example == "home" ? [] : [
            task(running, "Research electric bikes", .running, "Open https://example.com/reviews/best-electric-bikes…", 70),
            task(photo, "Find the QR code", .completed, "Here is the QR code from your Downloads folder.", 400),
            task(paused, "Sort my photos by year", .paused, "Paused by you.", 900),
        ]) + (["home", "reply"].contains(example) ? [reply] : []), removed: []), details: [
            RemoteDetail(id: answered, request: "Now add the total and sort them by date", understanding: nil, plan: [], steps: [.init(id: UUID(), text: "Create XLSX “Invoices with total”", state: .done)], stepCount: 1,
                result: "I added a **total of $4,310.50** and sorted the invoices by date.", warnings: [], nextSteps: [], outputs: [.init(id: UUID(), name: "Invoices with total.xlsx", place: "~/Documents/Bimo/Tasks/Invoices", symbol: "tablecells", verified: true, path: "/x/Invoices2.xlsx", isFolder: false, size: 49_100)], duration: "18s"),
            RemoteDetail(id: working, request: "Clean up my desktop and organize my files.", understanding: nil, plan: [
                .init(id: UUID(), text: "Look at what is on the Desktop", state: .done), .init(id: UUID(), text: "Move files into folders", state: .active), .init(id: UUID(), text: "Check and report", state: .waiting)],
                steps: [.init(id: UUID(), text: "List ~/Desktop", note: "14 items", state: .done)], stepCount: 1, result: nil, warnings: [], nextSteps: [], outputs: [], duration: nil),
            RemoteDetail(id: running, request: "Research the best electric bikes under $1,500 and make a PDF comparing them.", understanding: nil, plan: [
                .init(id: UUID(), text: "Find good reviews", state: .done), .init(id: UUID(), text: "Read them and compare the bikes", state: .active), .init(id: UUID(), text: "Create the PDF", state: .waiting), .init(id: UUID(), text: "Check it", state: .waiting)],
                steps: [.init(id: UUID(), text: "Search the web for “best electric bikes 2027”", state: .done), .init(id: UUID(), text: "Open https://example.com", state: .active)], stepCount: 2, result: nil, warnings: [], nextSteps: [], outputs: [], duration: nil),
            RemoteDetail(id: photo, request: "Find the qr code on my downloads folder and give it to me", understanding: nil, plan: [], steps: [.init(id: UUID(), text: "Search ~/Downloads", state: .done), .init(id: UUID(), text: "Check 2 item(s)", state: .done)], stepCount: 2,
                result: "Here is the QR code from your Downloads folder.", warnings: [], nextSteps: [], outputs: [.init(id: UUID(), name: "IMG_1611.heic", place: "~/Downloads", symbol: "doc", verified: true, path: "/x/qr.png", isFolder: false, size: 159_061)], duration: "9s"),
            RemoteDetail(id: partly, request: "Find software engineering jobs in Dubai and save them in a Word document", understanding: nil, plan: [], steps: [
                .init(id: UUID(), text: "Search the web for “software engineer jobs Dubai”", state: .done), .init(id: UUID(), text: "Open https://example.com/jobs", note: "The page did not load.", state: .failed), .init(id: UUID(), text: "Create DOCX “Jobs in Dubai”", note: "Opened and read back", state: .done)], stepCount: 3,
                result: "I found **12 jobs** and saved them in Jobs in Dubai.docx, with links.", warnings: ["Two pages could not be opened, so some jobs may be missing."], nextSteps: ["Ask me again tomorrow to check the two missing pages."], outputs: [
                    .init(id: UUID(), name: "Jobs in Dubai.docx", place: "~/Desktop", symbol: "doc.text", verified: true, path: "/x/Jobs.docx", isFolder: false, size: 38_400),
                    .init(id: UUID(), name: "Report.md", place: "~/Documents/Bimo", symbol: "doc.richtext", verified: true, path: "/x/Report.md", isFolder: false, size: 2_000)], duration: "1m 12s"),
            RemoteDetail(id: paused, request: "Sort my photos by year", understanding: nil, plan: [], steps: [.init(id: UUID(), text: "List ~/Pictures", state: .done)], stepCount: 1, result: nil, warnings: [], nextSteps: [], outputs: [], duration: nil),
            RemoteDetail(id: finished, request: "Find the PDF invoices in Downloads, put them in an Invoices folder and list them in a spreadsheet.", understanding: nil, plan: [], steps: [
                .init(id: UUID(), text: "Search ~/Downloads for .pdf files", state: .done), .init(id: UUID(), text: "Move 6 items", note: "6/6 moves confirmed on disk", state: .done)], stepCount: 2,
                result: "Found **6 PDF invoices** in Downloads, moved them into a new Invoices folder and listed them with their dates in Invoices.xlsx. Two other PDFs were not invoices and were left in place.",
                warnings: [], nextSteps: [], outputs: [.init(id: UUID(), name: "Invoices.xlsx", place: "~/Documents/Bimo/Tasks/Invoices", symbol: "tablecells", verified: true, path: "/x/Invoices.xlsx", isFolder: false, size: 48_200)], duration: "42s"),
        ], status: status, alertTopic: "bimo-example-channel", mac: RemoteMac(staysAwake: example == "mac", isPluggedIn: example == "mac", battery: 64, opensAtLogin: true))
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data("https://example.com/just-a-sample".utf8)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("sample.png")
        if let code = filter.outputImage?.transformed(by: .init(scaleX: 20, y: 20)), let picture = CIContext().createCGImage(code, from: code.extent) {
            try? UIImage(cgImage: picture).pngData()?.write(to: file)
            client.files.showExample("/x/qr.png", file)
        }
        return client
    }
}
#endif
