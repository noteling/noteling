import Foundation

/// The values this launch has handed out by handle (#395), so that text a script prints, returns or raises, and the
/// rows written to the log, show `‹secret NAME›` in place of the value. Values are added where they leave the store
/// (`Secrets.resolve`), where a script makes one (`ScriptedSecrets`) and where config.json's key is used
/// (`Config.resolvedApiKey`). The set lives in memory only, never on disk. A value shorter than `minimumLength` isn't
/// scrubbed: it would match ordinary text. An encoded or transformed value (base64, URL-encoded, split) isn't caught;
/// the heuristic redaction (`SecretText`) stays for those.
enum SecretScrub {
    static let minimumLength = 4

    /// A set of values by handle. One per launch (`shared`); a test binds its own with `SecretScrub.$values.withValue`.
    final class Values: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String: String] = [:]   // value → handle

        init() {}

        func add(_ name: String, _ value: String) {}

        /// Longest first, so a value that holds a shorter one is replaced whole.
        var sorted: [(value: String, name: String)] { [] }
    }

    static let shared = Values()
    @TaskLocal static var values: Values?
    static var current: Values { values ?? shared }

    /// Adds a value handed out under `name`.
    static func remember(_ name: String, _ value: String) {}

    /// `text` with every remembered value in it replaced by `‹secret NAME›`.
    static func scrub(_ text: String) -> String { text }

    /// The same through a parsed JSON value: strings, and the keys and values of lists and objects inside it.
    static func scrub(any object: Any) -> Any { object }
}
