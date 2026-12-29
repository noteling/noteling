import Foundation
import Testing
@testable import Familiar

/// #448: `--help` wasn't known, so it started the app, and a due job ran.
struct CommandHelpTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @Test(arguments: [["--help"], ["-h"], ["--help", "--find"], ["-h", "extra", "words"],
                      ["--find", "--help"], ["--type", "-h"], ["--session", "--help"], ["find", "--help"]])
    func helpIsAnswered(_ args: [String]) {
        #expect(CommandHelp.answer(args) == CommandHelp.text)
    }

    /// A value can look like the option: a program may type or look for "-h".
    @Test(arguments: [[], ["--find", "Help"], ["help"], ["--find", "--help", "--json"], ["--find", "Join", "--help"],
                      ["--type", "-h", "--into", "Flags", "--json"], ["--ask", "what does -h do"], ["-help"], ["--h"]])
    func anythingElseIsNot(_ args: [String]) {
        #expect(CommandHelp.answer(args) == nil)
    }

    /// Every command named in the text is one main.swift runs, and none that a program can call is missing.
    @Test func theTextNamesRealCommands() throws {
        let main = try String(contentsOf: Self.root.appendingPathComponent("Sources/Familiar/App/main.swift"), encoding: .utf8)
        let named = CommandHelp.text.split(separator: "\n").filter { $0.hasPrefix("  --") }
            .compactMap { $0.split(separator: " ").first.map { $0.replacingOccurrences(of: ",", with: "") } }
        #expect(named.count == 13)
        for command in named where command != "--help" { #expect(main.contains("\"\(command)\""), "\(command) isn't in main.swift") }
        for command in ["--read-page", "--find", "--scroll-to-visible", "--click", "--click-at", "--type", "--ensure", "--session", "--ask", "--help"] {
            #expect(named.contains(command), "\(command) is missing")
        }
    }

    #if DEBUG
    /// The real program. A second, unknown `--render-` option keeps one that doesn't know help from starting the app.
    @Test(arguments: [["--help", "--render-none"], ["-h", "--render-none"], ["--render-none", "--help"], ["--render-none", "-h"]])
    func theProgramPrintsItAndLeavesItsFolderAlone(_ args: [String]) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("noteling-help-\(UUID().uuidString)")
        let home = folder.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let config = Data(#"{"connectionMode": "api"}"#.utf8)
        try config.write(to: home.appendingPathComponent("config.json"))
        let out = folder.appendingPathComponent("out.txt")
        FileManager.default.createFile(atPath: out.path, contents: nil)
        let handle = try FileHandle(forWritingTo: out)
        defer { try? handle.close() }
        let child = Process()
        child.executableURL = Self.root.appendingPathComponent(".build/debug/Familiar")
        child.arguments = args
        var environment = ProcessInfo.processInfo.environment
        environment["NOTELING_HOME"] = home.path
        child.environment = environment
        child.standardOutput = handle
        child.standardError = FileHandle.nullDevice
        try child.run()
        let end = try await ChildEnd.of(child, limit: 20)
        #expect(end.status == 0)
        #expect(try String(contentsOf: out, encoding: .utf8) == CommandHelp.text + "\n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.path) == ["config.json"])
        #expect(try Data(contentsOf: home.appendingPathComponent("config.json")) == config)
    }
    #endif

    /// Before the settings, the Keychain or anything else is touched.
    @Test func itIsTheFirstThingTheProgramDoes() throws {
        let main = try String(contentsOf: Self.root.appendingPathComponent("Sources/Familiar/App/main.swift"), encoding: .utf8)
        let runAppEnd = try #require(main.range(of: "\n}\n"))
        let first = main[runAppEnd.upperBound...].split(separator: "\n").first { !$0.hasPrefix("//") }
        #expect(first == "if let help = CommandHelp.answer(Array(CommandLine.arguments.dropFirst())) {")
    }
}
