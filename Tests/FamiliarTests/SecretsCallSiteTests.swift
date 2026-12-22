import Foundation
import Testing
@testable import Familiar

/// #395 PR 1, one test per call site that used to read the store directly: each site's own default now resolves by
/// handle, so in a home set by the environment it gets nothing when withheld, and under `fixture` only what that home's
/// own secrets.json holds. `Secrets.$scope` stands in for the launch's source and store for the current task only, so
/// nothing here reads the Keychain or a real home.
@Suite
struct SecretsCallSiteTests {
    static let fixture = ["SHOP_API_KEY": "fixture-k1", "SHOP_GW": "fixture-gw", "ANTHROPIC_API_KEY": "sk-fixture",
                          LinkedTools.tokenKey: "github_pat_fixture"]

    /// Runs `body` with the given source and a fresh fixture file holding `fixture`.
    static func inScope<T>(_ source: Secrets.Source, _ body: () throws -> T) throws -> T {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("secrets-scope-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("secrets.json")
        try JSONSerialization.data(withJSONObject: fixture).write(to: file)
        return try Secrets.$scope.withValue(Secrets.Scope(source: source, file: file)) { try body() }
    }

    // 1. ScriptRunner: the required secrets handed to a script's child.
    @Test func aScriptGetsNoSecretWhenWithheldAndOnlyTheFixturesUnderFixture() throws {
        #expect(try Self.inScope(.withheld) { ScriptRunner.secretEnv(["SHOP_API_KEY"], for: "shop__orders") } == [:])
        #expect(try Self.inScope(.fixture) { ScriptRunner.secretEnv(["SHOP_API_KEY", "NOT_IN_THE_FIXTURE"], for: "shop__orders") }
                == ["SHOP_API_KEY": "fixture-k1"])
    }

    // 2. ConversationBackend: a gateway header naming a secret (make and setupMessage).
    private static var gatewayConfig: Config {
        var config = Config()
        config.connectionMode = "api"
        config.apiBaseURL = "https://gateway.example.com"
        config.apiHeaders = ["X-Gateway-Key": "$SHOP_GW"]
        return config
    }

    @Test func aGatewayHeaderIsUnresolvedWhenWithheldAndFromTheFixtureUnderFixture() throws {
        let config = Self.gatewayConfig
        #expect(try Self.inScope(.withheld) { ConversationBackend.make(config: config) } == nil)
        #expect(try Self.inScope(.withheld) { ConversationBackend.setupMessage(config: config) }.contains("SHOP_GW"))
        #expect(try Self.inScope(.fixture) { ConversationBackend.make(config: config) } != nil)
        #expect(try !Self.inScope(.fixture) { ConversationBackend.setupMessage(config: config) }.contains("SHOP_GW"))
    }

    // 3. Config.resolvedApiKey (ruling g): config.json's key and the stored one.
    @Test func theApiKeyIsNilWhenWithheldAndTheFixturesUnderFixture() throws {
        var config = Config()
        #expect(try Self.inScope(.withheld) { config.resolvedApiKey } == nil)
        #expect(try Self.inScope(.fixture) { config.resolvedApiKey } == "sk-fixture")
        config.apiKey = "sk-config"
        #expect(try Self.inScope(.withheld) { config.resolvedApiKey } == nil)
        #expect(try Self.inScope(.fixture) { config.resolvedApiKey } == "sk-config")
    }

    // 4. Settings: the fields read through SecretStore.live.
    @Test func settingsShowNoSecretWhenWithheldAndTheFixturesUnderFixture() throws {
        #expect(try Self.inScope(.withheld) { SettingsModel.SecretStore.live.get("SHOP_API_KEY") } == nil)
        #expect(try Self.inScope(.fixture) { SettingsModel.SecretStore.live.get("SHOP_API_KEY") } == "fixture-k1")
        #expect(try Self.inScope(.fixture) { SettingsModel.SecretStore.live.get("NOT_IN_THE_FIXTURE") } == nil)
    }

    // 5. LinkedTools: the team-tools token the updater reads by default.
    @Test func theTeamToolsTokenIsUnresolvedWhenWithheldAndTheFixturesUnderFixture() throws {
        #expect(try Self.inScope(.withheld) { LinkedTools.storedToken() } == nil)
        #expect(try Self.inScope(.fixture) { LinkedTools.storedToken() } == "github_pat_fixture")
    }

    // 6. SecretScripts.warm: the saved secrets its headers name. Until PR 3, a secret's script still runs when withheld,
    //    with no saved secret to fall back on.
    @Test func warmReadsNoSavedSecretWhenWithheldAndTheFixturesUnderFixture() throws {
        #expect(try Self.inScope(.withheld) { ScriptedSecrets.storedSecret("SHOP_GW") } == nil)
        #expect(try Self.inScope(.fixture) { ScriptedSecrets.storedSecret("SHOP_GW") } == "fixture-gw")
        #expect(try Self.inScope(.fixture) { ScriptedSecrets.storedSecret("NOT_IN_THE_FIXTURE") } == nil)
    }
}
