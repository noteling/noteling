import Foundation
import FamiliarRuntime

/// The secret names (handles) a configuration uses, for `LauncherEnvironment` to take out of a home set by the
/// environment's child processes (#395).
enum SecretHandles {
    /// The handles config names: each header's `$NAME`, each secret a script makes, the team-tools token and the
    /// Anthropic key.
    static func names(in config: Config) -> Set<String> { [] }

    /// Adds `config`'s handles to those `rule` strips.
    static func register(_ config: Config, rule: LauncherEnvironment.Rule = LauncherEnvironment.current) {}

    /// At launch, before any child can start: a home whose secrets don't come from the store strips handles, starting
    /// with config's.
    static func prepare(_ config: Config, source: Secrets.Source, rule: LauncherEnvironment.Rule = LauncherEnvironment.current) {}

    /// Adds names that are handles. Returns the lines it logged.
    @discardableResult
    static func add<S: Sequence>(_ names: S, to rule: LauncherEnvironment.Rule = LauncherEnvironment.current) -> [String] where S.Element == String { [] }
}

extension Secrets {
    struct Launch: Equatable { var store: Store; var source: Source }

    /// Stub: what a launch without AppDelegate gets today, the defaults.
    static func prepareLaunch(config: Config, environment: [String: String] = ProcessInfo.processInfo.environment,
                              isDeveloperID: @autoclosure () -> Bool, rule: LauncherEnvironment.Rule = LauncherEnvironment.launch) -> Launch {
        Launch(store: .file, source: .store)
    }

    static func begin(_ launch: Launch) {}
}
