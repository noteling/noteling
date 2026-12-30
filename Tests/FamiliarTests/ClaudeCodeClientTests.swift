import AppKit
import FamiliarContracts
@testable import FamiliarRuntime
import Darwin
import Foundation
import Testing
@testable import Familiar

/// Exercises the process and MCP boundaries with a local fake CLI; no account or model requests.
@Suite(.serialized)
struct ClaudeCodeClientTests {
    @Test
    func testInheritedAPIAndProviderOverridesAreRemovedWhileNormalLoginEnvironmentRemains() {
        let overrides = [
            "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL", "ANTHROPIC_CUSTOM_HEADERS",
            "ANTHROPIC_MODEL", "CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX",
            "CLAUDE_CODE_USE_FOUNDRY", "CLAUDE_CODE_MAX_OUTPUT_TOKENS", "CLAUDECODE",
        ]
        var inherited = Dictionary(uniqueKeysWithValues: overrides.map { ($0, "test-override") })
        inherited["HOME"] = "/test/user"
        inherited["PATH"] = "/test/bin"
        inherited["LANG"] = "en_US.UTF-8"

        let environment = ClaudeCodeClient.environment(inherited)

        for key in overrides { #expect(environment[key] == nil, "Inherited override would change CLI billing or provider: \(key)") }
        #expect(environment["HOME"] == "/test/user")
        #expect(environment["LANG"] == "en_US.UTF-8")
        #expect(environment["PATH"]?.contains("/test/bin") == true)
    }

    @Test
    func testRequestPreservesScreenshotsAndHistoryWithoutSendingAPIConfiguration() async throws {
        let fixture = try FakeClaude(script: #"""
        print(json.dumps({"type": "result", "subtype": "success", "is_error": False,
                          "result": "The highlighted control saves the document.",
                          "usage": {"input_tokens": 10, "output_tokens": 7,
                                    "cache_read_input_tokens": 3, "cache_creation_input_tokens": 2}}))
        """#)
        defer { fixture.remove() }
        var config = fixture.config
        config.apiKey = "API-KEY-MUST-NOT-BE-SENT"
        config.apiBaseURL = "https://gateway-must-not-be-used.example.test"
        config.apiHeaders = ["X-Private": "HEADER-MUST-NOT-BE-SENT"]
        config.env = ["ANTHROPIC_API_KEY": "PACK-KEY-MUST-NOT-BE-SENT"]
        config.model = "API-MODEL-MUST-NOT-BE-SENT"
        config.claudeModel = "sonnet"
        let client = ClaudeCodeClient(config: config)
        let screenshot = "ZmFrZS1zY3JlZW5zaG90"
        var messages: [[String: Any]] = [
            ["role": "user", "content": "How do I save?"],
            ["role": "assistant", "content": [["type": "text", "text": "Use the upper control."]]],
            ["role": "user", "content": [
                ["type": "text", "text": "Do you mean this one?"],
                ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": screenshot]],
            ]],
        ]

        let reply = try await client.converse(system: "Help explain the user's screen.", tools: [], messages: &messages,
                                              executor: { _, _, _ in Issue.record("Unexpected tool call"); return .text("unexpected") },
                                              onStatus: { _ in })

        #expect(reply.text == "The highlighted control saves the document.")
        #expect(reply.inputTokens == 15)
        #expect(reply.outputTokens == 7)
        #expect(reply.cacheRead == 3)
        #expect(reply.toolCalls == 0)
        let capture = try fixture.capture()
        #expect(capture["api_configuration_present"] as? Bool == false)
        let arguments = try #require(capture["args"] as? [String])
        #expect(arguments.contains("sonnet"))
        let allInput = String(decoding: try JSONSerialization.data(withJSONObject: capture), as: UTF8.self)
        for forbidden in [config.apiKey, config.apiBaseURL, "HEADER-MUST-NOT-BE-SENT", "PACK-KEY-MUST-NOT-BE-SENT", config.model] {
            #expect(!(allInput.contains(forbidden)), "CLI request leaked API configuration: \(forbidden)")
        }
        let input = try #require(capture["stdin"] as? String)
        #expect(input.contains("How do I save?"))
        #expect(input.contains("Use the upper control."))
        #expect(input.contains("Do you mean this one?"))
        let events = try input.split(separator: "\n").map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let blockGroups = events.compactMap { ($0?["message"] as? [String: Any])?["content"] as? [[String: Any]] }
        let blocks = try #require(blockGroups.last)
        let source = try #require(blocks.first { $0["type"] as? String == "image" }?["source"] as? [String: Any])
        #expect(source["data"] as? String == screenshot)
        #expect(source["media_type"] as? String == "image/png")
        #expect(messages.last?["role"] as? String == "assistant")
        try fixture.assertWorkingDirectoryRemoved()
    }

    @Test
    func testToolsRunThroughMCPAndPreserveImagesAndErrors() async throws {
        let fixture = try FakeClaude(script: #"""
        config_file = Path(args[args.index("--mcp-config") + 1])
        server = json.loads(config_file.read_text())["mcpServers"]["noteling"]
        bridge_env = os.environ.copy()
        bridge_env.update(server.get("env", {}))
        bridge = subprocess.Popen([server["command"], *server.get("args", [])], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=bridge_env)
        def rpc(identifier, method, params):
            bridge.stdin.write(json.dumps({"jsonrpc": "2.0", "id": identifier, "method": method, "params": params}) + "\n")
            bridge.stdin.flush()
            line = bridge.stdout.readline()
            if not line:
                raise RuntimeError("MCP bridge closed: " + bridge.stderr.read())
            return json.loads(line)
        results = {}
        try:
            results["initialize"] = rpc(1, "initialize", {"protocolVersion": "2024-11-05", "capabilities": {},
                                                         "clientInfo": {"name": "test-cli", "version": "1"}})
            results["list"] = rpc(2, "tools/list", {})
            results["image"] = rpc(3, "tools/call", {"name": "capture_region", "arguments": {"region": "toolbar"}})
            results["error"] = rpc(4, "tools/call", {"name": "unavailable_action", "arguments": {}})
            results["unknown"] = rpc(5, "tools/call", {"name": "not_registered", "arguments": {}})
            (capture_file.parent / "tool-results.json").write_text(json.dumps(results))
        finally:
            bridge.stdin.close()
            bridge.wait(timeout=10)
        print(json.dumps({"type": "result", "subtype": "success", "is_error": False,
                          "result": "I inspected the toolbar; that action is unavailable.", "usage": {}}))
        """#)
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        let definitions: [[String: Any]] = [
            ["name": "capture_region", "description": "Capture a named region.", "input_schema": ["type": "object", "properties": ["region": ["type": "string"]]]],
            ["name": "unavailable_action", "description": "Try an unavailable action.", "input_schema": ["type": "object", "properties": [:]]],
        ]
        var invoked: [String] = []
        var messages: [[String: Any]] = [["role": "user", "content": "Inspect the toolbar."]]

        let reply = try await client.converse(system: "Use the available tools.", tools: definitions, messages: &messages,
                                              executor: { name, input, toolset in
            invoked.append(name)
            #expect(toolset == nil)
            if name == "capture_region" {
                #expect(input["region"] as? String == "toolbar")
                return .blocks([["type": "text", "text": "Toolbar screenshot"],
                                ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "dG9vbC1pbWFnZQ=="]]])
            }
            return .text("Action is unavailable.", isError: true)
        }, onStatus: { _ in })

        #expect(invoked == ["capture_region", "unavailable_action"])
        #expect(reply.toolCalls == 2)
        let results = try fixture.jsonFile("tool-results.json")
        let listing = try #require((results["list"] as? [String: Any])?["result"] as? [String: Any])
        let listed = try #require(listing["tools"] as? [[String: Any]])
        #expect(Set(listed.compactMap { $0["name"] as? String }) == Set(invoked))
        let image = try #require((results["image"] as? [String: Any])?["result"] as? [String: Any])
        let imageBlocks = try #require(image["content"] as? [[String: Any]])
        #expect(imageBlocks.first?["text"] as? String == "Toolbar screenshot")
        #expect(imageBlocks.last?["type"] as? String == "image")
        #expect(imageBlocks.last?["mimeType"] as? String == "image/png")
        #expect(imageBlocks.last?["data"] as? String == "dG9vbC1pbWFnZQ==")
        for key in ["error", "unknown"] {
            let result = try #require((results[key] as? [String: Any])?["result"] as? [String: Any])
            #expect(result["isError"] as? Bool == true)
        }
        let allBlocks = messages.compactMap { $0["content"] as? [[String: Any]] }.flatMap { $0 }
        #expect(allBlocks.filter { $0["type"] as? String == "tool_use" }.count == 2)
        #expect(allBlocks.filter { $0["type"] as? String == "tool_result" }.count == 2)
        #expect(allBlocks.contains { $0["type"] as? String == "tool_result" && $0["is_error"] as? Bool == true })
        try fixture.assertWorkingDirectoryRemoved()
    }

    @Test(arguments: [false, true])
    func testRecoverableNoticePreservesComputerToolSequence(hardFailure: Bool) async throws {
        let fixture = try FakeClaude(script: relocationScript)
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        let definitions: [[String: Any]] = [["type": "computer_toolset_20260801"]]
        var invoked: [String] = []
        var messages: [[String: Any]] = [["role": "user", "content": "Click the target after looking again."]]

        let reply = try await client.converse(system: "Use the supplied computer tools.", tools: definitions, messages: &messages,
                                              executor: { name, input, toolset in
            invoked.append(name)
            #expect(toolset == "computer")
            if name == "left_click" { #expect(input["coordinate"] as? [Int] == [120, 80]) }
            if invoked.count == 1 {
                #expect(name == "left_click")
                return hardFailure ? .text("Computer action failed.", isError: true)
                                   : .text("needs_foreground: a drag. Take a fresh screenshot and look again.")   // recoverable: not an error
            }
            if name == "screenshot" {
                return .blocks([["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "c2NyZWVuc2hvdA=="]]])
            }
            return .text("OK")
        }, onStatus: { _ in })

        #expect(invoked == (hardFailure ? ["left_click"] : ["left_click", "screenshot", "left_click"]))
        #expect(reply.toolCalls == (hardFailure ? 1 : 3))
        #expect(reply.text == "Computer tool sequence complete.")
        let results = try fixture.jsonFile("relocation-results.json")
        for key in ["initial", "screenshot", "retry"] {
            let result = try #require((results[key] as? [String: Any])?["result"] as? [String: Any])
            #expect(result["isError"] as? Bool == hardFailure, "Unexpected MCP error status for \(key)")
            let content = try #require(result["content"] as? [[String: Any]])
            if hardFailure && key != "initial" {
                #expect(content.first?["text"] as? String == "Not executed: an earlier computer action failed. Stop and explain the failure.")
            } else if !hardFailure && key == "screenshot" {
                #expect(content.first?["mimeType"] as? String == "image/png")
                #expect(content.first?["data"] as? String == "c2NyZWVuc2hvdA==")
            }
        }
        try fixture.assertWorkingDirectoryRemoved()
    }

    /// #266: a new window or sheet during a background run is told to the next click as news.
    /// The screenshot it asks for runs, then the click runs; nothing latches the hard computer-error guard.
    @Test
    func testWindowNoticeLetsTheScreenshotAndTheNextClickRun() async throws {
        let fixture = try FakeClaude(script: relocationScript)
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        var notice = TargetNotice()
        notice.windowAppeared(in: "Google Chrome")
        var ran: [String] = []
        var messages: [[String: Any]] = [["role": "user", "content": "Fill in the form."]]

        let reply = try await client.converse(system: "Use the supplied computer tools.", tools: [["type": "computer_toolset_20260801"]],
                                              messages: &messages, executor: { name, _, _ in
            if let told = notice.take(before: name) { return told }
            ran.append(name)
            if name == "screenshot" {
                return .blocks([["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "c2NyZWVuc2hvdA=="]]])
            }
            return .text("OK")
        }, onStatus: { _ in })

        #expect(ran == ["screenshot", "left_click"], "The first click is told about the window; the screenshot and the retried click run")
        #expect(reply.text == "Computer tool sequence complete.")
        let results = try fixture.jsonFile("relocation-results.json")
        for key in ["initial", "screenshot", "retry"] {
            let result = try #require((results[key] as? [String: Any])?["result"] as? [String: Any])
            #expect(result["isError"] as? Bool == false, "Unexpected MCP error status for \(key)")
        }
        let initial = try #require(((results["initial"] as? [String: Any])?["result"] as? [String: Any])?["content"] as? [[String: Any]])
        #expect((initial.first?["text"] as? String)?.contains("new window") == true)
        let shot = try #require(((results["screenshot"] as? [String: Any])?["result"] as? [String: Any])?["content"] as? [[String: Any]])
        #expect(shot.first?["mimeType"] as? String == "image/png")
        try fixture.assertWorkingDirectoryRemoved()
    }

    /// The guard itself stays: a real failed action after the notice still stops later computer actions.
    @Test
    func testARealActionErrorAfterTheWindowNoticeStillLatches() async throws {
        let fixture = try FakeClaude(script: relocationScript)
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        var notice = TargetNotice()
        notice.windowAppeared(in: "Google Chrome")
        var ran: [String] = []
        var messages: [[String: Any]] = [["role": "user", "content": "Fill in the form."]]

        _ = try await client.converse(system: "Use the supplied computer tools.", tools: [["type": "computer_toolset_20260801"]],
                                      messages: &messages, executor: { name, _, _ in
            if let told = notice.take(before: name) { return told }
            ran.append(name)
            return .text("Computer action failed.", isError: true)
        }, onStatus: { _ in })

        #expect(ran == ["screenshot"], "After a real failure the retried click must not run")
        let results = try fixture.jsonFile("relocation-results.json")
        let retry = try #require((results["retry"] as? [String: Any])?["result"] as? [String: Any])
        #expect(retry["isError"] as? Bool == true)
        let content = try #require(retry["content"] as? [[String: Any]])
        #expect(content.first?["text"] as? String == "Not executed: an earlier computer action failed. Stop and explain the failure.")
        try fixture.assertWorkingDirectoryRemoved()
    }

    @Test
    func testFailedCLIRequestSurfacesActionableErrorAndCleansUp() async throws {
        let fixture = try FakeClaude(script: #"""
        print("Claude Code test authentication expired; run claude auth login.", file=sys.stderr)
        sys.exit(17)
        """#)
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        var messages: [[String: Any]] = [["role": "user", "content": "Hello"]]
        do {
            _ = try await client.converse(system: "Test", tools: [], messages: &messages,
                                          executor: { _, _, _ in .text("unexpected") }, onStatus: { _ in })
            Issue.record("A failed process must not produce a successful reply")
        } catch {
            #expect(error.localizedDescription.contains("login"), "\(error.localizedDescription)")
        }
        #expect(messages.count == 1)
        try fixture.assertWorkingDirectoryRemoved()
    }

    @Test
    func testRequestTimeoutTerminatesCLIAndRemovesTemporaryData() async throws {
        let fixture = try FakeClaude(script: "signal.signal(signal.SIGTERM, signal.SIG_IGN)\ntime.sleep(30)")
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        client.requestTimeout = 1
        var messages: [[String: Any]] = [["role": "user", "content": "Hello"]]
        let started = Date()
        do {
            _ = try await client.converse(system: "Test", tools: [], messages: &messages,
                                          executor: { _, _, _ in .text("unexpected") }, onStatus: { _ in })
            Issue.record("A timed out process must not succeed")
        } catch {
            #expect(error.localizedDescription.lowercased().contains("timed out"), "\(error.localizedDescription)")
        }
        #expect(Date().timeIntervalSince(started) < 5)
        try fixture.assertWorkingDirectoryRemoved()
        try await fixture.assertProcessTerminated()
    }

    /// #306: a timeout during a step keeps the steps taken and gives the cut-off step an "interrupted" result,
    /// so the turn can be kept and resent by Keep going.
    @Test
    func testATimeoutMidStepIsACutWithTheStepAnsweredAsInterrupted() async throws {
        let fixture = try FakeClaude(script: #"""
        config_file = Path(args[args.index("--mcp-config") + 1])
        server = json.loads(config_file.read_text())["mcpServers"]["noteling"]
        bridge_env = os.environ.copy()
        bridge_env.update(server.get("env", {}))
        bridge = subprocess.Popen([server["command"], *server.get("args", [])], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=bridge_env)
        def rpc(identifier, method, params):
            bridge.stdin.write(json.dumps({"jsonrpc": "2.0", "id": identifier, "method": method, "params": params}) + "\n")
            bridge.stdin.flush()
            return json.loads(bridge.stdout.readline())
        rpc(1, "initialize", {"protocolVersion": "2024-11-05", "capabilities": {},
                               "clientInfo": {"name": "test-cli", "version": "1"}})
        rpc(2, "tools/call", {"name": "quick", "arguments": {}})
        rpc(3, "tools/call", {"name": "slow", "arguments": {}})
        time.sleep(30)
        """#)
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        client.requestTimeout = 3
        let definitions: [[String: Any]] = [
            ["name": "quick", "description": "Quick.", "input_schema": ["type": "object", "properties": [:]]],
            ["name": "slow", "description": "Slow.", "input_schema": ["type": "object", "properties": [:]]],
        ]
        var messages: [[String: Any]] = [["role": "user", "content": "Do it."]]
        do {
            _ = try await client.converse(system: "Test", tools: definitions, messages: &messages, executor: { name, _, _ in
                if name == "slow" { try? await Task.sleep(nanoseconds: 30_000_000_000) }
                return .text("ok")
            }, onStatus: { _ in })
            Issue.record("A timed out process must not succeed")
        } catch let cut as ConversationCut {
            #expect(cut.ended.kind == .timeout)
            #expect(cut.ended.calls == 2)
        } catch {
            Issue.record("Expected a cut, got \(error)")
        }
        let blocks = messages.compactMap { $0["content"] as? [[String: Any]] }.flatMap { $0 }
        #expect(blocks.filter { $0["type"] as? String == "tool_use" }.count == 2)
        let results = blocks.filter { $0["type"] as? String == "tool_result" }
        #expect(results.count == 2)
        #expect(results.last?["is_error"] as? Bool == true)
        #expect((results.last?["content"] as? String)?.lowercased().contains("interrupted") == true)
        #expect(messages.last?["role"] as? String == "user")
        #expect(ToolHistory.isWellFormed(messages))
        try fixture.assertWorkingDirectoryRemoved()
        try await fixture.assertProcessTerminated()
    }

    @Test
    func testCLIStructuredErrorIsNotMistakenForAnAnswer() async throws {
        let fixture = try FakeClaude(script: #"""
        print(json.dumps({"type": "result", "subtype": "error_during_execution", "is_error": True,
                          "result": "Usage limit reached for this account.", "usage": {}}))
        """#)
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        var messages: [[String: Any]] = [["role": "user", "content": "Hello"]]
        do {
            _ = try await client.converse(system: "Test", tools: [], messages: &messages,
                                          executor: { _, _, _ in .text("unexpected") }, onStatus: { _ in })
            Issue.record("A CLI error result must not become an assistant answer")
        } catch {
            #expect(error.localizedDescription.lowercased().contains("usage limit"), "\(error.localizedDescription)")
        }
        #expect(messages.count == 1)
        try fixture.assertWorkingDirectoryRemoved()
    }

    @Test
    func testIncompleteStreamIsReportedAndCleanedUp() async throws {
        let fixture = try FakeClaude(script: #"""
        print(json.dumps({"type": "system", "subtype": "init", "session_id": "test-session"}))
        """#)
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        var messages: [[String: Any]] = [["role": "user", "content": "Hello"]]
        do {
            _ = try await client.converse(system: "Test", tools: [], messages: &messages,
                                          executor: { _, _, _ in .text("unexpected") }, onStatus: { _ in })
            Issue.record("An incomplete stream must not silently produce an empty answer")
        } catch {
            #expect(!(error.localizedDescription.isEmpty))
        }
        #expect(messages.count == 1)
        try fixture.assertWorkingDirectoryRemoved()
        try await fixture.assertProcessTerminated()
    }

    @Test
    func testCancellationTerminatesCLIAndRemovesTemporaryData() async throws {
        let fixture = try FakeClaude(script: "time.sleep(30)")
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        let task = Task {
            var messages: [[String: Any]] = [["role": "user", "content": "Hello"]]
            return try await client.converse(system: "Test", tools: [], messages: &messages,
                                             executor: { _, _, _ in .text("unexpected") }, onStatus: { _ in })
        }
        let deadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: fixture.captureFile.path), Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(FileManager.default.fileExists(atPath: fixture.captureFile.path), "Fake CLI never started")
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("A cancelled request must not succeed")
        } catch {
            #expect(error is CancellationError || error.localizedDescription.lowercased().contains("cancel"), "\(error.localizedDescription)")
        }
        try fixture.assertWorkingDirectoryRemoved()
        try await fixture.assertProcessTerminated()
    }
}

/// A fake CLI that clicks, looks, and clicks again through the real MCP bridge.
private let relocationScript = #"""
        config_file = Path(args[args.index("--mcp-config") + 1])
        server = json.loads(config_file.read_text())["mcpServers"]["noteling"]
        bridge_env = os.environ.copy()
        bridge_env.update(server.get("env", {}))
        bridge = subprocess.Popen([server["command"], *server.get("args", [])], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=bridge_env)
        def rpc(identifier, method, params):
            bridge.stdin.write(json.dumps({"jsonrpc": "2.0", "id": identifier, "method": method, "params": params}) + "\n")
            bridge.stdin.flush()
            line = bridge.stdout.readline()
            if not line:
                raise RuntimeError("MCP bridge closed: " + bridge.stderr.read())
            return json.loads(line)
        results = {}
        try:
            rpc(1, "initialize", {"protocolVersion": "2024-11-05", "capabilities": {},
                                   "clientInfo": {"name": "test-cli", "version": "1"}})
            click = {"name": "computer__left_click", "arguments": {"coordinate": [120, 80]}}
            results["initial"] = rpc(2, "tools/call", click)
            results["screenshot"] = rpc(3, "tools/call", {"name": "computer__screenshot", "arguments": {}})
            results["retry"] = rpc(4, "tools/call", click)
            (capture_file.parent / "relocation-results.json").write_text(json.dumps(results))
        finally:
            bridge.stdin.close()
            bridge.wait(timeout=10)
        print(json.dumps({"type": "result", "subtype": "success", "is_error": False,
                          "result": "Computer tool sequence complete.", "usage": {}}))
        """#

struct FakeClaude {
    let directory: URL
    let executable: URL
    var captureFile: URL { directory.appendingPathComponent("capture.json") }
    var config: Config {
        var config = Config()
        config.connectionMode = "claudeCode"
        config.claudePath = executable.path
        return config
    }

    init(script: String) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("familiar-tests-\(UUID().uuidString)", isDirectory: true)
        executable = directory.appendingPathComponent("fake claude")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let pathLiteral = String(decoding: try JSONSerialization.data(withJSONObject: [directory.appendingPathComponent("capture.json").path], options: [.withoutEscapingSlashes]), as: UTF8.self)
        let program = """
        #!/usr/bin/python3
        import json, os, signal, subprocess, sys, time
        from pathlib import Path
        capture_file = Path(\(pathLiteral)[0])
        args = sys.argv[1:]
        request = sys.stdin.read()
        forbidden_values = ["API-KEY-MUST-NOT-BE-SENT", "PACK-KEY-MUST-NOT-BE-SENT", "HEADER-MUST-NOT-BE-SENT",
                            "https://gateway-must-not-be-used.example.test", "API-MODEL-MUST-NOT-BE-SENT"]
        has_api_configuration = any(secret in value for secret in forbidden_values for value in os.environ.values())
        # Written whole, then given its name: a test may stop this process the moment the file is there.
        partial_file = capture_file.with_suffix(".partial")
        partial_file.write_text(json.dumps({"args": args, "stdin": request, "cwd": os.getcwd(), "pid": os.getpid(),
                                          "api_configuration_present": has_api_configuration}))
        os.replace(partial_file, capture_file)
        \(script)
        """
        try Data(program.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    }

    func capture() throws -> [String: Any] { try jsonFile("capture.json") }

    func jsonFile(_ name: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent(name))) as? [String: Any])
    }

    func assertWorkingDirectoryRemoved(sourceLocation: SourceLocation = #_sourceLocation) throws {
        let workingDirectory = try #require(try capture()["cwd"] as? String, sourceLocation: sourceLocation)
        #expect(!(FileManager.default.fileExists(atPath: workingDirectory)), "Request data was left behind at \(workingDirectory)", sourceLocation: sourceLocation)
    }

    /// How long a test waits for a stopped CLI to be gone. The app's SIGKILL is due 1 s after the SIGTERM, but on a busy
    /// Mac it has come more than 4 s late (#408). Stand-ins that ignore SIGTERM must run for longer than this (they
    /// sleep 30 s or more), so that a SIGKILL that never comes still fails the test.
    static let killWait: TimeInterval = 20

    func assertProcessTerminated(by deadline: Date = Date().addingTimeInterval(FakeClaude.killWait),
                                 sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let pid = pid_t(try #require(try capture()["pid"] as? Int, sourceLocation: sourceLocation))
        while kill(pid, 0) == 0, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(kill(pid, 0) == -1 && errno == ESRCH, "The CLI process continued after cancellation or timeout.", sourceLocation: sourceLocation)
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

/// stall33 F2: every Claude Code turn leaves one log line saying how it ended, in codes and counts only.
extension ClaudeCodeClientTests {
    @Test
    func testTurnEndLineIsCodesAndCountsOnly() {
        #expect(TurnEnd(kind: .answer, calls: 23, cap: 40, modelTurns: 24).line
                == "turn: ended answer, 23 of 40 tool calls, 24 model turns")
        #expect(TurnEnd(kind: .toolLimit, calls: 40, cap: 40, latchedBy: "left_click").line
                == "turn: ended tool-limit, 40 of 40 tool calls, computer actions stopped after left_click failed")
    }

    @Test
    func testAnsweredTurnLogsOneLineWithoutReplyOrTypedText() async throws {
        let fixture = try FakeClaude(script: #"""
        print(json.dumps({"type": "result", "subtype": "success", "is_error": False, "num_turns": 4,
                          "result": "REPLY-TEXT-MUST-NOT-BE-LOGGED", "usage": {}}))
        """#)
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        client.maxToolRounds = 40
        var lines: [String] = []
        client.logger = { lines.append($0) }
        var messages: [[String: Any]] = [["role": "user", "content": "TYPED-TEXT-MUST-NOT-BE-LOGGED"]]
        let reply = try await client.converse(system: "Test", tools: [], messages: &messages,
                                              executor: { _, _, _ in .text("unexpected") }, onStatus: { _ in })
        let expected = TurnEnd(kind: .answer, calls: 0, cap: 40, modelTurns: 4)
        #expect(reply.ended == expected)
        #expect(lines == [expected.line])
        #expect(!lines.joined().contains("MUST-NOT-BE-LOGGED"))
    }

    @Test
    func testLatchedTurnNamesTheActionWhoseFailureStoppedTheRest() async throws {
        let fixture = try FakeClaude(script: relocationScript)
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        client.maxToolRounds = 40
        var lines: [String] = []
        client.logger = { lines.append($0) }
        var messages: [[String: Any]] = [["role": "user", "content": "Fill in the form."]]
        let reply = try await client.converse(system: "Use the supplied computer tools.", tools: [["type": "computer_toolset_20260801"]],
                                              messages: &messages, executor: { name, _, _ in
            // The click works, the screenshot fails; the retried click is then refused but doesn't take the blame.
            name == "screenshot" ? .text("Computer action failed: PAGE-TEXT-MUST-NOT-BE-LOGGED", isError: true) : .text("OK")
        }, onStatus: { _ in })
        let expected = TurnEnd(kind: .answer, calls: 2, cap: 40, latchedBy: "screenshot")
        #expect(reply.ended == expected)
        #expect(lines == [expected.line])
        #expect(!lines.joined().contains("MUST-NOT-BE-LOGGED"))
    }

    /// The same turn with the screenshot refused instead: the line says so, and names the click that didn't run after it.
    @Test
    func testRefusedStepIsNotLoggedAsAFailure() async throws {
        let fixture = try FakeClaude(script: relocationScript)
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        client.maxToolRounds = 40
        var lines: [String] = []
        client.logger = { lines.append($0) }
        var messages: [[String: Any]] = [["role": "user", "content": "Fill in the form."]]
        let reply = try await client.converse(system: "Use the supplied computer tools.", tools: [["type": "computer_toolset_20260801"]],
                                              messages: &messages, executor: { name, _, _ in
            name == "screenshot" ? .refusal("Not done.") : .text("OK")
        }, onStatus: { _ in })
        #expect(reply.ended == TurnEnd(kind: .answer, calls: 2, cap: 40, latchedBy: "screenshot", latchedByRefusal: true, blockedAction: "left_click"))
        #expect(lines == ["turn: ended answer, 2 of 40 tool calls, computer actions stopped after screenshot was refused, left_click not run"])
    }

    @Test
    func testUnlatchedTurnHasNoLatch() async throws {
        let fixture = try FakeClaude(script: relocationScript)
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        var messages: [[String: Any]] = [["role": "user", "content": "Fill in the form."]]
        let reply = try await client.converse(system: "Use the supplied computer tools.", tools: [["type": "computer_toolset_20260801"]],
                                              messages: &messages, executor: { _, _, _ in .text("OK") }, onStatus: { _ in })
        #expect(reply.ended?.latchedBy == nil)
        #expect(reply.ended?.calls == 3)
    }

    @Test(arguments: [
        (#"print(json.dumps({"type": "result", "subtype": "error_max_turns", "is_error": True, "num_turns": 9, "result": "", "usage": {}}))"#, "tool-limit", 9),
        (#"print(json.dumps({"type": "result", "subtype": "success", "is_error": False, "num_turns": 2, "result": "", "usage": {}}))"#, "empty-answer", 2),
        (#"print(json.dumps({"type": "result", "subtype": "error_during_execution", "is_error": True, "result": "x", "usage": {}}))"#, "failed", nil),
    ] as [(String, String, Int?)])
    func testATurnThatThrowsStillLogsHowItEnded(script: String, kind: String, turns: Int?) async throws {
        let fixture = try FakeClaude(script: script)
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        client.maxToolRounds = 40
        var lines: [String] = []
        client.logger = { lines.append($0) }
        var messages: [[String: Any]] = [["role": "user", "content": "Hello"]]
        await #expect(throws: (any Error).self) {
            _ = try await client.converse(system: "Test", tools: [], messages: &messages,
                                          executor: { _, _, _ in .text("unexpected") }, onStatus: { _ in })
        }
        let kindCode = try #require(TurnEnd.Kind(rawValue: kind))
        #expect(lines == [TurnEnd(kind: kindCode, calls: 0, cap: 40, modelTurns: turns).line])
    }

    @Test
    func testTimedOutTurnLogsTimeout() async throws {
        let fixture = try FakeClaude(script: "signal.signal(signal.SIGTERM, signal.SIG_IGN)\ntime.sleep(30)")
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        client.requestTimeout = 1
        client.maxToolRounds = 40
        var lines: [String] = []
        client.logger = { lines.append($0) }
        var messages: [[String: Any]] = [["role": "user", "content": "Hello"]]
        await #expect(throws: (any Error).self) {
            _ = try await client.converse(system: "Test", tools: [], messages: &messages,
                                          executor: { _, _, _ in .text("unexpected") }, onStatus: { _ in })
        }
        #expect(lines == [TurnEnd(kind: .timeout, calls: 0, cap: 40).line])
        try await fixture.assertProcessTerminated()
    }

    @Test
    func testAnOlderCLIAskedAgainLogsTheTurnOnce() async throws {
        let fixture = try FakeClaude(script: #"""
        if "--include-partial-messages" in args:
            print("error: unknown option '--include-partial-messages'", file=sys.stderr)
            sys.exit(1)
        print(json.dumps({"type": "result", "subtype": "success", "is_error": False, "num_turns": 1,
                          "result": "Whole answer.", "usage": {}}))
        """#)
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        client.maxToolRounds = 40
        client.onText = { _ in }
        var lines: [String] = []
        client.logger = { lines.append($0) }
        var messages: [[String: Any]] = [["role": "user", "content": "Hello"]]
        let reply = try await client.converse(system: "Test", tools: [], messages: &messages,
                                              executor: { _, _, _ in .text("unexpected") }, onStatus: { _ in })
        #expect(reply.text == "Whole answer.")
        #expect(lines == [TurnEnd(kind: .answer, calls: 0, cap: 40, modelTurns: 1).line])
    }

    @Test
    func testCancelledTurnLogsCancelled() async throws {
        let fixture = try FakeClaude(script: "time.sleep(30)")
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        client.maxToolRounds = 40
        let lines = LockedLines()
        client.logger = { lines.append($0) }
        let task = Task {
            var messages: [[String: Any]] = [["role": "user", "content": "Hello"]]
            return try await client.converse(system: "Test", tools: [], messages: &messages,
                                             executor: { _, _, _ in .text("unexpected") }, onStatus: { _ in })
        }
        let deadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: fixture.captureFile.path), Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        task.cancel()
        _ = try? await task.value
        #expect(lines.all == [TurnEnd(kind: .cancelled, calls: 0, cap: 40).line])
        try await fixture.assertProcessTerminated()
    }

    @Test
    func testTurnStoppedByThePersonLogsStopped() async throws {
        let fixture = try FakeClaude(script: "time.sleep(30)")
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        client.maxToolRounds = 40
        let started = fixture.captureFile.path
        client.shouldStop = { FileManager.default.fileExists(atPath: started) }   // once the CLI is running
        var lines: [String] = []
        client.logger = { lines.append($0) }
        var messages: [[String: Any]] = [["role": "user", "content": "Hello"]]
        let reply = try await client.converse(system: "Test", tools: [], messages: &messages,
                                              executor: { _, _, _ in .text("unexpected") }, onStatus: { _ in })
        #expect(reply.ended == TurnEnd(kind: .stopped, calls: 0, cap: 40))
        #expect(lines == [TurnEnd(kind: .stopped, calls: 0, cap: 40).line])
        try await fixture.assertProcessTerminated()
    }

    // Claude Code's start (Quill event-00a65e4c, log-only): one line per spawn with the ms to its first usable
    // response and whether a question's page read was still running then. Kinds, ms and booleans only.

    private static func startMs(_ line: String?, first: String, reading: Bool) -> Int? {
        let prefix = "cli: start first=\(first) ms="
        let suffix = " page_read_running=\(reading)"
        guard let line, line.hasPrefix(prefix), line.hasSuffix(suffix) else { return nil }
        return Int(line.dropFirst(prefix.count).dropLast(suffix.count))
    }

    @Test(arguments: [false, true])
    func testClaudeCodeStartLogsMsToTheFirstResponseAndWhetherAPageReadRan(reading: Bool) async throws {
        let fixture = try FakeClaude(script: #"""
        print(json.dumps({"type": "result", "subtype": "success", "is_error": False, "num_turns": 1,
                          "result": "REPLY-TEXT-MUST-NOT-BE-LOGGED", "usage": {}}))
        """#)
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        var starts: [String] = []
        var ends: [String] = []
        client.startLogger = { starts.append($0) }
        client.logger = { ends.append($0) }
        client.pageReadRunning = { reading }
        var messages: [[String: Any]] = [["role": "user", "content": "TYPED-TEXT-MUST-NOT-BE-LOGGED"]]
        _ = try await client.converse(system: "Test", tools: [], messages: &messages,
                                      executor: { _, _, _ in .text("unexpected") }, onStatus: { _ in })
        #expect(starts.count == 1, "\(starts)")
        #expect((Self.startMs(starts.first, first: "exit", reading: reading) ?? -1) >= 0, "\(starts)")
        #expect(!starts.joined().contains("MUST-NOT-BE-LOGGED"))
        #expect(ends.count == 1)   // the turn's end line is still its only line there
    }

    @Test
    func testClaudeCodeStartCountsAToolRequestAsTheFirstResponse() async throws {
        let fixture = try FakeClaude(script: relocationScript)
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        client.maxToolRounds = 40
        var starts: [String] = []
        client.startLogger = { starts.append($0) }
        client.pageReadRunning = { false }
        var messages: [[String: Any]] = [["role": "user", "content": "Fill in the form."]]
        _ = try await client.converse(system: "Use the supplied computer tools.", tools: [["type": "computer_toolset_20260801"]],
                                      messages: &messages, executor: { _, _, _ in .text("OK") }, onStatus: { _ in })
        #expect(starts.count == 1, "\(starts)")
        #expect((Self.startMs(starts.first, first: "tool", reading: false) ?? -1) >= 0, "\(starts)")
    }
}

private final class LockedLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) { lock.lock(); lines.append(line); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }
}

/// #270 r2: the built-in open_url in background control, through the Claude Code path. A refused link is advice
/// the model can act on (switch with target_window, look again), so it must not stop later computer actions.
private let openURLScript = #"""
        config_file = Path(args[args.index("--mcp-config") + 1])
        server = json.loads(config_file.read_text())["mcpServers"]["noteling"]
        bridge_env = os.environ.copy()
        bridge_env.update(server.get("env", {}))
        bridge = subprocess.Popen([server["command"], *server.get("args", [])], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=bridge_env)
        def rpc(identifier, method, params):
            bridge.stdin.write(json.dumps({"jsonrpc": "2.0", "id": identifier, "method": method, "params": params}) + "\n")
            bridge.stdin.flush()
            line = bridge.stdout.readline()
            if not line:
                raise RuntimeError("MCP bridge closed: " + bridge.stderr.read())
            return json.loads(line)
        results = {}
        try:
            rpc(1, "initialize", {"protocolVersion": "2024-11-05", "capabilities": {},
                                   "clientInfo": {"name": "test-cli", "version": "1"}})
            results["open"] = rpc(2, "tools/call", {"name": "open_url", "arguments": {"url": os.environ.get("OPEN_URL_FIXTURE", "")}})
            results["target"] = rpc(3, "tools/call", {"name": "target_window", "arguments": {"window_id": 7}})
            results["screenshot"] = rpc(4, "tools/call", {"name": "computer__screenshot", "arguments": {}})
            (capture_file.parent / "open-url-results.json").write_text(json.dumps(results))
        finally:
            bridge.stdin.close()
            bridge.wait(timeout=10)
        print(json.dumps({"type": "result", "subtype": "success", "is_error": False,
                          "result": "Link sequence complete.", "usage": {}}))
        """#

extension ClaudeCodeClientTests {
    /// Runs open_url → target_window → screenshot through the fake CLI. open_url goes to a real background
    /// controller with a fixture opener; the other two are stubbed and recorded.
    @MainActor
    private func runOpenURLSequence(url: String, opensWeb: Bool = true, openError: Error? = nil,
                                    withTarget: Bool = true) async throws -> (ran: [String], results: [String: Any], asked: [URL]) {
        let script = openURLScript.replacingOccurrences(of: "os.environ.get(\"OPEN_URL_FIXTURE\", \"\")",
                                                        with: String(decoding: try JSONSerialization.data(withJSONObject: [url], options: [.withoutEscapingSlashes]),
                                                                      as: UTF8.self) + "[0]")
        let fixture = try FakeClaude(script: script)
        defer { fixture.remove() }
        let control: ComputerController
        if withTarget {
            let ax = AXUIElementCreateApplication(-23458)
            let target = TargetWindow(pid: -23458, bundleID: "test.browser", appName: "Fixture Browser", cgWindowID: 14,
                                      axApp: ax, axWindow: ax, toolkit: .chromium, backingScale: 1,
                                      scWindow: nil, frameCG: CGRect(x: 20, y: 20, width: 800, height: 600), title: "Form")
            control = ComputerController(backgroundSession: ActionLadder(target: target, maxLongEdge: 800), mouseGranted: false)
        } else {
            control = ComputerController()
            control.lane = .background
        }
        var asked: [URL] = []
        control.linkOpener = TargetLinkOpener(appURL: { _ in URL(fileURLWithPath: "/Applications/Fixture Browser.app") },
                                              canOpen: { _, link in asked.append(link); return opensWeb }, open: { _, _ in openError })
        let client = ClaudeCodeClient(config: fixture.config)
        var ran: [String] = []
        var messages: [[String: Any]] = [["role": "user", "content": "Open the register page."]]
        _ = try await client.converse(system: "Use the supplied tools.", tools: [["type": "computer_toolset_20260801"], ComputerController.openURLDefinition,
                                                                                 ComputerController.targetWindowDefinition], messages: &messages,
                                      executor: { name, input, _ in
            ran.append(name)
            switch name {
            case "open_url": return await control.openURL(input)
            case "screenshot":
                return .blocks([["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "c2NyZWVuc2hvdA=="]]])
            default: return .text("OK")
            }
        }, onStatus: { _ in })
        return (ran, try fixture.jsonFile("open-url-results.json"), asked)
    }

    private static func isError(_ results: [String: Any], _ key: String) -> Bool? {
        ((results[key] as? [String: Any])?["result"] as? [String: Any])?["isError"] as? Bool
    }

    @Test(arguments: ["file:///etc/hosts", "ftp://example.test/file", "example.test/register", "", "no target", "not a browser"])
    @MainActor
    func testARefusedLinkLetsTargetWindowAndTheScreenshotRun(case refusal: String) async throws {
        let url = ["no target", "not a browser"].contains(refusal) ? "https://example.test/" : refusal
        let (ran, results, asked) = try await runOpenURLSequence(url: url, opensWeb: refusal != "not a browser",
                                                                 withTarget: refusal != "no target")
        // Each case is refused by the check it names: only "not a browser" gets as far as asking the app.
        #expect(asked == (refusal == "not a browser" ? [URL(string: "https://example.test/")!] : []), "\(refusal)")
        #expect(ran == ["open_url", "target_window", "screenshot"], "\(refusal)")
        #expect(Self.isError(results, "open") == false, "A refusal the model can act on is not an error: \(refusal)")
        #expect(Self.isError(results, "screenshot") == false, "\(refusal)")
    }

    /// open_url is its own tool, not part of the computer toolset, so even a real open failure is reported as an
    /// error without stopping later computer actions (the computer-error guard covers the computer toolset only).
    @Test
    @MainActor
    func testARealOpenFailureIsAnErrorAndLeavesTheComputerGuardAlone() async throws {
        let (ran, results, asked) = try await runOpenURLSequence(url: "https://example.test/", openError: CocoaError(.fileNoSuchFile))
        #expect(asked == [URL(string: "https://example.test/")!], "The address must reach the opener intact")
        #expect(Self.isError(results, "open") == true)
        #expect(ran == ["open_url", "target_window", "screenshot"])
        #expect(Self.isError(results, "screenshot") == false)
    }
}

/// #319: the CLI path keeps Noteling's own step cap. Claude Code's --max-turns did not stop a turn that made 81 calls
/// against a cap of 40, so Noteling counts the calls itself and ends the turn at the cap.
extension ClaudeCodeClientTests {
    @Test
    func testACLIThatKeepsCallingToolsIsStoppedAtTheCap() async throws {
        let fixture = try FakeClaude(script: #"""
        config_file = Path(args[args.index("--mcp-config") + 1])
        server = json.loads(config_file.read_text())["mcpServers"]["noteling"]
        bridge_env = os.environ.copy()
        bridge_env.update(server.get("env", {}))
        bridge = subprocess.Popen([server["command"], *server.get("args", [])], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=bridge_env)
        def rpc(identifier, method, params):
            bridge.stdin.write(json.dumps({"jsonrpc": "2.0", "id": identifier, "method": method, "params": params}) + "\n")
            bridge.stdin.flush()
            line = bridge.stdout.readline()
            if not line:
                raise RuntimeError("MCP bridge closed: " + bridge.stderr.read())
            return json.loads(line)
        try:
            rpc(1, "initialize", {"protocolVersion": "2024-11-05", "capabilities": {},
                                   "clientInfo": {"name": "test-cli", "version": "1"}})
            for n in range(5):
                rpc(2 + n, "tools/call", {"name": "probe", "arguments": {"n": n}})
        finally:
            bridge.stdin.close()
            bridge.wait(timeout=10)
        print(json.dumps({"type": "result", "subtype": "success", "is_error": False, "num_turns": 6,
                          "result": "Done after five probes.", "usage": {}}))
        """#)
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        client.maxToolRounds = 2
        let lines = LockedLines()
        client.logger = { lines.append($0) }
        let ran = LockedLines()
        var messages: [[String: Any]] = [["role": "user", "content": "Probe until done."]]
        let definitions: [[String: Any]] = [
            ["name": "probe", "description": "Probe once.", "input_schema": ["type": "object", "properties": ["n": ["type": "integer"]]]],
        ]
        do {
            let reply = try await client.converse(system: "Test", tools: definitions, messages: &messages,
                                                  executor: { name, input, _ in
                ran.append("\(name) \(input["n"] as? Int ?? -1)")
                return .text("OK")
            }, onStatus: { _ in })
            Issue.record("A turn over the cap must not end as an answer: \(reply.text)")
        } catch let cut as ConversationCut {
            #expect(cut.ended.kind == .toolLimit)
            #expect(cut.ended.calls == 2)
            #expect(cut.ended.cap == 2)
            #expect(cut.message.contains("2 steps"))
        }
        #expect(ran.all == ["probe 0", "probe 1"])
        // The steps that ran stay in the history, each use with its result, so the turn can be kept going.
        let blocks = messages.compactMap { $0["content"] as? [[String: Any]] }.flatMap { $0 }
        #expect(blocks.filter { $0["type"] as? String == "tool_use" }.count == 2)
        #expect(blocks.filter { $0["type"] as? String == "tool_result" }.count == 2)
        #expect(lines.all == [TurnEnd(kind: .toolLimit, calls: 2, cap: 2).line])
        try fixture.assertWorkingDirectoryRemoved()
        try await fixture.assertProcessTerminated()
    }
}

/// #320: killing a turn doesn't leave Claude Code's helpers or its folder's owner unknown.
extension ClaudeCodeClientTests {
    /// The CLI ignores SIGTERM, so only the 1 s SIGKILL ends it; its helper (a stand-in for uv/Python) must go too.
    /// The helper ignores SIGTERM as well, so only a SIGKILL to the whole group ends it.
    @Test
    func testAKilledCLIDoesNotLeaveItsHelperRunning() async throws {
        let fixture = try FakeClaude(script: #"""
        helper = subprocess.Popen(["/bin/sh", "-c", "trap '' TERM; exec /bin/sleep 30"])
        (capture_file.parent / "helper.pid").write_text(str(helper.pid))
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        time.sleep(30)
        """#)
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        client.requestTimeout = 1
        var messages: [[String: Any]] = [["role": "user", "content": "Hello"]]
        _ = try? await client.converse(system: "Test", tools: [], messages: &messages,
                                       executor: { _, _, _ in .text("unexpected") }, onStatus: { _ in })
        // One deadline for both: a second full wait could outlast the helper's own 30 s and miss a SIGKILL never sent.
        let deadline = Date().addingTimeInterval(FakeClaude.killWait)
        try await fixture.assertProcessTerminated(by: deadline)
        let text = try String(contentsOf: fixture.directory.appendingPathComponent("helper.pid"), encoding: .utf8)
        let helper = try #require(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { if kill(helper, 0) == 0 { _ = kill(helper, SIGKILL) } }
        while kill(helper, 0) == 0, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        #expect(kill(helper, 0) == -1 && errno == ESRCH, "The CLI's helper outlived it.")
    }

    @Test
    func testTheWorkspaceRecordsItsOwner() async throws {
        let fixture = try FakeClaude(script: #"""
        owner = Path("owner.pid")
        (capture_file.parent / "owner.txt").write_text(owner.read_text() if owner.is_file() else "missing")
        print(json.dumps({"type": "result", "subtype": "success", "is_error": False, "result": "ok", "usage": {}}))
        """#)
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        var messages: [[String: Any]] = [["role": "user", "content": "Hello"]]
        _ = try await client.converse(system: "Test", tools: [], messages: &messages,
                                      executor: { _, _, _ in .text("unexpected") }, onStatus: { _ in })
        let owner = try String(contentsOf: fixture.directory.appendingPathComponent("owner.txt"), encoding: .utf8)
        #expect(owner.trimmingCharacters(in: .whitespacesAndNewlines) == String(getpid()))
        let cwd = try #require(try fixture.capture()["cwd"] as? String)
        #expect(URL(fileURLWithPath: cwd).lastPathComponent.hasPrefix(CLIWorkspaceSweep.prefix))
        try fixture.assertWorkingDirectoryRemoved()
    }
}

/// #298 generic path, Quill event-c8ef4d31 (5): the one plain model call runs through the tracked CLI child path
/// (CLIWorkspace with owner.pid, CLIChildren), with no tools and one turn, and is killed at its timeout.
@Suite(.serialized)
struct ClaudeCodeOneShotTests {
    @Test
    func theAnswerTextComesBackFromANoToolsOneTurnCall() throws {
        let fixture = try FakeClaude(script: #"""
        print(json.dumps({"press": 1}) if os.path.exists("owner.pid") else "no owner.pid")
        """#)
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        let answer = client.oneShot(prompt: "Pick one", system: "You pick.", timeout: 10)
        #expect(answer == "{\"press\": 1}")
        let args = try #require(try fixture.capture()["args"] as? [String])
        #expect(try fixture.capture()["stdin"] as? String == "Pick one")
        #expect(args.contains("--print"))
        #expect(args.contains("--no-session-persistence"))
        let tools = try #require(args.firstIndex(of: "--tools"))
        #expect(args[tools + 1] == "")
        let turns = try #require(args.firstIndex(of: "--max-turns"))
        #expect(args[turns + 1] == "1")
        #expect(args.contains("--strict-mcp-config"))
        #expect(!args.contains("--allowedTools"))
        let system = try #require(args.firstIndex(of: "--system-prompt"))
        #expect(args[system + 1] == "You pick.")
        try fixture.assertWorkingDirectoryRemoved()
    }

    @Test
    func aCallPastItsTimeoutIsKilledAndGivesNothing() async throws {
        // The limit counts from the launch, so on a busy Mac the fake can be killed before it has started (#408).
        // Then nothing was tested yet: try again with a longer limit.
        for limit in [1.0, 5, 15] {
            let fixture = try FakeClaude(script: "signal.signal(signal.SIGTERM, signal.SIG_IGN)\ntime.sleep(60)")
            defer { fixture.remove() }
            let client = ClaudeCodeClient(config: fixture.config)
            let started = Date()
            #expect(client.oneShot(prompt: "Pick one", system: "s", timeout: limit) == nil)
            #expect(Date().timeIntervalSince(started) < limit + 4)
            guard FileManager.default.fileExists(atPath: fixture.captureFile.path) else { continue }
            try fixture.assertWorkingDirectoryRemoved()
            try await fixture.assertProcessTerminated()
            return
        }
        Issue.record("The fake Claude never started, not even within 15 s")
    }

    @Test
    func aFailedCallGivesNothing() throws {
        let fixture = try FakeClaude(script: "print('half an answer')\nsys.exit(2)")
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        #expect(client.oneShot(prompt: "p", system: "s", timeout: 10) == nil)
    }

    @Test
    func aMissingExecutableGivesNothing() {
        var config = Config()
        config.connectionMode = "claudeCode"
        config.claudePath = "/nonexistent/claude-\(UUID().uuidString)"
        #expect(ClaudeCodeClient(config: config).oneShot(prompt: "p", system: "s", timeout: 2) == nil)
    }

    @Test
    func theCallIsInTheChildRegistryWhileItRuns() async throws {
        let fixture = try FakeClaude(script: "time.sleep(2)\nprint('{\"give_up\": true}')")
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        let call = Task.detached { client.oneShot(prompt: "p", system: "s", timeout: 10) }
        var pid: pid_t?
        for _ in 0..<60 where pid == nil {
            try await Task.sleep(nanoseconds: 50_000_000)
            pid = (try? fixture.capture())?["pid"].flatMap { ($0 as? NSNumber)?.int32Value }
        }
        let running = try #require(pid)
        // #320: the app's quit stops it too (CLIChildren.stopAll), so it must be registered while it runs.
        #expect(CLIChildRegistry.shared.tracks(pid: running))
        #expect(await call.value == "{\"give_up\": true}")
        #expect(!CLIChildRegistry.shared.tracks(pid: running))
    }
}
