import Foundation
import Testing
@testable import Familiar

/// #395 PR 1: secrets are named by handle and resolved in one place. A home named by `$NOTELING_HOME` or
/// `$FAMILIAR_HOME` (a test or scratch copy of the app) resolves nothing unless its config.json says
/// `"secretsSource": "fixture"`, and then only from its own secrets.json. The default home is unchanged. Pure inputs
/// only: nothing here touches the Keychain or a real home.
@Suite
struct SecretsSourceTests {
    private static let overrides = ["NOTELING_HOME", "FAMILIAR_HOME"]

    // MARK: - Which source a launch uses

    @Test(arguments: overrides, ["", "none", "bogus", "Fixture", "store"])
    func anOverrideHomeWithholdsEverySecretByDefault(variable: String, configValue: String) {
        #expect(Secrets.chooseSource(configValue: configValue, environment: [variable: "/tmp/scratch-home"]) == .withheld,
                "\(variable) set, secretsSource \(configValue)")
    }

    @Test(arguments: overrides)
    func anOverrideHomeReadsItsOwnFileOnlyWhenItSaysFixture(variable: String) {
        #expect(Secrets.chooseSource(configValue: "fixture", environment: [variable: "/tmp/scratch-home"]) == .fixture)
    }

    /// The default home ignores the setting: it keeps its store, whatever config.json says.
    @Test(arguments: ["", "none", "fixture"])
    func theDefaultHomeKeepsItsStore(configValue: String) {
        #expect(Secrets.chooseSource(configValue: configValue, environment: [:]) == .store)
        // An empty variable names no home (same rule as `Config.overrideDir`).
        #expect(Secrets.chooseSource(configValue: configValue, environment: ["NOTELING_HOME": "", "FAMILIAR_HOME": ""]) == .store)
    }

    // MARK: - Resolving a handle

    @Test func withheldResolvesNothingAndNeverReadsTheStore() {
        var reads: [String] = []
        let value = Secrets.resolve("SHOP_API_KEY", for: "test", source: .withheld) { reads.append($0); return "k1-value" }
        #expect(value == nil)
        #expect(reads.isEmpty)
        #expect(Secrets.resolve(LinkedTools.tokenKey, for: "linked tools", source: .withheld) { _ in "github_pat_x" } == nil)
        #expect(!Secrets.has("SHOP_API_KEY", source: .withheld) { _ in "k1-value" })
    }

    @Test(arguments: [Secrets.Source.store, .fixture])
    func storeAndFixtureResolveFromTheStore(source: Secrets.Source) {
        #expect(Secrets.resolve("SHOP_API_KEY", for: "test", source: source) { $0 == "SHOP_API_KEY" ? "k1-value" : nil } == "k1-value")
        #expect(Secrets.resolve("OTHER", for: "test", source: source) { $0 == "SHOP_API_KEY" ? "k1-value" : nil } == nil)
        #expect(Secrets.has("SHOP_API_KEY", source: source) { _ in "k1-value" })
        #expect(!Secrets.has("SHOP_API_KEY", source: source) { _ in nil })
    }

    /// Every value leaves the store through `Secrets.resolve`: no other file in Sources calls `Secrets.get`.
    @Test func onlySecretsSwiftReadsTheStore() throws {
        let root = #filePath.replacingOccurrences(of: "Tests/FamiliarTests/SecretsSourceTests.swift", with: "Sources/")
        let files = try #require(FileManager.default.enumerator(atPath: root)).compactMap { $0 as? String }
            .filter { $0.hasSuffix(".swift") }
        #expect(files.count > 50)
        #expect(files.contains("Familiar/Shared/Configuration/Secrets.swift"))
        for file in files where !file.hasSuffix("/Secrets.swift") {
            let src = try String(contentsOfFile: root + file, encoding: .utf8)
            #expect(!src.contains("Secrets.get("), "\(file) uses Secrets.get(")
        }
    }

    // MARK: - config.json apiKey (ruling g)

    @Test func theConfigApiKeyIsIgnoredWhenWithheldAndHonouredUnderFixture() {
        var config = Config()
        config.apiKey = " sk-config-key "
        #expect(config.resolvedApiKey(source: .withheld, secret: { _ in "sk-stored" }) == nil)
        #expect(config.resolvedApiKey(source: .fixture, secret: { _ in "sk-stored" }) == "sk-config-key")
        #expect(config.resolvedApiKey(source: .store, secret: { _ in "sk-stored" }) == "sk-config-key")
        config.apiKey = ""
        #expect(config.resolvedApiKey(source: .withheld, secret: { _ in "sk-stored" }) == nil)
        #expect(config.resolvedApiKey(source: .fixture, secret: { _ in "sk-stored" }) == "sk-stored")
    }

    // MARK: - The one line for a secrets.json that isn't read

    @Test func aWithheldHomeWithASecretsFileSaysOnceWhyItIsNotRead() {
        let line = Secrets.sourceNotice(source: .withheld, secretsFileExists: true)
        #expect(line == #"secrets: this home is set by the environment; its secrets.json is not read. Add "secretsSource": "fixture" to use it"#)
        #expect(Secrets.sourceNotice(source: .withheld, secretsFileExists: false) == nil)
        #expect(Secrets.sourceNotice(source: .fixture, secretsFileExists: true) == nil)
        #expect(Secrets.sourceNotice(source: .store, secretsFileExists: true) == nil)
    }

    @Test func secretsSourceIsReadFromConfigJSON() throws {
        let config = try JSONDecoder().decode(Config.self, from: Data(#"{"secretsSource": "fixture"}"#.utf8))
        #expect(config.secretsSource == "fixture")
        #expect(Config().secretsSource == "")
    }

    // MARK: - A setup file in a home set by the environment

    @Test(arguments: [Secrets.Source.withheld, .fixture])
    @MainActor func aSetupFilesSecretsAreRefusedInAnOverrideHome(source: Secrets.Source) throws {
        for json in [#"{"noteling_setup": 1, "secrets": {"SHOP_API_KEY": "k1"}}"#,
                     #"{"noteling_setup": 1, "tools_repo": {"url": "https://github.com/acme/tools", "token": "github_pat_x"}}"#] {
            let setup = try NotelingSetup.parse(Data(json.utf8))
            var config = Config()
            var saved: [String: String] = [:]
            #expect(throws: NotelingSetupError("This home is set by the environment, so a setup file's secrets aren't saved here. Nothing was changed.")) {
                try setup.apply(to: &config, source: source) { saved[$0] = $1; return true }
            }
            #expect(saved.isEmpty)
            #expect(config.toolsRepo == "")
        }
    }

    @MainActor @Test func aSetupFileStillSavesItsSecretsInTheDefaultHome() throws {
        let setup = try NotelingSetup.parse(Data(#"{"noteling_setup": 1, "secrets": {"SHOP_API_KEY": "k1"}}"#.utf8))
        var config = Config()
        var saved: [String: String] = [:]
        try setup.apply(to: &config, source: .store) { saved[$0] = $1; return true }
        #expect(saved == ["SHOP_API_KEY": "k1"])
    }
}
