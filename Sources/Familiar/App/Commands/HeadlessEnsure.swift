import AppKit
import Foundation

/// `--ensure STATE --profile zoom` (0.10.43). Fail-first stub: the types the tests use, no behaviour yet.
enum HeadlessEnsure {
    enum Exit: Int32 { case bindingLost = 11, ambiguous = 12, unknownOutcome = 13, numberMismatch = 14 }

    static let baselineFresh: TimeInterval = 180

    struct Copy: Equatable { var pid: Int32; var started: Double }

    struct Window: Equatable {
        var id: UInt32
        var pid: Int32
        var role: String
        var subrole: String?
        var identifier: String?
        var elements: [PageElement]
    }

    struct Report: Codable, Equatable {
        var ok: Bool
        var exit: Int32
        var error: String?
        var reason: String?
        var state_before: String?
        var state_after: String?
        var pressed: Bool?
        var binding: String?
        var bind: String?
        var baseline: String?
    }

    struct Hands {
        var trusted: () -> Bool
        var copies: () -> [Copy]
        var alive: (Copy) -> Bool
        var windows: (Copy) -> [Window]
        var press: (Copy, UInt32, PageElement) -> (() -> Bool)?
        var spend: (String) -> Bool
        var secret: () -> String
        var now: () -> Date
        var wait: (TimeInterval) -> Void
    }

    static func denied(_ label: String?) -> Bool { false }

    static func run(_ args: [String], hands: Hands, stdin: () -> String?, print say: (String) -> Void) -> Int32 {
        say(HeadlessClick.json(HeadlessClick.Report(ok: false, exit: HeadlessRead.Exit.usage.rawValue, error: "not built")))
        return HeadlessRead.Exit.usage.rawValue
    }
}
