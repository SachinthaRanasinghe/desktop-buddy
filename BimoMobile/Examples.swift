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

    @ViewBuilder private static func view(_ name: String) -> some View {
        switch name {
        case "pair": PairView(client: BimoClient(deviceName: "", pairing: nil, savePairing: { _ in true }, cacheURL: nil))
        case "task": NavigationStack { TaskView(id: working, client: client(.connected)) }
        case "result": NavigationStack { TaskView(id: finished, client: client(.connected)) }
        case "offline": HomeView(client: client(.offline("Can't reach MacBook Air. It may be asleep, offline, or Bimo may not be running.")))
        case "mac": MacView(client: client(.connected))
        default: HomeView(client: client(.connected))
        }
    }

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
                warnings: [], nextSteps: [], outputs: [.init(id: UUID(), name: "Invoices.xlsx", place: "~/Documents/Bimo/Tasks/Invoices", symbol: "tablecells", verified: true)], duration: "42s"),
        ], status: status)
        return client
    }
}
#endif
