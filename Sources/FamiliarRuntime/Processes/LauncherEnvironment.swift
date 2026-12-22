import Foundation

/// #395: in a home set by the environment (`$NOTELING_HOME` / `$FAMILIAR_HOME`), a secret's name, its handle, is taken
/// out of the environment every child inherits from whatever started Noteling, so a value set there never reaches a
/// script or the Claude CLI. Only a value Noteling hands over itself (a `fixture` home's required secret) arrives, as an
/// overlay after this. The app turns it on at launch for such a home and adds each handle as it learns it: config.json's
/// headers and secret scripts, each pack's and job's `requires`.
///
/// The names live here, not in the app, because Subprocess and the Claude CLI client are in this module and can't see
/// the app's Config. They are only ever added: a name left after its pack is gone only means one more is stripped.
package enum LauncherEnvironment {
    /// Whether handles are stripped, and which names are handles.
    package final class Rule: @unchecked Sendable {
        private let lock = NSLock()
        private var on: Bool
        private var names: Set<String>
        private var reported: Set<String> = []

        package init(strips: Bool = false, handles: Set<String> = []) { on = strips; names = handles }

        package var strips: Bool {
            get { lock.lock(); defer { lock.unlock() }; return on }
            set { lock.lock(); on = newValue; lock.unlock() }
        }
        package var handles: Set<String> { lock.lock(); defer { lock.unlock() }; return names }
        package func add<S: Sequence>(_ more: S) where S.Element == String {
            lock.lock(); names.formUnion(more); lock.unlock()
        }
        /// True the first time `name` is reported, so each line is logged once.
        package func firstReport(_ name: String) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return reported.insert(name).inserted
        }
    }

    /// This launch's rule.
    package static let launch = Rule()
    /// A task's own rule, for tests, so nothing they add reaches the launch's: `LauncherEnvironment.$scope.withValue`.
    @TaskLocal package static var scope: Rule?
    /// The rule in effect here: the task's, else this launch's.
    package static var current: Rule { scope ?? launch }

    /// Names every process needs, never stripped even when a header or `requires` names one.
    package static func isEssential(_ name: String) -> Bool {
        ["PATH", "HOME", "TMPDIR", "USER", "SHELL", "LANG"].contains(name) || name.hasPrefix("LC_")
    }

    /// Turns stripping on: a home set by the environment.
    package static func stripHandles(_ rule: Rule = current) { rule.strips = true }

    /// Adds names that are handles.
    package static func add<S: Sequence>(_ names: S, to rule: Rule = current) where S.Element == String { rule.add(names) }

    /// `source` without any handle, when `rule` strips them.
    package static func stripped(_ source: [String: String], rule: Rule = current) -> [String: String] {
        guard rule.strips else { return source }
        let handles = rule.handles
        return source.filter { !handles.contains($0.key) || isEssential($0.key) }
    }

    /// The handles in `source` that `stripped` takes out, sorted.
    package static func dropped(_ source: [String: String], rule: Rule = current) -> [String] {
        guard rule.strips else { return [] }
        let handles = rule.handles
        return source.keys.filter { handles.contains($0) && !isEssential($0) }.sorted()
    }
}
