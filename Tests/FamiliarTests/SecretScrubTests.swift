import Foundation
import Testing
@testable import Familiar

/// #395 PR 2: a value handed out by handle never reaches a finding, the log or the model's text as itself. Each test
/// binds its own `SecretScrub.Values`, so the values it adds don't scrub another test's output.
@Suite
struct SecretScrubTests {
    static func scoped<T>(_ body: () async throws -> T) async rethrows -> T {
        try await SecretScrub.$values.withValue(SecretScrub.Values()) { try await body() }
    }

    static func unique(_ prefix: String) -> String { prefix + "-" + UUID().uuidString.prefix(8).lowercased() }

    // The scrub itself.
    @Test func aRememberedValueIsReplacedByItsHandleWhereverItAppears() async {
        await Self.scoped {
            SecretScrub.remember("SHOP_API_KEY", "k-abc123")
            #expect(SecretScrub.scrub("key k-abc123 sent") == "key ‹secret SHOP_API_KEY› sent")
            #expect(SecretScrub.scrub("xk-abc123y") == "x‹secret SHOP_API_KEY›y")   // in a substring
            #expect(SecretScrub.scrub("k-abc123 and k-abc123") == "‹secret SHOP_API_KEY› and ‹secret SHOP_API_KEY›")
            #expect(SecretScrub.scrub("never resolved: k-zzz999") == "never resolved: k-zzz999")
        }
    }

    @Test func aValueShorterThanFourIsntScrubbedAndFourIs() async {
        await Self.scoped {
            SecretScrub.remember("PIN3", "abc")
            SecretScrub.remember("PIN4", "wxyz")
            #expect(SecretScrub.minimumLength == 4)
            #expect(SecretScrub.scrub("abc wxyz") == "abc ‹secret PIN4›")
        }
    }

    @Test func aLongerValueHoldingAShorterOneIsReplacedWhole() async {
        await Self.scoped {
            SecretScrub.remember("SHORT", "token-1234")
            SecretScrub.remember("LONG", "token-1234-tail")
            #expect(SecretScrub.scrub("a token-1234-tail b token-1234") == "a ‹secret LONG› b ‹secret SHORT›")
        }
    }

    @Test func listsAndObjectsAreScrubbedAllTheWayDown() async throws {
        await Self.scoped {
            SecretScrub.remember("SHOP_API_KEY", "k-abc123")
            let scrubbed = SecretScrub.scrub(any: ["a": ["b": "v k-abc123"], "list": ["k-abc123", 3], "k-abc123": true] as [String: Any])
            let d = scrubbed as? [String: Any]
            #expect((d?["a"] as? [String: Any])?["b"] as? String == "v ‹secret SHOP_API_KEY›")
            #expect((d?["list"] as? [Any])?.first as? String == "‹secret SHOP_API_KEY›")
            #expect((d?["list"] as? [Any])?.last as? Int == 3)
            #expect(d?["‹secret SHOP_API_KEY›"] as? Bool == true && d?["k-abc123"] == nil)
        }
    }

    // Where values join the set.
    @Test func whatResolveHandsOutJoinsTheSet() async throws {
        try await Self.scoped {
            let value = Self.unique("fixture-val")
            #expect(Secrets.resolve("SHOP_API_KEY", for: "a test", source: .fixture) { _ in value } == value)
            #expect(SecretScrub.scrub("got \(value)") == "got ‹secret SHOP_API_KEY›")
            // Through a call site's own default, under a fixture home's file.
            let env = try SecretsCallSiteTests.inScope(.fixture) { ScriptRunner.secretEnv(["SHOP_GW"], for: "shop__orders") }
            #expect(env == ["SHOP_GW": "fixture-gw"])
            #expect(SecretScrub.scrub("fixture-gw") == "‹secret SHOP_GW›")
        }
    }

    @Test func aWithheldHandleAddsNothing() async {
        await Self.scoped {
            #expect(Secrets.resolve("SHOP_API_KEY", for: "a test", source: .withheld) { _ in "would-be-value" } == nil)
            #expect(SecretScrub.scrub("would-be-value") == "would-be-value")
        }
    }

    // Ruling (g): config.json's apiKey, honoured under fixture, is scrubbed too.
    @Test func theConfigApiKeyJoinsTheSet() async {
        await Self.scoped {
            var config = Config()
            config.apiKey = Self.unique("sk-config")
            #expect(config.resolvedApiKey(source: .fixture, secret: { _ in nil }) == config.apiKey)
            #expect(SecretScrub.scrub("x-api-key: \(config.apiKey)") == "x-api-key: ‹secret ANTHROPIC_API_KEY›")
        }
    }

    // The ScriptRunner choke point: what a script prints, returns and raises.
    struct Pack {
        let root: URL
        var tools: URL { root.appendingPathComponent("tools") }

        init(_ name: String, script body: String) throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)")
            try SecretScriptsTests.Place.write("---\nname: Shop\n---\nShop tools.", to: tools.appendingPathComponent("shop/SKILL.md"))
            try SecretScriptsTests.Place.write("""
            import os, sys

            def run():
                \"\"\"Prints, returns or raises the value it's given.\"\"\"
                value = os.environ["SCRUB_TEST_VALUE"]
            \(body)
            """, to: tools.appendingPathComponent("shop/scripts/orders.py"))
        }

        var tool: ScriptTool {
            let file = tools.appendingPathComponent("shop/scripts/orders.py")
            return ScriptTool(id: "shop__orders", packDir: "shop", fileName: "orders.py", path: file, description: "",
                              inputSchema: ["type": "object", "properties": [:]], dependencies: [])
        }
    }

    @Test func whatAScriptPrintsAndReturnsArrivesScrubbed() async throws {
        let pack = try Pack("scrub-returns", script: """
                print("printed", value)
                print("to stderr", value, file=sys.stderr)
                return {"nested": {"auth": "Bearer " + value}, "list": [value, 3]}
            """)
        defer { try? FileManager.default.removeItem(at: pack.root) }
        try await Self.scoped {
            let value = Self.unique("sv")
            SecretScrub.remember("SHOP_API_KEY", value)
            let runner = ScriptRunner(config: Config())
            let env = ["SCRUB_TEST_VALUE": value]

            // What the model sees.
            let text = try await runner.run(pack.tool, args: [:], context: nil, env: env)
            #expect(!text.contains(value))
            #expect(text.contains("Bearer ‹secret SHOP_API_KEY›") && text.contains("printed ‹secret SHOP_API_KEY›"))

            // What a job's findings get.
            let result = try await runner.result(pack.tool, env: env) as? [String: Any]
            #expect((result?["nested"] as? [String: Any])?["auth"] as? String == "Bearer ‹secret SHOP_API_KEY›")
            #expect((result?["list"] as? [Any])?.first as? String == "‹secret SHOP_API_KEY›")
        }
    }

    @Test func aValueJsonEscapesIsScrubbedInTheParsedResult() async throws {
        let pack = try Pack("scrub-escaped", script: "    return {\"v\": value}")
        defer { try? FileManager.default.removeItem(at: pack.root) }
        try await Self.scoped {
            let value = "pässwörd/" + Self.unique("x")   // run_tool.py writes it as \\u00e4 …
            SecretScrub.remember("SHOP_PASSWORD", value)
            let result = try await ScriptRunner(config: Config()).result(pack.tool, env: ["SCRUB_TEST_VALUE": value]) as? [String: Any]
            #expect(result?["v"] as? String == "‹secret SHOP_PASSWORD›")
        }
    }

    @Test func whatAScriptRaisesOrWritesToStderrArrivesScrubbed() async throws {
        let raises = try Pack("scrub-raises", script: "    raise RuntimeError(\"refused \" + value)")
        let dies = try Pack("scrub-dies", script: "    print(\"stderr \" + value, file=sys.stderr); sys.stderr.flush(); os._exit(3)")
        defer { try? FileManager.default.removeItem(at: raises.root); try? FileManager.default.removeItem(at: dies.root) }
        try await Self.scoped {
            let value = Self.unique("sv")
            SecretScrub.remember("SHOP_API_KEY", value)
            let runner = ScriptRunner(config: Config())
            for pack in [raises, dies] {
                do {
                    _ = try await runner.result(pack.tool, env: ["SCRUB_TEST_VALUE": value])
                    Issue.record("\(pack.root.lastPathComponent) should have failed")
                } catch let failure as ScriptRunnerError {
                    #expect(!failure.message.contains(value))
                    #expect(failure.message.contains("‹secret SHOP_API_KEY›"))
                    #expect(!(failure.raised ?? "").contains(value))
                }
            }
        }
    }

    @Test func theSecretMakingCallGetsItsResultAsIsButNotItsErrors() async throws {
        let pack = try Pack("scrub-made", script: "    return value")
        let raises = try Pack("scrub-made-raises", script: "    raise RuntimeError(\"refused \" + value)")
        defer { try? FileManager.default.removeItem(at: pack.root); try? FileManager.default.removeItem(at: raises.root) }
        try await Self.scoped {
            let value = Self.unique("sv")
            SecretScrub.remember("GATEWAY_TOKEN", value)
            let runner = ScriptRunner(config: Config())
            #expect(try await runner.result(pack.tool, env: ["SCRUB_TEST_VALUE": value], scrubsResult: false) as? String == value)
            #expect(try await runner.result(pack.tool, env: ["SCRUB_TEST_VALUE": value]) as? String == "‹secret GATEWAY_TOKEN›")
            do {
                _ = try await runner.result(raises.tool, env: ["SCRUB_TEST_VALUE": value], scrubsResult: false)
                Issue.record("should have failed")
            } catch let failure as ScriptRunnerError {
                #expect(!failure.message.contains(value) && failure.message.contains("‹secret GATEWAY_TOKEN›"))
            }
        }
    }

    // A made secret joins the set, and its header still carries the real value.
    @MainActor @Test func aMadeSecretJoinsTheSetAndItsHeaderKeepsTheValue() async throws {
        let made = Self.unique("tok-made")
        let place = try SecretScriptsTests.Place("scrub-made-secret", returns: "return \"Bearer \(made)\"")
        defer { try? FileManager.default.removeItem(at: place.root) }
        try await Self.scoped {
            let headers = try await place.secrets().headers(for: place.config, secret: { _ in nil })
            #expect(headers["Authorization"] == "Bearer \(made)")
            #expect(SecretScrub.scrub("sent Bearer \(made)") == "sent ‹secret GATEWAY_TOKEN›")
        }
    }

    // The MemoryLog choke point.
    @Test func aLogRowHoldingAValueIsWrittenScrubbed() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("scrub-log-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try await Self.scoped {
            let value = Self.unique("sv")
            SecretScrub.remember("SHOP_API_KEY", value)
            let log = MemoryLog(directory: dir)
            log.append(["job": "own/orders", "row": ["note": "used \(value)", "list": [value]], "failed": "refused \(value)"])
            let text = try String(contentsOf: log.file(for: log.clock()), encoding: .utf8)
            #expect(!text.contains(value))
            let line = try #require(log.lines(on: log.clock()).first)
            #expect((line["row"] as? [String: Any])?["note"] as? String == "used ‹secret SHOP_API_KEY›")
            #expect(line["failed"] as? String == "refused ‹secret SHOP_API_KEY›")
        }
    }
}
