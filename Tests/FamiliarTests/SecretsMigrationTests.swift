import Foundation
import Testing
@testable import Familiar

/// The one-time Keychain → file-store copy runs only for the default home. A home named by `$NOTELING_HOME` or
/// `$FAMILIAR_HOME` (a test or scratch copy of the app) never gets the person's Keychain secrets written into it.
@Suite
struct SecretsMigrationTests {
    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("secrets-migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private final class Reader: @unchecked Sendable {
        var asked: [String] = []
        let values: [String: String]
        init(_ values: [String: String]) { self.values = values }
        func read(_ key: String) -> String? { asked.append(key); return values[key] }
    }

    @Test func defaultHomeMigratesKeychainValues() throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("secrets.json")
        let reader = Reader(["MAIL_ADDRESS": "a@example.com", "MAIL_APP_PASSWORD": "pw"])
        let copied = Secrets.migrate(keys: ["MAIL_ADDRESS", "MAIL_APP_PASSWORD"], environment: [:], file: file, keychain: reader.read)
        #expect(copied == ["MAIL_ADDRESS", "MAIL_APP_PASSWORD"])
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: String]
        #expect(saved == ["MAIL_ADDRESS": "a@example.com", "MAIL_APP_PASSWORD": "pw"])
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
    }

    @Test(arguments: ["NOTELING_HOME", "FAMILIAR_HOME"])
    func overriddenHomeNeverReadsOrCopiesTheKeychain(variable: String) throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("secrets.json")
        let reader = Reader(["MAIL_ADDRESS": "a@example.com", "MAIL_APP_PASSWORD": "pw"])
        let copied = Secrets.migrate(keys: ["MAIL_ADDRESS", "MAIL_APP_PASSWORD"], environment: [variable: dir.path], file: file, keychain: reader.read)
        #expect(copied.isEmpty)
        #expect(reader.asked.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    /// An empty variable doesn't name a home (`Config.dir` falls back to the default), so the default home's rule applies.
    @Test func emptyOverrideCountsAsTheDefaultHome() throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("secrets.json")
        let reader = Reader(["K": "v"])
        #expect(Config.overrideDir(["NOTELING_HOME": "", "FAMILIAR_HOME": ""]) == nil)
        #expect(Secrets.migrate(keys: ["K"], environment: ["NOTELING_HOME": "", "FAMILIAR_HOME": ""], file: file, keychain: reader.read) == ["K"])
    }

    @Test func aFilledStoreIsLeftAlone() throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("secrets.json")
        try Data(#"{"OTHER": "x"}"#.utf8).write(to: file)
        let reader = Reader(["K": "v"])
        #expect(Secrets.migrate(keys: ["K"], environment: [:], file: file, keychain: reader.read).isEmpty)
        #expect(reader.asked.isEmpty)
    }

    @Test func overrideDirFollowsConfigDirOrder() {
        #expect(Config.overrideDir([:]) == nil)
        #expect(Config.overrideDir(["NOTELING_HOME": "/tmp/a", "FAMILIAR_HOME": "/tmp/b"])?.path == "/tmp/a")
        #expect(Config.overrideDir(["FAMILIAR_HOME": "/tmp/b"])?.path == "/tmp/b")
    }
}
