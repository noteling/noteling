import Foundation
import Testing
import FamiliarContracts
@testable import FamiliarRuntime
@testable import Familiar

/// A chat question carries what time it is for the person, as the minister's turns do, so "what's on today" or "when
/// can I have lunch" have something to go by: typed or picked with the pen, and on the Claude Code connection too.
@Suite
@MainActor
struct ChatNowLineTests {
    /// 2026-09-21 14:13:20 UTC.
    static let now = ISO8601DateFormatter().date(from: "2026-09-21T14:13:20Z")!
    static let newYork = TimeZone(identifier: "America/New_York")!
    static let kolkata = TimeZone(identifier: "Asia/Kolkata")!

    @Test
    func theContextSaysWhatTimeItIsForThePerson() {
        let text = Prompt.context(nil, recent: [], now: Self.now, zone: Self.newYork)
        #expect(text.contains("Now: 2026-09-21T10:13:20-04:00\n"))
        let elsewhere = Prompt.context(nil, recent: [], now: Self.now, zone: Self.kolkata)
        #expect(elsewhere.contains("Now: 2026-09-21T19:43:20+05:30\n"))
    }

    @Test
    func aTypedQuestionCarriesTheNowLine() async throws {
        let fixture = Fixture(zone: Self.newYork)
        defer { fixture.remove() }
        let assistant = fixture.assistant

        assistant.question = "what is on my calendar this afternoon"
        assistant.ask()
        try await fixture.answered()

        let text = fixture.client.sentText
        #expect(fixture.client.asked == 1)
        #expect(text.contains("Now: 2026-09-21T10:13:20-04:00\n"))
        #expect(text.contains("## Question\nwhat is on my calendar this afternoon"))
    }

    @Test
    func aPenQuestionCarriesTheNowLine() async throws {
        let fixture = Fixture(zone: Self.kolkata)
        defer { fixture.remove() }
        let assistant = fixture.assistant

        assistant.wandPick(WandTarget(screenPoint: .zero, element: nil, windowOwner: nil, windowTitle: "Calendar"))
        assistant.question = "is this today"
        assistant.ask()
        try await fixture.answered()

        let text = fixture.client.sentText
        #expect(fixture.client.asked == 1)
        #expect(text.contains("Now: 2026-09-21T19:43:20+05:30\n"))
        #expect(text.contains("is this today"))
    }

    /// The Claude Code connection replaces Claude Code's own system prompt and sends the question as its user message:
    /// the line is in that message, as written.
    @Test
    func theNowLineReachesClaudeCodesRequest() async throws {
        let fixture = Fixture(zone: Self.newYork)
        defer { fixture.remove() }
        let assistant = fixture.assistant

        assistant.question = "what is on my calendar this afternoon"
        assistant.ask()
        try await fixture.answered()

        let input = ClaudeCodeClient.inputMessage(messages: fixture.client.sent)
        let message = input["message"] as? [String: Any]
        let blocks = message?["content"] as? [[String: Any]] ?? []
        let texts = blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
        #expect(texts.contains("Now: 2026-09-21T10:13:20-04:00\n"))
    }

    @MainActor
    private final class Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("chat-now-\(UUID().uuidString)")
        let assistant: Assistant
        let client = RecordingClient()

        init(zone: TimeZone) {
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
            assistant.clock = { ChatNowLineTests.now }
            assistant.zone = zone
            assistant.useConnection(client)
        }

        /// Waits until the question was sent and its answer landed.
        func answered() async throws {
            let end = Date().addingTimeInterval(30)
            while Date() < end, client.asked == 0 || assistant.chatBusy {
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    /// Keeps the messages of the turn it was asked, and answers at once.
    final class RecordingClient: ConversationClient {
        var effort = "medium"
        var maxTokens = 1024
        var maxToolRounds = 8
        var shouldStop: () -> Bool = { false }
        var sent: [[String: Any]] = []
        var asked = 0

        /// Every text block of the newest message sent.
        var sentText: String {
            let blocks = sent.last?["content"] as? [[String: Any]] ?? []
            return blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
        }

        func converse(system: String, tools: [[String: Any]], messages: inout [[String: Any]],
                      executor: @escaping ToolExecutor, onStatus: @escaping (String) -> Void) async throws -> ClaudeReply {
            sent = messages
            asked += 1
            let final = "Nothing after three."
            messages.append(["role": "assistant", "content": [["type": "text", "text": final]]])
            return ClaudeReply(text: final, inputTokens: 1, outputTokens: 1, cacheRead: 0, toolCalls: 0)
        }
    }
}
