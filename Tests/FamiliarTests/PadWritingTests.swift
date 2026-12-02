import Combine
import Foundation
import Testing
import FamiliarContracts
import FamiliarRuntime
@testable import Familiar

/// The answer shows on the pad as it is written, and the finished one takes its place: one answer, never the
/// Suggestions line, and the follow-ups as tabs at the end.
@Suite
@MainActor
struct PadWritingTests {
    @Test
    func theSuggestionsLineNeverShowsEvenHalfWritten() {
        #expect(Assistant.writingText("It's ADS Inc's offer.") == "It's ADS Inc's offer.")
        #expect(Assistant.writingText("It's ADS Inc's offer.\nSugg") == "It's ADS Inc's offer.")
        #expect(Assistant.writingText("It's ADS Inc's offer.\n**Suggestions") == "It's ADS Inc's offer.")
        #expect(Assistant.writingText("It's ADS Inc's offer.\nSuggestions: Why? | Wh") == "It's ADS Inc's offer.")
        #expect(Assistant.writingText("Sure.\nSo the price is right.") == "Sure.\nSo the price is right.")
        #expect(Assistant.writingText("") == "")
    }

    @Test
    func theAnswerShowsAsItIsWrittenAndTheFinishedOneTakesItsPlace() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let assistant = fixture.assistant

        // Every answer the pad shows while it writes, as it changes: not samples, which a busy main thread can miss.
        var during: [String] = []
        let watching = assistant.$transcript.sink { transcript in
            if let answer = transcript.last(where: { $0.role == .assistant }) { during.append(answer.text) }
        }
        defer { watching.cancel() }
        // The pad shows at most about twelve answers a second and skips any it had no time for, so the connection
        // writes each piece only once the one before is on the pad.
        fixture.client.shown = { piece in
            assistant.transcript.last(where: { $0.role == .assistant })?.text == Assistant.writingText(piece)
        }

        assistant.question = "whose offer wins here"
        assistant.ask()

        let end = Date().addingTimeInterval(30)   // the loop ends as soon as the answer lands; the budget is for a suite running in parallel
        while Date() < end, assistant.chatBusy {
            try await Task.sleep(for: .milliseconds(20))
        }
        // While it writes: one answer on the pad, growing, without the Suggestions line.
        #expect(!assistant.chatBusy)
        #expect(during.contains("It's"))
        #expect(during.contains("It's ADS Inc's offer."))
        #expect(!during.contains { $0.contains("Sugg") })

        let answers = assistant.transcript.filter { $0.role == .assistant }
        #expect(answers.count == 1)
        #expect(answers.first?.text == "It's ADS Inc's offer, the only one for 07960.")
        #expect(assistant.suggestions == ["Why is it the only one?", "Check another zip"])
    }


    /// Clear while an answer is being written: the pad stays empty. What the connection writes after Clear belongs to a
    /// turn that is gone, so none of it lands, and the pad takes a new question once that turn ends, as before.
    @Test
    func clearingWhileAnAnswerIsWrittenKeepsThePadEmpty() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let assistant = fixture.assistant
        let client = ClearedClient()
        assistant.useConnection(client)

        var cleared = false
        var afterClear: [String] = []
        let watching = assistant.$transcript.sink { transcript in
            if cleared { afterClear += transcript.map(\.text) }
        }
        defer { watching.cancel() }
        client.shown = { piece in
            assistant.transcript.last(where: { $0.role == .assistant })?.text == Assistant.writingText(piece)
        }
        client.clear = {
            assistant.clearConversation()
            cleared = true
        }

        assistant.question = "whose offer wins here"
        assistant.ask()

        let end = Date().addingTimeInterval(30)
        while Date() < end, assistant.chatBusy {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!assistant.chatBusy)
        #expect(client.wroteAfterClear)
        #expect(cleared)
        let shownAfterClear = afterClear
        #expect(shownAfterClear.isEmpty)
        let left = assistant.transcript.count
        #expect(left == 0)
    }

    @MainActor
    private final class Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pad-writing-\(UUID().uuidString)")
        let assistant: Assistant
        let client = WritingClient()

        init() {
            var config = Config()
            config.apiKey = "fixture-no-network"
            config.screenshotMode = "never"
            let registry = ToolRegistry(root: root, runner: ScriptRunner(config: config))
            let root = root
            let learning = WatchLearnSession(operations: .init(
                start: { _ in }, stop: { Recording(dir: root, events: [], meta: WatchMeta(startedAt: "test", clicks: 0)) }, abandon: {},
                summarize: { _, _, _ in throw ClaudeError(message: "Not recording") }, write: { _ in [] }, reload: {}
            ))
            assistant = Assistant(config: config, watcher: ContextWatcher(), registry: registry, shell: ShellState(), learning: learning)
            assistant.captureDisplay = { _ in throw ScreenCaptureError.notPermitted }
            assistant.useConnection(client)
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    /// Writes its answer in three pieces, a little apart, the way a streamed reply arrives: each once the pad shows
    /// the one before, when the test says what showing is.
    final class WritingClient: ConversationClient, StreamsText {
        var shown: (@MainActor (String) -> Bool)?
        var effort = "medium"
        var maxTokens = 1024
        var maxToolRounds = 8
        var shouldStop: () -> Bool = { false }
        var onText: ((String) -> Void)?

        func converse(system: String, tools: [[String: Any]], messages: inout [[String: Any]],
                      executor: @escaping ToolExecutor, onStatus: @escaping (String) -> Void) async throws -> ClaudeReply {
            let final = "It's ADS Inc's offer, the only one for 07960.\nSuggestions: Why is it the only one? | Check another zip"
            for piece in ["It's", "It's ADS Inc's offer.", "It's ADS Inc's offer.\nSugg"] {
                onText?(piece)
                try await Task.sleep(for: .milliseconds(200))
                if let shown {
                    let end = Date().addingTimeInterval(30)
                    while Date() < end, !(await MainActor.run { shown(piece) }) { try await Task.sleep(for: .milliseconds(20)) }
                }
            }
            messages.append(["role": "assistant", "content": [["type": "text", "text": final]]])
            return ClaudeReply(text: final, inputTokens: 1, outputTokens: 1, cacheRead: 0, toolCalls: 0)
        }
    }

    /// Writes one piece, waits until the pad shows it, has the test press Clear, then writes on as if nothing happened,
    /// slowly enough that the pad would show it.
    final class ClearedClient: ConversationClient, StreamsText {
        var shown: (@MainActor (String) -> Bool)?
        var clear: (@MainActor () -> Void)?
        var wroteAfterClear = false
        var effort = "medium"
        var maxTokens = 1024
        var maxToolRounds = 8
        var shouldStop: () -> Bool = { false }
        var onText: ((String) -> Void)?

        func converse(system: String, tools: [[String: Any]], messages: inout [[String: Any]],
                      executor: @escaping ToolExecutor, onStatus: @escaping (String) -> Void) async throws -> ClaudeReply {
            onText?("It's")
            if let shown {
                let end = Date().addingTimeInterval(30)
                while Date() < end, !(await MainActor.run { shown("It's") }) { try await Task.sleep(for: .milliseconds(20)) }
            }
            if let clear { await MainActor.run { clear() } }
            for piece in ["It's ADS Inc's offer.", "It's ADS Inc's offer, the only one."] {
                onText?(piece)
                wroteAfterClear = true
                try await Task.sleep(for: .milliseconds(300))
            }
            let final = "It's ADS Inc's offer, the only one for 07960."
            messages.append(["role": "assistant", "content": [["type": "text", "text": final]]])
            return ClaudeReply(text: final, inputTokens: 1, outputTokens: 1, cacheRead: 0, toolCalls: 0)
        }
    }
}
