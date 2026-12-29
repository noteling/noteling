import ApplicationServices
import Foundation
import Testing
@testable import Familiar
@testable import FamiliarRuntime
import FamiliarContracts

/// A background task whose model gives up is filed "Stopped partway" because the model says so with `task_ending`.
/// Without that call every task is filed as before. Each test runs a whole task: the real tools, the real card.
@Suite @MainActor
struct StoppedPartwayTests {
    static let report: [String: Any] = ["finished": false, "stopped_at": "I couldn't find Search by Id.", "next": "Open the search menu."]

    @Test func aModelThatGivesUpIsFiledStoppedPartway() async throws {
        let f = Fixture()
        let record = try await f.task { _ = await $0("task_ending", Self.report) }

        #expect(record.outcome == .handedBack)
        #expect(record.handback?.stoppedAt == "I couldn't find Search by Id.")
        #expect(String(describing: record.handback).contains("Open the search menu."))
        #expect(record.handback?.canKeepGoing == true)
        #expect(record.window == f.ladder.target.cgWindowID)   // Keep going carries on in the task's own window
        #expect(record.text == "The reply.")                    // the full reply still follows
    }

    /// Also a task that never got as far as a window.
    @Test func givingUpBeforeAnyWindowIsStillStoppedPartway() async throws {
        let f = Fixture(withWindow: false)
        let record = try await f.task { _ = await $0("task_ending", Self.report) }
        #expect(record.outcome == .handedBack)
        #expect(record.handback?.stoppedAt == "I couldn't find Search by Id.")
        #expect(record.window == nil)
    }

    @Test func withoutTheCallATaskIsFiledAsBefore() async throws {
        let f = Fixture()
        let record = try await f.task { _ = await $0("do_steps", Fixture.press) }
        #expect(f.presses == 1)
        #expect(record.outcome == .completed && record.handback == nil)
    }

    /// What's left must be named: a report without it is refused and changes nothing.
    @Test(arguments: 0..<4)
    func aReportThatDoesNotSayWhatIsLeftIsRefused(number: Int) async throws {
        let inputs: [[String: Any]] = [["finished": false], ["finished": false, "stopped_at": "I couldn't find it.", "next": " \n "],
                                       ["finished": false, "stopped_at": "", "next": "Sign in."], ["stopped_at": "Here.", "next": "Sign in."]]
        let f = Fixture()
        var answer = ToolResult.text("not called")
        let record = try await f.task { answer = await $0("task_ending", inputs[number]) }
        #expect(answer.isError)
        #expect((answer.content as? String)?.contains("If nothing is left, just reply.") == true)
        #expect(record.outcome == .completed && record.handback == nil)
    }

    @Test func finishedTrueWithdrawsAnEarlierReport() async throws {
        let f = Fixture()
        let record = try await f.task {
            _ = await $0("task_ending", Self.report)
            _ = await $0("task_ending", ["finished": true])
        }
        #expect(record.outcome == .completed && record.handback == nil)
    }

    // MARK: what cancels it

    @Test func goingOnCancelsTheReport() async throws {
        let f = Fixture()
        let record = try await f.task {
            _ = await $0("task_ending", Self.report)
            _ = await $0("do_steps", Fixture.press)
        }
        #expect(f.presses == 1)
        #expect(record.outcome == .completed && record.handback == nil)
    }

    @Test func aReportMadeAgainAfterGoingOnCounts() async throws {
        let f = Fixture()
        let record = try await f.task {
            _ = await $0("task_ending", Self.report)
            _ = await $0("do_steps", Fixture.press)
            _ = await $0("task_ending", ["finished": false, "stopped_at": "The page won't load.", "next": "Sign in."])
        }
        #expect(record.outcome == .handedBack)
        #expect(record.handback?.stoppedAt == "The page won't load.")
    }

    @Test func aRefusalCancelsTheReport() {
        let control = ComputerController()
        _ = control.taskEnding(Self.report)
        #expect(control.ending != nil)
        control.noteRefusal(TaskHandback.refusal(declined: "Send"))
        #expect(control.ending == nil)
    }

    @Test(arguments: ["left_click", "right_click", "type", "key", "hold_key", "scroll", "left_click_drag", "mouse_move", "some_new_action",
                      "click_element", "do_steps", "send_message", "ask_for_the_mouse", "open_url"])
    func theseGoOnWithTheTask(name: String) { #expect(!ComputerController.onlyLooks.contains(name)) }

    /// Only looking keeps the report, so a last check before the reply doesn't lose it.
    @Test func lookingDoesNotCancelTheReport() async throws {
        let f = Fixture(withWindow: false)   // without a window nothing is really captured
        let record = try await f.task { call in
            _ = await call("task_ending", Self.report)
            for name in ["look_at_screen", "read_screen", "target_window", "give_the_mouse_back"] {
                _ = await call(name, name == "target_window" ? ["select": 0xFFFF_FFF0] : [:])
            }
            _ = await call("find_on_screen", ["query": "Search"])
            for name in ["screenshot", "zoom", "cursor_position", "wait"] { _ = await f.computer(name) }
        }
        #expect(record.outcome == .handedBack)
    }

    /// The same calls without a window, but one that would act: the attempt alone is going on.
    @Test(arguments: ["left_click", "type", "key"])
    func anAttemptedActionCancelsTheReport(name: String) async throws {
        let f = Fixture(withWindow: false)
        let record = try await f.task {
            _ = await $0("task_ending", Self.report)
            _ = await f.computer(name)
        }
        #expect(record.outcome == .completed)
    }

    /// A pack's script may change something, so running one is going on too (this one has no file and fails).
    @Test func aPackScriptCancelsTheReport() async throws {
        let packs = try OpenURLTargetTests.PackFixture()
        defer { packs.remove() }
        let control = ComputerController()
        let router = try ExecutionTools.make(registry: try await packs.registry(), context: nil, control: control,
                                             background: true, lookAtScreen: { .text("unused") })
        _ = await router.execute("task_ending", Self.report)
        #expect(control.ending != nil)
        _ = await router.execute("shared__inspect", [:])
        #expect(control.ending == nil)
    }

    /// While a press waits for the person's yes, a report can't be made: the press may still go through.
    @Test func noReportWhileAStepIsStillRunning() async throws {
        let f = Fixture(label: "Submit")
        f.onApproval = { f.control.taskEnding(Self.report) }
        let record = try await f.task { _ = await $0("do_steps", Fixture.press) }
        #expect(f.reportDuringApproval?.isError == true && f.presses == 1)
        #expect(record.outcome == .completed)
    }

    @Test func theNextRequestStartsWithoutAReport() {
        let control = ComputerController()
        _ = control.taskEnding(Self.report)
        control.reset()
        #expect(control.ending == nil)
    }

    // MARK: which label wins

    /// After a guard refusal or the person's no, the report adds what is left but never Keep going.
    @Test(arguments: [("Close", BackgroundActionApproval.Decision.approved), ("Submit", .denied)])
    func afterARefusalTheReportNeverOffersKeepGoing(label: String, answer: BackgroundActionApproval.Decision) async throws {
        let f = Fixture(label: label)
        f.approval = answer
        let record = try await f.task {
            _ = await $0("do_steps", Fixture.press)
            _ = await $0("task_ending", Self.report)
        }
        #expect(f.presses == 0)
        #expect(f.control.refusedBy != nil)
        #expect(record.outcome == .failed)
        #expect(record.handback?.canKeepGoing == false)
        #expect(record.handback?.stoppedAt == f.control.refusedBy)
        #expect(record.handback?.also == "I couldn't find Search by Id.")
        #expect(String(describing: record.handback).contains("Open the search menu."))
    }

    /// An approval nobody answered isn't a refusal: with the report it is "Stopped partway", and Keep going may ask again.
    @Test func anApprovalThatTimedOutCanBeReported() async throws {
        let f = Fixture(label: "Submit")
        f.approval = .timedOut
        let record = try await f.task {
            _ = await $0("do_steps", Fixture.press)
            _ = await $0("task_ending", ["finished": false, "stopped_at": "Nobody answered about Submit.", "next": "Be there to say yes."])
        }
        #expect(f.presses == 0 && f.control.refusedBy == nil)
        #expect(record.outcome == .handedBack)
        #expect(record.handback?.canKeepGoing == true)
    }

    /// The person's Stop wins over everything; a failed step and the step limit keep their own line and add the report's.
    @Test func stopWinsAndTheOtherEndsKeepTheirOwnLine() async throws {
        let stopped = Fixture()
        let record = try await stopped.task {
            _ = await $0("task_ending", Self.report)
            stopped.control.stop(reason: "you asked")
        }
        #expect(record.outcome == .stopped && record.handback == nil)

        for (ended, line) in [(TurnEnd(kind: .answer, calls: 3, cap: 40, latchedBy: "left_click"), "A click didn't work, so it stopped there."),
                              (TurnEnd(kind: .toolLimit, calls: 40, cap: 40), "It used all 40 steps it gets at a time.")] {
            let f = Fixture()
            let record = try await f.task(ended: ended) { _ = await $0("task_ending", Self.report) }
            #expect(record.outcome == .handedBack)
            #expect(record.handback?.stoppedAt == line && record.handback?.canKeepGoing == true)
            #expect(String(describing: record.handback).contains("Open the search menu."))
        }
    }

    // MARK: wiring

    /// Only a background task can be reported on.
    @Test func theToolIsOfferedOnlyToBackgroundTasks() throws {
        for (control, background) in [(ComputerController() as ComputerController?, true), (ComputerController(), false), (nil, true)] {
            let router = try ExecutionTools.make(registry: Fixture.registry(), context: nil, control: control,
                                                 background: background, lookAtScreen: { .text("unused") })
            #expect(router.accepts(name: "task_ending") == (control != nil && background))
        }
        #expect(ComputerController.backgroundToolNames.contains("task_ending"))
    }

    @Test(arguments: [false, true])
    func theModelIsToldWhenToReportAndWhenNot(smooth: Bool) {
        let lane = Prompt.background(smooth: smooth)
        #expect(lane.contains("call task_ending with finished false"))
        #expect(lane.contains("Don't call it when the job is done"))
        #expect(!Prompt.control(smooth: smooth).contains("task_ending"))   // the foreground lane has no such tool
    }

    @Test func theCardsLinesAreShortAndOnOneLine() {
        let control = ComputerController()
        _ = control.taskEnding(["finished": false, "stopped_at": "  I couldn't\n\nfind it. ", "next": String(repeating: "long ", count: 200)])
        #expect(control.ending?.stoppedAt == "I couldn't find it.")
        #expect((control.ending?.next.count ?? 999) <= TaskEnding.longest)
    }

    // MARK: fixture

    typealias Call = (_ name: String, _ input: [String: Any]) async -> ToolResult

    /// One task on a pretend window: #1 is the control under test, #2 a harmless “Details” button, #3 a password field.
    /// Nothing real is read, pressed or captured.
    @MainActor
    final class Fixture {
        static let press: [String: Any] = ["steps": [["press": 1]]]
        let ladder: ActionLadder
        let control: ComputerController
        let desktop: DesktopExecutionService
        var presses = 0
        var approval: BackgroundActionApproval.Decision = .approved
        var onApproval: (() -> ToolResult)?
        private(set) var reportDuringApproval: ToolResult?
        private var executor: ToolExecutor?

        init(label: String = "Details", withWindow: Bool = true) {
            let ax = AXUIElementCreateApplication(-23461)
            let target = TargetWindow(pid: -23461, bundleID: "test.partway", appName: "Fixture", cgWindowID: 17,
                                      axApp: ax, axWindow: ax, toolkit: .appKit, backingScale: 1,
                                      scWindow: nil, frameCG: CGRect(x: 0, y: 0, width: 640, height: 480), title: "Claim")
            ladder = ActionLadder(target: target, maxLongEdge: 640)
            control = withWindow ? ComputerController(backgroundSession: ladder, mouseGranted: false) : ComputerController()
            desktop = DesktopExecutionService(control: control, activities: NativeActivityGate(), enablesPeek: false)
            ladder.refreshWindow = { _ in true }
            let details = AXUIElementCreateApplication(-30462), password = AXUIElementCreateApplication(-30463)
            ladder.setHitsForTesting([1: AXUIElementCreateApplication(-30461), 2: details, 3: password])
            ladder.readPressInfo = { element in
                if CFEqual(element, details) { return IrreversibleGuard.ElementInfo(role: "AXButton", title: "Details") }
                if CFEqual(element, password) { return IrreversibleGuard.ElementInfo(role: "AXTextField", isSecure: true) }
                return label == "Close" ? IrreversibleGuard.ElementInfo(role: "AXButton", subrole: "AXCloseButton", title: label)
                                        : IrreversibleGuard.ElementInfo(role: "AXButton", title: label)
            }
            ladder.capturePressState = { _ in AXSnapshot() }
            ladder.performPress = { [unowned self] _ in presses += 1 }
            ladder.verifyOverride = { _ in .confirmed("changed") }
            ladder.clearOverride = { true }
            ladder.finalLook = { .text("look") }
            ladder.approvalBindingOverride = { _ in true }
            ladder.logBatch = { _ in }
            ladder.requestApproval = { [unowned self] _ in
                reportDuringApproval = onApproval?()
                return approval
            }
            ladder.onRefused = { [unowned self] in control.noteRefusal($0) }
        }

        static func registry() -> ToolRegistry {
            ToolRegistry(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                         runner: ScriptRunner(config: Config()))
        }

        func computer(_ name: String) async -> ToolResult { await executor!(name, [:], "computer") }

        /// Runs a whole background task whose model makes these calls and then answers "The reply.".
        func task(ended: TurnEnd = TurnEnd(kind: .answer, calls: 2, cap: 40),
                  _ calls: @escaping @MainActor (Call) async -> Void) async throws -> BackgroundTaskRecord {
            try await task(client: ScriptedClient(ended: ended) { [unowned self] executor in
                self.executor = executor
                await calls { name, input in await executor(name, input, nil) }
            })
        }

        /// The same task on any client, so how the turn ends can be the client's own word.
        func task(client: any ConversationClient) async throws -> BackgroundTaskRecord {
            let id = UUID()
            let task = try desktop.executor.begin(TaskRequest(id: id, title: "Fill the form"))
            let result = try await task.run(TaskPlan(content: [["type": "text", "text": "Fill the form"]]) { [unowned self] in
                try await desktop.prepare(id: id, registry: Self.registry(), context: nil, background: true,
                                          resolveFrontmost: false, lookAtScreen: { .text("unused") })
            }, client: client)
            guard case .reply(let reply) = result.outcome else { throw ClaudeError(message: "the task didn't reply: \(result.outcome)") }
            task.finish(reply: reply.text, ended: reply.ended, elapsed: result.elapsed)
            return try #require(desktop.tasks.history.first)
        }
    }

    final class ScriptedClient: ConversationClient {
        var effort = "medium"
        var maxTokens = 1024
        var maxToolRounds = 40
        var shouldStop: () -> Bool = { false }
        private let ended: TurnEnd
        private let script: @MainActor (@escaping ToolExecutor) async -> Void

        init(ended: TurnEnd, script: @escaping @MainActor (@escaping ToolExecutor) async -> Void) {
            self.ended = ended
            self.script = script
        }

        func converse(system: String, tools: [[String: Any]], messages: inout [[String: Any]],
                      executor: @escaping ToolExecutor, onStatus: @escaping (String) -> Void) async throws -> ClaudeReply {
            await script(executor)
            messages.append(["role": "assistant", "content": [["type": "text", "text": "The reply."]]])
            return ClaudeReply(text: "The reply.", inputTokens: 1, outputTokens: 1, cacheRead: 0, toolCalls: ended.calls, ended: ended)
        }
    }
}
