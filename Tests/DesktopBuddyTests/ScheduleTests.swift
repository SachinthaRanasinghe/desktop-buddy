import Foundation
import Testing
@testable import Desktop_Buddy

private func at(_ text: String) -> Date { ISO8601DateFormatter().date(from: text + "Z")! }
private let finish = ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "All done."])

@MainActor
@Suite struct RoutineTimingTests {
    @Test func dailyRunsAtTheNextChosenDay() {
        var t = RoutineTiming(hour: 8, minute: 30)
        #expect(t.next(after: at("2026-12-23T07:00:00"), calendar: .testUTC) == at("2026-12-23T08:30:00"))
        #expect(t.next(after: at("2026-12-23T08:30:00"), calendar: .testUTC) == at("2026-12-24T08:30:00"))
        t.weekdays = Set(2...6)   // Friday → Monday
        #expect(t.next(after: at("2026-12-25T09:00:00"), calendar: .testUTC) == at("2026-12-28T08:30:00"))
        t.weekdays = [6]          // the same weekday, already past
        #expect(t.next(after: at("2026-12-25T09:00:00"), calendar: .testUTC) == at("2027-01-01T08:30:00"))
    }

    @Test func survivesDaylightSaving() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        // Clocks jump from 01:00 to 02:00 on 28 March 2027, so 01:30 does not exist that day.
        let t = RoutineTiming(hour: 1, minute: 30)
        let run = t.next(after: at("2027-03-27T12:00:00"), calendar: calendar)
        #expect(run > at("2027-03-28T00:00:00") && run < at("2027-03-28T03:00:00"))
        #expect(RoutineTiming(hour: 8).next(after: at("2027-03-27T12:00:00"), calendar: calendar) == at("2027-03-28T07:00:00"))
    }

    @Test func saysItInWords() {
        #expect(RoutineTiming(repeats: .interval, minutes: 180).text() == "every 3 hours")
        #expect(RoutineTiming(hour: 7, minute: 5, weekdays: Set(2...6)).text() == "on weekdays at 07:05")
    }
}

@MainActor
@Suite struct WatchingTests {
    @Test func agesAndSpacesAreNotChanges() {
        let old = PageDiff.lines(of: "Senior  Engineer\nPosted 3 hours ago\n\nPrice $20")
        #expect(PageDiff.compare(old, PageDiff.lines(of: "Senior Engineer\n Posted 1 day ago \nPrice $20")).isEmpty)
        let change = PageDiff.compare(old, PageDiff.lines(of: "Senior Engineer\nPosted 5h ago\nPrice $25"))
        #expect(change == WatchChange(added: ["Price $25"], removed: ["Price $20"]))
    }

    @Test func onlyChangesInBothReadingsCount() {
        let old = ["Jobs", "Ad: shoes"]
        let first = PageDiff.compare(old, ["Jobs", "Ad: hats", "New job"]), second = PageDiff.compare(old, ["Jobs", "Ad: cars", "New job"])
        let change = PageDiff.confirmed(first, second)
        #expect(change.added == ["New job"])
        #expect(change.removed == ["Ad: shoes"])
        #expect(PageDiff.apply(change, to: old) == ["Jobs", "New job"])
        #expect(PageDiff.matching(change, keywords: "swift, JOB").added == ["New job"])
        #expect(PageDiff.matching(change, keywords: "swift").isEmpty)
    }

    @Test func formChecksItsInput() throws {
        let box = try AgentSandbox(script: [])
        let s = Scheduler(engine: box.engine, fileURL: nil)
        #expect(throws: (any Error).self) { try s.save(Routine(kind: .task, request: "  ")) }
        #expect(throws: (any Error).self) { try s.save(Routine(kind: .page, target: "file:///etc/passwd")) }
        #expect(throws: (any Error).self) { try s.save(Routine(kind: .page, target: "https://me:pw@example.com")) }
        #expect(throws: (any Error).self) { try s.save(Routine(kind: .folder, target: "~/Library")) }
        #expect(throws: (any Error).self) { try s.save(Routine(kind: .folder, target: "/etc")) }
        #expect(throws: (any Error).self) { try s.save(Routine(kind: .task, request: "x", timing: RoutineTiming(weekdays: []))) }
        #expect(s.routines.isEmpty)
        try s.save(Routine(kind: .page, target: "example.com/jobs", timing: RoutineTiming(repeats: .interval, minutes: 15)))
        #expect(s.routines[0].target == "https://example.com/jobs" && s.routines[0].name == "example.com" && s.routines[0].timing.minutes == 60)
    }
}

@MainActor
@Suite(.serialized) struct SchedulerTests {
    private func make(_ box: AgentSandbox) -> Scheduler {
        let s = Scheduler(engine: box.engine, fileURL: box.support.appendingPathComponent("schedule.json"))
        s.calendar = .testUTC
        s.confirmDelay = 0
        box.engine.onEvent = { [weak s] event in
            switch event { case .finished(let t), .stopped(let t): s?.taskEnded(t); default: break }
        }
        return s
    }
    private func settle(_ s: Scheduler) async {
        await s.waitUntilIdle(); await s.engine.waitUntilIdle(); await s.waitUntilIdle()
    }

    @Test func dueTaskRunsOnceEvenAfterSeveralMissedDays() async throws {
        let box = try AgentSandbox(script: [finish])
        let s = make(box)
        try s.save(Routine(name: "Morning", kind: .task, request: "Check the jobs", timing: RoutineTiming(hour: 8)), now: at("2026-12-20T09:00:00"))
        s.tick(now: at("2026-12-20T12:00:00"))
        #expect(box.engine.tasks.isEmpty)
        s.tick(now: at("2026-12-23T10:00:00"))   // the Mac slept for three days
        s.tick(now: at("2026-12-23T10:00:20"))
        await settle(s)
        #expect(box.engine.tasks.count == 1)
        #expect(box.engine.tasks[0].routineID == s.routines[0].id)
        #expect(box.provider.requests.first?.messages.first?.text?.contains("runs by itself (“Morning”") == true)
        #expect(s.routines[0].nextRun == at("2026-12-24T08:00:00"))
        #expect(s.routines[0].events.map(\.kind) == [.started, .finished])
        #expect(s.routines[0].unread)
        // Saved, and loaded again after a restart.
        let again = Scheduler(engine: box.engine, fileURL: box.support.appendingPathComponent("schedule.json"))
        #expect(again.routines.count == 1 && again.routines[0].lastTaskID == box.engine.tasks[0].id)
    }

    @Test func skipsWhileTheLastRunWaitsForTheUser() async throws {
        let box = try AgentSandbox(script: [ScriptedProvider.call("create_folder", ["path": "~/Desktop/New"]), finish], autoAnswer: false)
        let s = make(box)
        var news: [RoutineEvent.Kind] = []
        s.onNews = { news.append($1.kind) }
        try s.save(Routine(kind: .task, request: "Make a folder"))
        let id = s.routines[0].id
        s.run(id)
        // No permission is given for being scheduled: it asks like any task.
        #expect(await waitFor { !box.engine.gate.pending.isEmpty })
        s.run(id)
        #expect(box.engine.tasks.count == 1)
        #expect(news == [.skipped])
        #expect(!box.exists("Desktop/New"))
        box.engine.gate.answer(box.engine.gate.pending[0].id, with: .deny)
        await settle(s)
    }

    @Test func aRunThatCouldNotStartIsContinuedNextTime() async throws {
        let box = try AgentSandbox(script: [finish])
        let s = make(box)
        let provider = box.provider
        box.engine.makeProvider = { throw AIError.notConfigured("add a key") }
        try s.save(Routine(kind: .task, request: "Do it"))
        s.run(s.routines[0].id); await settle(s)
        #expect(box.engine.tasks[0].status == .paused)
        box.engine.makeProvider = { provider }
        s.run(s.routines[0].id); await settle(s)
        #expect(box.engine.tasks.count == 1 && box.engine.tasks[0].status == .completed)
    }

    @Test func theClockStartsDueWork() async throws {
        let box = try AgentSandbox(script: [finish])
        let s = make(box)
        try s.save(Routine(kind: .task, request: "Do it"), now: .now.addingTimeInterval(-3 * 86_400))
        s.start(every: 0.05)
        #expect(await waitFor { box.engine.tasks.first?.status == .completed })
        s.stop()
        #expect(box.engine.tasks.count == 1)
    }

    @Test func pausedOrOffNeverRuns() async throws {
        let box = try AgentSandbox(script: [])
        let s = make(box)
        try s.save(Routine(kind: .task, request: "Do it"), now: at("2026-12-20T09:00:00"))
        s.setPaused(true)
        s.tick(now: at("2026-12-22T09:00:00"))
        s.setPaused(false)
        s.setEnabled(s.routines[0].id, false)
        s.tick(now: at("2026-12-23T09:00:00"))
        #expect(box.engine.tasks.isEmpty)
    }

    @Test func folderWatchReportsAndDoesNotTriggerItself() async throws {
        let box = try AgentSandbox(script: [
            { r in
                #expect(r.messages.first?.text?.contains("What changed is in ~/Documents/Bimo/Reports/") == true)
                return try ScriptedProvider.call("move_items", ["items": [["from": "~/Inbox/b.pdf", "to": "~/Inbox/PDF/"]]])(r)
            }, finish])
        let s = make(box)
        try box.file("Inbox/a.txt"); try box.file("Inbox/.hidden"); try box.file("Inbox/x.crdownload")
        try s.save(Routine(kind: .folder, request: "Sort the new files", target: "~/Inbox"))
        let id = s.routines[0].id
        s.tick(); await settle(s)
        #expect(s.routines[0].baseline?.files.keys.sorted() == ["a.txt"])
        #expect(s.routines[0].events.isEmpty)

        try box.file("Inbox/b.pdf"); try box.file("Inbox/a.txt", "longer now")
        s.run(id); await settle(s)
        let event = try #require(s.routines[0].events.first)
        #expect(event.kind == .changed && event.text.hasPrefix("1 new, 1 changed: b.pdf"))
        let report = try String(contentsOfFile: try #require(event.reportPath), encoding: .utf8)
        #expect(report.contains("- b.pdf") && report.contains("- a.txt"))
        #expect(box.exists("Inbox/PDF/b.pdf"))

        // The follow-up task's own move is not news; a file from someone else is.
        s.run(id); await settle(s)
        #expect(box.engine.tasks.count == 1)
        #expect(s.routines[0].events.filter { $0.kind == .changed }.count == 1)
    }

    @Test func aMissingFolderIsAProblemNotADeletion() async throws {
        let box = try AgentSandbox(script: [])
        let s = make(box)
        try box.file("Inbox/a.txt")
        try s.save(Routine(kind: .folder, target: "~/Inbox"))
        let id = s.routines[0].id
        s.run(id); await settle(s)
        var news = 0
        s.onNews = { _, _ in news += 1 }
        try FileManager.default.removeItem(at: box.home.appendingPathComponent("Inbox"))
        for _ in 0..<5 { s.run(id); await settle(s) }
        #expect(s.routines[0].events.allSatisfy { $0.kind == .problem } && s.routines[0].events.count == 2)
        #expect(news == 1)
        #expect(s.routines[0].baseline?.files.count == 1)
        try box.file("Inbox/a.txt"); try box.file("Inbox/b.txt")
        s.run(id); await settle(s)
        #expect(s.routines[0].events.last?.kind == .changed && s.routines[0].failuresInRow == 0)
    }

    @Test func watchingDocumentsLeavesOutBimosOwnFolder() async throws {
        let box = try AgentSandbox(script: [])
        let s = make(box)
        try box.file("Documents/a.txt"); try box.file("Documents/Bimo/Reports/r.md")
        try s.save(Routine(kind: .folder, target: "~/Documents"))
        s.run(s.routines[0].id); await settle(s)
        #expect(s.routines[0].baseline?.files.keys.sorted() == ["a.txt"])
    }

    @Test func summaryListsWhatHappenedSinceTheLastOne() async throws {
        let box = try AgentSandbox(script: [finish])
        let s = make(box)
        _ = try await box.run("Tidy the desktop")
        try s.save(Routine(name: "Daily", kind: .summary))
        let id = s.routines[0].id
        s.run(id)
        let first = try #require(s.routines[0].events.last)
        #expect(first.text == "1 task done")
        let text = try String(contentsOfFile: try #require(first.reportPath), encoding: .utf8)
        #expect(text.contains("**Tidy the desktop**: Completed") && text.contains("All done."))
        #expect(box.provider.requests.count == 1)   // no AI for the summary itself
        s.run(id, now: .now.addingTimeInterval(5))
        #expect(try String(contentsOfFile: try #require(s.routines[0].events.last?.reportPath), encoding: .utf8).contains("Nothing happened"))
    }

    @Test func anUnreadableScheduleIsSetAside() throws {
        let box = try AgentSandbox(script: [])
        try FileManager.default.createDirectory(at: box.support, withIntermediateDirectories: true)
        let file = box.support.appendingPathComponent("schedule.json")
        try Data("{broken".utf8).write(to: file)
        let s = Scheduler(engine: box.engine, fileURL: file)
        #expect(s.routines.isEmpty)
        #expect(FileManager.default.fileExists(atPath: box.support.appendingPathComponent("schedule.unreadable.json").path))
    }

    /// Real Chrome (headless) against a local page that changes between looks.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/Applications/Google Chrome.app"))) func pageWatchInRealChrome() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bimo-page-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func page(_ lines: String) throws {
            // A line that differs on every load, like an advertisement, and one added late by a script.
            let html = "<body>\(lines)<p id=ad></p><script>ad.textContent='Ad '+Math.random();setTimeout(()=>document.body.append('Late text'),300)</script></body>"
            try Data(html.utf8).write(to: folder.appendingPathComponent("index.html"))
        }
        try page("<p>iOS Engineer</p><p>Posted 2 days ago</p>")
        let real = try #require(realpath(folder.path, nil)); defer { free(real) }
        let server = try PreviewServer(root: String(cString: real))
        try await server.start()
        defer { server.stop() }

        let browser = BrowserService(launcher: ChromeLauncher(profileFolder: folder.appendingPathComponent("profile"), mode: .headless))
        let box = try AgentSandbox(script: [], browser: browser)
        let s = make(box)
        try s.save(Routine(kind: .page, target: "http://127.0.0.1:\(server.port)/", keywords: "engineer"))
        let id = s.routines[0].id
        s.run(id); await settle(s)
        #expect(s.routines[0].baseline?.lines.contains("iOS Engineer") == true, "\(s.routines[0].events)")
        #expect(await browser.launcher.runningEndpoint() == nil)   // Chrome was only opened for the look

        try page("<p>iOS Engineer</p><p>Posted 3 days ago</p><p>Swift Engineer</p><p>Cookie notice</p>")
        s.run(id); await settle(s)
        let event = try #require(s.routines[0].events.last)
        #expect(event.kind == .changed && event.text == "1 new: Swift Engineer")

        s.run(id); await settle(s)
        #expect(s.routines[0].events.count == 1, "\(s.routines[0].events)")

        try FileManager.default.removeItem(at: folder.appendingPathComponent("index.html"))
        s.run(id); await settle(s)
        #expect(s.routines[0].events.last?.text.contains("HTTP 404") == true, "\(s.routines[0].events)")
        #expect(s.routines[0].baseline?.lines.contains("Swift Engineer") == true)
        await browser.quitBrowser()
    }
}
