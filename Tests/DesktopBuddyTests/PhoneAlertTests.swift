import Foundation
import Testing
@testable import Desktop_Buddy

@MainActor
struct PhoneAlertTests {
    private final class Sent { var bodies: [[String: Any]] = []; var codes: [Int] = [] }

    private func task(_ status: TaskStatus, detail: String? = nil, retryAt: Date? = nil) -> AgentTask {
        var task = AgentTask(request: "Find my salary letters", title: "Find my salary letters", createdAt: .now, updatedAt: .now, outputFolder: "/tmp/secret", budget: TaskBudget(maxToolCalls: 1, maxTokens: 1))
        task.status = status; task.statusDetail = detail; task.retryAt = retryAt
        return task
    }

    private func alerts(_ sent: Sent, topic: String? = "bimo-t", open: Bool = false, answered: Bool = true, waiting: @escaping () -> Bool = { true }) -> PhoneAlerts {
        let alerts = PhoneAlerts(topic: { topic }, isAppOpen: { open }, isWaiting: { _ in waiting() }, hasAnswered: { _ in answered }, post: { request in
            sent.bodies.append((try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:])
            return sent.codes.isEmpty ? 200 : sent.codes.removeFirst()
        })
        alerts.answerTime = 0.05; alerts.questionDelay = 0.05; alerts.retryDelay = 0.01
        return alerts
    }

    private func question(_ task: AgentTask) -> AgentEvent {
        .needsPermission(task, PermissionPrompt(taskID: task.id, taskTitle: task.title, requests: [], createdAt: .now))
    }

    @Test func saysThatButNeverWhat() async throws {
        let sent = Sent(), alerts = alerts(sent)
        for event in [AgentEvent.finished(task(.completed)), .finished(task(.failed)), .finished(task(.partial)), .stopped(task(.paused, detail: "The API key is wrong")), question(task(.waitingForPermission))] {
            let before = sent.bodies.count
            alerts.handle(event)
            #expect(await waitFor { sent.bodies.count == before + 1 })
        }
        #expect(sent.bodies.compactMap { $0["message"] as? String } == ["A task is finished.", "A task didn't work. Have a look.", "A task is partly done. Have a look.", "A task stopped and needs you.", "I need your OK to go on."])
        for body in sent.bodies {
            let text = "\(body)"
            #expect(!text.contains("salary") && !text.contains("secret") && !text.contains("API key"))
            #expect(body["topic"] as? String == "bimo-t" && (body["click"] as? String)?.hasPrefix("bimo://task/") == true)
        }
    }

    @Test func staysQuietWhenThereIsNoNeed() async throws {
        let sent = Sent()
        alerts(sent, topic: nil).handle(.finished(task(.completed)))
        alerts(sent, open: true).handle(.finished(task(.completed)))
        alerts(sent, waiting: { false }).handle(question(task(.waitingForPermission)))
        for quiet in [task(.paused, detail: "Paused by you."), task(.paused, detail: "Paused by Stop All."), task(.cancelled), task(.interrupted, retryAt: .now)] { alerts(sent).handle(.stopped(quiet)) }
        alerts(sent).handle(.started(task(.running)))
        try await Task.sleep(for: .milliseconds(300))
        #expect(sent.bodies.isEmpty)
    }

    /// The iPhone lost its signal with the app open: the connection still looks fine on the Mac.
    @Test func anOpenAppThatDoesNotAnswerGetsAnAlert() async {
        let sent = Sent()
        alerts(sent, open: true, answered: false).handle(.finished(task(.completed)))
        #expect(await waitFor { sent.bodies.count == 1 })
    }

    @Test func triesAgainAndSaysWhyNot() async {
        let sent = Sent(), alerts = alerts(sent)
        sent.codes = [503, 200]
        #expect(await alerts.test() == nil)
        #expect(sent.bodies.count == 2)
        sent.codes = [429]
        #expect(await alerts.test()?.contains("daily limit") == true)
        #expect(sent.bodies.count == 3)
    }

    @Test func topicsCannotBeGuessed() {
        let topics = Set((0..<50).map { _ in PhoneAlerts.newTopic() })
        #expect(topics.count == 50 && topics.allSatisfy { $0.range(of: "^bimo-[A-Za-z0-9_-]{24}$", options: .regularExpression) != nil })
    }
}
