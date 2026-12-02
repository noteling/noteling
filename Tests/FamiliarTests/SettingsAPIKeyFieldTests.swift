import Foundation
import Testing
@testable import Familiar

/// A pack or job that requires ANTHROPIC_API_KEY: while the API key field shows, it is the only field for that key,
/// says who gets it, and what is typed there is what gets saved (#ISSUE).
@MainActor
struct SettingsAPIKeyFieldTests {
    static let key = "ANTHROPIC_API_KEY"

    /// Secrets in a dictionary, with every write in order; no Keychain, no file.
    final class Store {
        var values: [String: String]
        var writes: [(String, String)] = []
        init(_ values: [String: String]) { self.values = values }
        var seam: SettingsModel.SecretStore {
            SettingsModel.SecretStore(get: { self.values[$0] },
                                      set: { k, v in self.writes.append((k, v)); self.values[k] = v.isEmpty ? nil : v; return true })
        }
    }

    final class Saved { var config: Config? }

    static let noLogin = SettingsModel.LoginItem(isOn: { false }, turn: { _ in Issue.record("start at login touched") })

    static func model(_ store: Store, _ saved: Saved = Saved()) -> SettingsModel {
        SettingsModel(secrets: store.seam, loginItem: noLogin, writeConfig: { saved.config = $0 })
    }

    /// A pack named "Summarise" and a job named "Weekly digest", both requiring the key.
    static func needers() async throws -> (packs: [ToolPack], jobs: [FolderJob], root: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("api-key-packs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("summarise"), withIntermediateDirectories: true)
        try "---\nname: Summarise\nrequires: [ANTHROPIC_API_KEY]\n---\n".write(to: root.appendingPathComponent("summarise/SKILL.md"), atomically: true, encoding: .utf8)
        let registry = ToolRegistry(root: root, runner: ScriptRunner(config: Config()))
        await registry.reload()
        let job = FolderJob(id: UUID(), source: .team, path: "team/digest", name: "Weekly digest", requires: [key])
        return (registry.packs, [job], root)
    }

    static func config(_ mode: String) -> Config {
        var c = Config()
        c.connectionMode = mode
        return c
    }

    @Test func theAPIKeyFieldIsTheOnlyFieldForTheKey() async throws {
        let (packs, jobs, root) = try await Self.needers()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = Self.model(Store([Self.key: "old-key"]))
        model.load(config: Self.config("api"), packs: packs, jobs: jobs)
        #expect(model.showsAPIKey)
        #expect(model.apiKey == "old-key")
        #expect(!model.packSecrets.map(\.id).contains(Self.key))
    }

    @Test func aNewKeyTypedInTheAPIFieldIsTheOneSaved() async throws {
        let (packs, jobs, root) = try await Self.needers()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = Store([Self.key: "old-key"]), saved = Saved()
        let model = Self.model(store, saved)
        model.load(config: Self.config("api"), packs: packs, jobs: jobs)
        model.apiKey = "new-key"
        _ = model.save(into: Self.config("api"))
        #expect(store.values[Self.key] == "new-key")
        #expect(store.writes.filter { $0.0 == Self.key }.map(\.1) == ["new-key"])
        #expect(model.message == "Saved.")
        #expect(saved.config != nil)
    }

    @Test func theAPIFieldWinsOverAPackFieldOfTheSameName() async throws {
        let store = Store([Self.key: "old-key"])
        let model = Self.model(store)
        model.load(config: Self.config("api"), packs: [])
        model.packSecrets.append(.init(id: Self.key, packNames: ["Summarise"], value: "old-key"))
        model.apiKey = "new-key"
        _ = model.save(into: Self.config("api"))
        #expect(store.values[Self.key] == "new-key")
    }

    @Test func theAPIFieldSaysWhichPacksAndJobsGetTheKey() async throws {
        let (packs, jobs, root) = try await Self.needers()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = Self.model(Store([:]))
        model.load(config: Self.config("api"), packs: packs, jobs: jobs)
        #expect(model.apiKeyUsedBy == "used by Summarise, Weekly digest")

        let none = Self.model(Store([:]))
        none.load(config: Self.config("api"), packs: [])
        #expect(none.apiKeyUsedBy == nil)
    }

    @Test func withClaudeCodeThePackFieldStaysTheOnlyPlaceForTheKey() async throws {
        let (packs, jobs, root) = try await Self.needers()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = Store([Self.key: "old-key"])
        let model = Self.model(store)
        model.load(config: Self.config("claudeCode"), packs: packs, jobs: jobs)
        #expect(!model.showsAPIKey)
        #expect(model.apiKeyUsedBy == nil)
        let field = model.packSecrets.first { $0.id == Self.key }
        #expect(field?.value == "old-key")
        #expect(field?.usedBy == "used by Summarise, Weekly digest")
        if let i = model.packSecrets.firstIndex(where: { $0.id == Self.key }) { model.packSecrets[i].value = "pack-typed" }
        _ = model.save(into: Self.config("claudeCode"))
        #expect(store.values[Self.key] == "pack-typed")
    }

    @Test func switchingConnectionKeepsOneFieldAndWhatWasTyped() async throws {
        let (packs, jobs, root) = try await Self.needers()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = Self.model(Store([Self.key: "old-key"]))
        model.load(config: Self.config("api"), packs: packs, jobs: jobs)
        model.apiKey = "typed-key"
        model.connectionMode = "claudeCode"
        #expect(model.packSecrets.first { $0.id == Self.key }?.value == "typed-key")
        model.connectionMode = "api"
        #expect(!model.packSecrets.map(\.id).contains(Self.key))
        #expect(model.apiKey == "typed-key")
    }

    @Test func aKeyTypedInThePackFieldMovesToTheAPIField() async throws {
        let (packs, jobs, root) = try await Self.needers()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = Self.model(Store([Self.key: "old-key"]))
        model.load(config: Self.config("claudeCode"), packs: packs, jobs: jobs)
        if let i = model.packSecrets.firstIndex(where: { $0.id == Self.key }) { model.packSecrets[i].value = "pack-typed" }
        model.connectionMode = "api"
        #expect(model.apiKey == "pack-typed")
        #expect(!model.packSecrets.map(\.id).contains(Self.key))
    }

    @Test func withTheTeamsGatewayThePackFieldStays() async throws {
        let (packs, jobs, root) = try await Self.needers()
        defer { try? FileManager.default.removeItem(at: root) }
        let team = try TeamSettings.parse(Data(#"{"claude": {"baseURL": "https://llm-gateway.example.com"}}"#.utf8))
        let model = Self.model(Store([Self.key: "old-key"]))
        model.load(config: Self.config("api"), packs: packs, team: team, jobs: jobs)
        #expect(!model.showsAPIKey)
        #expect(model.packSecrets.map(\.id).contains(Self.key))
        #expect(model.apiKeyUsedBy == nil)
    }
}
