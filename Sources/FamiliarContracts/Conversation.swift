import Foundation

/// Both connections provide the same conversation and tool-execution boundary.
///
/// The wire-shaped dictionaries are transitional: preserve provider content blocks,
/// including signed thinking and image payloads, until a typed representation can
/// replace them without changing conversation replay or tool behavior.
package protocol ConversationClient: AnyObject {
    var effort: String { get set }
    var maxTokens: Int { get set }
    var maxToolRounds: Int { get set }
    var shouldStop: () -> Bool { get set }

    func converse(system: String, tools: [[String: Any]], messages: inout [[String: Any]],
                  executor: @escaping ToolExecutor, onStatus: @escaping (String) -> Void) async throws -> ClaudeReply
}

/// A connection whose model can change for one turn, such as a pen question on a faster model. An empty model leaves
/// the choice to the connection (the CLI's own default); an empty effort sends none, for models that take no effort.
package protocol ModelSwitchable: AnyObject {
    var model: String { get set }
}

/// A connection that can show an answer as it is written. While `onText` is set, each turn streams, and `onText`
/// gets the answer so far (this round's text) as it grows; it may be called off the main thread.
package protocol StreamsText: AnyObject {
    var onText: ((String) -> Void)? { get set }
}

package struct ClaudeError: LocalizedError {
    package let message: String
    package var errorDescription: String? { message }

    package init(message: String) { self.message = message }
}

/// A turn the connection cut short before it finished (the tool limit, or no answer in time). Unlike other errors,
/// the steps taken so far stay in `messages`, so the turn can be kept and continued (#306).
package struct ConversationCut: LocalizedError {
    package let ended: TurnEnd
    package let message: String
    package var errorDescription: String? { message }

    package init(ended: TurnEnd, message: String) {
        self.ended = ended
        self.message = message
    }
}

/// Tool steps in a conversation history, checked the way a provider checks a resent request (#306).
package enum ToolHistory {
    package static let interruptedText = "Interrupted: this step was cut off before it returned, so its outcome is unknown. Check the current state before repeating it."

    /// Every assistant tool_use is answered by a tool_result in the very next (user) message, and every tool_result
    /// answers a tool_use in the message just before it.
    package static func isWellFormed(_ messages: [[String: Any]]) -> Bool {
        var open: Set<String> = []
        for message in messages {
            let blocks = message["content"] as? [[String: Any]] ?? []
            let role = message["role"] as? String
            let answered = Set(blocks.filter { $0["type"] as? String == "tool_result" }.compactMap { $0["tool_use_id"] as? String })
            if role == "user" {
                guard answered == open else { return false }
                open = []
            } else {
                guard open.isEmpty, answered.isEmpty else { return false }
                open = Set(blocks.filter { $0["type"] as? String == "tool_use" }.compactMap { $0["id"] as? String })
            }
        }
        return open.isEmpty
    }

    /// When the history ends with tool steps that never returned, answers each one as interrupted.
    package static func closingInterrupted(_ messages: [[String: Any]]) -> [[String: Any]] {
        guard let last = messages.last, last["role"] as? String == "assistant" else { return messages }
        let uses = (last["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "tool_use" }
        guard !uses.isEmpty else { return messages }
        let results: [[String: Any]] = uses.map { use in
            var block: [String: Any] = ["type": "tool_result", "tool_use_id": use["id"] as? String ?? "",
                                        "content": interruptedText, "is_error": true]
            if let toolset = use["toolset_name"] { block["toolset_name"] = toolset }
            return block
        }
        return messages + [["role": "user", "content": results]]
    }
}

package struct ClaudeReply {
    package let text: String
    package let inputTokens: Int
    package let outputTokens: Int
    package let cacheRead: Int
    package let toolCalls: Int
    /// How the turn ended, when the connection records it (Claude Code does).
    package var ended: TurnEnd?

    package init(text: String, inputTokens: Int, outputTokens: Int, cacheRead: Int, toolCalls: Int, ended: TurnEnd? = nil) {
        self.text = text
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheRead = cacheRead
        self.toolCalls = toolCalls
        self.ended = ended
    }
}

/// How one conversation turn ended, in codes and counts only. It never holds reply, tool or page text: the reply can
/// quote what the person typed or what was on their screen, and this goes to the log.
package struct TurnEnd: Equatable {
    package enum Kind: String {
        case answer, stopped, cancelled, timeout, failed
        case toolLimit = "tool-limit"
        case emptyAnswer = "empty-answer"
    }

    package var kind: Kind
    /// Tool calls run, and the cap the turn had.
    package var calls: Int
    package var cap: Int
    /// The computer action whose failure stopped every later computer action in the turn; nil when none did.
    package var latchedBy: String?
    /// That action was refused (by a guard, or the person said no), and no computer action really failed.
    package var latchedByRefusal: Bool
    /// The first computer action the refusal kept from running that could have changed something; a look isn't one.
    package var blockedAction: String?
    /// Model turns as the Claude Code CLI counts them (`num_turns`), when it said.
    package var modelTurns: Int?

    package init(kind: Kind, calls: Int, cap: Int, latchedBy: String? = nil, latchedByRefusal: Bool = false, blockedAction: String? = nil,
                 modelTurns: Int? = nil) {
        self.kind = kind
        self.calls = calls
        self.cap = cap
        self.latchedBy = latchedBy
        self.latchedByRefusal = latchedByRefusal
        self.blockedAction = blockedAction
        self.modelTurns = modelTurns
    }

    /// The computer actions that only look.
    package static let looks: Set<String> = ["screenshot", "zoom", "cursor_position", "wait"]

    /// A computer action came back as an error. A real failure counts over a refusal, whichever came first.
    package mutating func computerActionFailed(_ name: String, refused: Bool) {
        guard latchedBy == nil || (latchedByRefusal && !refused) else { return }
        latchedBy = name
        latchedByRefusal = refused
    }

    /// A computer action didn't run, because of an earlier one.
    package mutating func computerActionBlocked(_ name: String) {
        if latchedByRefusal, blockedAction == nil, !Self.looks.contains(name) { blockedAction = name }
    }

    /// One log line, e.g. "turn: ended answer, 23 of 40 tool calls, 24 model turns, computer actions stopped after left_click failed".
    package var line: String {
        var parts = ["turn: ended \(kind.rawValue)", "\(calls) of \(cap) tool calls"]
        if let modelTurns { parts.append("\(modelTurns) model turns") }
        if let latchedBy { parts.append("computer actions stopped after \(latchedBy) \(latchedByRefusal ? "was refused" : "failed")") }
        if latchedByRefusal, let blockedAction { parts.append("\(blockedAction) not run") }
        return parts.joined(separator: ", ")
    }
}

/// A tool's result: plain text, or content blocks (e.g. an image) for the model.
/// The untyped content shares the transitional wire representation above.
package struct ToolResult {
    package var content: Any          // String or [[String: Any]] blocks
    package var isError: Bool
    /// The error is a no, not a failure: a guard or the person refused the step, so it wasn't done.
    package var refused = false

    package init(content: Any, isError: Bool = false) {
        self.content = content
        self.isError = isError
    }

    package static func text(_ s: String, isError: Bool = false) -> ToolResult { ToolResult(content: s, isError: isError) }
    package static func refusal(_ s: String) -> ToolResult {
        var result = ToolResult(content: s, isError: true)
        result.refused = true
        return result
    }
    package static func blocks(_ b: [[String: Any]]) -> ToolResult { ToolResult(content: b) }
}

package typealias ToolExecutor = (_ name: String, _ input: [String: Any], _ toolset: String?) async -> ToolResult
