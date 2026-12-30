import Foundation

/// An option no command takes used to start the whole app, with its due jobs. A mistyped command shouldn't.
enum UnknownOption {
    /// One line for stderr, or nil when these arguments (without the program) may start the app. macOS's own launch
    /// arguments have a single dash. Only the option's name is repeated: the rest can be text someone meant to type.
    static func refusal(_ args: [String]) -> String? {
        guard let option = args.first(where: { $0.hasPrefix("--") }) else { return nil }
        let name = option.prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return "\(name) isn't a command Noteling knows. Noteling --help lists them."
    }
}
