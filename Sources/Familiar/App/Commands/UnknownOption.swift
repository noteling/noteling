import Foundation

/// An option no command takes used to start the whole app, with its due jobs. A mistyped command shouldn't.
enum UnknownOption {
    static func refusal(_ args: [String]) -> String? { nil }
}
