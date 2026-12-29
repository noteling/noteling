import Foundation
import Testing
@testable import Familiar
@testable import FamiliarRuntime
import FamiliarContracts

/// #306: a background task that ends other than as a finished answer is handed back: what it did, where it stopped in
/// the person's words, and Keep going, unless a guard refused or the person said no.
@Suite @MainActor
struct TaskHandbackTests {
    /// Test 2: a latched failure is handed back, naming the step in plain words.
    @Test func aLatchedFailureIsHandedBackNamingTheStep() throws {
        let (assistant, desktop) = fixture()
        let task = try desktop.executor.begin(TaskRequest(id: UUID(), title: "Fill the form"))
        assistant.completeExecution(reply("The click on Register failed, so I stopped at the Description field.",
                                          ended: TurnEnd(kind: .answer, calls: 12, cap: 40, latchedBy: "left_click")), task: task)
        let record = try #require(desktop.tasks.history.first)
        #expect(record.outcome == .handedBack)
        #expect(record.handback == TaskHandback(stoppedAt: "A click didn't work, so it stopped there.", canKeepGoing: true))
        #expect(record.text == "The click on Register failed, so I stopped at the Description field.")
        #expect(assistant.transcript.last?.text.hasPrefix("Stopped partway in the background") == true)
    }

    /// Test 1's panel side: a turn cut at its step limit or by a timeout is handed back, not filed as "Result ready".
    @Test(arguments: [(TurnEnd.Kind.toolLimit, "It used all 40 steps it gets at a time."),
                      (TurnEnd.Kind.timeout, "It ran out of time.")])
    func aCutTurnIsHandedBackNotFiledAsDone(kind: TurnEnd.Kind, line: String) throws {
        let (assistant, desktop) = fixture()
        let task = try desktop.executor.begin(TaskRequest(id: UUID(), title: "Fill the form"))
        assistant.completeExecution(reply("I stopped here.", ended: TurnEnd(kind: kind, calls: 40, cap: 40)), task: task)
        let record = try #require(desktop.tasks.history.first)
        #expect(record.outcome == .handedBack)
        #expect(record.handback == TaskHandback(stoppedAt: line, canKeepGoing: true))
        #expect(record.outcome.label != BackgroundTaskOutcome.completed.label)
    }

    /// Test 3: a guard refusal (or a declined ask-first) is not offered Keep going, and it wins over a latch.
    @Test func aRefusalIsNotOfferedKeepGoingAndBeatsALatch() {
        let latched = TurnEnd(kind: .answer, calls: 3, cap: 40, latchedBy: "click_element")
        let refused = TaskHandback.end(ended: latched, stopped: false, refusedBy: "You said no to “Send”, so it wasn't pressed.")
        #expect(refused.outcome == .failed)
        #expect(refused.handback == TaskHandback(stoppedAt: "You said no to “Send”, so it wasn't pressed.", canKeepGoing: false))
        // Stop wins over everything: the person ended it.
        #expect(TaskHandback.end(ended: latched, stopped: true, refusedBy: "x").outcome == .stopped)
        #expect(TaskHandback.end(ended: latched, stopped: true, refusedBy: "x").handback == nil)
        // A clean answer is a result.
        let clean = TaskHandback.end(ended: TurnEnd(kind: .answer, calls: 3, cap: 40), stopped: false, refusedBy: nil)
        #expect(clean.outcome == .completed && clean.handback == nil)
        #expect(TaskHandback.end(ended: nil, stopped: false, refusedBy: nil).outcome == .completed)
    }

    @Test func theControllerKeepsTheFirstRefusalUntilTheNextRequest() {
        let control = ComputerController()
        #expect(control.refusedBy == nil)
        control.noteRefusal(TaskRefusal(line: "You said no to “Send”, so it wasn't pressed.", byPerson: true))
        control.noteRefusal(TaskRefusal(line: "Later one", byPerson: true))
        #expect(control.refusedBy == "You said no to “Send”, so it wasn't pressed.")
        control.reset()
        #expect(control.refusedBy == nil)
    }

    @Test func refusalLinesAreInThePersonsWords() {
        #expect(TaskHandback.refusal(declined: "Send").line == "You said no to “Send”, so it wasn't done.")
        #expect(TaskHandback.refusal(forbidden: "window controls (AXCloseButton)").line == "It stopped at something Noteling never does on its own: window controls.")
        #expect(TaskHandback.refusal(forbidden: "cmd+q quits the app").line == "It stopped at something Noteling never does on its own: cmd+q quits the app.")
        #expect(TaskHandback.plainStep("left_click") == "A click")
        #expect(TaskHandback.plainStep("type") == "Typing")
        #expect(TaskHandback.plainStep("some_new_tool") == "A step")
    }

    /// Keep going: one tap sends the continuation in the same conversation; it isn't offered once the chat that held
    /// the task was cleared.
    @Test func keepGoingContinuesTheSameConversationOnlyWhileItIsThere() async throws {
        let (assistant, desktop) = fixture()
        let client = RecordingClient()
        assistant.useConnection(client)
        let task = try desktop.executor.begin(TaskRequest(id: UUID(), title: "Fill the form"))
        assistant.completeExecution(reply("I stopped here.", ended: TurnEnd(kind: .toolLimit, calls: 40, cap: 40)), task: task)
        let record = try #require(desktop.tasks.history.first)

        #expect(record.report.canKeepGoing)
        #expect(assistant.keepGoing(record.report))
        #expect(assistant.transcript.last(where: { $0.role == .user })?.text == Assistant.keepGoingText)
        let end = Date().addingTimeInterval(30)
        while Date() < end, assistant.chatBusy { try await Task.sleep(for: .milliseconds(20)) }
        #expect(client.requests.count == 1)
        let last = try #require(client.requests.first?.last)
        #expect(last["role"] as? String == "user")
        #expect(String(describing: last["content"] ?? "").contains(Assistant.keepGoingText))

        assistant.clearConversation()
        #expect(!assistant.keepGoing(record.report))
        #expect(client.requests.count == 1)
    }

    /// A refused task (or one that finished) isn't continued by Keep going, even if asked to.
    @Test func keepGoingSendsNothingForATaskThatWasNotHandedBackForIt() throws {
        let (assistant, desktop) = fixture()
        let client = RecordingClient()
        assistant.useConnection(client)
        let task = try desktop.executor.begin(TaskRequest(id: UUID(), title: "Send it"))
        assistant.completeExecution(reply("Done.", ended: TurnEnd(kind: .answer, calls: 2, cap: 40)), task: task)
        let report = try #require(desktop.tasks.history.first?.report)
        #expect(!report.canKeepGoing)
        #expect(!assistant.keepGoing(report))
        #expect(assistant.continuing == nil && !assistant.chatBusy)
        #expect(!assistant.transcript.contains { $0.role == .user && $0.text == Assistant.keepGoingText })
    }

    /// A Watch Me draft waiting for review takes the chat's next words, so Keep going is refused there: nothing is sent,
    /// no window is left behind for the person's next ordinary question, and the tap says why (#310 review).
    /// `stage`: 0 Watch Me is asking what the recording was for, 1 writing it up failed, 2 a draft waits for review.
    @Test(arguments: [0, 1, 2])
    func keepGoingIsRefusedWhileAWatchMeDraftIsPending(stage: Int) async throws {
        let (assistant, desktop) = fixture(draft: stage == 2 ? Self.parsedDraft : nil)
        let client = RecordingClient()
        assistant.useConnection(client)
        let task = try desktop.executor.begin(TaskRequest(id: UUID(), title: "Fill the form"))
        assistant.completeExecution(reply("I stopped here.", ended: TurnEnd(kind: .toolLimit, calls: 40, cap: 40)), task: task)
        let report = try #require(desktop.tasks.history.first?.report)
        #expect(report.canKeepGoing)

        #expect(try assistant.learning.start())
        await assistant.learning.stop()?.value
        if stage == 0 {
            #expect(assistant.learning.awaitingPurpose)
        } else {
            #expect(assistant.learning.submitDescription(nil))
            await assistant.learning.submitContext(nil)?.value
            #expect(stage == 2 ? assistant.pendingDraft != nil : assistant.learning.draftFailed)
        }
        let before = assistant.transcript.count

        #expect(!assistant.keepGoing(report))
        #expect(assistant.continuing == nil)
        #expect(assistant.status == "Finish the draft first.")
        #expect(client.requests.isEmpty && !assistant.chatBusy)
        #expect(assistant.transcript.count == before)
        #expect(!assistant.transcript.contains { $0.role == .user && $0.text == Assistant.keepGoingText })
        if stage == 0 { #expect(assistant.learning.awaitingPurpose) }   // "Keep going." didn't become the description
    }

    /// While an answer is still coming, Keep going waits for it and says so instead of doing nothing.
    @Test func keepGoingSaysToWaitWhileTheChatIsAnswering() throws {
        let (assistant, desktop) = fixture()
        let client = RecordingClient()
        assistant.useConnection(client)
        let task = try desktop.executor.begin(TaskRequest(id: UUID(), title: "Fill the form"))
        assistant.completeExecution(reply("I stopped here.", ended: TurnEnd(kind: .toolLimit, calls: 40, cap: 40)), task: task)
        let report = try #require(desktop.tasks.history.first?.report)
        assistant.chatBusy = true
        #expect(!assistant.keepGoing(report))
        #expect(assistant.continuing == nil)
        #expect(assistant.status == "Wait for the current answer.")
        #expect(client.requests.isEmpty)
        assistant.chatBusy = false
    }

    private static let parsedDraft = PackDraft(packDir: "forms", packName: "Forms", matchURLs: ["forms.example.test"],
                                               workflowSlug: "fill", workflowTitle: "Fill a form",
                                               workflowMarkdown: "# Fill\nPress Save.", confidence: 0.8, parsed: true)

    /// Keep going carries on in the task's own window. When that window is gone it never falls back to whichever is in
    /// front when the person taps: the model is told to choose one.
    @Test func keepGoingNeverFallsBackToTheWindowInFront() async throws {
        let desktop = DesktopExecutionService(control: ComputerController(), activities: NativeActivityGate(), enablesPeek: false)
        let registry = ToolRegistry(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                                    runner: ScriptRunner(config: Config()))
        let id = UUID()
        let prepared = try await desktop.prepare(id: id, registry: registry, context: nil, background: true,
                                                 keepGoing: true, keepGoingWindow: 0xFFFF_FFF0, lookAtScreen: { .text("Fixture") })
        #expect(desktop.control.target == nil)
        #expect(prepared.system.contains(DesktopExecutionService.keepGoingWindowGone))
        _ = desktop.finish(id: id)
    }

    private func reply(_ text: String, ended: TurnEnd) -> ExecutionResult {
        .init(outcome: .reply(.init(text: text, inputTokens: 1, outputTokens: 1, cacheRead: 0, toolCalls: ended.calls, ended: ended)),
              accepted: true, elapsed: 3)
    }

    final class RecordingClient: ConversationClient {
        var effort = "medium"
        var maxTokens = 1024
        var maxToolRounds = 40
        var shouldStop: () -> Bool = { false }
        private(set) var requests: [[[String: Any]]] = []

        func converse(system: String, tools: [[String: Any]], messages: inout [[String: Any]],
                      executor: @escaping ToolExecutor, onStatus: @escaping (String) -> Void) async throws -> ClaudeReply {
            requests.append(messages)
            messages.append(["role": "assistant", "content": [["type": "text", "text": "Carried on."]]])
            return ClaudeReply(text: "Carried on.", inputTokens: 1, outputTokens: 1, cacheRead: 0, toolCalls: 0)
        }
    }

    /// `draft`: with one, Watch Me's stop records a click and writes that draft (nil: writing it up fails).
    private func fixture(draft: PackDraft? = nil) -> (Assistant, DesktopExecutionService) {
        var config = Config()
        config.apiKey = "fixture-no-network"
        config.screenshotMode = "never"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let registry = ToolRegistry(root: root, runner: ScriptRunner(config: config))
        let learning = WatchLearnSession(operations: .init(
            start: { _ in },
            stop: { Recording(dir: root, events: [WatchEvent(index: 0, t: 0, kind: "click")], meta: WatchMeta(startedAt: "test", clicks: 1)) },
            abandon: {},
            summarize: { _, _, _ in
                if let draft { return draft }
                throw ClaudeError(message: "Not recording")
            }, write: { _ in [] }, reload: {}, saveMeta: { _ in }, deleteRecording: { _ in }
        ))
        let desktop = DesktopExecutionService(control: ComputerController(), activities: NativeActivityGate())
        let assistant = Assistant(config: config, watcher: ContextWatcher(), registry: registry,
                                  shell: ShellState(), learning: learning, desktop: desktop)
        assistant.captureDisplay = { _ in throw ScreenCaptureError.notPermitted }
        return (assistant, desktop)
    }
}
