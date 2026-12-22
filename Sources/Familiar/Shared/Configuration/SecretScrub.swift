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

        /// The first handle a value was handed out under keeps it.
        func add(_ name: String, _ value: String) {
            guard value.count >= SecretScrub.minimumLength else { return }
            lock.lock(); defer { lock.unlock() }
            if names[value] == nil { names[value] = name }
        }

        /// Longest first, so a value that holds a shorter one is replaced whole.
        var sorted: [(value: String, name: String)] {
            lock.lock(); defer { lock.unlock() }
            return names.map { (value: $0.key, name: $0.value) }
                .sorted { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.value < $1.value }
        }
    }

    static let shared = Values()
    @TaskLocal static var values: Values?
    static var current: Values { values ?? shared }

    /// Adds a value handed out under `name`.
    static func remember(_ name: String, _ value: String) { current.add(name, value) }

    /// `text` with every remembered value in it replaced by `‹secret NAME›`.
    static func scrub(_ text: String) -> String { scrub(text, with: current.sorted) }

    private static func scrub(_ text: String, with values: [(value: String, name: String)]) -> String {
        var out = text
        for (value, name) in values where out.contains(value) {
            out = out.replacingOccurrences(of: value, with: "‹secret \(name)›")
        }
        return out
    }

    /// The same through a parsed JSON value: strings, and the keys and values of lists and objects inside it.
    static func scrub(any object: Any) -> Any {
        let values = current.sorted
        return values.isEmpty ? object : scrub(any: object, with: values)
    }

    private static func scrub(any object: Any, with values: [(value: String, name: String)]) -> Any {
        switch object {
        case let text as String: return scrub(text, with: values)
        case let list as [Any]: return list.map { scrub(any: $0, with: values) }
        case let fields as [String: Any]:
            var out: [String: Any] = [:]
            for (key, value) in fields { out[scrub(key, with: values)] = scrub(any: value, with: values) }
            return out
        default: return object
        }
    }
}
