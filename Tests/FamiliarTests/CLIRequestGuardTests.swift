#if DEBUG
import Darwin
import Foundation
import Testing
@testable import Familiar
@testable import FamiliarRuntime

/// #481: when Noteling is gone, its Claude Code ends and the request folder is deleted, with nobody opening Noteling
/// again. Each owner here is a real process of its own (`--probe-cli-turn`), killed the way a crash ends one.
@Suite(.serialized, .timeLimit(.minutes(3)))
struct CLIRequestGuardTests {
    /// One Noteling in the middle of a turn. Its Claude Code and that one's own helper ignore SIGTERM; the helper has
    /// nothing of the request in its arguments. Both run 90 s, far longer than any wait here.
    private final class Owner {
        let fixture: FakeClaude
        let process = Process()
        private(set) var claude: pid_t = 0
        private(set) var helper: pid_t = 0
        private(set) var folder = URL(fileURLWithPath: "/")

        init(toolOpen: Bool = false) async throws {
            let call = #"Path("requests/open.json").write_text(json.dumps({"name": "wait_here", "arguments": {}}))"#
            fixture = try FakeClaude(script: #"""
            signal.signal(signal.SIGTERM, signal.SIG_IGN)
            helper = subprocess.Popen(["/bin/sh", "-c", "trap '' TERM; while :; do /bin/sleep 90; done"])
            \#(toolOpen ? call : "")
            (capture_file.parent / "helper.partial").write_text(str(helper.pid))
            os.replace(capture_file.parent / "helper.partial", capture_file.parent / "helper.pid")
            time.sleep(90)
            """#)
            let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            process.executableURL = repository.appendingPathComponent(".build/debug/Familiar")
            process.arguments = ["--probe-cli-turn", fixture.executable.path]
            var environment = ProcessInfo.processInfo.environment
            environment["NOTELING_HOME"] = fixture.directory.appendingPathComponent("home").path
            process.environment = environment
            let said = Pipe()
            process.standardOutput = said
            process.standardError = FileHandle.nullDevice
            try process.run()
            let helperFile = fixture.directory.appendingPathComponent("helper.pid")
            #expect(await CLIRequestGuardTests.within(30) { FileManager.default.fileExists(atPath: helperFile.path) }, "the turn never started")
            claude = pid_t(try #require(try fixture.capture()["pid"] as? Int))
            helper = try #require(pid_t(String(contentsOf: helperFile, encoding: .utf8)))
            folder = URL(fileURLWithPath: try #require(try fixture.capture()["cwd"] as? String))
            #expect(folder.lastPathComponent.hasPrefix(CLIWorkspaceSweep.prefix))
            if toolOpen { #expect(String(decoding: said.fileHandleForReading.availableData, as: UTF8.self).contains("tool open")) }
        }

        var picture: Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent("input.jsonl").path) }
        var running: [Bool] { [claude, helper].map { kill($0, 0) == 0 } }
        var nothingLeft: Bool { running == [false, false] && !FileManager.default.fileExists(atPath: folder.path) }
        var state: String { "Claude Code and its helper running: \(running), folder there: \(FileManager.default.fileExists(atPath: folder.path))" }

        /// Not waitUntilExit(): called from a test, it can sleep on after the process is gone, and then no time limit ends it.
        func end(_ signal: Int32) async {
            _ = kill(process.processIdentifier, signal)
            #expect(await CLIRequestGuardTests.within(CLIRequestGuardTests.limit) { !process.isRunning }, "it didn't end")
        }

        func remove() {
            if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
            for pid in [claude, helper] where pid > 0 && kill(pid, 0) == 0 { _ = kill(pid, SIGKILL) }
            if folder.lastPathComponent.hasPrefix(CLIWorkspaceSweep.prefix) { try? FileManager.default.removeItem(at: folder) }
            fixture.remove()
        }
    }

    private static func within(_ seconds: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    /// About 10 s is what a person is promised; a busy Mac gets twice that, as for a stopped CLI.
    private static let limit = FakeClaude.killWait

    @Test(arguments: [false, true])
    func aKilledNotelingLeavesNothing(toolOpen: Bool) async throws {
        let owner = try await Owner(toolOpen: toolOpen)
        defer { owner.remove() }
        #expect(owner.running == [true, true] && owner.picture)
        await owner.end(SIGKILL)
        #expect(await Self.within(Self.limit) { owner.nothingLeft }, "\(owner.state)")
    }

    /// The app's quit ends Claude Code itself (#320) but never reached the folder.
    @Test func aQuitLeavesNothing() async throws {
        let owner = try await Owner()
        defer { owner.remove() }
        await owner.end(SIGTERM)
        #expect(owner.process.terminationReason == .exit && owner.process.terminationStatus == 0)
        #expect(await Self.within(Self.limit) { owner.nothingLeft }, "\(owner.state)")
    }

    /// The dead one's record names a process that is alive, as after its number was given out again: that changes nothing.
    @Test func onlyTheDeadNotelingsTurnEnds() async throws {
        let dead = try await Owner(), alive = try await Owner()
        defer { dead.remove(); alive.remove() }
        try CLIWorkspaceSweep.recordOwner(in: dead.folder, pid: getpid())
        await dead.end(SIGKILL)
        #expect(await Self.within(Self.limit) { dead.nothingLeft }, "\(dead.state)")
        try await Task.sleep(for: .seconds(3))
        #expect(alive.running == [true, true] && alive.picture && alive.process.isRunning, "the other Noteling's turn was touched: \(alive.state)")
        await alive.end(SIGKILL)
        #expect(await Self.within(Self.limit) { alive.nothingLeft }, "\(alive.state)")
    }

    // MARK: the guard by itself

    private func folder(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        try Data("x".utf8).write(to: url.appendingPathComponent("input.jsonl"))
        return url
    }

    @Test func itWaitsForTheEndAndThenGoesToo() async throws {
        let url = try folder(CLIWorkspaceSweep.prefix + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let cleanup = try CLIRequestGuard(folder: url)
        try await Task.sleep(for: .seconds(1))
        #expect(kill(cleanup.pid, 0) == 0 && FileManager.default.fileExists(atPath: url.path))
        cleanup.close()
        #expect(await Self.within(Self.limit) { !FileManager.default.fileExists(atPath: url.path) && kill(cleanup.pid, 0) == -1 })
    }

    @Test func aFolderThatIsNotARequestStays() async throws {
        let url = try folder("orphan-guard-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        let cleanup = try CLIRequestGuard(folder: url)
        cleanup.close()
        #expect(await Self.within(Self.limit) { kill(cleanup.pid, 0) == -1 })
        #expect(FileManager.default.fileExists(atPath: url.appendingPathComponent("input.jsonl").path))
    }

    /// Without its clean-up process a turn still answers; the log says so once.
    @Test func aTurnWithoutOneStillAnswers() async throws {
        let fixture = try FakeClaude(script: #"""
        print(json.dumps({"type": "result", "subtype": "success", "is_error": False, "result": "ok", "usage": {}}))
        """#)
        defer { fixture.remove() }
        let client = ClaudeCodeClient(config: fixture.config)
        client.cleanupShell = "/nonexistent/sh"
        var lines: [String] = []
        client.startLogger = { lines.append($0) }
        var messages: [[String: Any]] = [["role": "user", "content": "Hello"]]
        let reply = try await client.converse(system: "Test", tools: [], messages: &messages,
                                              executor: { _, _, _ in .text("unexpected") }, onStatus: { _ in })
        #expect(reply.text == "ok")
        #expect(lines.filter { $0.contains("no clean-up process") }.count == 1)
        try fixture.assertWorkingDirectoryRemoved()
    }
}
#endif
