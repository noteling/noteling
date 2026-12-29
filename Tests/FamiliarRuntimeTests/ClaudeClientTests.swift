import Foundation
import Testing
import FamiliarContracts
@testable import FamiliarRuntime

/// All HTTP traffic is intercepted by a fixture session; no account or service is used.
@Suite
struct ClaudeClientTests {
    @Test
    func toolRoundTripPreservesNamespacesInputsImagesErrorsAndSignedHistory() async throws {
        let thinking: [String: Any] = ["type": "thinking", "thinking": "Inspect the current screen.", "signature": "fixture-signature"]
        let screenInput: [String: Any] = ["display_id": 4, "region": [10, 20, 300, 200]]
        let lookupInput: [String: Any] = ["query": "release notes", "include_archived": false]
        let assistantBlocks: [[String: Any]] = [
            thinking,
            ["type": "tool_use", "id": "screen-call", "name": "screenshot", "toolset_name": "computer", "input": screenInput],
            ["type": "tool_use", "id": "lookup-call", "name": "notes__lookup", "input": lookupInput],
        ]
        let fixture = try HTTPFixture(responses: [
            HTTPFixture.Response(json: ["stop_reason": "tool_use", "content": assistantBlocks,
                                        "usage": ["input_tokens": 10, "output_tokens": 4, "cache_read_input_tokens": 3, "cache_creation_input_tokens": 2]]),
            HTTPFixture.Response(json: ["stop_reason": "end_turn", "content": [["type": "text", "text": "The lookup failed; the screen is visible."]],
                                        "usage": ["input_tokens": 20, "output_tokens": 6, "cache_read_input_tokens": 8, "cache_creation_input_tokens": 1]]),
        ])
        defer { fixture.close() }
        let client = ClaudeClient(options: options(baseURL: fixture.baseURL), session: fixture.session)
        let tools: [[String: Any]] = [
            ["type": "computer_toolset_20260801"],
            ["name": "notes__lookup", "description": "Search notes", "input_schema": ["type": "object", "properties": ["query": ["type": "string"]]]],
        ]
        let imageBlocks: [[String: Any]] = [
            ["type": "text", "text": "Current screen"],
            ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "ZmFrZS1zY3JlZW5zaG90"]],
        ]
        let initialHistory: [[String: Any]] = [["role": "user", "content": "Read this screen and find the release notes."]]
        var messages = initialHistory
        var calls: [(String, [String: Any], String?)] = []
        let reply = try await client.converse(system: "Help with the current task.", tools: tools, messages: &messages,
                                              executor: { name, input, toolset in
            calls.append((name, input, toolset))
            return toolset == "computer" ? .blocks(imageBlocks) : .text("Notes service unavailable.", isError: true)
        }, onStatus: { _ in })

        #expect(calls.map { $0.0 } == ["screenshot", "notes__lookup"])
        #expect(calls.map { $0.2 } == ["computer", nil])
        let screenCall = try #require(calls.first)
        let lookupCall = try #require(calls.last)
        #expect(NSDictionary(dictionary: screenCall.1).isEqual(to: screenInput))
        #expect(NSDictionary(dictionary: lookupCall.1).isEqual(to: lookupInput))
        let requests = fixture.requests
        #expect(requests.count == 2)
        let first = try #require(requests.first)
        let second = try #require(requests.last)
        let sentTools = try #require(first.body["tools"] as? [[String: Any]])
        #expect(NSArray(array: sentTools).isEqual(to: tools))
        let firstHistory = try #require(first.body["messages"] as? [[String: Any]])
        #expect(NSArray(array: firstHistory).isEqual(to: initialHistory))
        let continuedHistory = try #require(second.body["messages"] as? [[String: Any]])
        let expectedResults: [[String: Any]] = [
            ["type": "tool_result", "tool_use_id": "screen-call", "toolset_name": "computer", "content": imageBlocks],
            ["type": "tool_result", "tool_use_id": "lookup-call", "content": "Notes service unavailable.", "is_error": true],
        ]
        let expectedHistory = initialHistory + [
            ["role": "assistant", "content": assistantBlocks],
            ["role": "user", "content": expectedResults],
        ]
        #expect(NSArray(array: continuedHistory).isEqual(to: expectedHistory))
        #expect(NSArray(array: Array(messages.dropLast())).isEqual(to: expectedHistory))
        #expect(messages.last?["role"] as? String == "assistant")
        #expect(reply.text == "The lookup failed; the screen is visible.")
        #expect(reply.inputTokens == 44)
        #expect(reply.outputTokens == 10)
        #expect(reply.cacheRead == 11)
        #expect(reply.toolCalls == 2)
    }

    /// A turn that can't take control (a card discussion, a watch item's explanation) follows one that used the computer.
    /// The API refuses a history naming a toolset the request doesn't declare ("toolset_name 'computer' on a tool_use block
    /// is not the family of a declared toolset entry"), so those earlier steps go out as words, and the kept history stays.
    @Test
    func anEarlierComputerStepGoesAsWordsWhenThisTurnCantTakeControl() async throws {
        let fixture = try HTTPFixture(responses: [
            HTTPFixture.Response(json: ["stop_reason": "end_turn", "content": [["type": "text", "text": "Because the page is behind."]]]),
        ])
        defer { fixture.close() }
        let client = ClaudeClient(options: options(baseURL: fixture.baseURL), session: fixture.session)
        let earlier: [[String: Any]] = [
            ["role": "user", "content": "Open the item page."],
            ["role": "assistant", "content": [
                ["type": "thinking", "thinking": "Click it.", "signature": "fixture-signature"],
                ["type": "text", "text": "Opening it."],
                ["type": "tool_use", "id": "click-1", "name": "left_click", "toolset_name": "computer", "input": ["coordinate": [10, 20]]],
                ["type": "tool_use", "id": "lookup-1", "name": "shop__brief", "input": ["item": "123"]],
            ]],
            ["role": "user", "content": [
                ["type": "tool_result", "tool_use_id": "click-1", "toolset_name": "computer", "content": [
                    ["type": "text", "text": "Clicked."],
                    ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "ZmFrZQ=="]],
                ]],
                ["type": "tool_result", "tool_use_id": "lookup-1", "content": "{\"price\": 12.33}"],
            ]],
            ["role": "assistant", "content": [["type": "text", "text": "It's open."]]],
            ["role": "user", "content": "Why?"],
        ]
        var messages = earlier
        let tools: [[String: Any]] = [["name": "shop__brief", "description": "Brief", "input_schema": ["type": "object", "properties": [:]]]]
        _ = try await client.converse(system: "Explain.", tools: tools, messages: &messages,
                                      executor: { _, _, _ in Issue.record("Unexpected tool call"); return .text("unexpected") },
                                      onStatus: { _ in })

        let sent = try #require(fixture.requests.first?.body["messages"] as? [[String: Any]])
        let blocks = sent.flatMap { ($0["content"] as? [[String: Any]]) ?? [] }
        #expect(!blocks.contains { $0["toolset_name"] as? String == "computer" })
        #expect(!blocks.contains { ($0["tool_use_id"] as? String) == "click-1" || ($0["id"] as? String) == "click-1" })
        // The step and its result are still there, in words; the declared tool's call and result are untouched.
        let words = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
        #expect(words.contains("left_click") && words.contains("Clicked."))
        #expect(blocks.contains { $0["id"] as? String == "lookup-1" } && blocks.contains { $0["tool_use_id"] as? String == "lookup-1" })
        // A rewritten turn leaves its thinking out: its signature covers the turn as it was.
        let rewritten = try #require(sent[1]["content"] as? [[String: Any]])
        #expect(!rewritten.contains { $0["type"] as? String == "thinking" })
        // In the results message, the remaining tool results still come first.
        let results = try #require(sent[2]["content"] as? [[String: Any]])
        #expect(results.first?["type"] as? String == "tool_result")
        #expect(sent.count == earlier.count)   // same turns, so roles still alternate
        // What the conversation keeps is unchanged: a later turn that can take control sends it as it was.
        #expect(NSArray(array: Array(messages.prefix(earlier.count))).isEqual(to: earlier))
    }

    @Test
    func aHistoryIsSentAsItIsWhenItsToolsetsAreDeclared() {
        let history: [[String: Any]] = [
            ["role": "user", "content": "Click it."],
            ["role": "assistant", "content": [["type": "tool_use", "id": "c", "name": "left_click", "toolset_name": "computer", "input": [:]]]],
            ["role": "user", "content": [["type": "tool_result", "tool_use_id": "c", "toolset_name": "computer", "content": "Clicked."]]],
        ]
        #expect(NSArray(array: ClaudeClient.fitted(history, to: [["type": "computer_toolset_20260801"]])).isEqual(to: history))
        let fitted = ClaudeClient.fitted(history, to: [])
        #expect((fitted[1]["content"] as? [[String: Any]])?.first?["text"] as? String == "[Earlier, with the computer: left_click]")
        #expect((fitted[2]["content"] as? [[String: Any]])?.first?["text"] as? String == "[What it gave: Clicked.]")
        #expect(fitted[0]["content"] as? String == "Click it.")   // plain turns untouched
    }

    @Test
    func toolsetFamiliesAndResultWords() {
        #expect(ClaudeClient.toolsetFamily("computer_toolset_20260801") == "computer")
        #expect(ClaudeClient.toolsetFamily("web_search_20260209") == nil)
        #expect(ClaudeClient.resultWords("Done.") == "Done.")
        #expect(ClaudeClient.resultWords([["type": "text", "text": "Clicked."], ["type": "image", "source": [:]]]) == "Clicked. a screenshot")
        #expect(ClaudeClient.resultWords(nil) == "nothing")
        #expect(ClaudeClient.resultWords(String(repeating: "a", count: 400)).count == 301)
    }

    @Test
    func gatewayHeadersAndModelOptionsRemainSpecificToEachClient() async throws {
        let success = try HTTPFixture.Response(json: ["stop_reason": "end_turn", "content": [["type": "text", "text": "Ready."]]])
        let firstFixture = HTTPFixture(responses: [success, success])
        let secondFixture = HTTPFixture(responses: [success])
        defer { firstFixture.close(); secondFixture.close() }
        let firstClient = ClaudeClient(options: ClaudeAPIOptions(apiKey: "fixture-key-one", model: "fixture-model-one", effort: "low", maxTokens: 321,
                                                                 baseURL: firstFixture.baseURL, headers: ["Authorization": "Bearer fixture-gateway-one", "X-First-Only": "first"]),
                                       session: firstFixture.session)
        let secondClient = ClaudeClient(options: ClaudeAPIOptions(apiKey: "fixture-key-two", model: "fixture-model-two", effort: "high", maxTokens: 654,
                                                                  baseURL: secondFixture.baseURL, headers: ["Authorization": "Bearer fixture-gateway-two", "x-api-key": "fixture-header-override"]),
                                        session: secondFixture.session)
        for client in [firstClient, secondClient, firstClient] {
            var messages: [[String: Any]] = [["role": "user", "content": "Hello"]]
            _ = try await client.converse(system: "Fixture system prompt", tools: [], messages: &messages,
                                           executor: { _, _, _ in Issue.record("Unexpected tool call"); return .text("unexpected") },
                                           onStatus: { _ in })
        }
        #expect(firstFixture.requests.count == 2)
        #expect(secondFixture.requests.count == 1)
        for captured in firstFixture.requests {
            #expect(captured.request.url?.absoluteString == firstFixture.baseURL + "/v1/messages")
            #expect(captured.request.httpMethod == "POST")
            #expect(captured.request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            #expect(captured.request.value(forHTTPHeaderField: "x-api-key") == "fixture-key-one")
            #expect(captured.request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-gateway-one")
            #expect(captured.request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
            #expect(captured.request.value(forHTTPHeaderField: "anthropic-beta") == nil)
            #expect(captured.body["fallbacks"] == nil)
            #expect(captured.body["model"] as? String == "fixture-model-one")
            #expect(captured.body["max_tokens"] as? Int == 321)
            #expect((captured.body["output_config"] as? [String: Any])?["effort"] as? String == "low")
            #expect(captured.body["tools"] == nil)
        }
        let second = try #require(secondFixture.requests.first)
        #expect(second.request.url?.absoluteString == secondFixture.baseURL + "/v1/messages")
        #expect(second.request.value(forHTTPHeaderField: "x-api-key") == "fixture-header-override")
        #expect(second.request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-gateway-two")
        #expect(second.request.value(forHTTPHeaderField: "X-First-Only") == nil)
        #expect(second.body["model"] as? String == "fixture-model-two")
        #expect(second.body["max_tokens"] as? Int == 654)
        #expect((second.body["output_config"] as? [String: Any])?["effort"] as? String == "high")
    }

    @Test
    func anthropicsOwnAPIGetsServerSideFallbacks() async throws {
        let success = try HTTPFixture.Response(json: ["stop_reason": "end_turn", "content": [["type": "text", "text": "Ready."]]])
        let fixture = HTTPFixture(responses: [success], host: "api.anthropic.com")
        defer { fixture.close() }
        let client = ClaudeClient(options: options(baseURL: ""), session: fixture.session)
        #expect(client.serverFallbacks)
        var messages: [[String: Any]] = [["role": "user", "content": "Hello"]]
        _ = try await client.converse(system: "Fixture system prompt", tools: [], messages: &messages,
                                       executor: { _, _, _ in Issue.record("Unexpected tool call"); return .text("unexpected") },
                                       onStatus: { _ in })
        let captured = try #require(fixture.requests.first)
        #expect(captured.request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(captured.request.value(forHTTPHeaderField: "anthropic-beta") == "server-side-fallback-2026-07-01")
        #expect(captured.body["fallbacks"] as? String == "default")
    }

    @Test
    func aWatchedAnswerStreamsAndComesBackWhole() async throws {
        let fixture = HTTPFixture(responses: [
            try HTTPFixture.Response(events: Self.events(blocks: [("tool_use", ["id": "t1", "name": "shop__summary", "input": [String: Any]()],
                                                                    ["{\"item\":", " \"123\"}"])], stop: "tool_use")),
            try HTTPFixture.Response(events: Self.events(blocks: [("text", ["text": ""], ["It's ", "ADS Inc's ", "offer."])], stop: "end_turn")),
        ])
        defer { fixture.close() }
        let client = ClaudeClient(options: options(baseURL: fixture.baseURL), session: fixture.session)
        var seen: [String] = []
        client.onText = { seen.append($0) }
        var messages: [[String: Any]] = [["role": "user", "content": "Whose offer?"]]
        var inputs: [[String: Any]] = []
        let reply = try await client.converse(system: "Fixture system prompt", tools: [["name": "shop__summary", "input_schema": ["type": "object"]]],
                                              messages: &messages, executor: { _, input, _ in inputs.append(input); return .text("ADS Inc") },
                                              onStatus: { _ in })

        #expect(reply.text == "It's ADS Inc's offer.")
        #expect(reply.toolCalls == 1)
        #expect(inputs.first?["item"] as? String == "123")   // the tool's input, put back together from its pieces
        #expect(seen.last == "It's ADS Inc's offer.")
        #expect(seen.contains("It's "))                       // the text grew as it came
        #expect(fixture.requests.allSatisfy { $0.body["stream"] as? Bool == true })
        let call = try #require((messages[1]["content"] as? [[String: Any]])?.first)
        #expect(call["type"] as? String == "tool_use" && (call["input"] as? [String: Any])?["item"] as? String == "123")
        #expect(reply.outputTokens == 14)
    }

    @Test
    func anUnwatchedAnswerDoesNotStream() async throws {
        let fixture = HTTPFixture(responses: [try HTTPFixture.Response(json: ["stop_reason": "end_turn", "content": [["type": "text", "text": "Ready."]]])])
        defer { fixture.close() }
        let client = ClaudeClient(options: options(baseURL: fixture.baseURL), session: fixture.session)
        var messages: [[String: Any]] = [["role": "user", "content": "Hello"]]
        _ = try await client.converse(system: "Fixture system prompt", tools: [], messages: &messages,
                                       executor: { _, _, _ in .text("unexpected") }, onStatus: { _ in })
        #expect(fixture.requests.first?.body["stream"] == nil)
    }

    @Test
    func aStreamedRequestTheAPIRefusesSaysWhy() async throws {
        let fixture = HTTPFixture(responses: [try HTTPFixture.Response(json: ["error": ["type": "invalid_request_error", "message": "Fixture bad model."]], status: 400)])
        defer { fixture.close() }
        let client = ClaudeClient(options: options(baseURL: fixture.baseURL), session: fixture.session)
        client.onText = { _ in }
        var messages: [[String: Any]] = [["role": "user", "content": "Hello"]]
        do {
            _ = try await client.converse(system: "Fixture system prompt", tools: [], messages: &messages,
                                           executor: { _, _, _ in .text("unexpected") }, onStatus: { _ in })
            Issue.record("Expected the request to be refused")
        } catch {
            #expect(error.localizedDescription == "API error 400: Fixture bad model.")
        }
    }

    /// The events of one streamed reply: each block's start, its pieces, its stop; then the stop reason and usage.
    static func events(blocks: [(type: String, start: [String: Any], pieces: [String])], stop: String) -> [[String: Any]] {
        var out: [[String: Any]] = [["type": "message_start", "message": ["id": "msg_fixture", "type": "message", "role": "assistant",
                                                                          "content": [Any](), "usage": ["input_tokens": 10, "output_tokens": 1]]]]
        for (i, block) in blocks.enumerated() {
            var start = block.start
            start["type"] = block.type
            out.append(["type": "content_block_start", "index": i, "content_block": start])
            for piece in block.pieces {
                let delta: [String: Any] = block.type == "text" ? ["type": "text_delta", "text": piece] : ["type": "input_json_delta", "partial_json": piece]
                out.append(["type": "content_block_delta", "index": i, "delta": delta])
            }
            out.append(["type": "content_block_stop", "index": i])
        }
        out.append(["type": "ping"])
        out.append(["type": "message_delta", "delta": ["stop_reason": stop, "stop_sequence": NSNull()], "usage": ["output_tokens": 7]])
        out.append(["type": "message_stop"])
        return out
    }

    @Test
    func aHaikuTurnSendsNoEffortAndNoFallbacks() async throws {
        let success = try HTTPFixture.Response(json: ["stop_reason": "end_turn", "content": [["type": "text", "text": "Ready."]]])
        let fixture = HTTPFixture(responses: [success, success])
        defer { fixture.close() }
        let client = ClaudeClient(options: options(baseURL: fixture.baseURL), session: fixture.session)
        client.serverFallbacks = true   // as on Anthropic's own API, without sharing its fixture host with another test
        client.model = "claude-haiku-4-5"
        client.effort = ""
        var messages: [[String: Any]] = [["role": "user", "content": "Hello"]]
        _ = try await client.converse(system: "Fixture system prompt", tools: [], messages: &messages,
                                       executor: { _, _, _ in Issue.record("Unexpected tool call"); return .text("unexpected") },
                                       onStatus: { _ in })
        let haiku = try #require(fixture.requests.first)
        #expect(haiku.body["model"] as? String == "claude-haiku-4-5")
        #expect(haiku.body["output_config"] == nil)
        #expect(haiku.body["fallbacks"] == nil)
        #expect(haiku.request.value(forHTTPHeaderField: "anthropic-beta") == nil)

        // back on the usual model, both return
        client.model = "fixture-model"
        client.effort = "medium"
        messages = [["role": "user", "content": "Hello"]]
        _ = try await client.converse(system: "Fixture system prompt", tools: [], messages: &messages,
                                       executor: { _, _, _ in Issue.record("Unexpected tool call"); return .text("unexpected") },
                                       onStatus: { _ in })
        let usual = try #require(fixture.requests.last)
        #expect((usual.body["output_config"] as? [String: Any])?["effort"] as? String == "medium")
        #expect(usual.body["fallbacks"] as? String == "default")
    }

    @Test
    func gatewayWithoutAnAnthropicKeyAuthenticatesThroughItsOwnHeader() async throws {
        let success = try HTTPFixture.Response(json: ["stop_reason": "end_turn", "content": [["type": "text", "text": "Ready."]]])
        let fixture = HTTPFixture(responses: [success])
        defer { fixture.close() }
        let client = ClaudeClient(options: ClaudeAPIOptions(apiKey: "", model: "fixture-model", effort: "medium", maxTokens: 1024,
                                                            baseURL: fixture.baseURL, headers: ["Authorization": "Bearer fixture-gateway"]),
                                  session: fixture.session)
        #expect(!client.serverFallbacks)
        var messages: [[String: Any]] = [["role": "user", "content": "Hello"]]
        _ = try await client.converse(system: "Fixture system prompt", tools: [], messages: &messages,
                                       executor: { _, _, _ in Issue.record("Unexpected tool call"); return .text("unexpected") },
                                       onStatus: { _ in })
        let captured = try #require(fixture.requests.first)
        #expect(captured.request.value(forHTTPHeaderField: "x-api-key") == nil)
        #expect(captured.request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-gateway")
        #expect(captured.request.value(forHTTPHeaderField: "anthropic-beta") == nil)
        #expect(captured.body["fallbacks"] == nil)
    }

    @Test
    func providerHTTPErrorKeepsTheExistingHistoryAndDoesNotExecuteTools() async throws {
        let fixture = try HTTPFixture(responses: [HTTPFixture.Response(json: ["error": ["type": "authentication_error", "message": "Fixture key rejected."]], status: 401)])
        defer { fixture.close() }
        let client = ClaudeClient(options: options(baseURL: fixture.baseURL), session: fixture.session)
        let original: [[String: Any]] = [["role": "user", "content": "Hello"]]
        var messages = original
        do {
            _ = try await client.converse(system: "Fixture prompt", tools: [], messages: &messages,
                                           executor: { _, _, _ in Issue.record("Unexpected tool call"); return .text("unexpected") },
                                           onStatus: { _ in })
            Issue.record("Expected an API error")
        } catch let error as ClaudeError {
            #expect(error.message == "API error 401: Fixture key rejected.")
        }
        #expect(fixture.requests.count == 1)
        #expect(NSArray(array: messages).isEqual(to: original))
    }

    // MARK: headers made per request (a gateway's short-lived token)

    /// Counts what the client asks of its header source, as a gateway token's script would see it.
    private final class HeaderSource: @unchecked Sendable {
        var made = 0
        var freshAsks = 0
        var fails: String?

        func headers(fresh: Bool) throws -> [String: String] {
            if let fails { throw ClaudeError(message: fails) }
            made += 1
            if fresh { freshAsks += 1 }
            return ["Authorization": "Bearer tok-\(made)"]
        }
    }

    @Test
    func headersMadePerRequestAreSentEachTimeAndMadeAgainAfterTheGatewayTurnsThemDown() async throws {
        let success = try HTTPFixture.Response(json: ["stop_reason": "end_turn", "content": [["type": "text", "text": "Ready."]]])
        let expired = try HTTPFixture.Response(json: ["error": ["type": "authentication_error", "message": "Token expired."]], status: 401)
        let fixture = HTTPFixture(responses: [success, expired, success])
        defer { fixture.close() }
        let client = ClaudeClient(options: ClaudeAPIOptions(apiKey: "", model: "fixture-model", effort: "medium", maxTokens: 1024, baseURL: fixture.baseURL,
                                                            headers: ["X-Consumer-Id": "abc"]), session: fixture.session)
        let source = HeaderSource()
        client.refreshHeaders = { fresh in try source.headers(fresh: fresh) }

        for _ in 0..<2 {
            var messages: [[String: Any]] = [["role": "user", "content": "Hello"]]
            let reply = try await client.converse(system: "Fixture prompt", tools: [], messages: &messages,
                                                  executor: { _, _, _ in Issue.record("Unexpected tool call"); return .text("unexpected") },
                                                  onStatus: { _ in })
            #expect(reply.text == "Ready.")
        }
        // Each request gets the headers as they are now; the one turned down is sent once more with new ones.
        #expect(fixture.requests.map { $0.request.value(forHTTPHeaderField: "Authorization") } == ["Bearer tok-1", "Bearer tok-2", "Bearer tok-3"])
        #expect(fixture.requests.allSatisfy { $0.request.value(forHTTPHeaderField: "X-Consumer-Id") == "abc" })
        #expect(source.freshAsks == 1)
    }

    @Test
    func headersMadeAgainAreTriedOnceAndAFailureToMakeThemEndsTheTurn() async throws {
        let expired = try HTTPFixture.Response(json: ["error": ["type": "authentication_error", "message": "Token expired."]], status: 401)
        let fixture = HTTPFixture(responses: [expired, expired])
        defer { fixture.close() }
        let client = ClaudeClient(options: options(baseURL: fixture.baseURL), session: fixture.session)
        let source = HeaderSource()
        client.refreshHeaders = { fresh in try source.headers(fresh: fresh) }
        var messages: [[String: Any]] = [["role": "user", "content": "Hello"]]
        do {
            _ = try await client.converse(system: "Fixture prompt", tools: [], messages: &messages,
                                           executor: { _, _, _ in Issue.record("Unexpected tool call"); return .text("unexpected") },
                                           onStatus: { _ in })
            Issue.record("Expected an API error")
        } catch let error as ClaudeError {
            #expect(error.message == "API error 401: Token expired. (tried 2 times)")
        }
        #expect(fixture.requests.count == 2 && source.freshAsks == 1)

        // Headers that can't be made send nothing, and say why.
        source.fails = "GATEWAY_TOKEN comes from the script gateway-auth/token, and it failed: Sign in first."
        do {
            _ = try await client.converse(system: "Fixture prompt", tools: [], messages: &messages,
                                           executor: { _, _, _ in Issue.record("Unexpected tool call"); return .text("unexpected") },
                                           onStatus: { _ in })
            Issue.record("Expected the header source's error")
        } catch let error as ClaudeError {
            #expect(error.message == source.fails)
        }
        #expect(fixture.requests.count == 2)
    }

    // MARK: network failures (the bug: a fresh install showed only "The network connection was lost.")

    @Test
    func aDroppedConnectionIsRetriedAndTheQuestionStillGetsAnswered() async throws {
        let success = try HTTPFixture.Response(json: ["stop_reason": "end_turn", "content": [["type": "text", "text": "Ready."]]])
        let fixture = HTTPFixture(responses: [HTTPFixture.Response(failure: URLError(.networkConnectionLost)), success])
        defer { fixture.close() }
        let client = ClaudeClient(options: options(baseURL: fixture.baseURL), session: fixture.session)
        var messages: [[String: Any]] = [["role": "user", "content": "Hello"]]

        let reply = try await client.converse(system: "Fixture prompt", tools: [], messages: &messages,
                                              executor: { _, _, _ in Issue.record("Unexpected tool call"); return .text("unexpected") },
                                              onStatus: { _ in })

        #expect(reply.text == "Ready.")
        #expect(fixture.requests.count == 2)
    }

    @Test
    func aConnectionThatKeepsDroppingSaysWhereWhatAndWhatToTry() async throws {
        let lost = HTTPFixture.Response(failure: URLError(.networkConnectionLost))
        let fixture = HTTPFixture(responses: [lost, lost, lost])
        defer { fixture.close() }
        let host = try #require(URL(string: fixture.baseURL)?.host)
        let client = ClaudeClient(options: options(baseURL: fixture.baseURL), session: fixture.session)
        var messages: [[String: Any]] = [["role": "user", "content": "Hello"]]

        do {
            _ = try await client.converse(system: "Fixture prompt", tools: [], messages: &messages,
                                           executor: { _, _, _ in Issue.record("Unexpected tool call"); return .text("unexpected") },
                                           onStatus: { _ in })
            Issue.record("Expected a connection error")
        } catch let error as ClaudeError {
            #expect(error.message.contains(host))
            #expect(error.message.contains("dropped"))
            #expect(error.message.contains("tried 3 times"))
            #expect(error.message.contains("Check your connection"))
        }
        #expect(fixture.requests.count == 3)
    }

    @Test
    func aBusyServerIsRetriedThenAnswers() async throws {
        let busy = try HTTPFixture.Response(json: ["error": ["type": "overloaded_error", "message": "Overloaded"]], status: 529)
        let success = try HTTPFixture.Response(json: ["stop_reason": "end_turn", "content": [["type": "text", "text": "Ready."]]])
        let fixture = HTTPFixture(responses: [busy, success])
        defer { fixture.close() }
        let reply = try await ask(fixture)
        #expect(reply.text == "Ready.")
        #expect(fixture.requests.count == 2)
    }

    @Test
    func aRateLimitHonorsRetryAfter() async throws {
        let limited = try HTTPFixture.Response(json: ["error": ["type": "rate_limit_error", "message": "Slow down"]], status: 429, headers: ["retry-after": "0"])
        let success = try HTTPFixture.Response(json: ["stop_reason": "end_turn", "content": [["type": "text", "text": "Ready."]]])
        let fixture = HTTPFixture(responses: [limited, success])
        defer { fixture.close() }
        #expect(try await ask(fixture).text == "Ready.")
        #expect(fixture.requests.count == 2)
        #expect(ClaudeClient.retryAfter("2") == 2)
        #expect(ClaudeClient.retryAfter(" 0.5 ") == 0.5)
        #expect(ClaudeClient.retryAfter("Wed, 21 Oct 2026 07:28:00 GMT") == nil)
        #expect(ClaudeClient.retryAfter("-1") == nil)
        #expect(ClaudeClient.retryAfter(nil) == nil)
    }

    @Test
    func aServerThatStaysDownSaysHowManyTimesItTried() async throws {
        let down = try HTTPFixture.Response(json: ["error": ["type": "api_error", "message": "Service unavailable"]], status: 503)
        let fixture = HTTPFixture(responses: [down, down, down])
        defer { fixture.close() }
        do { _ = try await ask(fixture); Issue.record("Expected an API error") }
        catch let error as ClaudeError { #expect(error.message == "API error 503: Service unavailable (tried 3 times)") }
        #expect(fixture.requests.count == 3)
    }

    @Test
    func beingOfflineIsNotRetriedAndSaysSo() async throws {
        let fixture = HTTPFixture(responses: [HTTPFixture.Response(failure: URLError(.notConnectedToInternet))])
        defer { fixture.close() }
        let host = try #require(URL(string: fixture.baseURL)?.host)
        do { _ = try await ask(fixture); Issue.record("Expected an offline error") }
        catch let error as ClaudeError {
            #expect(error.message.contains("offline"))
            #expect(error.message.contains(host))
        }
        #expect(fixture.requests.count == 1)
    }

    @Test
    func aTimeoutIsNotRetriedAndSaysHowLongItWaited() async throws {
        let fixture = HTTPFixture(responses: [HTTPFixture.Response(failure: URLError(.timedOut))])
        defer { fixture.close() }
        do { _ = try await ask(fixture); Issue.record("Expected a timeout error") }
        catch let error as ClaudeError { #expect(error.message.contains("didn't answer within")) }
        #expect(fixture.requests.count == 1)
    }

    @Test
    func aStoppedRequestStaysAStop() async throws {
        let fixture = HTTPFixture(responses: [HTTPFixture.Response(failure: URLError(.cancelled))])
        defer { fixture.close() }
        do { _ = try await ask(fixture); Issue.record("Expected cancellation") }
        catch let error as URLError { #expect(error.code == .cancelled) }
        #expect(fixture.requests.count == 1)
    }

    @Test
    func certificateFailuresPointAtAProxy() {
        let message = ClaudeClient.explain(URLError(.serverCertificateUntrusted), host: "api.anthropic.com", elapsed: 0.2, attempts: 1, timeout: 240)
        #expect(message.contains("api.anthropic.com"))
        #expect(message.contains("proxy"))
    }

    @Test
    func failedAttemptsAreLoggedWithCodeHostAndAttempt() async throws {
        let success = try HTTPFixture.Response(json: ["stop_reason": "end_turn", "content": [["type": "text", "text": "Ready."]]])
        let fixture = HTTPFixture(responses: [HTTPFixture.Response(failure: URLError(.networkConnectionLost)), success])
        defer { fixture.close() }
        let host = try #require(URL(string: fixture.baseURL)?.host)
        let lines = LogLines()
        let client = ClaudeClient(options: options(baseURL: fixture.baseURL), session: fixture.session, logger: { lines.append($0) })
        client.retryDelays = [0, 0]
        var messages: [[String: Any]] = [["role": "user", "content": "Hello"]]
        _ = try await client.converse(system: "Fixture prompt", tools: [], messages: &messages,
                                       executor: { _, _, _ in .text("unexpected") }, onStatus: { _ in })
        #expect(lines.all.contains { $0.contains("URLError -1005") && $0.contains(host) && $0.contains("attempt 1") })
    }

    @Test
    func toolErrorsAreLoggedNotJustTheCalls() async throws {
        let toolUse = try HTTPFixture.Response(json: ["stop_reason": "tool_use", "content": [["type": "tool_use", "id": "call-1", "name": "lookup", "input": ["q": "status"]]]])
        let done = try HTTPFixture.Response(json: ["stop_reason": "end_turn", "content": [["type": "text", "text": "Done."]]])
        let fixture = HTTPFixture(responses: [toolUse, done])
        defer { fixture.close() }
        let lines = LogLines()
        let client = ClaudeClient(options: options(baseURL: fixture.baseURL), session: fixture.session, logger: { lines.append($0) })
        var messages: [[String: Any]] = [["role": "user", "content": "Hello"]]
        _ = try await client.converse(system: "Fixture prompt", tools: [["name": "lookup"]], messages: &messages,
                                       executor: { _, _, _ in .text("Lookup service is down.", isError: true) }, onStatus: { _ in })
        #expect(lines.all.contains("tool error: lookup: Lookup service is down."))
    }

    @Test
    func aReplyCutOffInsideAToolCallIsAskedAgainWithMoreRoom() async throws {
        let cut = try HTTPFixture.Response(json: ["stop_reason": "max_tokens", "usage": ["input_tokens": 10, "output_tokens": 1024],
            "content": [["type": "text", "text": "Submitting."], ["type": "tool_use", "id": "cut-call", "name": "submit_reading_collection", "input": [:]]]])
        let whole = try HTTPFixture.Response(json: ["stop_reason": "tool_use", "usage": ["input_tokens": 10, "output_tokens": 1500],
            "content": [["type": "tool_use", "id": "whole-call", "name": "submit_reading_collection", "input": ["items": 25]]]])
        let done = try HTTPFixture.Response(json: ["stop_reason": "end_turn", "usage": ["input_tokens": 20, "output_tokens": 3],
            "content": [["type": "text", "text": "Saved."]]])
        let fixture = HTTPFixture(responses: [cut, whole, done])
        defer { fixture.close() }
        let lines = LogLines(), calls = LogLines()
        let client = ClaudeClient(options: options(baseURL: fixture.baseURL), session: fixture.session, logger: { lines.append($0) })
        var messages: [[String: Any]] = [["role": "user", "content": "Read the inbox."]]
        let reply = try await client.converse(system: "Fixture prompt", tools: [["name": "submit_reading_collection"]], messages: &messages,
                                              executor: { name, _, _ in calls.append(name); return .text("Saved locally.") }, onStatus: { _ in })

        #expect(reply.text == "Saved.")
        #expect(calls.all == ["submit_reading_collection"])                // the cut-off call never ran
        #expect(fixture.requests.map { $0.body["max_tokens"] as? Int } == [1024, 2048, 2048])
        #expect(!String(describing: messages).contains("cut-call"))
        #expect(reply.outputTokens == 1024 + 1500 + 3)                     // the cut-off attempt is still counted
        #expect(lines.all.contains("reply cut off inside a tool call at 1024 tokens; asking again with 2048"))
    }

    @Test
    func aReplyStillCutOffAtTheCeilingComesBackWithoutItsUnfinishedCall() async throws {
        let cut = try HTTPFixture.Response(json: ["stop_reason": "max_tokens",
            "content": [["type": "tool_use", "id": "cut-call", "name": "submit_reading_collection", "input": [:]]]])
        let fixture = HTTPFixture(responses: [cut, cut])
        defer { fixture.close() }
        let client = ClaudeClient(options: options(baseURL: fixture.baseURL), session: fixture.session)
        client.maxTokens = 16_000
        var messages: [[String: Any]] = [["role": "user", "content": "Read the inbox."]]
        let reply = try await client.converse(system: "Fixture prompt", tools: [["name": "submit_reading_collection"]], messages: &messages,
                                              executor: { _, _, _ in Issue.record("An unfinished call must not run"); return .text("unexpected") },
                                              onStatus: { _ in })

        #expect(fixture.requests.map { $0.body["max_tokens"] as? Int } == [16_000, 32_000])
        #expect(reply.text.hasSuffix(ClaudeClient.cutOffNote))
        #expect(!String(describing: messages).contains("cut-call"))       // the history stays valid for the next turn
    }

    /// #306 ruling A: the API connection says how a turn ended, like Claude Code does, so a tool cap shows the same
    /// handback on either connection. The cap is recorded when the summarizing round starts; the latch from the batch rule.
    @Test
    func aTurnThatHitsTheToolCapEndsAsToolLimitAndNamesTheLatch() async throws {
        func use(_ id: String, _ name: String, computer: Bool = false) -> [String: Any] {
            var block: [String: Any] = ["type": "tool_use", "id": id, "name": name, "input": [:]]
            if computer { block["toolset_name"] = "computer" }
            return block
        }
        let fixture = try HTTPFixture(responses: [
            HTTPFixture.Response(json: ["stop_reason": "tool_use", "content": [use("c1", "left_click", computer: true), use("c2", "type", computer: true)]]),
            HTTPFixture.Response(json: ["stop_reason": "tool_use", "content": [use("l1", "notes__lookup")]]),
            HTTPFixture.Response(json: ["stop_reason": "tool_use", "content": [use("l2", "notes__lookup")]]),
            HTTPFixture.Response(json: ["stop_reason": "end_turn", "content": [["type": "text", "text": "I tried Save and looked up the notes."]]]),
        ])
        defer { fixture.close() }
        let client = ClaudeClient(options: options(baseURL: fixture.baseURL), session: fixture.session)
        client.maxToolRounds = 2
        var messages: [[String: Any]] = [["role": "user", "content": "Save it."]]
        var calls: [String] = []
        let reply = try await client.converse(system: "Fixture prompt", tools: [["type": "computer_toolset_20260801"], ["name": "notes__lookup"]],
                                              messages: &messages, executor: { name, _, _ in
            calls.append(name)
            return name == "left_click" ? .text("Not done: the button moved.", isError: true) : .text("ok")
        }, onStatus: { _ in })

        #expect(calls == ["left_click", "notes__lookup"])
        #expect(reply.ended == TurnEnd(kind: .toolLimit, calls: 2, cap: 2, latchedBy: "left_click"))
        #expect(reply.text == "I tried Save and looked up the notes.")
        #expect(ToolHistory.isWellFormed(messages))
    }

    /// How a turn's computer actions ended: "no" is refused, "bad" really failed, the rest didn't run. A failure counts
    /// over a refusal whichever came first, and of what a refusal stopped, only an action counts.
    @Test(arguments: [
        ("no", "key was refused", "key", true, nil), ("no no2", "key was refused", "key", true, nil),
        ("no bad", "left_click failed", "left_click", false, nil), ("bad no", "left_click failed", "left_click", false, nil),
        ("no screenshot", "key was refused", "key", true, nil), ("no screenshot type scroll", "key was refused, type not run", "key", true, "type"),
        ("bad type", "left_click failed", "left_click", false, nil),
    ] as [(String, String, String, Bool, String?)])
    func aTurnSaysWhetherItWasRefusedOrFailed(steps: String, line: String, by: String, refused: Bool, blocked: String?) {
        var end = TurnEnd(kind: .answer, calls: 1, cap: 40)
        for step in steps.split(separator: " ").map(String.init) {
            switch step {
            case "no": end.computerActionFailed("key", refused: true)
            case "no2": end.computerActionFailed("hold_key", refused: true)
            case "bad": end.computerActionFailed("left_click", refused: false)
            default: end.computerActionBlocked(step)
            }
        }
        #expect(end == TurnEnd(kind: .answer, calls: 1, cap: 40, latchedBy: by, latchedByRefusal: refused, blockedAction: blocked))
        #expect(end.line == "turn: ended answer, 1 of 40 tool calls, computer actions stopped after \(line)")
    }

    @Test
    func aTurnThatAnswersWithoutTheCapEndsAsAnAnswer() async throws {
        let fixture = try HTTPFixture(responses: [
            HTTPFixture.Response(json: ["stop_reason": "end_turn", "content": [["type": "text", "text": "Done."]]]),
        ])
        defer { fixture.close() }
        let reply = try await ask(fixture)
        #expect(reply.ended == TurnEnd(kind: .answer, calls: 0, cap: ClaudeClient(options: options(baseURL: fixture.baseURL)).maxToolRounds))
    }

    /// The summarizing round is the last one. Before, the counter went back to one under the cap, so a model that kept
    /// calling tools alternated a real round with a refused one and never stopped.
    @Test
    func toolsCalledAgainAfterTheSummarizingRoundDoNotRunAndTheTurnEnds() async throws {
        let again = try HTTPFixture.Response(json: ["stop_reason": "tool_use", "content": [
            ["type": "text", "text": "Still looking."],
            ["type": "tool_use", "id": "x", "name": "notes__lookup", "input": [:]]]])
        let fixture = HTTPFixture(responses: [again, again, again, again, again, again])
        defer { fixture.close() }
        let client = ClaudeClient(options: options(baseURL: fixture.baseURL), session: fixture.session)
        client.maxToolRounds = 1
        var messages: [[String: Any]] = [["role": "user", "content": "Find it."]]
        var calls = 0
        let reply = try await client.converse(system: "Fixture prompt", tools: [["name": "notes__lookup"]], messages: &messages,
                                              executor: { _, _, _ in calls += 1; return .text("ok") }, onStatus: { _ in })

        #expect(calls == 1)
        #expect(fixture.requests.count == 3)       // one real round, the summarizing round, then the turn ends
        #expect(reply.ended?.kind == .toolLimit)
        #expect(reply.text == "Still looking.")
        #expect(ToolHistory.isWellFormed(messages))
        #expect(messages.last?["role"] as? String == "assistant")
    }

    private func ask(_ fixture: HTTPFixture) async throws -> ClaudeReply {
        let client = ClaudeClient(options: options(baseURL: fixture.baseURL), session: fixture.session)
        client.retryDelays = [0, 0]
        var messages: [[String: Any]] = [["role": "user", "content": "Hello"]]
        return try await client.converse(system: "Fixture prompt", tools: [], messages: &messages,
                                         executor: { _, _, _ in Issue.record("Unexpected tool call"); return .text("unexpected") },
                                         onStatus: { _ in })
    }

    private func options(baseURL: String) -> ClaudeAPIOptions {
        ClaudeAPIOptions(apiKey: "fixture-api-key", model: "fixture-model", effort: "medium", maxTokens: 1024, baseURL: baseURL)
    }
}

private final class LogLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) { lock.lock(); lines.append(line); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }
}

private final class HTTPFixture: @unchecked Sendable {
    struct Response {
        let status: Int
        let data: Data
        var headers: [String: String] = [:]
        /// The connection fails instead of answering, e.g. URLError(.networkConnectionLost).
        var failure: URLError?

        init(json: [String: Any], status: Int = 200, headers: [String: String] = [:]) throws {
            self.status = status
            self.data = try JSONSerialization.data(withJSONObject: json)
            self.headers = headers
        }

        init(failure: URLError) {
            status = 0
            data = Data()
            self.failure = failure
        }

        /// A streamed reply: each event as an `event:` line and a `data:` line, the way the API sends them.
        init(events: [[String: Any]]) throws {
            status = 200
            var body = ""
            for event in events {
                let json = String(decoding: try JSONSerialization.data(withJSONObject: event), as: UTF8.self)
                body += "event: \(event["type"] as? String ?? "message")\ndata: \(json)\n\n"
            }
            data = Data(body.utf8)
            headers = ["Content-Type": "text/event-stream"]
        }
    }

    struct CapturedRequest {
        let request: URLRequest
        let body: [String: Any]
    }

    let session: URLSession
    let baseURL: String
    private let host: String
    private let lock = NSLock()
    private var responses: [Response]
    private var captured: [CapturedRequest] = []

    /// A made-up gateway host by default; pass a host to stand in for a real one (requests never leave the process).
    init(responses: [Response], host: String? = nil) {
        self.responses = responses
        if let host {
            self.host = host
            baseURL = "https://\(host)"
        } else {
            self.host = "fixture-\(UUID().uuidString.lowercased()).example.test"
            baseURL = "https://\(self.host)/gateway"
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureURLProtocol.self]
        session = URLSession(configuration: configuration)
        FixtureURLProtocol.registry.register(self, host: self.host)
    }

    var requests: [CapturedRequest] {
        lock.lock()
        defer { lock.unlock() }
        return captured
    }

    func close() {
        session.invalidateAndCancel()
        FixtureURLProtocol.registry.remove(host: host)
    }

    func response(for request: URLRequest) throws -> Response {
        let data: Data
        if let body = request.httpBody {
            data = body
        } else if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count < 0 { throw stream.streamError ?? URLError(.cannotDecodeRawData) }
                if count == 0 { break }
                bytes.append(contentsOf: buffer.prefix(count))
            }
            data = bytes
        } else {
            throw URLError(.cannotDecodeRawData)
        }
        guard let body = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }
        lock.lock()
        defer { lock.unlock() }
        captured.append(CapturedRequest(request: request, body: body))
        guard !responses.isEmpty else { throw URLError(.badServerResponse) }
        return responses.removeFirst()
    }
}

private final class FixtureURLProtocol: URLProtocol {
    final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var fixtures: [String: HTTPFixture] = [:]

        func register(_ fixture: HTTPFixture, host: String) {
            lock.lock()
            defer { lock.unlock() }
            fixtures[host] = fixture
        }

        func remove(host: String) {
            lock.lock()
            defer { lock.unlock() }
            fixtures.removeValue(forKey: host)
        }

        func fixture(for host: String) -> HTTPFixture? {
            lock.lock()
            defer { lock.unlock() }
            return fixtures[host]
        }
    }

    static let registry = Registry()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            guard let url = request.url, let host = url.host, let fixture = Self.registry.fixture(for: host) else {
                throw URLError(.unsupportedURL)
            }
            let fixtureResponse = try fixture.response(for: request)
            if let failure = fixtureResponse.failure { throw failure }
            let headers = fixtureResponse.headers.merging(["Content-Type": "application/json"]) { given, _ in given }
            guard let response = HTTPURLResponse(url: url, statusCode: fixtureResponse.status, httpVersion: "HTTP/1.1", headerFields: headers) else {
                throw URLError(.badServerResponse)
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: fixtureResponse.data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
