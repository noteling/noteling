import ApplicationServices
import FamiliarContracts
@testable import FamiliarRuntime
import Foundation
import Testing
@testable import Familiar

/// A task finished another way, with the turn's end made by the real clients instead of by the test: a refused `key` or
/// `type` is a computer action that didn't run, and stops later ones, which a refused `do_steps` doesn't. Behind them
/// are a fake CLI and a fake API; the tools and the card are the app's own.
@Suite(.serialized) @MainActor
struct AnotherWayRealClientTests {
    enum Connection: CaseIterable { case claudeCode, api }

    static let refusedReturn = Call("key", ["text": "Return"])                    // in a filled message box
    static let refusedPress = Call("do_steps", ["steps": [["press": 1]]])         // the window's Close button
    static let failure = Call("key", ["text": "nosuchkey"])
    static let details = Call("do_steps", ["steps": [["press": 2]]])              // confirmed
    static let done = Call("task_ending", ["finished": true, "how": "Used the Details button instead."])

    /// The live try of 0.10.68: Return refused in a filled message box, the button pressed, the task reported as done.
    @Test(arguments: Connection.allCases)
    func aRefusedReturnThenAnotherWayIsAResult(connection: Connection) async throws {
        let (record, ran) = try await run([[Self.refusedReturn], [Self.details], [Self.done]], on: connection)
        #expect(ran.map(\.name) == ["key", "do_steps", "task_ending"])
        #expect(ran.first?.text.contains("was not pressed") == true)
        #expect(record.outcome == .completed)
        #expect(record.handback?.stoppedAt == "One step was refused: Return in a message box with text. Used the Details button instead.")
        #expect(record.handback?.canKeepGoing == false)
    }

    /// A look that didn't run changes nothing.
    @Test(arguments: Connection.allCases, ["screenshot", "zoom", "cursor_position", "wait"])
    func aLookBlockedByTheRefusalDoesNotSpoilTheResult(connection: Connection, look: String) async throws {
        let (record, ran) = try await run([[Self.refusedReturn, Call(look, [:])], [Self.details], [Self.done]], on: connection)
        #expect(!ran.map(\.name).contains(look))
        #expect(record.outcome == .completed)
    }

    /// Anything else the refusal kept from running was part of the job, as far as Noteling can tell.
    @Test(arguments: Connection.allCases, ["key", "left_click", "type", "mouse_move"])
    func anActionBlockedByTheRefusalKeepsCouldntFinish(connection: Connection, action: String) async throws {
        let blocked = Call(action, action == "key" || action == "type" ? ["text": "x"] : ["coordinate": [5, 5]])
        let (record, ran) = try await run([[Self.refusedReturn, blocked], [Self.details], [Self.done]], on: connection)
        #expect(ran.map(\.name) == ["key", "do_steps", "task_ending"])             // later actions stay blocked
        #expect(ran.last?.text.hasPrefix("Noted.") == true)                        // so only the blocked one decides
        #expect(record.outcome == .failed)
        #expect(record.handback?.canKeepGoing == false)
    }

    /// A step that really failed is never turned into a result, before or after the refusal.
    @Test(arguments: Connection.allCases, [[refusedPress, failure], [failure, refusedPress], [refusedReturn, failure], [failure, refusedReturn]])
    func aRealFailureKeepsCouldntFinish(connection: Connection, first: [Call]) async throws {
        let (record, ran) = try await run(first.map { [$0] } + [[Self.details], [Self.done]], on: connection)
        if connection == .api { #expect(ran.count == 4 && ran.map(\.text).contains("Unknown key: nosuchkey")) }
        #expect(record.outcome != .completed)
        #expect(record.handback?.stoppedAt.contains("Used the Details button") != true)
    }

    @Test(arguments: Connection.allCases)
    func aRefusedPasswordKeepsCouldntFinish(connection: Connection) async throws {
        let (record, ran) = try await run([[Call("type", ["text": "made-up"])], [Self.details], [Self.done]], on: connection, password: true)
        #expect(ran.last?.text.hasPrefix("Not noted: a password field") == true)
        #expect(record.outcome == .failed)
        #expect(record.handback?.stoppedAt == "It stopped at something Noteling never does on its own: a password field.")
    }

    // MARK: fixture

    struct Call: @unchecked Sendable {
        static let own: Set<String> = ["do_steps", "task_ending"]
        let name: String
        let input: [String: Any]
        init(_ name: String, _ input: [String: Any]) { self.name = name; self.input = input }
        var isComputer: Bool { !Self.own.contains(name) }
    }

    /// Runs one background task whose model makes these calls, a round at a time, and gives its card and what each call
    /// that ran gave back. Claude Code has no rounds: every call is one of its own.
    private func run(_ rounds: [[Call]], on connection: Connection, password: Bool = false) async throws -> (BackgroundTaskRecord, [(name: String, text: String)]) {
        let f = StoppedPartwayTests.Fixture(label: "Close")
        let box = f.ladder.target.axWindow
        f.ladder.readTypingFocus = {
            let info = password ? IrreversibleGuard.ElementInfo(role: "AXTextField", isSecure: true) : IrreversibleGuard.ElementInfo(role: "AXTextArea", value: "Buy oat milk")
            return ActionLadder.TypingFocus(element: box, info: info, belongsToTarget: true)
        }
        f.ladder.makeMainForTyping = { _ in true }
        f.ladder.postKey = { _, _, _ in Issue.record("a key was posted") }
        f.ladder.postTypedText = { _, _, _ in Issue.record("text was typed") }
        let client: RecordingClient
        switch connection {
        case .claudeCode:
            let fake = try FakeClaude(script: Self.script(rounds.flatMap { $0 }))
            defer { fake.remove() }
            client = RecordingClient(ClaudeCodeClient(config: fake.config))
            return (try await f.task(client: client), client.ran)
        case .api:
            let api = FakeAPI(rounds.enumerated().map { i, round in
                ["stop_reason": "tool_use", "content": round.enumerated().map { j, call in
                    var use: [String: Any] = ["type": "tool_use", "id": "c\(i)-\(j)", "name": call.name, "input": call.input]
                    if call.isComputer { use["toolset_name"] = "computer" }
                    return use
                }]
            } + [["stop_reason": "end_turn", "content": [["type": "text", "text": "The reply."]]]])
            defer { api.close() }
            client = RecordingClient(ClaudeClient(options: ClaudeAPIOptions(apiKey: "fixture", model: "fixture", effort: "medium", maxTokens: 1024, baseURL: api.baseURL),
                                                  session: api.session))
            return (try await f.task(client: client), client.ran)
        }
    }

    private static func script(_ calls: [Call]) throws -> String {
        let list = calls.map { ["name": $0.isComputer ? "computer__\($0.name)" : $0.name, "arguments": $0.input] as [String: Any] }
        let encoded = try JSONSerialization.data(withJSONObject: list).base64EncodedString()
        return #"""
        import base64
        config_file = Path(args[args.index("--mcp-config") + 1])
        server = json.loads(config_file.read_text())["mcpServers"]["noteling"]
        bridge = subprocess.Popen([server["command"], *server.get("args", [])], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        def rpc(identifier, method, params):
            bridge.stdin.write(json.dumps({"jsonrpc": "2.0", "id": identifier, "method": method, "params": params}) + "\n")
            bridge.stdin.flush()
            line = bridge.stdout.readline()
            if not line:
                raise RuntimeError("MCP bridge closed: " + bridge.stderr.read())
            return json.loads(line)
        try:
            rpc(1, "initialize", {"protocolVersion": "2024-11-05", "capabilities": {}, "clientInfo": {"name": "test-cli", "version": "1"}})
            for number, call in enumerate(json.loads(base64.b64decode("\#(encoded)"))):
                rpc(number + 2, "tools/call", call)
        finally:
            bridge.stdin.close()
            bridge.wait(timeout=10)
        print(json.dumps({"type": "result", "subtype": "success", "is_error": False, "result": "The reply.", "usage": {}}))
        """#
    }

    /// The real client, with a note of every call it really ran.
    private final class RecordingClient: ConversationClient {
        private let client: any ConversationClient
        private(set) var ran: [(name: String, text: String)] = []
        init(_ client: any ConversationClient) { self.client = client }
        var effort: String { get { client.effort } set { client.effort = newValue } }
        var maxTokens: Int { get { client.maxTokens } set { client.maxTokens = newValue } }
        var maxToolRounds: Int { get { client.maxToolRounds } set { client.maxToolRounds = newValue } }
        var shouldStop: () -> Bool { get { client.shouldStop } set { client.shouldStop = newValue } }

        func converse(system: String, tools: [[String: Any]], messages: inout [[String: Any]],
                      executor: @escaping ToolExecutor, onStatus: @escaping (String) -> Void) async throws -> ClaudeReply {
            try await client.converse(system: system, tools: tools, messages: &messages, executor: { name, input, toolset in
                let result = await executor(name, input, toolset)
                self.ran.append((name, result.content as? String ?? "blocks"))
                return result
            }, onStatus: onStatus)
        }
    }

    /// Answers each request with the next reply, inside the process.
    private final class FakeAPI: @unchecked Sendable {
        let baseURL: String
        let session: URLSession
        private let host = "another-way-\(UUID().uuidString.lowercased()).example.test"
        private let lock = NSLock()
        private var replies: [[String: Any]]

        init(_ replies: [[String: Any]]) {
            self.replies = replies
            baseURL = "https://\(host)"
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [Answers.self]
            session = URLSession(configuration: configuration)
            Answers.lock.withLock { Answers.apis[host] = self }
        }

        func next() -> Data { lock.withLock { (try? JSONSerialization.data(withJSONObject: replies.isEmpty ? [:] : replies.removeFirst())) ?? Data() } }

        func close() {
            session.invalidateAndCancel()
            Answers.lock.withLock { Answers.apis[host] = nil }
        }

        private final class Answers: URLProtocol, @unchecked Sendable {
            static let lock = NSLock()
            nonisolated(unsafe) static var apis: [String: FakeAPI] = [:]
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                let api = Self.lock.withLock { Self.apis[request.url?.host ?? ""] }
                guard let api, let url = request.url, let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
                    client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost)); return
                }
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: api.next())
                client?.urlProtocolDidFinishLoading(self)
            }
            override func stopLoading() {}
        }
    }
}
