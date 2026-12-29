import Foundation
import FamiliarContracts

/// Raw HTTP client for the Claude Messages API with a manual tool-use loop.
package final class ClaudeClient: ConversationClient, ModelSwitchable, StreamsText {
    package var apiKey: String
    package var model: String
    package var effort: String
    package var maxTokens: Int
    package var baseURL: URL
    package var extraHeaders: [String: String]
    /// Headers made right before each request, for a value that changes while the client lives, such as a gateway's
    /// short-lived token. They are sent over `extraHeaders`. `fresh` asks for them again, after the gateway turned the
    /// last ones down (401 or 403): once per request. A throw ends the turn with its message.
    package var refreshHeaders: ((_ fresh: Bool) async throws -> [String: String])?
    package var maxToolRounds = 8
    /// Server-side refusal fallbacks (the `fallbacks` field and its beta header) exist only on Anthropic's own API.
    /// Gateways and cloud platforms reject them, so they are sent only to api.anthropic.com.
    package var serverFallbacks: Bool
    /// Refusal fallbacks are for the current Opus, Sonnet and Fable models; a Haiku turn (a fast pen model) goes without.
    package var fallbacksApply: Bool { serverFallbacks && !model.lowercased().hasPrefix("claude-haiku") }
    /// Set while someone watches the answer being written: each request then streams, and this gets the text so far.
    package var onText: ((String) -> Void)?
    /// Checked before every tool round; when true the loop ends gracefully (pending tool calls get an error result).
    package var shouldStop: () -> Bool = { false }
    /// Seconds to wait before each retry of a dropped connection or a busy server. Resending is safe: the Messages
    /// call has no side effects, and tools only run here after a reply arrives.
    package var retryDelays: [Double] = [0.5, 2]
    /// A reply cut off inside a tool call can't be used, so it is asked again with double the room, up to this.
    package var maxTokensCeiling = 32_000
    /// Ends a reply that ran out of room, so the person knows it's incomplete.
    package static let cutOffNote = "_(answer was cut off)_"

    private static let retryableErrors: Set<URLError.Code> = [.networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed]
    private static let retryableStatuses: Set<Int> = [408, 429, 500, 502, 503, 504, 529]

    private let session: URLSession
    private let logger: (String) -> Void

    package init(options: ClaudeAPIOptions, session: URLSession? = nil,
                 logger: @escaping (String) -> Void = { _ in }) {
        self.apiKey = options.apiKey
        self.model = options.model
        self.effort = options.effort
        self.maxTokens = options.maxTokens
        let baseURL = URL(string: options.baseURL.isEmpty ? "https://api.anthropic.com" : options.baseURL) ?? URL(string: "https://api.anthropic.com")!
        self.baseURL = baseURL
        self.serverFallbacks = baseURL.host?.lowercased() == "api.anthropic.com"
        self.extraHeaders = options.headers
        self.logger = logger
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.default
            // A non-streamed reply arrives all at once; a long one (a full inbox's findings) can take minutes, and
            // Anthropic's SDKs wait ten.
            configuration.timeoutIntervalForRequest = 600
            self.session = URLSession(configuration: configuration)
        }
    }

    /// Runs the conversation until Claude stops calling tools. `messages` is updated in place with every turn.
    package func converse(system: String, tools: [[String: Any]], messages: inout [[String: Any]],
                  executor: @escaping ToolExecutor, onStatus: @escaping (String) -> Void) async throws -> ClaudeReply {
        var totalIn = 0, totalOut = 0, cacheRead = 0, toolCalls = 0
        var rounds = 0
        var budget = maxTokens
        // How the turn ended (#306), as Claude Code reports it: the cap once the summarizing round starts, and the
        // first computer action the batch rule stopped on.
        var capped = false
        var latch = TurnEnd(kind: .failed, calls: 0, cap: 0)   // only which computer action stopped the later ones
        func ended(_ kind: TurnEnd.Kind) -> TurnEnd {
            var end = latch
            end.kind = capped ? .toolLimit : kind; end.calls = toolCalls; end.cap = maxToolRounds
            return end
        }
        while true {
            let json = try await post(system: system, tools: tools, messages: messages, maxTokens: budget)
            let usage = json["usage"] as? [String: Any] ?? [:]
            let read = usage["cache_read_input_tokens"] as? Int ?? 0
            let created = usage["cache_creation_input_tokens"] as? Int ?? 0
            totalIn += (usage["input_tokens"] as? Int ?? 0) + read + created   // total prompt size, all buckets
            totalOut += usage["output_tokens"] as? Int ?? 0
            cacheRead += read

            let stop = json["stop_reason"] as? String ?? ""
            if stop == "refusal" {
                let cat = (json["stop_details"] as? [String: Any])?["category"] as? String ?? "unspecified"
                throw ClaudeError(message: "Claude declined this request (category: \(cat)).")
            }
            var content = json["content"] as? [[String: Any]] ?? []
            if stop == "max_tokens", content.last?["type"] as? String == "tool_use" {
                // Anthropic's advice for a reply cut off inside a tool call: ask again with more room.
                if budget < maxTokensCeiling {
                    let larger = min(budget * 2, maxTokensCeiling)
                    logger("reply cut off inside a tool call at \(budget) tokens; asking again with \(larger)")
                    budget = larger
                    continue
                }
                // Still out of room: an unfinished call can't be answered, so it's left out to keep the history valid.
                content.removeLast()
                if !content.contains(where: { $0["type"] as? String == "text" }) {
                    content.append(["type": "text", "text": "I ran out of room before finishing."])
                }
            }
            if capped, stop == "tool_use" {
                // The summarizing round was the last: tools asked for after it don't run, and they're left out so the
                // history stays valid to send again. Without this the turn never ended.
                content.removeAll { $0["type"] as? String == "tool_use" }
                if !content.contains(where: { $0["type"] as? String == "text" }) {
                    content.append(["type": "text", "text": "I reached the step limit before finishing."])
                }
                messages.append(["role": "assistant", "content": content])
                let text = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
                return ClaudeReply(text: text, inputTokens: totalIn, outputTokens: totalOut, cacheRead: cacheRead, toolCalls: toolCalls,
                                   ended: ended(.toolLimit))
            }
            // Echo the assistant turn back unchanged (including thinking blocks) so tool loops stay valid.
            messages.append(["role": "assistant", "content": content])

            let uses = content.filter { $0["type"] as? String == "tool_use" }
            if stop == "tool_use", !uses.isEmpty {
                let stopped = shouldStop()
                let overBudget = rounds >= maxToolRounds
                if overBudget && !stopped { capped = true }
                rounds += 1
                var results: [[String: Any]] = []
                var computerFailed = false
                for u in uses {
                    let name = u["name"] as? String ?? "?"
                    let id = u["id"] as? String ?? ""
                    let input = u["input"] as? [String: Any] ?? [:]
                    let toolset = u["toolset_name"] as? String
                    var block: [String: Any] = ["type": "tool_result", "tool_use_id": id]
                    if let toolset { block["toolset_name"] = toolset }
                    if stopped || overBudget {
                        block["content"] = stopped ? "Stopped by the user." : "Tool budget exhausted; summarize and stop."
                        block["is_error"] = true
                    } else if toolset == "computer", computerFailed {
                        // Batch rule: run in order, stop at the first failed computer action.
                        latch.computerActionBlocked(name)
                        block["content"] = "Not executed: an earlier computer action in this turn failed."
                        block["is_error"] = true
                    } else {
                        if toolset == nil { onStatus("Running \(name.replacingOccurrences(of: "__", with: "/"))…") }
                        logger("tool call: \(toolset.map { "\($0)." } ?? "")\(name) \(Self.describe(input))")
                        let r = await executor(name, input, toolset)
                        toolCalls += 1
                        block["content"] = r.content
                        if r.isError {
                            block["is_error"] = true
                            if toolset == "computer" {
                                computerFailed = true
                                latch.computerActionFailed(name, refused: r.refused)
                            }
                            logger("tool error: \(toolset.map { "\($0)." } ?? "")\(name): \(Self.errorLine(r.content))")
                        }
                    }
                    results.append(block)
                }
                messages.append(["role": "user", "content": results])
                if stopped {
                    return ClaudeReply(text: "Stopped.", inputTokens: totalIn, outputTokens: totalOut, cacheRead: cacheRead, toolCalls: toolCalls,
                                       ended: ended(.stopped))
                }
                onStatus("Thinking…")
                continue
            }

            var text = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
            if stop == "max_tokens" { text += "\n\n" + Self.cutOffNote }
            return ClaudeReply(text: text, inputTokens: totalIn, outputTokens: totalOut, cacheRead: cacheRead, toolCalls: toolCalls,
                               ended: ended(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .emptyAnswer : .answer))
        }
    }

    /// The history as this request can send it. A step taken with a toolset this request doesn't declare (the computer,
    /// from an earlier turn that could take control, before a card discussion or a watch item's explanation that can't)
    /// goes as a line of text, and so does its result: the API refuses a tool_use naming a toolset it wasn't given. A
    /// rewritten turn leaves its thinking out, since its signature covers the turn as it was. Only what is sent changes;
    /// the conversation keeps every step, so a later turn that can take control sends them as they were.
    package static func fitted(_ messages: [[String: Any]], to tools: [[String: Any]]) -> [[String: Any]] {
        let declared = Set(tools.compactMap { ($0["type"] as? String).flatMap(toolsetFamily) })
        var rewritten = Set<String>()
        return messages.map { message in
            guard let blocks = message["content"] as? [[String: Any]] else { return message }
            var changed = false
            var kept: [[String: Any]] = [], words: [[String: Any]] = []
            for block in blocks {
                let type = block["type"] as? String
                if type == "tool_use", let toolset = block["toolset_name"] as? String, !declared.contains(toolset) {
                    rewritten.insert(block["id"] as? String ?? "")
                    let step = "\(block["name"] as? String ?? "a step") \(describe(block["input"] as? [String: Any] ?? [:]))"
                    kept.append(["type": "text", "text": "[Earlier, with the \(toolset): \(step.trimmingCharacters(in: .whitespaces))]"])
                    changed = true
                } else if type == "tool_result", let id = block["tool_use_id"] as? String, rewritten.contains(id) {
                    words.append(["type": "text", "text": "[What it gave: \(resultWords(block["content"]))]"])
                    changed = true
                } else {
                    kept.append(block)
                }
            }
            guard changed else { return message }
            var content = kept + words   // a results message keeps its remaining tool results first
            if message["role"] as? String == "assistant" {
                content.removeAll { ["thinking", "redacted_thinking"].contains($0["type"] as? String ?? "") }
            }
            var fitted = message
            fitted["content"] = content.isEmpty ? [["type": "text", "text": "[an earlier step]"]] : content
            return fitted
        }
    }

    /// The family a toolset declaration belongs to: "computer_toolset_20260801" is the computer.
    static func toolsetFamily(_ type: String) -> String? {
        type.range(of: "_toolset_").map { String(type[..<$0.lowerBound]) }
    }

    /// A tool result as a few words: its text, and "a screenshot" for an image.
    static func resultWords(_ content: Any?) -> String {
        let text: String
        if let plain = content as? String {
            text = plain
        } else if let blocks = content as? [[String: Any]] {
            text = blocks.map { block in
                block["type"] as? String == "image" ? "a screenshot" : (block["text"] as? String ?? "")
            }.filter { !$0.isEmpty }.joined(separator: " ")
        } else {
            text = ""
        }
        let flat = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        if flat.isEmpty { return "nothing" }
        return flat.count > 300 ? String(flat.prefix(300)) + "…" : flat
    }

    /// A tool's error result as one log line.
    package static func errorLine(_ content: Any) -> String {
        guard let text = content as? String else { return "(non-text result)" }
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        return flat.count > 300 ? String(flat.prefix(300)) + "…" : flat
    }

    /// Short, secret-free description of a tool input for the log.
    package static func describe(_ input: [String: Any]) -> String {
        let s = input.map { k, v in "\(k)=\(String(describing: v).prefix(60))" }.sorted().joined(separator: " ")
        return String(s.prefix(200))
    }

    private func post(system: String, tools: [[String: Any]], messages: [[String: Any]], maxTokens: Int) async throws -> [String: Any] {
        var body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "system": [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]]],
            "messages": Self.fitted(messages, to: tools),
        ]
        if !effort.isEmpty { body["output_config"] = ["effort": effort] }   // Haiku 4.5 takes none
        if fallbacksApply { body["fallbacks"] = "default" }
        if !tools.isEmpty { body["tools"] = tools }
        let streaming = onText != nil
        if streaming { body["stream"] = true }

        var req = URLRequest(url: baseURL.appendingPathComponent("v1/messages"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // A gateway may authenticate through its own header instead (config apiHeaders).
        if !apiKey.isEmpty { req.setValue(apiKey, forHTTPHeaderField: "x-api-key") }
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        if fallbacksApply { req.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta") }
        for (k, v) in extraHeaders { req.setValue(v, forHTTPHeaderField: k) }
        if let refreshHeaders { for (k, v) in try await refreshHeaders(false) { req.setValue(v, forHTTPHeaderField: k) } }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let host = baseURL.host ?? baseURL.absoluteString
        var attempt = 0
        var refreshed = false
        while true {
            attempt += 1
            let started = Date()
            let http: HTTPURLResponse
            let data: Data
            let reply: [String: Any]?
            do {
                (http, data, reply) = try await exchange(req, streaming: streaming)
            } catch let error as URLError where error.code != .cancelled {
                let elapsed = Date().timeIntervalSince(started)
                logger("request to \(host) failed: URLError \(error.code.rawValue) after \(Self.seconds(elapsed)) (attempt \(attempt))")
                if Self.retryableErrors.contains(error.code), attempt <= retryDelays.count {
                    try await Task.sleep(nanoseconds: UInt64(retryDelays[attempt - 1] * 1_000_000_000))
                    continue
                }
                throw ClaudeError(message: Self.explain(error, host: host, elapsed: elapsed, attempts: attempt,
                                                        timeout: session.configuration.timeoutIntervalForRequest))
            }
            if let reply { return reply }
            if [401, 403].contains(http.statusCode), let refreshHeaders, !refreshed {
                // A token kept a little too long: make it again, and send once more.
                refreshed = true
                logger("request to \(host): HTTP \(http.statusCode) (attempt \(attempt)); making its headers again")
                for (k, v) in try await refreshHeaders(true) { req.setValue(v, forHTTPHeaderField: k) }
                continue
            }
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            let msg = (json["error"] as? [String: Any])?["message"] as? String ?? String(data: data, encoding: .utf8) ?? "unknown"
            if Self.retryableStatuses.contains(http.statusCode), attempt <= retryDelays.count {
                let wait = min(Self.retryAfter(http.value(forHTTPHeaderField: "retry-after")) ?? retryDelays[attempt - 1], 30)
                logger("request to \(host): HTTP \(http.statusCode) (attempt \(attempt)); retrying in \(Self.seconds(wait))")
                try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                continue
            }
            throw ClaudeError(message: "API error \(http.statusCode): \(msg)" + (attempt > 1 ? " (tried \(attempt) times)" : ""))
        }
    }

    /// One request: a success's reply, or the HTTP response and its body to judge. Streamed, the reply is put back
    /// together as it arrives (`MessageStream`) and each change to its text goes to `onText`.
    private func exchange(_ req: URLRequest, streaming: Bool) async throws -> (HTTPURLResponse, Data, [String: Any]?) {
        if !streaming {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else { throw ClaudeError(message: "No HTTP response.") }
            guard (200..<300).contains(http.statusCode) else { return (http, data, nil) }
            return (http, data, (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
        }
        let (bytes, resp) = try await session.bytes(for: req)
        guard let http = resp as? HTTPURLResponse else { throw ClaudeError(message: "No HTTP response.") }
        guard (200..<300).contains(http.statusCode) else {
            var data = Data()
            for try await byte in bytes { data.append(byte) }
            return (http, data, nil)
        }
        var stream = MessageStream()
        onText?("")   // a new round starts with nothing written
        for try await line in bytes.lines {
            if try stream.apply(line: line) { onText?(stream.text) }
        }
        guard let message = stream.message else { throw ClaudeError(message: "The answer stopped before it finished. Try again.") }
        return (http, Data(), message)
    }

    /// What someone can act on when Claude can't be reached: where, what happened, how long, and what to try.
    package static func explain(_ error: URLError, host: String, elapsed: TimeInterval, attempts: Int, timeout: TimeInterval) -> String {
        let tries = attempts > 1 ? " (tried \(attempts) times)" : ""
        switch error.code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
            return "This Mac is offline, so Noteling can't reach Claude at \(host). Check your connection and try again."
        case .networkConnectionLost:
            return "The connection to \(host) dropped after \(seconds(elapsed))\(tries). This happens on unstable Wi-Fi, right after sleep, or when a VPN or proxy cuts long requests. Check your connection and try again."
        case .timedOut:
            return "\(host) didn't answer within \(seconds(timeout)). Claude may be busy, or a VPN or proxy is holding the request. Try again, or ask something shorter."
        case .cannotFindHost, .dnsLookupFailed:
            return "Noteling couldn't find \(host)\(tries). Check your connection, or the gateway address in Settings if your company uses one."
        case .cannotConnectToHost:
            return "Noteling couldn't connect to \(host)\(tries). Check your connection, or the gateway address in Settings if your company uses one."
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
             .serverCertificateHasUnknownRoot, .clientCertificateRejected, .clientCertificateRequired:
            return "The secure connection to \(host) failed. A company proxy or network filter may be intercepting it: ask IT, or set your company's gateway in Settings."
        default:
            return "Noteling couldn't reach \(host)\(tries): \(error.localizedDescription) Check your connection and try again."
        }
    }

    /// A Retry-After header in seconds (the HTTP-date form is ignored).
    package static func retryAfter(_ value: String?) -> Double? {
        guard let text = value?.trimmingCharacters(in: .whitespaces), let seconds = Double(text), seconds >= 0 else { return nil }
        return seconds
    }

    private static func seconds(_ value: TimeInterval) -> String {
        value < 10 ? String(format: "%.1f s", value) : "\(Int(value.rounded())) s"
    }
}
