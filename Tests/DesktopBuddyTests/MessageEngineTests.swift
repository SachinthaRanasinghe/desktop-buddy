import Foundation
import Testing
@testable import Desktop_Buddy

@Suite struct MessageEngineTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func catalogCoversEveryMoment() {
        for moment in BuddyMoment.allCases {
            #expect(!(MessageCatalog.lines[moment] ?? []).isEmpty, "missing lines for \(moment)")
        }
    }

    @Test func requiredLinesExist() {
        #expect(MessageCatalog.lines[.welcomeBack]!.contains("Hey! Welcome back!"))
        #expect(MessageCatalog.lines[.focusStarted]!.contains("Let's get things done!"))
        #expect(MessageCatalog.lines[.focusCompleted]!.contains("Look at you! Amazing work!"))
        #expect(MessageCatalog.lines[.taskCompleted]!.contains("WE DID IT!"))
        #expect(MessageCatalog.lines[.longWork]!.contains("You've been working hard. Take a little break?"))
        #expect(MessageCatalog.lines[.inactive]!.contains("Everything okay? I'm still here!"))
    }

    @Test func doesNotRepeatBackToBack() {
        var engine = MessageEngine()
        var rng = SeededGenerator(state: 42)
        var previous: String?
        for i in 0..<60 {
            let line = engine.line(for: .taskCompleted, now: t0.addingTimeInterval(Double(i) * 10), using: &rng)
            #expect(line != nil)
            #expect(line != previous)
            previous = line
        }
    }

    @Test func automaticMessagesRespectChattiness() {
        var engine = MessageEngine()
        engine.chattiness = .normal   // 5 minutes between automatic lines
        var rng = SeededGenerator(state: 1)
        #expect(engine.line(for: .inactive, now: t0, using: &rng) != nil)
        #expect(engine.line(for: .longWork, now: t0.addingTimeInterval(60), using: &rng) == nil)
        #expect(engine.line(for: .longWork, now: t0.addingTimeInterval(301), using: &rng) != nil)
    }

    @Test func userInitiatedIgnoresChattiness() {
        var engine = MessageEngine()
        engine.chattiness = .quiet
        var rng = SeededGenerator(state: 2)
        #expect(engine.line(for: .inactive, now: t0, using: &rng) != nil)
        #expect(engine.line(for: .taskCompleted, now: t0.addingTimeInterval(1), using: &rng) != nil)
    }

    @Test func perMomentCooldown() {
        var engine = MessageEngine()
        engine.chattiness = .chatty
        var rng = SeededGenerator(state: 3)
        #expect(engine.line(for: .appSwitched, now: t0, using: &rng) != nil)
        // Chatty allows another automatic line after 90 s, but app-switch has its own 20 min cooldown.
        #expect(engine.line(for: .appSwitched, now: t0.addingTimeInterval(600), using: &rng) == nil)
        #expect(engine.line(for: .appSwitched, now: t0.addingTimeInterval(1201), using: &rng) != nil)
    }

    @Test func quietHoursSilenceAutomaticOnly() {
        var engine = MessageEngine()
        engine.quietHours = QuietHours(enabled: true, startHour: 0, endHour: 23)
        var rng = SeededGenerator(state: 4)
        let midday = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: t0)!
        #expect(engine.line(for: .inactive, now: midday, using: &rng) == nil)
        #expect(engine.line(for: .taskCompleted, now: midday, using: &rng) != nil)
    }
}

@Suite struct QuietHoursTests {
    func date(hour: Int) -> Date {
        Calendar.testUTC.date(from: DateComponents(year: 2026, month: 3, day: 1, hour: hour))!
    }

    @Test func disabledNeverQuiet() {
        let q = QuietHours(enabled: false, startHour: 0, endHour: 23)
        #expect(!q.contains(date(hour: 5), calendar: .testUTC))
    }

    @Test func sameDayWindow() {
        let q = QuietHours(enabled: true, startHour: 13, endHour: 15)
        #expect(!q.contains(date(hour: 12), calendar: .testUTC))
        #expect(q.contains(date(hour: 13), calendar: .testUTC))
        #expect(q.contains(date(hour: 14), calendar: .testUTC))
        #expect(!q.contains(date(hour: 15), calendar: .testUTC))
    }

    @Test func overnightWindow() {
        let q = QuietHours(enabled: true, startHour: 22, endHour: 8)
        #expect(q.contains(date(hour: 23), calendar: .testUTC))
        #expect(q.contains(date(hour: 2), calendar: .testUTC))
        #expect(!q.contains(date(hour: 8), calendar: .testUTC))
        #expect(!q.contains(date(hour: 12), calendar: .testUTC))
    }
}
