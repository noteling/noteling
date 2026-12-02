import Foundation
import Testing
import FamiliarContracts
import FamiliarRuntime
@testable import Familiar

/// Noteling never destroys a settings file it can't read: a value of the wrong kind costs only that key, a file that
/// can't be read at all is left as it is and copied aside (owner-only, it may hold a key), and the person is told once.
@Suite
struct ConfigReadTests {
    final class Lines { var all: [String] = [] }

    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("config-read-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func perms(_ url: URL) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    @Test func aWrongKindOfValueCostsOnlyThatKey() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config.json")
        let text = #"{"maxTokens": "VALUE-XYZ", "model": "kept-model", "hotkey": "command+k", "toolsRepo": "team/tools", "env": {"A": "1"}}"#
        try Data(text.utf8).write(to: file)
        let lines = Lines()
        let read = Config.read(file: file, log: { lines.all.append($0) })
        #expect(read.config.model == "kept-model")
        #expect(read.config.hotkey == "command+k")
        #expect(read.config.toolsRepo == "team/tools")
        #expect(read.config.env == ["A": "1"])
        #expect(read.config.maxTokens == Config().maxTokens)
        #expect(read.problem == .keysSkipped(["maxTokens"]))
        #expect(lines.all.contains { $0.contains("maxTokens") })
        #expect(!lines.all.contains { $0.contains("VALUE-XYZ") })
        // The person's value stays in the file for them to fix; only their own save writes over it.
        #expect(String(decoding: try Data(contentsOf: file), as: UTF8.self) == text)
    }

    @Test(arguments: [
        #"{"model": "kept-model" "apiKey": "PLACEHOLDER-KEY-123"}"#,     // a hand edit that lost a comma
        #"{"model": "kept-model", "apiKey": "PLACEHOLDER-KEY-123""#,     // cut short
        #"["model", "PLACEHOLDER-KEY-123"]"#,                              // not settings at all
    ])
    func aFileThatCantBeReadIsKeptAndCopiedAside(text: String) throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config.json")
        try Data(text.utf8).write(to: file)
        let lines = Lines()
        let read = Config.read(file: file, log: { lines.all.append($0) })
        #expect(read.problem == .unreadable)
        #expect(read.config.model == Config().model)
        #expect(String(decoding: try Data(contentsOf: file), as: UTF8.self) == text)
        let bad = dir.appendingPathComponent("config.json.bad")
        #expect(FileManager.default.fileExists(atPath: bad.path))
        #expect(String(decoding: (try? Data(contentsOf: bad)) ?? Data(), as: UTF8.self) == text)
        #expect(!lines.all.isEmpty)
        #expect(!lines.all.contains { $0.contains("PLACEHOLDER-KEY-123") })
    }

    @Test func theCopyAsideIsOwnerOnlyEvenOverAnOlderOne() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config.json")
        let bad = dir.appendingPathComponent("config.json.bad")
        try Data("old".utf8).write(to: bad)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: bad.path)
        try Data(#"{"apiKey": "PLACEHOLDER" "model": "x"}"#.utf8).write(to: file)
        _ = Config.read(file: file, log: { _ in })
        #expect((try? perms(bad)) == 0o600)
        #expect(String(decoding: (try? Data(contentsOf: bad)) ?? Data(), as: UTF8.self) == #"{"apiKey": "PLACEHOLDER" "model": "x"}"#)
    }

    @Test func aGoodFileIsReadAndGainsNewKeys() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config.json")
        try Data(#"{"model": "kept-model", "hotkey": "command+k"}"#.utf8).write(to: file)
        let read = Config.read(file: file, log: { _ in })
        #expect(read.problem == nil)
        #expect(read.config.model == "kept-model")
        #expect(read.config.hotkey == "command+k")
        let written = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        #expect(written.contains("\"maxTokens\""))
        #expect(written.contains("kept-model"))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("config.json.bad").path))
        let again = Config.read(file: file, log: { _ in })
        #expect(again.problem == nil)
        #expect(again.config.model == "kept-model")
    }

    @Test(arguments: [nil, ""] as [String?])
    func noFileOrAnEmptyOneStartsFromDefaults(text: String?) throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config.json")
        if let text { try Data(text.utf8).write(to: file) }
        let read = Config.read(file: file, log: { _ in })
        #expect(read.problem == nil)
        #expect(read.config.model == Config().model)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("config.json.bad").path))
    }

    @Test @MainActor func thePersonIsToldOnce() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("config-tell-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        var config = Config()
        config.apiKey = "fixture-no-network"
        let learning = WatchLearnSession(operations: .init(
            start: { _ in }, stop: { Recording(dir: root, events: [], meta: WatchMeta(startedAt: "test", clicks: 0)) }, abandon: {},
            summarize: { _, _, _ in throw ClaudeError(message: "Not recording") }, write: { _ in [] }, reload: {}
        ))
        let assistant = Assistant(config: config, watcher: ContextWatcher(), registry: ToolRegistry(root: root, runner: ScriptRunner(config: config)),
                                  shell: ShellState(), learning: learning)
        assistant.tellSettingsProblem(.unreadable)
        assistant.tellSettingsProblem(.unreadable)
        let rows = assistant.transcript.filter { $0.role == .error }
        #expect(rows.count == 1)
        #expect(rows.first?.text == ConfigReadProblem.unreadable.message)
        #expect(rows.first?.text.contains("config.json.bad") == true)
    }
}
