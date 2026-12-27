import Foundation
import FamiliarRuntime

/// The secret names (handles) a configuration uses, for `LauncherEnvironment` to take out of a home set by the
/// environment's child processes (#395).
enum SecretHandles {
    /// The handles config names: each header's `$NAME`, each secret a script makes, the team-tools token and the
    /// Anthropic key.
    static func names(in config: Config) -> Set<String> {
        Set(GatewayHeaders.secretNames(config.apiHeaders)).union(config.secretScripts.keys).union([LinkedTools.tokenKey, "ANTHROPIC_API_KEY"])
    }

    /// Adds `config`'s handles to those `rule` strips.
    static func register(_ config: Config, rule: LauncherEnvironment.Rule = LauncherEnvironment.current) {
        add(names(in: config), to: rule)
    }

    /// Adds names that are handles (a pack's or a job's `requires`). A name every process needs (PATH, HOME, …) is
    /// never stripped; each such name is logged once. Returns the lines it logged.
    @discardableResult
    static func add<S: Sequence>(_ names: S, to rule: LauncherEnvironment.Rule = LauncherEnvironment.current) -> [String] where S.Element == String {
        let list = Array(names)
        LauncherEnvironment.add(list, to: rule)
        var lines: [String] = []
        for name in Set(list).sorted() where LauncherEnvironment.isEssential(name) && rule.firstReport("essential " + name) {
            let line = "secrets: \(name) is named as a secret, but every process needs it, so it's passed on as is"
            Log.info(line)
            lines.append(line)
        }
        return lines
    }

    /// At launch, before any child can start: a home whose secrets don't come from the store strips handles, starting
    /// with config's.
    static func prepare(_ config: Config, source: Secrets.Source, rule: LauncherEnvironment.Rule = LauncherEnvironment.current) {
        if source != .store { LauncherEnvironment.stripHandles(rule) }
        register(config, rule: rule)
    }
}

extension Secrets {
    /// The store and source a launch uses, and whether it's the app, the only one that may show a Keychain prompt (#404).
    struct Launch: Equatable { var store: Store; var source: Source; var entry: KeychainItems.Entry }

    /// Every entry point, the app's and each headless command's, calls this before anything can read a secret or start
    /// a child (#395): which store and source this launch uses, and the handles its children don't inherit, into `rule`.
    /// The same config gives the same answer, so calling it again is harmless. A launch is headless unless it says it's
    /// the app.
    static func prepareLaunch(config: Config, entry: KeychainItems.Entry = .headless, environment: [String: String] = ProcessInfo.processInfo.environment,
                              isDeveloperID: @autoclosure () -> Bool, rule: LauncherEnvironment.Rule = LauncherEnvironment.launch) -> Launch {
        let launch = Launch(store: chooseStore(configValue: config.secretsStore, isDeveloperID: isDeveloperID(), environment: environment),
                            source: chooseSource(configValue: config.secretsSource, environment: environment), entry: entry)
        SecretHandles.prepare(config, source: launch.source, rule: rule)
        return launch
    }

    /// Makes `launch` this process's store and source, and turns Keychain prompts on for the app or off for the rest.
    static func begin(_ launch: Launch) {
        store = launch.store
        source = launch.source
        keychain = KeychainItems.access(for: launch.entry)
        if keychain == .refused { Log.info("secrets: Keychain prompts couldn't be turned off, so this run doesn't read the Keychain") }
    }
}
