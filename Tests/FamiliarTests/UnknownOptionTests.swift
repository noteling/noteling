import Foundation
import Testing
@testable import Familiar

/// A mistyped command, or one from a newer version, started the app, and its due jobs ran.
struct UnknownOptionTests {
    static let root = CommandHelpTests.root
    static let branch = """
    } else if let refusal = UnknownOption.refusal(Array(CommandLine.arguments.dropFirst())) {
        // Only here, after every command above has had its turn.
        FileHandle.standardError.write(Data((refusal + "\\n").utf8))
        exit(2)
    } else {
        MainActor.assumeIsolated { runApp() }
    }
    """

    static func line(_ name: String) -> String { "\(name) isn't a command Noteling knows. Noteling --help lists them." }

    @Test(arguments: [["--version"], ["--version", "x"], ["x", "--version"], ["-x", "--version", "--other"], ["--version=2"],
                      ["--version my own words"], ["--version\nmy own words"], ["--version“my own words”"]])
    func anUnknownOptionIsRefusedByNameOnly(_ args: [String]) {
        #expect(UnknownOption.refusal(args) == Self.line("--version"))
    }

    @Test func aNameKeepsItsDashesAndDigits() {
        #expect(UnknownOption.refusal(["--find-step2_b"]) == Self.line("--find-step2_b"))
        #expect(UnknownOption.refusal(["--"]) == Self.line("--"))
    }

    /// macOS starts the app with no arguments, and its own ones have a single dash.
    @Test(arguments: [[], [""], ["-"], ["-psn_0_12345"], ["-NSDocumentRevisionsDebugMode", "YES"], ["-AppleLanguages", "(en)"],
                      ["open"], ["/tmp/a--b.txt"], ["a --version"], ["—version"]])
    func anythingElseStillStartsTheApp(_ args: [String]) {
        #expect(UnknownOption.refusal(args) == nil)
    }

    /// The last branch before the app, so no command is refused.
    @Test func itComesAfterEveryCommand() throws { #expect(try Self.isAsked()) }

    static func isAsked() throws -> Bool {
        try String(contentsOf: root.appendingPathComponent("Sources/Familiar/App/main.swift"), encoding: .utf8).hasSuffix(branch + "\n")
    }

    #if DEBUG
    /// The real program. It runs only when the two checks before it say that it will refuse: otherwise it would start the app.
    @Test func theProgramRefusesAndLeavesItsFolderAlone() async throws {
        let args = ["--no-such-command=secret", "words to type"]
        try #require(try Self.isAsked())
        try #require(UnknownOption.refusal(args) != nil)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("noteling-option-\(UUID().uuidString)")
        let home = folder.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let config = Data(#"{"connectionMode": "api"}"#.utf8)
        try config.write(to: home.appendingPathComponent("config.json"))
        let child = Process()
        child.executableURL = Self.root.appendingPathComponent(".build/debug/Familiar")
        child.arguments = args
        var environment = ProcessInfo.processInfo.environment
        environment["NOTELING_HOME"] = home.path
        child.environment = environment
        let files = ["out.txt", "err.txt"].map { folder.appendingPathComponent($0) }
        for file in files { FileManager.default.createFile(atPath: file.path, contents: nil) }
        let handles = try files.map { try FileHandle(forWritingTo: $0) }
        defer { for handle in handles { try? handle.close() } }
        child.standardOutput = handles[0]
        child.standardError = handles[1]
        try child.run()
        let end = try await ChildEnd.of(child, limit: 20)
        #expect(end.status == 2)
        #expect(try String(contentsOf: files[0], encoding: .utf8) == "")
        #expect(try String(contentsOf: files[1], encoding: .utf8) == Self.line("--no-such-command") + "\n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.path) == ["config.json"])
        #expect(try Data(contentsOf: home.appendingPathComponent("config.json")) == config)
    }
    #endif
}
