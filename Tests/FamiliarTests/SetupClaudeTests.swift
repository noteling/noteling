import FamiliarContracts
@testable import FamiliarRuntime
import Foundation
import Testing
@testable import Familiar

/// A setup file's `claude` block (#273): the same Claude settings a team's `noteling.json` makes, for a team that
/// hands out a setup file without a tools repository. It is the same team layer: it wins over each person's own
/// settings exactly as `noteling.json` does, a linked repository's own `claude` block takes its place whole, it is kept
/// in its own owner-only file (never config.json), and Stop using in Settings brings the person's own values back.
@Suite @MainActor
struct SetupClaudeTests {
    static let block = #""claude": {"baseURL": "https://llm-gateway.example.com", "headers": {"X-Consumer-Id": "abc", "X-Api-Key": "$GATEWAY_KEY"}, "model": "claude-opus-5", "effort": "medium"}"#
    static let withClaude = "{\"noteling_setup\": 1, \"name\": \"Gateway pilot\", \(block)}"

    private func parse(_ json: String) throws -> NotelingSetup { try NotelingSetup.parse(Data(json.utf8)) }

    private func refusal(_ json: String) -> String? {
        do { _ = try parse(json); return nil } catch { return error.localizedDescription }
    }

    private func tempHome() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("setup-claude-\(UUID().uuidString)")
    }

    private func apply(_ json: String, home: URL, config: inout Config) throws {
        try parse(json).apply(to: &config, home: home) { _, _ in true }
    }

    // MARK: - The file

    @Test func aSetupFileCanCarryTheTeamsClaudeSettingsWithoutAToolsRepo() throws {
        let setup = try parse("{\"noteling_setup\": 1, \"name\": \"Gateway pilot\", \"claude\": {\"baseURL\": \"https://llm-gateway.example.com\", \"headers\": {\"X-Consumer-Id\": \"abc\", \"X-Api-Key\": \"$GATEWAY_KEY\"}, \"model\": \"claude-opus-5\", \"effort\": \"medium\", \"timeout\": 30}}")
        #expect(setup.toolsRepo == nil && setup.secrets.isEmpty)
        #expect(setup.claude?.claude == (try TeamSettingsTests.team()).claude)
        #expect(setup.unused == ["claude.timeout"])   // unused keys still show before applying
    }

    @Test func itSaysWhatTheClaudeBlockWillDoBeforeDoingIt() throws {
        let text = try parse(Self.withClaude).summary(currentRepo: "")
        #expect(text.contains("• Use Claude through llm-gateway.example.com, model claude-opus-5, effort medium, in place of your own Claude settings."))
        #expect(text.contains("Everything Noteling sends to Claude goes to llm-gateway.example.com"))
        #expect(text.contains("Headers sent: X-Api-Key, X-Consumer-Id."))
        #expect(!text.contains("abc") && !text.contains("Your own settings stay as they are."))   // never a header's value
        #expect(text.contains("Your own settings are kept: Settings › Claude › Stop using brings them back."))

        let modelOnly = try parse(#"{"noteling_setup": 1, "claude": {"model": "claude-opus-5"}}"#).summary(currentRepo: "")
        #expect(modelOnly.contains("• Use Claude with model claude-opus-5, in place of your own Claude settings."))
        #expect(!modelOnly.contains("Everything Noteling sends"))
    }

    @Test func aSetupFileStaysDataOnly() {
        // No packs: a setup file never brings code (#41).
        let packs = refusal(#"{"noteling_setup": 1, "packs": {"gateway-auth": {}}, "secrets": {"A": "b"}}"#)
        #expect(packs?.contains("can't carry packs") == true)
        #expect(refusal(#"{"noteling_setup": 1, "claude": "gateway"}"#)?.contains("Its claude block can't be used: claude must be an object") == true)
        #expect(refusal(#"{"noteling_setup": 1, "claude": {"baseURL": "http://gateway.example.com"}}"#)?.contains("Its claude block can't be used: claude.baseURL must be") == true)
        // A block that sets nothing Noteling uses doesn't count as setting something.
        #expect(refusal(#"{"noteling_setup": 1, "claude": {"timeout": 30}}"#)?.contains("doesn't set anything") == true)
        #expect(refusal(#"{"noteling_setup": 1}"#)?.contains("no tools_repo, secrets or claude block") == true)
    }

    // MARK: - Applying it

    @Test func applyingKeepsTheBlockInItsOwnOwnerOnlyFileAndItWinsLikeTheTeamsFile() throws {
        let home = tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        var config = TeamSettingsTests.own
        try apply(Self.withClaude, home: home, config: &config)

        // Nothing of it goes into config.json.
        let own = TeamSettingsTests.own
        #expect(config.apiBaseURL == own.apiBaseURL && config.apiHeaders == own.apiHeaders && config.connectionMode == own.connectionMode)
        #expect(config.model == own.model && config.effort == own.effort && config.teamClaude == nil && config.toolsRepo.isEmpty)
        let file = SetupClaudeFile.file(home: home)
        #expect((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        // Nothing linked: the setup file's block is the team layer.
        let state = TeamSettingsFile.load(root: nil, url: nil, home: home)
        #expect(state.settings?.claude == (try TeamSettingsTests.team()).claude && state.fromSetupFile && state.problem == nil)
        let effective = config.applying(state.settings)
        #expect(effective.apiBaseURL == "https://llm-gateway.example.com" && effective.connectionMode == "api")
        #expect(effective.apiHeaders == ["X-Consumer-Id": "abc", "X-Api-Key": "$GATEWAY_KEY"])   // never your own headers
        #expect(effective.model == "claude-opus-5" && effective.effort == "medium")
        #expect(TeamSettingsFile.describe(state).hasSuffix("(from your setup file)"))
    }

    @Test func aLaterSetupFileReplacesTheBlockOnlyWhenItHasOne() throws {
        let home = tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        var config = Config()
        try apply(Self.withClaude, home: home, config: &config)
        try apply(#"{"noteling_setup": 1, "claude": {"model": "claude-sonnet-5"}}"#, home: home, config: &config)
        #expect(TeamSettingsFile.load(root: nil, url: nil, home: home).settings?.claude == .init(model: "claude-sonnet-5"))   // whole, not merged

        try apply(#"{"noteling_setup": 1, "secrets": {"SHOP_API_KEY": "k1"}}"#, home: home, config: &config)
        #expect(TeamSettingsFile.load(root: nil, url: nil, home: home).settings?.claude == .init(model: "claude-sonnet-5"))   // left as is
    }

    @Test func aLinkedRepositorysClaudeBlockTakesItsPlaceWhole() throws {
        let home = tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        var config = Config()
        try apply(Self.withClaude, home: home, config: &config)
        let folder = LinkedToolsFolder(home: home)
        let repoFile = folder.root.appendingPathComponent(TeamSettings.fileName)
        try FileManager.default.createDirectory(at: folder.root, withIntermediateDirectories: true)
        let url = "https://github.example.com/acme/tools"

        // The repository sets only a model: its block replaces the setup file's whole, with no gateway left over.
        try #"{"claude": {"model": "team-model"}}"#.write(to: repoFile, atomically: true, encoding: .utf8)
        let repo = TeamSettingsFile.load(root: folder.root, url: url, home: home)
        #expect(repo.settings?.claude == .init(model: "team-model") && !repo.fromSetupFile)

        // The repository's file sets no claude block: the setup file's is used, with the repository's words.
        try #"{"verbs": {"teach": "Show me how"}}"#.write(to: repoFile, atomically: true, encoding: .utf8)
        let words = TeamSettingsFile.load(root: folder.root, url: url, home: home)
        #expect(words.settings?.claude == (try TeamSettingsTests.team()).claude && words.fromSetupFile)
        #expect(words.settings?.verbs?.word(.teach) == "Show me how")

        // No noteling.json at all, or one that can't be used with nothing earlier: still the setup file's.
        try FileManager.default.removeItem(at: repoFile)
        #expect(TeamSettingsFile.load(root: folder.root, url: url, home: home).fromSetupFile)
        try #"{"claude": {"baseURL": 42}}"#.write(to: repoFile, atomically: true, encoding: .utf8)
        let broken = TeamSettingsFile.load(root: folder.root, url: url, home: home)
        #expect(broken.fromSetupFile && broken.settings?.claude.host == "llm-gateway.example.com" && broken.problem != nil)

        // Unlinking the tools doesn't remove what the setup file set.
        folder.remove()
        #expect(FileManager.default.fileExists(atPath: SetupClaudeFile.file(home: home).path))
        #expect(TeamSettingsFile.load(root: nil, url: nil, home: home).fromSetupFile)
    }

    // MARK: - Stop using

    @Test func stopUsingBringsYourOwnValuesBack() throws {
        let home = tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let own = TeamSettingsTests.own
        var config = own
        try apply(Self.withClaude, home: home, config: &config)

        let updater = LinkedToolsUpdater(folder: LinkedToolsFolder(home: home), token: { nil }, config: { own })
        #expect(updater.team.fromSetupFile)
        updater.stopUsingSetupClaude()
        #expect(updater.team == TeamSettingsState())
        #expect(!FileManager.default.fileExists(atPath: SetupClaudeFile.file(home: home).path))
        let back = own.applying(updater.team.settings)
        #expect(back.apiBaseURL == "https://own-gateway.example.net" && back.apiHeaders == ["X-Own": "mine"])
        #expect(back.connectionMode == "claudeCode" && back.model == "own-model" && back.effort == "low")

        // A setup applied while the app runs shows up without a restart.
        try apply(Self.withClaude, home: home, config: &config)
        updater.setupClaudeChanged()
        #expect(updater.team.fromSetupFile)
    }

    @Test func settingsSayTheSetupFileSetsItAndOfferStopUsing() throws {
        let home = tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        var config = TeamSettingsTests.own
        try apply(Self.withClaude, home: home, config: &config)
        let state = TeamSettingsFile.load(root: nil, url: nil, home: home)

        let model = SettingsModel()
        model.load(config: TeamSettingsTests.own, packs: [], team: state.settings, teamFromSetupFile: state.fromSetupFile)
        #expect(model.teamLine == "Claude through llm-gateway.example.com · model claude-opus-5 · from your setup file")
        #expect(model.showsStopUsing)
        #expect(model.teamNoteText == "Your setup file sets these. Choose Stop using to use your own.")
        #expect(!model.showsAPIKey)   // your key isn't sent to the setup file's gateway either

        // Stop using: your own fields come back.
        model.applyTeam(nil)
        #expect(model.teamLine == nil && !model.showsStopUsing)
        #expect(model.connectionMode == "claudeCode" && model.apiBaseURL == "https://own-gateway.example.net" && model.model == "own-model")

        // The team's tools set it: no Stop using, and the note says to unlink.
        model.applyTeam(try TeamSettingsTests.team())
        #expect(!model.showsStopUsing && model.teamLine?.hasSuffix("set by your team's tools") == true)
    }
}
