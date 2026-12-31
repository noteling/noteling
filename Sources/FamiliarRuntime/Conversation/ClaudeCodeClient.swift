import Foundation
import FamiliarContracts

/// Runs the user's unmodified, signed-in Claude Code executable. Noteling owns
/// conversation history and all tools; the CLI owns authentication and its loop.
package final class ClaudeCodeClient: ConversationClient, ModelSwitchable, StreamsText {
    package var effort: String
    /// Empty = Claude Code's own default model.
    package var model: String
    package var maxTokens: Int
    package var maxToolRounds = 8
    package var shouldStop: () -> Bool = { false }
    package var requestTimeout: TimeInterval = 300
    /// Set while someone watches the answer being written: the CLI then sends its partial messages, read as they come.
    package var onText: ((String) -> Void)?
    /// Gets one line when each turn ends (`TurnEnd.line`): codes and counts only.
    package var logger: (String) -> Void = { _ in }
    /// Gets one line per Claude Code start: the ms from spawn to its first usable response (a tool request, written
    /// words or the finished answer) and whether a question's page read was still running at spawn. Kinds, ms and
    /// booleans only. Apart from `logger` so each turn's end stays its one `TurnEnd` line.
    package var startLogger: (String) -> Void = { _ in }
    /// Whether a question's page read is running right now, asked once at spawn for the start line; tests replace it.
    package var pageReadRunning: () -> Bool = { PageReads.shared.running }
    /// The shell that runs a request's clean-up process (#481); tests replace it.
    package var cleanupShell = "/bin/sh"
    /// Claude Code executables too old for `--include-partial-messages`: their answers arrive whole.
    private static let withoutPartials = LockedPaths()
    private let options: ClaudeCodeOptions
    private let pythonRuntime: PythonRuntime

    package init(options: ClaudeCodeOptions, pythonRuntime: PythonRuntime) {
        self.options = options
        self.pythonRuntime = pythonRuntime
        effort = options.effort
        model = options.model
        maxTokens = options.maxTokens
    }

    package static func executable(path: String) -> String? {
        let fm = FileManager.default
        let specified = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let home = fm.homeDirectoryForCurrentUser.path
        let directories = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").components(separatedBy: ":")
        if !specified.isEmpty {
            let expanded = (specified as NSString).expandingTildeInPath
            if expanded.contains("/") { return fm.isExecutableFile(atPath: expanded) ? expanded : nil }
            return directories.map { URL(fileURLWithPath: $0).appendingPathComponent(expanded).path }
                .first { fm.isExecutableFile(atPath: $0) }
        }
        return directories.map { URL(fileURLWithPath: $0).appendingPathComponent("claude").path }
            .first { fm.isExecutableFile(atPath: $0) }
    }

    /// Never inspect or export credentials: ask the installed CLI about its login.
    package static func authenticationStatus(path: String) async -> String {
        guard let executable = executable(path: path) else { return "Claude Code not found. Install it, or set its executable path." }
        do {
            let workspace = try CLIWorkspace()
            defer { workspace.close() }
            let process = try workspace.process(executable: executable,
                                                arguments: ["auth", "status", "--json"], environment: environment())
            defer { stop(process) }
            try process.run()
            let deadline = Date().addingTimeInterval(15)
            while process.isRunning {
                if Task.isCancelled || Date() > deadline {
                    stop(process)
                    return "Claude Code login check timed out. Try claude auth status in Terminal."
                }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            let output = try Data(contentsOf: workspace.output)
            guard let status = try? JSONSerialization.jsonObject(with: output) as? [String: Any] else {
                return "Could not check login. Update Claude Code and run claude auth login in Terminal."
            }
            guard status["loggedIn"] as? Bool == true else { return "Not signed in. Run claude auth login in Terminal." }
            let method = status["authMethod"] as? String ?? ""
            if method == "claude.ai" {
                let plan = status["subscriptionType"] as? String ?? ""
                let label = ["free", "pro", "max", "team", "enterprise"].contains(plan.lowercased()) ? " (\(plan.capitalized))" : ""
                return "Signed in to Claude\(label). Uses your plan's allowance."
            }
            return "Claude Code is signed in using \(method == "api_key" ? "an API key" : "its configured account"). For a Claude plan, run claude auth login."
        } catch {
            return "Could not check Claude Code login. Run claude auth status in Terminal."
        }
    }

    package func converse(system: String, tools: [[String: Any]], messages: inout [[String: Any]],
                  executor: @escaping ToolExecutor, onStatus: @escaping (String) -> Void) async throws -> ClaudeReply {
        // How the turn ended, logged once whichever way it leaves (codes and counts only).
        var toolCalls = 0
        var latch = TurnEnd(kind: .failed, calls: 0, cap: 0)   // only which computer action stopped the later ones
        var endKind = TurnEnd.Kind.failed
        var modelTurns: Int?
        var logsEnd = true
        func ended() -> TurnEnd {
            var end = latch
            end.kind = endKind; end.calls = toolCalls; end.cap = maxToolRounds; end.modelTurns = modelTurns
            return end
        }
        defer { if logsEnd { logger(ended().line) } }
        guard let executable = Self.executable(path: options.executablePath) else {
            throw ClaudeError(message: "Claude Code was not found. Install it, sign in with claude auth login, then set its path in Noteling Settings if needed.")
        }
        let workspace = try CLIWorkspace(shell: cleanupShell)
        defer { workspace.close() }
        if let why = workspace.unguarded { startLogger("cli: no clean-up process for this request (\(why)); a crash would leave it running") }
        let bindings = Self.toolBindings(tools)
        let byName = Dictionary(uniqueKeysWithValues: bindings.map { ($0.name, $0) })
        try workspace.writeJSON(bindings.map(\.definition), to: "tools.json")
        let mcp: [String: Any]
        if bindings.isEmpty {
            mcp = ["mcpServers": [String: Any]()]
        } else {
            let helper = pythonRuntime.helpers.appendingPathComponent("claude_mcp.py").path
            guard FileManager.default.fileExists(atPath: helper) else {
                throw ClaudeError(message: "Noteling's Claude Code tool bridge is missing. Rebuild or reinstall Noteling.")
            }
            let command: String
            let args: [String]
            if let uv = pythonRuntime.uv {
                command = uv
                args = ["run", "--no-project", "--quiet", helper, workspace.root.path]
            } else if let python = pythonRuntime.python {
                command = python
                args = [helper, workspace.root.path]
            } else {
                throw ClaudeError(message: "Claude Code tools need Noteling's bundled uv or Python 3. Reinstall Noteling or install uv.")
            }
            mcp = ["mcpServers": ["noteling": ["type": "stdio", "command": command, "args": args]]]
        }
        try workspace.writeJSON(mcp, to: "mcp.json")
        var input = try JSONSerialization.data(withJSONObject: Self.inputMessage(messages: messages))
        input.append(0x0a)
        try workspace.write(input, to: "input.jsonl")

        var args = ["--print", "--verbose", "--input-format", "stream-json", "--output-format", "stream-json",
                    "--no-session-persistence", "--tools", "", "--disable-slash-commands", "--no-chrome",
                    "--setting-sources", "", "--settings", "{\"disableAllHooks\":true}",
                    "--strict-mcp-config", "--mcp-config", workspace.root.appendingPathComponent("mcp.json").path,
                    "--permission-mode", "dontAsk", "--max-turns", String(max(1, maxToolRounds + 1)),
                    "--system-prompt", system + "\n\nYou are running inside Noteling. Use only the supplied Noteling tools. Tool names are prefixed with mcp__noteling__; computer actions are named computer__screenshot, computer__left_click, etc. Earlier conversation is historical context. Answer the latest user request."]
        if !bindings.isEmpty { args += ["--allowedTools", "mcp__noteling__*"] }
        let model = self.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !model.isEmpty { args += ["--model", model] }
        if !effort.isEmpty { args += ["--effort", effort == "low" ? "low" : effort == "medium" ? "medium" : "high"] }
        let partials = onText != nil && !Self.withoutPartials.contains(executable)
        if partials { args += ["--include-partial-messages"] }
        var environment = Self.environment()
        environment["CLAUDE_CODE_MAX_OUTPUT_TOKENS"] = String(max(256, maxTokens))
        let process = try workspace.process(executable: executable, arguments: args, environment: environment,
                                            input: workspace.root.appendingPathComponent("input.jsonl"))
        var pending: PendingCLITool?
        defer {
            pending?.task.cancel()
            Self.stop(process)
        }
        // The start line: ms from spawn to the first usable response, once, whichever comes first.
        let readingAtSpawn = pageReadRunning()
        let spawned = DispatchTime.now().uptimeNanoseconds
        var answered = false
        func firstResponse(_ kind: String) {
            guard !answered else { return }
            answered = true
            let ms = (DispatchTime.now().uptimeNanoseconds &- spawned) / 1_000_000
            startLogger("cli: start first=\(kind) ms=\(ms) page_read_running=\(readingAtSpawn)")
        }
        do {
            do { try process.run() } catch {
                throw ClaudeError(message: "Could not start Claude Code. Check its executable path in Noteling Settings.")
            }
            defer { firstResponse("none") }   // stopped, cancelled or timed out before any response
            CLIChildren.add(process)   // #320: stopped with the app's quit, which never reaches this turn's defer
            onStatus("Thinking with Claude Code…")
            let deadline = Date().addingTimeInterval(requestTimeout)
            var partial = partials ? CLIPartials(output: workspace.output) : nil
            while process.isRunning {
                if Task.isCancelled { throw CancellationError() }
                if shouldStop() {
                    if let pending { Self.appendResult(.text("Stopped by the user.", isError: true), pending: pending, messages: &messages) }
                    pending?.task.cancel()
                    Self.stop(process)
                    if let pending { await pending.task.value }
                    messages.append(["role": "assistant", "content": [["type": "text", "text": "Stopped."]]])
                    endKind = .stopped
                    return ClaudeReply(text: "Stopped.", inputTokens: 0, outputTokens: 0, cacheRead: 0, toolCalls: toolCalls, ended: ended())
                }
                if Date() > deadline {
                    endKind = .timeout
                    // A step still running is answered as interrupted, so the kept history stays valid to resend;
                    // the catch below stops it before the turn ends.
                    if let pending { Self.appendResult(.text(ToolHistory.interruptedText, isError: true), pending: pending, messages: &messages) }
                    // The steps taken so far are in `messages`: the turn is kept and can be continued (#306).
                    throw ConversationCut(ended: ended(), message: "Claude Code timed out, so I stopped here.")
                }
                let outputSize = (try? FileManager.default.attributesOfItem(atPath: workspace.output.path)[.size] as? NSNumber)?.intValue ?? 0
                if outputSize > 64 * 1024 * 1024 { throw ClaudeError(message: "Claude Code returned too much output. Start a new conversation and try a smaller request.") }

                if let active = pending, let result = active.result.take() {
                    Self.appendResult(result, pending: active, messages: &messages)
                    if result.isError && active.binding.toolset == "computer" && !active.blocked {
                        latch.computerActionFailed(active.binding.originalName, refused: result.refused)
                    }
                    try workspace.writeJSON(Self.mcpResult(result), to: "responses/\(active.identifier).json")
                    pending = nil
                    onStatus("Thinking with Claude Code…")
                }
                if pending == nil,
                   let request = try FileManager.default.contentsOfDirectory(at: workspace.requests, includingPropertiesForKeys: nil)
                    .filter({ $0.pathExtension == "json" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).first {
                    firstResponse("tool")
                    let data = try Data(contentsOf: request)
                    try FileManager.default.removeItem(at: request)
                    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let name = json["name"] as? String, let binding = byName[name],
                          let arguments = json["arguments"] as? [String: Any] else {
                        try workspace.writeJSON(Self.mcpResult(.text("Unknown tool or invalid arguments.", isError: true)),
                                                to: "responses/\(request.lastPathComponent)")
                        continue
                    }
                    let identifier = request.deletingPathExtension().lastPathComponent
                    let failed = latch.latchedBy != nil && binding.toolset == "computer"
                    if failed { latch.computerActionBlocked(binding.originalName) }
                    let invalid = !Self.validComputerArguments(arguments, for: binding)
                    if !failed && !invalid && toolCalls >= maxToolRounds {
                        // #319: Claude Code's --max-turns did not hold a turn to the cap (81 calls against 40), so
                        // Noteling counts for itself. The call over the cap doesn't run and isn't kept: the history
                        // holds only the steps that ran, each with its result, so the turn can be kept going.
                        endKind = .toolLimit
                        Self.stop(process)
                        throw ConversationCut(ended: ended(), message: "I used up my \(maxToolRounds) steps before finishing, so I stopped here.")
                    }
                    var use: [String: Any] = ["type": "tool_use", "id": identifier, "name": binding.originalName, "input": arguments]
                    if let toolset = binding.toolset { use["toolset_name"] = toolset }
                    messages.append(["role": "assistant", "content": [use]])
                    let resultBox = CLIToolResultBox()
                    if !failed && !invalid { toolCalls += 1 }
                    onStatus("Running \(binding.originalName.replacingOccurrences(of: "__", with: "/"))…")
                    let task = Task {
                        if Task.isCancelled || self.shouldStop() { resultBox.put(.text("Stopped by the user.", isError: true)); return }
                        if failed { resultBox.put(.text("Not executed: an earlier computer action failed. Stop and explain the failure.", isError: true)); return }
                        if invalid { resultBox.put(.text("Invalid computer action arguments. Stop and explain the failure.", isError: true)); return }
                        resultBox.put(await executor(binding.originalName, arguments, binding.toolset))
                    }
                    pending = PendingCLITool(identifier: identifier, binding: binding, blocked: failed, result: resultBox, task: task)
                }
                if var reading = partial {
                    if let text = reading.read() { firstResponse("text"); onText?(text) }
                    partial = reading
                }
                do { try await Task.sleep(nanoseconds: 40_000_000) } catch { /* Observe cancellation above. */ }
            }
            firstResponse("exit")
            if let pending {
                pending.task.cancel()
                await pending.task.value
                if let result = pending.result.take() { Self.appendResult(result, pending: pending, messages: &messages) }
            }
            try Task.checkCancellation()

            let stdout = try Data(contentsOf: workspace.output)
            let events = String(decoding: stdout, as: UTF8.self).split(separator: "\n").compactMap { line -> [String: Any]? in
                guard let data = line.data(using: .utf8) else { return nil }
                return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            }
            guard let result = events.last(where: { $0["type"] as? String == "result" }) else {
                let stderr = (try? String(contentsOf: workspace.errorOutput, encoding: .utf8)) ?? ""
                if partials, (String(decoding: stdout, as: UTF8.self) + stderr).contains("include-partial-messages") {
                    // An older Claude Code: the answer comes whole from now on.
                    Self.withoutPartials.insert(executable)
                    logsEnd = false   // the turn asked again logs its own end
                    return try await converse(system: system, tools: tools, messages: &messages, executor: executor, onStatus: onStatus)
                }
                throw ClaudeError(message: Self.failureMessage(String(decoding: stdout, as: UTF8.self) + stderr))
            }
            modelTurns = result["num_turns"] as? Int
            guard process.terminationStatus == 0, result["is_error"] as? Bool != true,
                  result["subtype"] as? String == "success" else {
                if result["subtype"] as? String == "error_max_turns" {
                    endKind = .toolLimit
                    throw ConversationCut(ended: ended(), message: "I used up my \(maxToolRounds) steps before finishing, so I stopped here.")
                }
                throw ClaudeError(message: Self.failureMessage(String(decoding: stdout, as: UTF8.self)))
            }
            let answer = result["result"] as? String ?? ""
            guard !answer.isEmpty else { endKind = .emptyAnswer; throw ClaudeError(message: "Claude Code returned an empty answer. Try again.") }
            let usage = result["usage"] as? [String: Any] ?? [:]
            let read = usage["cache_read_input_tokens"] as? Int ?? 0
            let created = usage["cache_creation_input_tokens"] as? Int ?? 0
            messages.append(["role": "assistant", "content": [["type": "text", "text": answer]]])
            endKind = .answer
            return ClaudeReply(text: answer,
                               inputTokens: (usage["input_tokens"] as? Int ?? 0) + read + created,
                               outputTokens: usage["output_tokens"] as? Int ?? 0, cacheRead: read, toolCalls: toolCalls, ended: ended())
        } catch {
            if error is CancellationError { endKind = .cancelled }
            Self.stop(process)
            pending?.task.cancel()
            // Existing native/script executors have their own bounded work.
            // Drain it before ending the turn so a stopped turn cannot act later.
            if let pending { await pending.task.value }
            throw error
        }
    }

    /// Preserve the CLI's normal login while excluding API/gateway/provider and
    /// nested-session overrides inherited from an app launcher or development shell.
    static func environment(_ source: [String: String] = ProcessInfo.processInfo.environment,
                            rule: LauncherEnvironment.Rule = LauncherEnvironment.current) -> [String: String] {
        var env = LauncherEnvironment.stripped(source, rule: rule).filter {   // #395: and no handle in an override home
            !$0.key.hasPrefix("ANTHROPIC_") && !$0.key.hasPrefix("CLAUDE_CODE_") && $0.key != "CLAUDECODE"
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["PATH"] = [env["PATH"] ?? "", "\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"].joined(separator: ":")
        env["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
        return env
    }

    static func inputMessage(messages: [[String: Any]]) -> [String: Any] {
        var content: [[String: Any]] = []
        if messages.count > 1 {
            let history = messages.dropLast().map { message in
                "\(message["role"] as? String ?? "user"):\n\(historyText(message["content"]))"
            }.joined(separator: "\n\n")
            content.append(["type": "text", "text": "Earlier conversation (historical context):\n\(history)\n\nLatest user request follows:"])
        }
        if let latest = messages.last {
            if let text = latest["content"] as? String { content.append(["type": "text", "text": text]) }
            else if let blocks = latest["content"] as? [[String: Any]] {
                for block in blocks {
                    if block["type"] as? String == "text", let text = block["text"] as? String {
                        content.append(["type": "text", "text": text])
                    } else if block["type"] as? String == "image", let source = block["source"] as? [String: Any] {
                        content.append(["type": "image", "source": source])
                    } else {
                        let text = historyText([block])
                        if !text.isEmpty { content.append(["type": "text", "text": text]) }
                    }
                }
            }
        }
        if content.isEmpty { content = [["type": "text", "text": "Hello."]] }
        return ["type": "user", "message": ["role": "user", "content": content], "parent_tool_use_id": NSNull(), "session_id": ""]
    }

    private static func historyText(_ value: Any?) -> String {
        if let text = value as? String { return text }
        guard let blocks = value as? [[String: Any]] else { return "" }
        return blocks.compactMap { block -> String? in
            switch block["type"] as? String {
            case "text": return block["text"] as? String
            case "tool_use":
                let input = (try? JSONSerialization.data(withJSONObject: block["input"] ?? [:], options: [.sortedKeys])) ?? Data()
                return "Tool \(block["name"] as? String ?? "tool"): \(String(decoding: input, as: UTF8.self))"
            case "tool_result": return "Tool result: \(historyText(block["content"]))"
            case "image": return "[Earlier screenshot omitted; take a fresh screenshot if needed.]"
            default: return nil // Thinking/signature blocks belong to the previous API session.
            }
        }.joined(separator: "\n")
    }

    static func mcpResult(_ result: ToolResult) -> [String: Any] {
        let content: [[String: Any]]
        if let text = result.content as? String { content = [["type": "text", "text": text]] }
        else if let blocks = result.content as? [[String: Any]] {
            content = blocks.compactMap { block in
                if block["type"] as? String == "text", let text = block["text"] as? String { return ["type": "text", "text": text] }
                if block["type"] as? String == "image", let source = block["source"] as? [String: Any],
                   source["type"] as? String == "base64", let data = source["data"] as? String,
                   let mime = source["media_type"] as? String { return ["type": "image", "data": data, "mimeType": mime] }
                return nil
            }
        } else { content = [["type": "text", "text": "Tool returned no supported content."]] }
        return ["content": content, "isError": result.isError]
    }

    private static func appendResult(_ result: ToolResult, pending: PendingCLITool, messages: inout [[String: Any]]) {
        var block: [String: Any] = ["type": "tool_result", "tool_use_id": pending.identifier, "content": result.content, "is_error": result.isError]
        if let toolset = pending.binding.toolset { block["toolset_name"] = toolset }
        messages.append(["role": "user", "content": [block]])
    }

    private static func failureMessage(_ output: String) -> String {
        let text = output.lowercased()
        if ["not logged in", "authentication", "oauth", "invalid api key", "please run /login"].contains(where: text.contains) {
            return "Claude Code needs a valid login. Run claude auth login in Terminal, then try again."
        }
        if ["rate_limit", "rate limit", "usage limit", "hit your limit"].contains(where: text.contains) {
            return "Your Claude Code usage limit was reached. Wait for your plan's allowance to reset, or switch to API mode."
        }
        if ["unknown option", "unknown command", "unrecognized option"].contains(where: text.contains) {
            return "This Claude Code version is too old. Run claude update in Terminal and try again."
        }
        return "Claude Code could not complete the request. Check your connection and run claude auth status in Terminal, then try again."
    }

    /// #298 generic path (Quill event-c8ef4d31): one plain model call, no tools, one turn, through the tracked CLI child
    /// path (CLIWorkspace with owner.pid, CLIChildren), killed at `timeout`. The answer text, or nil on any failure.
    package func oneShot(prompt: String, system: String, timeout: TimeInterval) -> String? {
        guard let executable = Self.executable(path: options.executablePath), let workspace = try? CLIWorkspace() else { return nil }
        defer { workspace.close() }
        do {
            try workspace.writeJSON(["mcpServers": [String: Any]()], to: "mcp.json")
            try workspace.write(Data(prompt.utf8), to: "input.txt")
        } catch { return nil }
        var args = ["--print", "--output-format", "text", "--no-session-persistence", "--tools", "",
                    "--disable-slash-commands", "--no-chrome", "--setting-sources", "", "--settings", "{\"disableAllHooks\":true}",
                    "--strict-mcp-config", "--mcp-config", workspace.root.appendingPathComponent("mcp.json").path,
                    "--permission-mode", "dontAsk", "--max-turns", "1", "--system-prompt", system]
        let model = self.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !model.isEmpty { args += ["--model", model] }
        guard let process = try? workspace.process(executable: executable, arguments: args, environment: Self.environment(),
                                                   input: workspace.root.appendingPathComponent("input.txt")) else { return nil }
        do { try process.run() } catch { return nil }
        CLIChildren.add(process)   // #320: stopped with the app's quit as well as here
        defer { Self.stop(process) }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning {
            if Date() > deadline { return nil }
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard process.terminationStatus == 0, let data = try? Data(contentsOf: workspace.output) else { return nil }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// #320: by the group recorded at launch (CLIChildren.signal), so a SIGKILL doesn't leave Claude Code's tool helpers
    /// running, even when Claude Code itself has already exited.
    private static func stop(_ process: Process) {
        guard CLIChildren.isAlive(process) else { CLIChildren.remove(process); return }
        CLIChildren.signal(process, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
            if CLIChildren.isAlive(process) { CLIChildren.signal(process, SIGKILL) }
            CLIChildren.remove(process)
        }
    }

    static func toolBindings(_ definitions: [[String: Any]]) -> [CLIToolBinding] {
        var result: [CLIToolBinding] = []
        var used = Set<String>()
        let hasComputer = definitions.contains { ($0["type"] as? String)?.hasPrefix("computer_toolset_") == true }
        let reserved = hasComputer ? Set(computerBindings.map(\.name)) : []
        for definition in definitions {
            if (definition["type"] as? String)?.hasPrefix("computer_toolset_") == true {
                for binding in computerBindings where used.insert(binding.name).inserted { result.append(binding) }
                continue
            }
            guard let original = definition["name"] as? String else { continue }
            var name = original
            if name.isEmpty || name.count > 64 || name.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) == nil || used.contains(name) || reserved.contains(name) {
                name = "familiar_tool_\(result.count)"
                while used.contains(name) { name += "_" }
            }
            used.insert(name)
            result.append(CLIToolBinding(name: name, originalName: original, toolset: nil,
                                         definition: ["name": name, "description": definition["description"] as? String ?? original,
                                                      "inputSchema": definition["input_schema"] ?? ["type": "object", "properties": [:]]]))
        }
        return result
    }

    /// MCP transports schemas but does not enforce them. Validate the native
    /// computer subset here before numeric conversions or any input events.
    static func validComputerArguments(_ arguments: [String: Any], for binding: CLIToolBinding) -> Bool {
        guard binding.toolset == "computer" else { return true }
        guard let schema = binding.definition["inputSchema"] as? [String: Any] else { return false }
        return matches(arguments, schema: schema)
    }

    private static func matches(_ value: Any, schema: [String: Any]) -> Bool {
        switch schema["type"] as? String {
        case "object":
            guard let object = value as? [String: Any], let properties = schema["properties"] as? [String: Any] else { return false }
            let required = schema["required"] as? [String] ?? []
            guard required.allSatisfy({ object[$0] != nil }) else { return false }
            for (name, value) in object {
                guard let property = properties[name] as? [String: Any], matches(value, schema: property) else { return false }
            }
            return true
        case "array":
            guard let array = value as? [Any], let items = schema["items"] as? [String: Any],
                  array.count >= (schema["minItems"] as? Int ?? 0), array.count <= (schema["maxItems"] as? Int ?? Int.max) else { return false }
            return array.allSatisfy { matches($0, schema: items) }
        case "string":
            guard let text = value as? String else { return false }
            return (schema["enum"] as? [String]).map { $0.contains(text) } ?? true
        case "integer", "number":
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return false }
            let double = number.doubleValue
            guard double.isFinite else { return false }
            if schema["type"] as? String == "integer", double.rounded() != double { return false }
            if let minimum = schema["minimum"] as? NSNumber, double < minimum.doubleValue { return false }
            if let maximum = schema["maximum"] as? NSNumber, double > maximum.doubleValue { return false }
            return true
        default: return false
        }
    }

    private static var computerBindings: [CLIToolBinding] {
        let coordinate: [String: Any] = ["type": "array", "items": ["type": "number", "minimum": 0, "maximum": 100_000], "minItems": 2, "maxItems": 2,
                                         "description": "[x,y] in screenshot pixels"]
        let text: [String: Any] = ["type": "string"]
        let duration: [String: Any] = ["type": "number", "minimum": 0, "maximum": 30]
        var definitions: [(String, String, [String: Any], [String])] = [
            ("screenshot", "Capture the display before choosing coordinates.", [:], []),
            ("zoom", "Zoom into a screenshot region [left,top,right,bottom] in screenshot pixels.",
             ["region": ["type": "array", "items": ["type": "number", "minimum": 0, "maximum": 100_000], "minItems": 4, "maxItems": 4]], ["region"]),
            ("mouse_move", "Move the mouse to screenshot coordinates.", ["coordinate": coordinate], ["coordinate"]),
            ("left_click_drag", "Drag from start_coordinate to coordinate.", ["start_coordinate": coordinate, "coordinate": coordinate, "text": text], ["start_coordinate", "coordinate"]),
            ("left_mouse_down", "Press the left mouse button at the current cursor.", [:], []),
            ("left_mouse_up", "Release the left mouse button.", [:], []),
            ("cursor_position", "Get the cursor position in screenshot pixels.", [:], []),
            ("scroll", "Scroll at the current or given screenshot coordinate. text optionally specifies modifier keys.",
             ["scroll_direction": ["type": "string", "enum": ["up", "down", "left", "right"]], "scroll_amount": ["type": "integer", "minimum": 1, "maximum": 100], "coordinate": coordinate, "text": text], ["scroll_direction", "scroll_amount"]),
            ("type", "Type text into the focused control.", ["text": text], ["text"]),
            ("key", "Press a key or combination, e.g. Return, Tab, cmd+c; repeat optionally repeats it.", ["text": text, "repeat": ["type": "integer", "minimum": 1, "maximum": 100]], ["text"]),
            ("hold_key", "Hold a key or combination for up to 30 seconds.", ["text": text, "duration": duration], ["text", "duration"]),
            ("wait", "Wait up to 30 seconds.", ["duration": duration], ["duration"]),
        ]
        for name in ["left_click", "right_click", "middle_click", "double_click", "triple_click"] {
            definitions.append((name, "\(name.replacingOccurrences(of: "_", with: " ").capitalized) at screenshot coordinates or the current cursor. text optionally specifies modifier keys.", ["coordinate": coordinate, "text": text], []))
        }
        return definitions.map { name, description, properties, required in
            let exposed = "computer__\(name)"
            return CLIToolBinding(name: exposed, originalName: name, toolset: "computer",
                                  definition: ["name": exposed, "description": description,
                                               "inputSchema": ["type": "object", "properties": properties, "required": required, "additionalProperties": false]])
        }
    }
}

struct CLIToolBinding {
    let name: String
    let originalName: String
    let toolset: String?
    let definition: [String: Any]
}

private struct PendingCLITool {
    let identifier: String
    let binding: CLIToolBinding
    /// An earlier computer action stopped this one before it ran.
    let blocked: Bool
    let result: CLIToolResultBox
    let task: Task<Void, Never>
}

private final class CLIToolResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var result: ToolResult?
    func put(_ value: ToolResult) { lock.lock(); result = value; lock.unlock() }
    func take() -> ToolResult? { lock.lock(); defer { lock.unlock() }; defer { result = nil }; return result }
}

/// Writes a file only its owner can read, complete and with its final permissions when it appears. Nothing touches it
/// after that: the tool bridge may read and delete a reply at once (#407).
package enum OwnerOnlyFile {
    package static func write(_ data: Data, to destination: URL) throws {
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            try data.write(to: temporary, options: [.withoutOverwriting])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
            guard rename(temporary.path, destination.path) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: destination.path])
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }
}

/// Files avoid pipe buffer deadlocks for large screenshots. Nothing is retained
/// after the turn, and even temporary input/output is accessible only to its owner.
private final class CLIWorkspace {
    let root: URL
    var requests: URL { root.appendingPathComponent("requests") }
    var output: URL { root.appendingPathComponent("output.jsonl") }
    var errorOutput: URL { root.appendingPathComponent("error.txt") }
    private var handles: [FileHandle] = []
    private var cleanup: CLIRequestGuard?
    /// Why this folder has no clean-up process of its own (#481); the turn runs all the same.
    private(set) var unguarded: String?

    init(shell: String = "/bin/sh") throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(CLIWorkspaceSweep.prefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            for name in ["requests", "responses"] {
                try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            }
            try CLIWorkspaceSweep.recordOwner(in: root)   // #320: a later launch removes the folder only once we are over
            // #481: before anything of the request is written here.
            do { cleanup = try CLIRequestGuard(folder: root, shell: shell) } catch { unguarded = "code \((error as NSError).code)" }
        } catch { try? FileManager.default.removeItem(at: root); throw error }
    }

    func write(_ data: Data, to name: String) throws { try OwnerOnlyFile.write(data, to: root.appendingPathComponent(name)) }

    func writeJSON(_ object: Any, to name: String) throws { try write(JSONSerialization.data(withJSONObject: object), to: name) }

    func process(executable: String, arguments: [String], environment: [String: String], input: URL? = nil) throws -> Process {
        try write(Data(), to: "output.jsonl")
        try write(Data(), to: "error.txt")
        let out = try FileHandle(forWritingTo: output), err = try FileHandle(forWritingTo: errorOutput)
        handles += [out, err]
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = root
        process.standardOutput = out
        process.standardError = err
        if let input {
            let handle = try FileHandle(forReadingFrom: input)
            handles.append(handle)
            process.standardInput = handle
        } else { process.standardInput = FileHandle.nullDevice }
        return process
    }

    func close() {
        for handle in handles { try? handle.close() }
        handles.removeAll()
        try? FileManager.default.removeItem(at: root)
        cleanup?.close()   // after the folder: two deletions at once could make ours fail halfway
    }
    deinit { close() }
}

/// Reads the CLI's output file as it grows and keeps the answer being written: `--include-partial-messages` lines carry
/// the Messages API's stream events, one message per model turn.
package struct CLIPartials {
    private let handle: FileHandle?
    private var buffer = Data()
    private var stream = MessageStream()
    private var last = ""

    package init(output: URL) { handle = try? FileHandle(forReadingFrom: output) }

    /// The text so far when it changed since the last read; nil otherwise.
    package mutating func read() -> String? {
        guard let handle else { return nil }
        buffer.append(handle.availableData)
        var changed = false
        while let end = buffer.firstIndex(of: 0x0a) {
            let line = buffer[buffer.startIndex..<end]
            buffer.removeSubrange(buffer.startIndex...end)
            changed = take(line) || changed
        }
        guard changed, stream.text != last else { return nil }
        last = stream.text
        return last
    }

    /// One output line; true when it changed the text.
    mutating func take<Line: DataProtocol>(_ line: Line) -> Bool {
        guard let json = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
              json["type"] as? String == "stream_event", let event = json["event"] as? [String: Any] else { return false }
        if event["type"] as? String == "message_start" { stream = MessageStream() }   // a new turn starts empty
        let changed = (try? stream.apply(event: event)) ?? false
        return changed || (event["type"] as? String == "message_start" && !last.isEmpty)
    }
}

/// A set of executable paths shared across turns.
final class LockedPaths: @unchecked Sendable {
    private let lock = NSLock()
    private var paths = Set<String>()
    func contains(_ path: String) -> Bool { lock.lock(); defer { lock.unlock() }; return paths.contains(path) }
    func insert(_ path: String) { lock.lock(); paths.insert(path); lock.unlock() }
}

/// Page reads for a question in flight, counted only so a Claude Code start can log whether one was still running
/// when it was spawned (log only; nothing waits on it).
package final class PageReads: @unchecked Sendable {
    package static let shared = PageReads()
    private let lock = NSLock()
    private var count = 0
    package func begin() { lock.lock(); count += 1; lock.unlock() }
    package func end() { lock.lock(); count = max(0, count - 1); lock.unlock() }
    package var running: Bool { lock.lock(); defer { lock.unlock() }; return count > 0 }
}
