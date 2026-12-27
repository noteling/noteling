import Foundation
import Testing
@testable import Familiar
@testable import FamiliarRuntime

/// #395 PR 3: in a home set by the environment, a secret set in the environment Noteling was started with (or in its
/// config.json `env`) never reaches a child, and the needs-secret checks don't count it; a `fixture` value still arrives.
/// Each test binds its own `LauncherEnvironment.Rule` and `Secrets.Scope`, so nothing here changes the launch's.
@Suite @MainActor
struct LauncherEnvTests {
    static let launcher = ["SHOP_API_KEY": "launcher-k", "SHOP_GW": "launcher-gw", "GATEWAY_TOKEN": "launcher-tok",
                           "ANTHROPIC_API_KEY": "sk-launcher", LinkedTools.tokenKey: "github_pat_launcher", "PLAIN": "kept"]

    static var gatewayConfig: Config {
        var config = Config()
        config.connectionMode = "api"
        config.apiBaseURL = "https://gateway.example.com"
        config.apiHeaders = ["X-Gateway-Key": "$SHOP_GW", "Authorization": "$GATEWAY_TOKEN"]
        config.apiSecretScripts = ["GATEWAY_TOKEN": "gateway-auth/token"]
        return config
    }

    static func overrideHome<T>(_ handles: Set<String> = [], _ body: () async throws -> T) async rethrows -> T {
        try await LauncherEnvironment.$scope.withValue(LauncherEnvironment.Rule(strips: true, handles: handles)) { try await body() }
    }

    static func secretsScope<T>(_ source: Secrets.Source, file: [String: String] = [:], _ body: () async throws -> T) async throws -> T {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("launcher-env-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("secrets.json")
        try JSONSerialization.data(withJSONObject: file).write(to: url)
        return try await Secrets.$scope.withValue(Secrets.Scope(source: source, file: url)) { try await body() }
    }

    // MARK: - Which names are handles

    @Test func configsHandlesAreItsHeadersItsScriptedSecretsTheTokenAndTheKey() {
        #expect(SecretHandles.names(in: Self.gatewayConfig) == ["SHOP_GW", "GATEWAY_TOKEN", LinkedTools.tokenKey, "ANTHROPIC_API_KEY"])
        var config = Self.gatewayConfig   // a scripted secret no header names yet is a handle too
        config.apiSecretScripts["SIGNIN_TOKEN"] = "gateway-auth/signin"
        #expect(SecretHandles.names(in: config).contains("SIGNIN_TOKEN"))
    }

    @Test func registeringAddsToTheRuleItsGivenOnly() {
        let rule = LauncherEnvironment.Rule(strips: true)
        SecretHandles.register(Self.gatewayConfig, rule: rule)
        #expect(rule.handles.isSuperset(of: ["SHOP_GW", "GATEWAY_TOKEN", "ANTHROPIC_API_KEY", LinkedTools.tokenKey]))
        LauncherEnvironment.add(["SHOP_API_KEY"], to: rule)
        #expect(rule.handles.contains("SHOP_API_KEY"))
        let off = LauncherEnvironment.Rule()
        LauncherEnvironment.stripHandles(off)
        #expect(off.strips)
    }

    /// Quill's condition a: launch preparation alone, before any pack or job is loaded, strips config's handles in a
    /// home whose secrets don't come from the store, and leaves a default home alone.
    @Test func aLaunchBeforeAnyPackLoadsStillStripsConfigsHandles() {
        for source in [Secrets.Source.withheld, .fixture] {
            let rule = LauncherEnvironment.Rule()
            SecretHandles.prepare(Self.gatewayConfig, source: source, rule: rule)
            let base = Subprocess.baseEnvironment(Self.launcher, rule: rule)
            for name in ["SHOP_GW", "GATEWAY_TOKEN", LinkedTools.tokenKey, "ANTHROPIC_API_KEY"] {
                #expect(base[name] == nil, "\(name) reached a child under \(source)")
            }
            #expect(base["PLAIN"] == "kept")
        }
        let store = LauncherEnvironment.Rule()
        SecretHandles.prepare(Self.gatewayConfig, source: .store, rule: store)
        #expect(!store.strips && Subprocess.baseEnvironment(Self.launcher, rule: store)["SHOP_GW"] == "launcher-gw")
    }

    /// Quill's condition c: a name every process needs is never stripped, even when a header or `requires` names it.
    @Test func essentialNamesAreNeverStripped() {
        let rule = LauncherEnvironment.Rule(strips: true, handles: ["HOME", "PATH", "TMPDIR", "USER", "SHELL", "LANG", "LC_ALL", "LC_CTYPE", "SHOP_API_KEY"])
        let source = ["HOME": "/Users/x", "PATH": "/usr/bin", "TMPDIR": "/tmp/x", "USER": "x", "SHELL": "/bin/zsh", "LANG": "en_US.UTF-8",
                      "LC_ALL": "C", "LC_CTYPE": "UTF-8", "SHOP_API_KEY": "launcher-k"]
        let kept = LauncherEnvironment.stripped(source, rule: rule)
        #expect(kept == source.filter { $0.key != "SHOP_API_KEY" })
        #expect(LauncherEnvironment.dropped(source, rule: rule) == ["SHOP_API_KEY"])
        for name in ["HOME", "PATH", "TMPDIR", "USER", "SHELL", "LANG", "LC_ALL", "LC_MESSAGES"] { #expect(LauncherEnvironment.isEssential(name)) }
        for name in ["SHOP_API_KEY", "HOMEPAGE_TOKEN", "LCX"] { #expect(!LauncherEnvironment.isEssential(name)) }
    }

    /// Quill's condition d: the same name in the launcher's environment and in what Noteling hands over: the handed
    /// value wins and the launcher's is gone.
    @Test func theOverlayWinsAndTheLaunchersValueIsGone() {
        let rule = LauncherEnvironment.Rule(strips: true, handles: ["SHOP_API_KEY"])
        let env = Subprocess.environment(Self.launcher, overlay: ["SHOP_API_KEY": "fixture-handed"], rule: rule)
        #expect(env["SHOP_API_KEY"] == "fixture-handed")
        #expect(!env.values.contains("launcher-k"))
        #expect(Subprocess.environment(Self.launcher, overlay: [:], rule: rule)["SHOP_API_KEY"] == nil)
        // And a name that isn't a handle: the overlay wins over the launcher's value there too.
        #expect(Subprocess.environment(Self.launcher, overlay: ["PLAIN": "overlay"], rule: rule)["PLAIN"] == "overlay")
    }

    @Test func aPacksAndAJobsRequiresAreHandles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("launcher-env-packs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let pack = root.appendingPathComponent("shop")
        try FileManager.default.createDirectory(at: pack, withIntermediateDirectories: true)
        try "---\nname: Shop\nrequires: [SHOP_PACK_KEY]\n---\nShop tools.".write(to: pack.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        try await Self.overrideHome {
            await ToolRegistry(root: root, runner: ScriptRunner(config: Config())).reload()
            _ = try FolderJobFiles.parse(Data(#"{"name": "Orders", "requires": ["SHOP_JOB_KEY"]}"#.utf8), path: "orders", source: .team)
            #expect(LauncherEnvironment.current.handles.isSuperset(of: ["SHOP_PACK_KEY", "SHOP_JOB_KEY"]))
        }
    }

    /// Quill's condition c: the collision is logged, once per name.
    @Test func anEssentialNameNamedAsASecretIsLoggedOnce() {
        let rule = LauncherEnvironment.Rule(strips: true)
        let lines = SecretHandles.add(["HOME", "SHOP_API_KEY"], to: rule)
        #expect(lines.count == 1 && lines.first?.contains("HOME") == true)
        #expect(SecretHandles.add(["HOME"], to: rule).isEmpty)
        #expect(rule.handles.contains("SHOP_API_KEY"))
    }

    // MARK: - Headless commands (Quill's ruling on the PR 1 gap)

    /// A home set by the environment, with a secrets.json and the launcher's own copies of the same names.
    struct Home {
        let dir: URL
        var secrets: URL { dir.appendingPathComponent("secrets.json") }
        var environment: [String: String] { LauncherEnvTests.launcher.merging(["NOTELING_HOME": dir.path]) { _, home in home } }
        init() throws {
            dir = FileManager.default.temporaryDirectory.appendingPathComponent("launcher-env-home-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: ["SHOP_GW": "home-gw", "GATEWAY_TOKEN": "home-tok", "ANTHROPIC_API_KEY": "sk-home"])
                .write(to: secrets)
        }
    }

    /// What headless --ask reads, through prepareLaunch: the Claude client its headers need and the Anthropic key.
    static func asks(_ config: Config, in home: Home, rule: LauncherEnvironment.Rule) throws -> (Secrets.Launch, Bool, String?) {
        let launch = Secrets.prepareLaunch(config: config, environment: home.environment, isDeveloperID: true, rule: rule)
        return try LauncherEnvironment.$scope.withValue(rule) {
            try Secrets.$scope.withValue(Secrets.Scope(source: launch.source, file: home.secrets)) {
                var plain = Config()
                plain.connectionMode = "api"
                return (launch, ConversationBackend.make(config: config) != nil, plain.resolvedApiKey(environment: home.environment, secret: {
                    Secrets.resolve($0, for: "the Anthropic key")
                }))
            }
        }
    }

    @Test func headlessAskInAnOverrideHomeWithoutASecretsSourceReadsNothingAndStrips() throws {
        let home = try Home()
        defer { try? FileManager.default.removeItem(at: home.dir) }
        var config = Self.gatewayConfig
        config.apiSecretScripts = [:]   // the token is a saved secret here, so only the home's file could supply it
        let rule = LauncherEnvironment.Rule()
        let (launch, madeClient, key) = try Self.asks(config, in: home, rule: rule)
        #expect(launch == Secrets.Launch(store: .file, source: .withheld, entry: .headless))
        #expect(!madeClient && key == nil)
        let base = Subprocess.baseEnvironment(home.environment, rule: rule)
        #expect(base["SHOP_GW"] == nil && base["GATEWAY_TOKEN"] == nil && base["ANTHROPIC_API_KEY"] == nil && base[LinkedTools.tokenKey] == nil)
    }

    @Test func headlessAskInAFixtureHomeReadsItsOwnFile() throws {
        let home = try Home()
        defer { try? FileManager.default.removeItem(at: home.dir) }
        var config = Self.gatewayConfig
        config.apiSecretScripts = [:]
        config.secretsSource = "fixture"
        let rule = LauncherEnvironment.Rule()
        let (launch, madeClient, key) = try Self.asks(config, in: home, rule: rule)
        #expect(launch == Secrets.Launch(store: .file, source: .fixture, entry: .headless))
        #expect(madeClient && key == "sk-home")
        #expect(rule.strips && Subprocess.baseEnvironment(home.environment, rule: rule)["SHOP_GW"] == nil)
    }

    @Test func aDefaultHomesLaunchIsUnchanged() {
        var config = Self.gatewayConfig
        let rule = LauncherEnvironment.Rule()
        #expect(Secrets.prepareLaunch(config: config, environment: Self.launcher, isDeveloperID: true, rule: rule)
                == Secrets.Launch(store: .keychain, source: .store, entry: .headless))
        config.secretsStore = "file"
        #expect(Secrets.prepareLaunch(config: config, environment: Self.launcher, isDeveloperID: true, rule: rule).store == .file)
        #expect(!rule.strips)
    }

    /// main.swift reads config.json for every entry point, so that read must never write, copy or create anything.
    @Test func peekingAtConfigNeverWrites() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("launcher-env-peek-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config.json")
        #expect(Config.peek(file: file).secretsSource == "")
        #expect(!FileManager.default.fileExists(atPath: dir.path))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let bytes = Data(#"{"secretsSource": "fixture", "hotkey": 7}"#.utf8)   // hotkey of the wrong kind: read would rewrite
        try bytes.write(to: file)
        #expect(Config.peek(file: file).secretsSource == "fixture")
        #expect(try Data(contentsOf: file) == bytes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["config.json"])
    }

    // MARK: - The launcher's environment

    @Test func aDefaultHomeKeepsTheLaunchersEnvironment() {
        let rule = LauncherEnvironment.Rule(strips: false, handles: ["SHOP_API_KEY", "ANTHROPIC_API_KEY"])
        #expect(Subprocess.baseEnvironment(Self.launcher, rule: rule)["SHOP_API_KEY"] == "launcher-k")
        #expect(ClaudeCodeClient.environment(Self.launcher, rule: rule)["SHOP_API_KEY"] == "launcher-k")
        #expect(LauncherEnvironment.dropped(Self.launcher, rule: rule).isEmpty)
    }

    @Test func inAnOverrideHomeHandlesAreAbsentFromTheBaseAndTheCLIsEnvironment() {
        let rule = LauncherEnvironment.Rule(strips: true, handles: SecretHandles.names(in: Self.gatewayConfig).union(["SHOP_API_KEY"]))
        let base = Subprocess.baseEnvironment(Self.launcher, rule: rule)
        for name in ["SHOP_API_KEY", "SHOP_GW", "GATEWAY_TOKEN", "ANTHROPIC_API_KEY", LinkedTools.tokenKey] {
            #expect(base[name] == nil, "\(name) reached the base environment")
        }
        #expect(base["PLAIN"] == "kept" && base["PATH"] != nil)
        let cli = ClaudeCodeClient.environment(Self.launcher, rule: rule)
        #expect(cli["SHOP_API_KEY"] == nil && cli["SHOP_GW"] == nil && cli[LinkedTools.tokenKey] == nil && cli["PLAIN"] == "kept")
        #expect(LauncherEnvironment.dropped(Self.launcher, rule: rule) == ["ANTHROPIC_API_KEY", "GATEWAY_TOKEN", LinkedTools.tokenKey, "SHOP_API_KEY", "SHOP_GW"].sorted())
    }

    @Test func aValueNotelingHandsOverStillArrivesAfterTheStrip() async throws {
        try await Self.overrideHome(["SHOP_API_KEY"]) {
            let r = try await Subprocess.run("/usr/bin/env", [], env: ["SHOP_API_KEY": "fixture-handed"])
            #expect(r.stdout.split(separator: "\n").contains("SHOP_API_KEY=fixture-handed"))
        }
    }

    // MARK: - config.json env (f)

    @Test func configEnvLosesItsHandlesInAnOverrideHomeOnly() {
        let extra = ["SHOP_API_KEY": "from-config", "PLAIN": "ok"]
        #expect(ScriptRunner.configEnv(extra, rule: LauncherEnvironment.Rule(strips: true, handles: ["SHOP_API_KEY"])) == ["PLAIN": "ok"])
        #expect(ScriptRunner.configEnv(extra, rule: LauncherEnvironment.Rule(strips: false, handles: ["SHOP_API_KEY"])) == extra)
    }

    @Test func aScriptGetsTheFixtureValueNotConfigsNorTheLaunchers() async throws {
        let pack = try SecretScrubTests.Pack("launcher-env-script", script: "    return os.environ.get(\"SHOP_API_KEY\", \"none\") + \" \" + value",
                                             valueFrom: "PLAIN")
        defer { try? FileManager.default.removeItem(at: pack.root) }
        try await Self.overrideHome(["SHOP_API_KEY"]) {
            let runner = ScriptRunner(config: Config())
            runner.extraEnv = ["SHOP_API_KEY": "from-config", "PLAIN": "ok"]
            try await SecretScrub.$values.withValue(SecretScrub.Values()) {
                let unset = try await Self.secretsScope(.withheld) { try await runner.result(pack.tool, secrets: ["SHOP_API_KEY"]) }
                #expect(unset as? String == "none ok")
                let fixture = try await Self.secretsScope(.fixture, file: ["SHOP_API_KEY": "fixture-required"]) {
                    try await runner.result(pack.tool, secrets: ["SHOP_API_KEY"], scrubResult: false)
                }
                #expect(fixture as? String == "fixture-required ok")
            }
        }
    }

    // MARK: - The needs-secret checks

    @Test func theLaunchersEnvironmentCountsOnlyInTheDefaultHome() async throws {
        let env = ["SHOP_API_KEY": "launcher-k"]
        #expect(try await Self.secretsScope(.store) { Secrets.launcherHas("SHOP_API_KEY", environment: env) })
        #expect(try await !Self.secretsScope(.withheld) { Secrets.launcherHas("SHOP_API_KEY", environment: env) })
        #expect(try await !Self.secretsScope(.fixture) { Secrets.launcherHas("SHOP_API_KEY", environment: env) })
    }

    @Test func missingRequirementsReportsALauncherOnlySecretInAnOverrideHome() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("launcher-env-missing-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = root.appendingPathComponent("shop")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "---\nname: Shop\nrequires: [SHOP_API_KEY]\n---\nShop tools.".write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        let registry = ToolRegistry(root: root, runner: ScriptRunner(config: Config()))
        await registry.reload()
        let packs = registry.packs
        let env = ["SHOP_API_KEY": "launcher-k"]
        let store = try await Self.secretsScope(.store) { registry.missingRequirements(for: packs, environment: env).flatMap(\.keys) }
        let fixture = try await Self.secretsScope(.fixture) { registry.missingRequirements(for: packs, environment: env).flatMap(\.keys) }
        #expect(store.isEmpty)
        #expect(fixture == ["SHOP_API_KEY"])
    }

    @Test func bothJobChecksDontCountTheLauncherInAnOverrideHome() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("launcher-env-jobs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FolderJobStore(directory: root.appendingPathComponent("jobs"), results: root.appendingPathComponent("job-results"))
        let buttons = FolderJobButtons(store: store, execute: { _ in throw FolderJobError("not run") })
        let runner = FolderJobRunner(store: store, execute: { _ in throw FolderJobError("not run") })
        // PATH is set wherever the tests run; it stands in for a secret set where Noteling was started.
        #expect(try await Self.secretsScope(.store) { buttons.hasSecret("PATH") && runner.hasSecret("PATH") })
        #expect(try await Self.secretsScope(.fixture) { !buttons.hasSecret("PATH") && !runner.hasSecret("PATH") })
    }

    // MARK: - The Anthropic key from the environment (Quill's ruling b on #399)

    @Test func theEnvironmentsKeyCountsOnlyInTheDefaultHomeAndJoinsTheSet() async {
        await SecretScrub.$values.withValue(SecretScrub.Values()) {
            let key = "sk-env-" + UUID().uuidString.prefix(8).lowercased()
            let config = Config()
            #expect(config.resolvedApiKey(source: .store, environment: ["ANTHROPIC_API_KEY": key], secret: { _ in nil }) == key)
            #expect(SecretScrub.scrub("key \(key)") == "key ‹secret ANTHROPIC_API_KEY›")
            #expect(config.resolvedApiKey(source: .fixture, environment: ["ANTHROPIC_API_KEY": "sk-env-other"], secret: { _ in nil }) == nil)
        }
    }

    // MARK: - Settings (Quill's ruling 2 on #398)

    @Test func settingsSaysAWithheldHomeDoesntUseSavedSecrets() {
        let notice = SettingsModel.secretsNotice(source: .withheld)
        #expect(notice?.contains("doesn't use saved secrets") == true)
        #expect(notice?.contains(#""secretsSource": "fixture""#) == true)
        #expect(SettingsModel.secretsNotice(source: .store) == nil)
        #expect(SettingsModel.secretsNotice(source: .fixture) == nil)
    }
}

/// #395 PR 3: under `none` (withheld), a header's scripted secret is never made; under `fixture` it is, and the made
/// value joins the scrub set.
@Suite @MainActor
struct SecretScriptsOverrideTests {
    @Test func aWithheldHomeNeverRunsASecretScript() async throws {
        let place = try SecretScriptsTests.Place("secret-script-withheld", returns: #"return "Bearer tok-withheld""#)
        defer { try? FileManager.default.removeItem(at: place.root) }
        let secrets = place.secrets()
        let message = try await LauncherEnvTests.secretsScope(.withheld) {
            await SecretScriptsTests.message { try await secrets.headers(for: place.config, secret: ScriptedSecrets.storedSecret) }
        }
        #expect(place.runs == 0)
        #expect(message?.contains("GATEWAY_TOKEN") == true && message?.contains("set by the environment") == true)
    }

    @Test func aFixtureHomeRunsItAndTheValueJoinsTheSet() async throws {
        let made = "Bearer tok-fixture-" + UUID().uuidString.prefix(8).lowercased()
        let place = try SecretScriptsTests.Place("secret-script-fixture", returns: "return \"\(made)\"")
        defer { try? FileManager.default.removeItem(at: place.root) }
        let secrets = place.secrets()
        try await SecretScrub.$values.withValue(SecretScrub.Values()) {
            let headers = try await LauncherEnvTests.secretsScope(.fixture) {
                try await secrets.headers(for: place.config, secret: ScriptedSecrets.storedSecret)
            }
            #expect(headers["Authorization"] == made && place.runs == 1)
            #expect(SecretScrub.scrub(made) == "‹secret GATEWAY_TOKEN›")
        }
    }
}
