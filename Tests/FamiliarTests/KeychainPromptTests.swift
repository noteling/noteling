import Foundation
import Security
import Testing
import FamiliarRuntime
@testable import Familiar

/// #404: only the app may put a Keychain prompt on screen. Nothing here reads a Keychain: the calls into Security are
/// passed in. scripts/keychain-silent-check shows the same source file against a real, throwaway keychain.
@Suite
struct KeychainPromptTests {
    static let root = #filePath.replacingOccurrences(of: "Tests/FamiliarTests/KeychainPromptTests.swift", with: "")
    static func source(_ path: String) throws -> String { try String(contentsOfFile: root + "Sources/Familiar/" + path, encoding: .utf8) }

    // MARK: who may prompt

    @Test func theAppMayPromptAndAHeadlessCommandMayNot() {
        var asked: [Bool] = []
        #expect(KeychainItems.access(for: .app, set: { asked.append($0); return errSecSuccess }) == .interactive)
        #expect(KeychainItems.access(for: .headless, set: { asked.append($0); return errSecSuccess }) == .silent)
        #expect(asked == [true, false])
    }

    /// If prompts can't be turned off, the Keychain isn't read at all.
    @Test func promptsThatCannotBeTurnedOffMeanNoRead() {
        let access = KeychainItems.access(for: .headless, set: { _ in errSecNotAvailable })
        #expect(access == .refused)
        var reads = 0
        #expect(KeychainItems.read("K", service: "s", access: access, copy: { _, _ in reads += 1; return errSecSuccess }) == .needsOK)
        #expect(reads == 0)
    }

    @Test func aLaunchIsHeadlessUnlessItSaysItIsTheApp() {
        let rule = LauncherEnvironment.Rule()
        #expect(Secrets.prepareLaunch(config: Config(), environment: [:], isDeveloperID: true, rule: rule).entry == .headless)
        #expect(Secrets.prepareLaunch(config: Config(), entry: .app, environment: [:], isDeveloperID: true, rule: rule).entry == .app)
    }

    /// Every flag main.swift knows is reached after the headless `begin`, and only `runApp` launches as the app.
    @Test func everyHeadlessEntryRunsWithPromptsOff() throws {
        let main = try Self.source("App/main.swift")
        let runApp = try #require(main.range(of: "func runApp() {\n"))
        let runAppEnd = try #require(main.range(of: "\n}\n", range: runApp.upperBound..<main.endIndex))
        let begin = try #require(main.range(of: "\nSecrets.begin(Secrets.prepareLaunch(config: Config.peek(), isDeveloperID: Signing.isDeveloperID))\n"))
        #expect(begin.lowerBound >= main.index(before: runAppEnd.upperBound))
        let flags = try NSRegularExpression(pattern: #""--[a-z-]+""#).matches(in: main, range: NSRange(main.startIndex..., in: main))
            .compactMap { Range($0.range, in: main) }
        #expect(Set(flags.map { main[$0] }).count > 20)
        for flag in flags { #expect(flag.lowerBound > begin.upperBound, "\(main[flag]) is handled before prompts are off") }
        // As the app: once in runApp, before anything else there, and once in AppDelegate, which only runApp makes.
        #expect(main.components(separatedBy: "entry: .app").count == 2)
        let app = try #require(main.range(of: "entry: .app"))
        let delegate = try #require(main.range(of: "AppDelegate()"))
        #expect(app.lowerBound > runApp.upperBound && app.upperBound < delegate.lowerBound && delegate.upperBound < runAppEnd.lowerBound)
        #expect(main.components(separatedBy: "runApp() }").count == 2)
        #expect(main.hasSuffix("} else {\n    MainActor.assumeIsolated { runApp() }\n}\n"))
        let files = try #require(FileManager.default.enumerator(atPath: Self.root + "Sources")).compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }
        #expect(files.count > 50)
        for file in files {
            let src = try String(contentsOfFile: Self.root + "Sources/" + file, encoding: .utf8)
            if file.hasSuffix("App/main.swift") { continue }
            #expect(!src.contains("AppDelegate()"), "\(file) makes an AppDelegate")
            #expect(src.contains("entry: .app") == file.hasSuffix("App/AppDelegate.swift"), "\(file) launches as the app")
            // One file holds the switch and the only read of a value.
            let own = file.hasSuffix("Configuration/KeychainItems.swift")
            #expect(src.contains("SecKeychainSetUserInteractionAllowed(") == own, "\(file) changes Keychain prompts")
            if !own { #expect(!src.contains("kSecReturnData"), "\(file) reads a Keychain value itself") }
        }
    }

    #if DEBUG
    /// The real process, as a headless command starts: macOS itself says prompts are off.
    @Test func aHeadlessProcessHasPromptsOff() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("noteling-prompts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: Self.root + ".build/debug/Familiar")
        child.arguments = ["--probe-keychain-prompts"]
        child.environment = ProcessInfo.processInfo.environment.merging(["NOTELING_HOME": home.path]) { _, own in own }
        let out = Pipe()
        child.standardOutput = out
        child.standardError = FileHandle.nullDevice
        try child.run()
        let end = try await ChildEnd.of(child, limit: 20)
        #expect(end.status == 0)
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(text == "status 0 allowed false access silent\n")
    }
    #endif

    // MARK: what a read says

    @Test(arguments: [errSecInteractionNotAllowed, errSecInteractionRequired, errSecAuthFailed])
    func aRefusedReadNeedsOKOnlyWhenHeadless(status: OSStatus) {
        #expect(KeychainItems.found(status, nil, access: .silent) == .needsOK)
        #expect(KeychainItems.found(status, nil, access: .interactive) == .missing)   // the app, as before
    }

    @Test func missingAndValuesAreTheSameForBoth() {
        for access in [KeychainItems.Access.silent, .interactive] {
            #expect(KeychainItems.found(errSecItemNotFound, nil, access: access) == .missing)
            #expect(KeychainItems.found(errSecUserCanceled, nil, access: access) == .missing)
            #expect(KeychainItems.found(errSecSuccess, Data(" v1\n".utf8), access: access) == .value("v1"))
            #expect(KeychainItems.found(errSecSuccess, Data(" ".utf8), access: access) == .missing)
        }
    }

    // MARK: where a key is looked for

    private final class Fake {
        var items: [String: KeychainItems.Found]
        var file: String?
        var adopts = true
        var read: [String] = [], adopted: [String] = [], dropped: [String] = []
        init(_ items: [String: KeychainItems.Found], file: String? = nil) { self.items = items; self.file = file }
        func find(_ access: KeychainItems.Access) -> KeychainItems.Found {
            KeychainItems.find(service: "now", older: ["old1", "old2"], access: access,
                               read: { self.read.append($0); return self.items[$0] ?? .missing }, inFile: { self.file },
                               adopt: { if self.adopts { self.adopted.append($0) }; return self.adopts }, drop: { self.dropped.append($0) })
        }
    }

    @Test func theCurrentNameNeedingOKStopsThere() {
        let fake = Fake(["now": .needsOK, "old1": .value("stale")], file: "stale")
        #expect(fake.find(.silent) == .needsOK)
        #expect(fake.read == ["now"] && fake.adopted.isEmpty)
    }

    @Test(arguments: ["old1", "old2"])
    func anOlderNameNeedingOKIsNotMissing(name: String) {
        let fake = Fake([name: .needsOK])
        #expect(fake.find(.silent) == .needsOK)
        #expect(fake.read == ["now", "old1", "old2"] && fake.dropped.isEmpty)
    }

    @Test func aLaterOlderNameStillCounts() {
        let fake = Fake(["old1": .needsOK, "old2": .value("v")])
        #expect(fake.find(.silent) == .value("v"))
        #expect(fake.adopted == ["v"] && fake.dropped == ["old2"])
    }

    @Test func nothingAnywhereIsMissing() { #expect(Fake([:]).find(.silent) == .missing) }

    /// A value in the secrets file is used when the Keychain won't take a copy silently; the app goes on as before.
    @Test func aFileValueThatCannotBeCopied() {
        let silent = Fake([:], file: "f"); silent.adopts = false
        #expect(silent.find(.silent) == .value("f"))
        #expect(silent.read == ["now"])
        let app = Fake(["old1": .value("o")], file: "f"); app.adopts = false
        #expect(app.find(.interactive) == .value("o"))
        #expect(app.dropped.isEmpty)
    }

    // MARK: what a command says

    private static func scoped<T>(_ needsOK: Set<String>, _ body: () throws -> T) rethrows -> T {
        let none = FileManager.default.temporaryDirectory.appendingPathComponent("no-secrets-\(UUID().uuidString).json")
        return try Secrets.$scope.withValue(Secrets.Scope(source: .store, file: none, needsOK: needsOK)) { try body() }
    }

    @Test func theMessageNamesTheSecretAndSettings() {
        for name in ["SHOP_GW", "ANTHROPIC_API_KEY"] {
            let text = Secrets.needsOKMessage([name])
            #expect(text.contains(name) && text.contains("macOS needs your OK") && text.contains("Open Noteling Settings"))
        }
    }

    /// `--ask` prints `setupMessage` and exits 1 when there is no client.
    @Test func askWithAKeyThatNeedsOKSaysSo() {
        var config = Config()
        config.connectionMode = "api"
        Self.scoped(["ANTHROPIC_API_KEY"]) {
            #expect(config.resolvedApiKey(environment: [:], secret: { Secrets.resolve($0, for: "t") }) == nil)
            #expect(ConversationBackend.setupMessage(config: config) == Secrets.needsOKMessage(["ANTHROPIC_API_KEY"]))
        }
        Self.scoped([]) { #expect(ConversationBackend.setupMessage(config: config) == "Add your API key in Noteling Settings to connect to Claude.") }
    }

    @Test func aHeaderSecretThatNeedsOKSaysSo() {
        var config = Config()
        config.connectionMode = "api"
        config.apiBaseURL = "https://gateway.example.com"
        config.apiHeaders = ["X-Key": "$SHOP_GW"]
        Self.scoped(["SHOP_GW"]) {
            #expect(ConversationBackend.make(config: config) == nil)
            #expect(ConversationBackend.setupMessage(config: config) == Secrets.needsOKMessage(["SHOP_GW"]))
        }
        Self.scoped([]) { #expect(ConversationBackend.setupMessage(config: config).contains("a secret that isn't set")) }
    }

    @Test func aScriptWhoseSecretNeedsOKDoesNotStart() {
        Self.scoped(["SHOP_KEY_404"]) {
            #expect(ScriptRunner.secretEnv(["SHOP_KEY_404"], for: "t") == [:])
            #expect(ScriptRunner.blocked(["SHOP_KEY_404", "OTHER_404"], resolved: [:]) == Secrets.needsOKMessage(["SHOP_KEY_404"]))
            #expect(ScriptRunner.blocked(["OTHER_404"], resolved: [:]) == nil)   // missing, as before
        }
    }

    /// The whole way through the runner: the script never runs, and its error is the message.
    @Test func runningSuchAScriptFailsBeforeItStarts() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("needs-ok-\(UUID().uuidString)")
        let scripts = dir.appendingPathComponent("scripts")
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ran = dir.appendingPathComponent("ran")
        let file = scripts.appendingPathComponent("go.py")
        try Data("def run():\n    open(\"\(ran.path)\", \"w\").close()\n    return 1\n".utf8).write(to: file)
        let tool = ScriptTool(id: "needs_ok__go", packDir: "needs-ok", fileName: "go.py", path: file, description: "",
                              inputSchema: ["type": "object", "properties": [:]], dependencies: [])
        func run(_ needsOK: Set<String>) async throws {
            let scope = Secrets.Scope(source: .store, file: dir.appendingPathComponent("none.json"), needsOK: needsOK)
            _ = try await Secrets.$scope.withValue(scope) { try await ScriptRunner(config: Config()).result(tool, secrets: ["SHOP_KEY_404"]) }
        }
        do {
            try await run(["SHOP_KEY_404"])
            Issue.record("it should have failed")
        } catch let failure as ScriptRunnerError {
            #expect(failure.message == Secrets.needsOKMessage(["SHOP_KEY_404"]))
        }
        #expect(!FileManager.default.fileExists(atPath: ran.path))
        try await run([])   // a secret that's only missing doesn't stop it, as before
        #expect(FileManager.default.fileExists(atPath: ran.path))
    }

    @Test func aReadThatWorksLaterClearsIt() {
        let notes = Secrets.NeedsOK()
        #expect(notes.note("K404", .needsOK, for: "t") == nil && notes.contains("K404"))
        #expect(notes.note("K404", .value("v"), for: "t") == "v" && !notes.contains("K404"))
        _ = notes.note("K404", .needsOK, for: "t")
        #expect(notes.note("K404", .missing, for: "t") == nil && !notes.contains("K404"))
    }
}
