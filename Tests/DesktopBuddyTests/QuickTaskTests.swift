import AppKit
import Testing
@testable import Desktop_Buddy

@MainActor
@Suite(.serialized) struct QuickTaskTests {
    private func model(_ box: AgentSandbox) -> QuickTaskModel {
        QuickTaskModel(engine: box.engine) { request in
            do { _ = try box.engine.submit(request); return nil } catch { return error.localizedDescription }
        }
    }

    private let finish = ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "The answer is **42**."])

    @Test func followsOneTaskFromRequestToResult() async throws {
        let box = try AgentSandbox(script: [finish])
        let model = model(box)
        model.opened()
        #expect(model.isIdle)
        model.draft = "   "
        model.submit()
        #expect(model.task == nil && box.engine.tasks.isEmpty)

        model.draft = " What is the answer? "
        model.submit()
        #expect(model.draft.isEmpty && model.problem == nil)
        #expect(model.task?.request == "What is the answer?")
        #expect(!model.isIdle)
        // Closed while Bimo works: the task stays, so its result can bring the popup back.
        model.closed()
        #expect(model.task != nil)
        await box.engine.waitUntilIdle()
        let done = try #require(model.task)
        #expect(done.status == .completed && done.report?.summary == "The answer is **42**.")
        #expect(model.shouldReturn(for: .finished(done)))
        #expect(!model.shouldReturn(for: .progress(done, message: "x", speak: false)))
        // Closed after the result was shown: ready for the next request.
        model.closed()
        #expect(model.task == nil && !model.shouldReturn(for: .finished(done)))
    }

    @Test func keepsTheRequestWhenItCannotStart() throws {
        let box = try AgentSandbox(script: [])
        let model = QuickTaskModel(engine: box.engine) { _ in "Agent mode is off." }
        model.draft = "Do it"
        model.submit()
        #expect(model.problem == "Agent mode is off." && model.draft == "Do it" && model.task == nil)
    }

    @Test func returnsOnlyWhenTheUserIsNeeded() throws {
        let box = try AgentSandbox(script: [])
        let model = model(box)
        var task = AgentTask(request: "x", title: "x", createdAt: .now, updatedAt: .now, status: .interrupted, outputFolder: "/tmp",
                             budget: TaskBudget(maxToolCalls: 1, maxTokens: 1))
        #expect(!model.shouldReturn(for: .stopped(task)))   // not the task it follows
        model.show(task.id)
        #expect(model.shouldReturn(for: .stopped(task)))
        task.retryAt = .now
        #expect(!model.shouldReturn(for: .stopped(task)))   // goes on by itself
        task.retryAt = nil
        task.status = .cancelled
        #expect(!model.shouldReturn(for: .stopped(task)))
    }

    @Test func resultTextShowsMarkdownWithoutClickableLinks() {
        let text = QuickTaskView.formatted("**Bold** and [a link](https://example.com)\n- two")
        #expect(String(text.characters) == "Bold and a link\n- two")
        #expect(text.runs.allSatisfy { $0.link == nil })
    }

    /// The real panel: hangs from its anchor, grows downwards, asks a question and shows the result.
    @Test func panelStaysUnderBimoAndGrows() async throws {
        let box = try AgentSandbox(script: [
            ScriptedProvider.call("list_folder", ["path": "~/Downloads"]), finish,
        ], autoAnswer: false)
        try box.file("Downloads/a.txt")
        let screen = try #require(NSScreen.screens.first?.visibleFrame)
        let anchor = CGPoint(x: screen.midX, y: screen.maxY - 10)
        let agent = AgentController(coordinator: nil)
        let quick = QuickTaskController(controller: agent, engine: box.engine) { anchor }
        var visible: [Bool] = []
        quick.onVisibility = { visible.append($0) }
        box.engine.onEvent = { quick.handle($0) }

        quick.toggle()
        #expect(quick.isVisible)
        #expect(await waitFor { quick.frame.height > 60 && quick.frame.height < 140 })
        #expect(abs(quick.frame.maxY - anchor.y) < 1 && abs(quick.frame.midX - anchor.x) < 1)
        let asking = quick.frame.height

        let task = try box.engine.submit("List my downloads")
        quick.model.show(task.id)
        quick.hide()
        #expect(!quick.isVisible)
        // The permission question brings it back.
        #expect(await waitFor { quick.isVisible && quick.model.question != nil })
        #expect(await waitFor { quick.frame.height > asking + 60 })
        #expect(abs(quick.frame.maxY - anchor.y) < 1)
        let prompt = try #require(quick.model.question)
        box.engine.gate.answer(prompt.id, with: .allowOnce)
        await box.engine.waitUntilIdle()
        #expect(quick.model.task?.status == .completed)
        quick.hide()
        #expect(quick.model.task == nil && visible == [true, false, true, false])
    }
}
