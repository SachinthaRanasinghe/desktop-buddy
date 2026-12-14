import Foundation
import Testing
@testable import Desktop_Buddy

@Suite struct DailyTaskListTests {
    let cal = Calendar.testUTC
    func day(_ d: Int, hour: Int = 10) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 3, day: d, hour: hour))!
    }

    @Test func showsOpenTasksAndTodaysCompletions() {
        let oldOpen = BuddyTask(title: "old open", createdAt: day(1))
        let newOpen = BuddyTask(title: "new open", createdAt: day(10, hour: 8))
        let doneToday = BuddyTask(title: "done today", createdAt: day(9), completedAt: day(10, hour: 9))
        let doneYesterday = BuddyTask(title: "done yesterday", createdAt: day(8), completedAt: day(9))
        let list = DailyTaskList.tasks(from: [doneToday, newOpen, doneYesterday, oldOpen], now: day(10), calendar: cal)
        #expect(list.map(\.title) == ["old open", "new open", "done today"])
    }
}

@Suite struct DataStoreTests {
    @Test func addToggleDelete() throws {
        let store = DataStore(fileURL: nil)
        #expect(store.addTask(title: "   ") == nil)
        let task = try #require(store.addTask(title: "  Write report "))
        #expect(task.title == "Write report")
        #expect(store.toggleTask(id: task.id))          // became complete
        #expect(!store.toggleTask(id: task.id))         // reopened
        #expect(store.data.tasks.first?.completedAt == nil)
        store.deleteTask(id: task.id)
        #expect(store.data.tasks.isEmpty)
    }

    @Test func persistsAcrossInstances() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("data.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let store = DataStore(fileURL: url)
        store.addTask(title: "Persist me")
        store.record(FocusSession(startedAt: .now, endedAt: .now, plannedSeconds: 1500, focusedSeconds: 1500,
                                  completed: true))

        let reloaded = DataStore(fileURL: url)
        #expect(reloaded.data.tasks.map(\.title) == ["Persist me"])
        #expect(reloaded.data.sessions.count == 1)
    }

    @Test func clearHistoryKeepsOpenTasks() throws {
        let store = DataStore(fileURL: nil)
        let done = try #require(store.addTask(title: "done"))
        store.addTask(title: "open")
        store.toggleTask(id: done.id)
        store.record(FocusSession(startedAt: .now, endedAt: .now, plannedSeconds: 1, focusedSeconds: 1, completed: true))
        store.clearHistory()
        #expect(store.data.tasks.map(\.title) == ["open"])
        #expect(store.data.sessions.isEmpty)
    }

    @Test func corruptFileFallsBackToEmpty() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("not json".utf8).write(to: url)
        let store = DataStore(fileURL: url)
        #expect(store.data == AppData())
    }
}

@Suite struct ExpressionTests {
    @Test func everyEyeShapeHasAPath() {
        for shape in EyeShape.allCases {
            #expect(!shape.path.isEmpty, "\(shape) has an empty path")
        }
    }

    @Test func blinkOnlyOnOpenEyes() {
        #expect(Expression.neutral.canBlink)
        #expect(!Expression.sleeping.canBlink)
        #expect(!Expression.happy.canBlink)
    }
}
