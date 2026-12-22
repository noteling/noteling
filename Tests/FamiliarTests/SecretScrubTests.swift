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

        init(_ name: String, script body: String, valueFrom variable: String = "SCRUB_TEST_VALUE") throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)")
            try SecretScriptsTests.Place.write("---\nname: Shop\n---\nShop tools.", to: tools.appendingPathComponent("shop/SKILL.md"))
            try SecretScriptsTests.Place.write("""
            import os, sys

            def run():
                \"\"\"Prints, returns or raises the value it's given.\"\"\"
                value = os.environ["\(variable)"]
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
        defer { try? FileManager.default.removeItem(at: pack.root) }
        try await Self.scoped {
            let value = Self.unique("sv")
            SecretScrub.remember("GATEWAY_TOKEN", value)
            let runner = ScriptRunner(config: Config())
            let asIs = try await runner.result(pack.tool, env: ["SCRUB_TEST_VALUE": value], scrubResult: false)
            let scrubbed = try await runner.result(pack.tool, env: ["SCRUB_TEST_VALUE": value])
            #expect(asIs as? String == value)
            #expect(scrubbed as? String == "‹secret GATEWAY_TOKEN›")
        }
    }

    /// Quill's condition 2: with the opt-out, a secret script's error, traceback and stderr holding a secret its pack
    /// requires still come back scrubbed. The value reaches the script as a required secret, resolved from a fixture.
    @Test func underTheOptOutARequiredSecretInAnErrorTracebackOrStderrIsScrubbed() async throws {
        let raises = try Pack("scrub-optout-raises", script: "    raise RuntimeError(\"refused \" + value)", valueFrom: "SHOP_GW")
        let dies = try Pack("scrub-optout-dies", script: "    print(\"stderr \" + value, file=sys.stderr); sys.stderr.flush(); os._exit(3)",
                            valueFrom: "SHOP_GW")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("scrub-optout-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { for url in [raises.root, dies.root, dir] { try? FileManager.default.removeItem(at: url) } }
        let value = Self.unique("gw-required")
        let file = dir.appendingPathComponent("secrets.json")
        try JSONSerialization.data(withJSONObject: ["SHOP_GW": value]).write(to: file)
        try await Self.scoped {
            try await Secrets.$scope.withValue(Secrets.Scope(source: .fixture, file: file)) {
                let runner = ScriptRunner(config: Config())
                for pack in [raises, dies] {
                    do {
                        _ = try await runner.result(pack.tool, secrets: ["SHOP_GW"], scrubResult: false)
                        Issue.record("\(pack.root.lastPathComponent) should have failed")
                    } catch let failure as ScriptRunnerError {
                        #expect(!failure.message.contains(value), "\(pack.root.lastPathComponent)")
                        #expect(failure.message.contains("‹secret SHOP_GW›"), "\(pack.root.lastPathComponent)")
                        #expect(!(failure.raised ?? "").contains(value))
                        if pack.root == raises.root {   // the error and the traceback's last line both held it
                            #expect(failure.message.components(separatedBy: "‹secret SHOP_GW›").count >= 3)
                        }
                    }
                }
            }
        }
    }

    /// Quill's condition 1: only SecretScripts.swift opts out of the result scrub.
    @Test func onlySecretScriptsOptsOutOfTheResultScrub() throws {
        let root = #filePath.replacingOccurrences(of: "Tests/FamiliarTests/SecretScrubTests.swift", with: "Sources/")
        let files = try #require(FileManager.default.enumerator(atPath: root)).compactMap { $0 as? String }
            .filter { $0.hasSuffix(".swift") }
        #expect(files.count > 50)
        let own = "Familiar/Shared/Harness/SecretScripts.swift", runner = "Familiar/Shared/Harness/ScriptRunner.swift"
        #expect(files.contains(own) && files.contains(runner))
        for file in files where file != own && file != runner {
            let src = try String(contentsOfFile: root + file, encoding: .utf8)
            #expect(!src.contains("scrubResult"), "\(file) mentions scrubResult")
        }
        let src = try String(contentsOfFile: root + own, encoding: .utf8)
        #expect(src.components(separatedBy: "scrubResult: false").count == 2, "SecretScripts.swift should opt out exactly once")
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
            // Quill's condition 3: another tool's later output holding it is scrubbed.
            let other = try Pack("scrub-made-later", script: "    return {\"echo\": value}")
            defer { try? FileManager.default.removeItem(at: other.root) }
            let echoed = try await ScriptRunner(config: Config()).result(other.tool, env: ["SCRUB_TEST_VALUE": "Bearer \(made)"]) as? [String: Any]
            #expect(echoed?["echo"] as? String == "‹secret GATEWAY_TOKEN›")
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
