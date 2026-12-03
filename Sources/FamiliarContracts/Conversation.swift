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
    /// Model turns as the Claude Code CLI counts them (`num_turns`), when it said.
    package var modelTurns: Int?

    package init(kind: Kind, calls: Int, cap: Int, latchedBy: String? = nil, modelTurns: Int? = nil) {
        self.kind = kind
        self.calls = calls
        self.cap = cap
        self.latchedBy = latchedBy
        self.modelTurns = modelTurns
    }

    /// One log line, e.g. "turn: ended answer, 23 of 40 tool calls, 24 model turns, computer actions stopped after left_click failed".
    package var line: String {
        var parts = ["turn: ended \(kind.rawValue)", "\(calls) of \(cap) tool calls"]
        if let modelTurns { parts.append("\(modelTurns) model turns") }
        if let latchedBy { parts.append("computer actions stopped after \(latchedBy) failed") }
        return parts.joined(separator: ", ")
    }
}

/// A tool's result: plain text, or content blocks (e.g. an image) for the model.
/// The untyped content shares the transitional wire representation above.
package struct ToolResult {
    package var content: Any          // String or [[String: Any]] blocks
    package var isError: Bool

    package init(content: Any, isError: Bool = false) {
        self.content = content
        self.isError = isError
    }

    package static func text(_ s: String, isError: Bool = false) -> ToolResult { ToolResult(content: s, isError: isError) }
    package static func blocks(_ b: [[String: Any]]) -> ToolResult { ToolResult(content: b) }
}

package typealias ToolExecutor = (_ name: String, _ input: [String: Any], _ toolset: String?) async -> ToolResult
